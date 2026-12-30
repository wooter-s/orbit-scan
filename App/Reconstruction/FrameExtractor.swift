import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 从环绕视频里抽出清晰、角度分布均匀的帧，写成 JPEG 作为摄影测量输入。
///
/// 速度：所有候选时间按升序一次交给 `images(for:)`，先用缩小的画面打分；
/// 只有被选中的帧再按原尺寸取一次。比逐帧零容差寻帧快得多，内存里也只留缩略图。
struct FrameExtractor {
    /// 想要的帧数；nil 时按视频时长估算（约每秒 3 帧，限制在 40～200）。
    var targetCount: Int?
    /// 帧数上限。本机重建时取 PhotogrammetrySession.limits.maximumNumberOfInputImages。
    var maxCount = 200
    /// 每个时间槽评估几帧，挑最清晰的。
    var candidatesPerSlot = 3
    /// 输出 JPEG 的最长边，0 表示保持原尺寸。
    /// 本机重建时必须不超过 PhotogrammetrySession.limits.maximumInputImageDimension，否则照片会被整张忽略。
    var maxDimension: CGFloat = 0
    var jpegQuality: CGFloat = 0.92
    /// 录制时相机的 35mm 等效焦距，写入每帧 EXIF。为空时尝试从视频元数据读取。
    var focalLength35mm: Double?
    /// 应用内录制时记下的转角轨迹。有轨迹就按角度抽帧，没有（导入的视频、转台模式）就按时间抽帧。
    var motionTrack: MotionTrack?
    /// 轨迹只用来写重力等附加数据、不用来定抽帧位置（转台模式：手机不动，物体在转）。
    var sampleByTimeEvenWithTrack = false
    /// 按角度抽帧时每隔多少度取一帧。
    var stepDegrees: Double = 4
    /// 追加补拍时从第几张开始编号，并保留目录里已有的照片。
    var appendStartIndex: Int?
    /// 第几段拍摄，写进附加数据，建模后定位缺角时区分。
    var segment = 0

    /// 本次实际用的抽帧方式，给界面显示。
    enum Strategy { case byAngle, byTime }

    struct Output {
        /// 本次留下的帧数。
        let count: Int
        /// 因为明显比前后帧模糊而剔除的帧数。
        let blurryRemoved: Int
        /// 按时间抽帧时，因为和前一张几乎一样而剔除的帧数。
        let duplicatesRemoved: Int
        let strategy: Strategy
        let videoDuration: Double
    }

    func extract(video: URL, into directory: URL,
                 progress: @escaping @Sendable (Double) -> Void) async throws -> Output {
        let asset = AVURLAsset(url: video)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 1 else { throw ExtractionError.tooShort }

        let limit = max(maxCount, 20)
        let count = min(targetCount ?? min(max(Int(duration * 3), 40), 200), limit)
        let plan: FrameSamplingPlan
        let strategy: Strategy
        if let motionTrack, !sampleByTimeEvenWithTrack,
           let byAngle = FrameSamplingPlan(track: motionTrack, duration: duration, stepDegrees: stepDegrees,
                                           maxCount: limit, candidatesPerSlot: candidatesPerSlot) {
            plan = byAngle
            strategy = .byAngle
        } else {
            plan = FrameSamplingPlan(duration: duration, targetCount: count, candidatesPerSlot: candidatesPerSlot)
            strategy = .byTime
        }
        var focalLength = focalLength35mm
        if focalLength == nil {
            focalLength = await Self.focalLengthFromMetadata(asset)
        }

        // 第一遍：缩小的画面给每个候选打分，同时留一张很小的缩略图用来判断重复。
        let scorer = AVAssetImageGenerator(asset: asset)
        scorer.appliesPreferredTrackTransform = true
        scorer.requestedTimeToleranceBefore = .zero
        scorer.requestedTimeToleranceAfter = .zero
        scorer.maximumSize = CGSize(width: 1080, height: 1080)

        var flat: [(slot: Int, time: Double)] = []
        for (slot, candidates) in plan.slots.enumerated() {
            for time in candidates { flat.append((slot, time)) }
        }
        flat.sort { $0.time < $1.time }
        var best: [Int: (time: Double, score: Double, thumbnail: [UInt8])] = [:]
        var processed = 0
        for await element in scorer.images(for: flat.map { CMTime(seconds: $0.time, preferredTimescale: 600) }) {
            try Task.checkCancellation()
            let request = flat[processed]
            processed += 1
            if case .success(_, let image, _) = element {
                let score = Self.sharpness(of: image)
                if score > (best[request.slot]?.score ?? -1) {
                    best[request.slot] = (request.time, score, Self.thumbnail(of: image))
                }
            }
            progress(0.6 * Double(processed) / Double(max(flat.count, 1)))
            if processed >= flat.count { break }
        }

        // 去掉重复和模糊的，再决定要原尺寸取哪些。
        var chosen = best.keys.sorted().map { (slot: $0, time: best[$0]!.time, score: best[$0]!.score, thumb: best[$0]!.thumbnail) }
        var duplicates = 0
        if strategy == .byTime {
            let redundant = Set(DuplicateFilter.redundantIndices(thumbnails: chosen.map(\.thumb)))
            duplicates = redundant.count
            chosen = chosen.enumerated().filter { !redundant.contains($0.offset) }.map(\.element)
        }
        let blurry = Set(FrameSelection.blurryOutliers(scores: chosen.map(\.score)))
        chosen = chosen.enumerated().filter { !blurry.contains($0.offset) }.map(\.element)
        guard chosen.count >= 20 || appendStartIndex != nil else {
            throw ExtractionError.notEnoughFrames(chosen.count)
        }

        // 第二遍：只为选中的帧按输出尺寸取图、写文件。
        let fileManager = FileManager.default
        if appendStartIndex == nil {
            // 重新抽帧时清掉上一次的结果，避免新旧帧混在一起。
            try? fileManager.removeItem(at: directory)
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let writer = AVAssetImageGenerator(asset: asset)
        writer.appliesPreferredTrackTransform = true
        writer.requestedTimeToleranceBefore = .zero
        writer.requestedTimeToleranceAfter = .zero
        if maxDimension > 0 {
            writer.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        }
        let startIndex = appendStartIndex ?? 0
        var written = 0
        for await element in writer.images(for: chosen.map { CMTime(seconds: $0.time, preferredTimescale: 600) }) {
            try Task.checkCancellation()
            let item = chosen[written]
            let url = directory.appendingPathComponent(ScanFolder.frameFileName(index: startIndex + written))
            written += 1
            if case .success(_, let image, _) = element {
                try Self.writeJPEG(image, to: url, quality: jpegQuality, focalLength35mm: focalLength)
                let motion = motionTrack?.sample(at: item.time)
                let sidecar = SampleSidecar(gravity: motion?.gravity, depthWidth: nil, depthHeight: nil,
                                            heading: sampleByTimeEvenWithTrack ? nil : motion?.heading,
                                            tilt: motion?.tilt, segment: segment)
                try? sidecar.save(forImage: url)
            }
            progress(0.6 + 0.4 * Double(written) / Double(max(chosen.count, 1)))
            if written >= chosen.count { break }
        }
        return Output(count: written, blurryRemoved: blurry.count, duplicatesRemoved: duplicates,
                      strategy: strategy, videoDuration: duration)
    }

    /// iPhone 拍的视频通常在 QuickTime 元数据里带 35mm 等效焦距，导入的视频可以用它。
    static func focalLengthFromMetadata(_ asset: AVURLAsset) async -> Double? {
        guard let items = try? await asset.load(.metadata) else { return nil }
        for item in items {
            let key = item.identifier?.rawValue ?? ""
            guard key.contains("focal_length.35mm_equivalent") else { continue }
            if let number = try? await item.load(.numberValue) {
                return number.doubleValue
            }
            if let text = try? await item.load(.stringValue), let value = Double(text) {
                return value
            }
        }
        return nil
    }

    /// 取画面中央 60% 区域、缩到 640 宽的灰度图，算拉普拉斯方差。
    /// 只看中央是为了让分数反映物体本身，而不是纹理多的背景；640 宽能分辨出 4K 画面里几个像素的模糊。
    static func sharpness(of image: CGImage) -> Double {
        let cropWidth = Int(Double(image.width) * 0.6)
        let cropHeight = Int(Double(image.height) * 0.6)
        let cropRect = CGRect(x: (image.width - cropWidth) / 2, y: (image.height - cropHeight) / 2,
                              width: cropWidth, height: cropHeight)
        let source = image.cropping(to: cropRect) ?? image
        let width = min(640, source.width)
        let height = max(3, Int(Double(source.height) / Double(source.width) * Double(width)))
        guard let pixels = grayscale(source, width: width, height: height) else { return 0 }
        return Sharpness.laplacianVariance(pixels: pixels, width: width, height: height)
    }

    /// 32×32 灰度缩略图，用来判断相邻画面是不是几乎一样。
    static func thumbnail(of image: CGImage) -> [UInt8] {
        grayscale(image, width: 32, height: 32) ?? []
    }

    static func grayscale(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    static func writeJPEG(_ image: CGImage, to url: URL, quality: CGFloat, focalLength35mm: Double?) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ExtractionError.writeFailed
        }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let focalLength35mm {
            properties[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifFocalLenIn35mmFilm: Int(focalLength35mm.rounded())
            ] as [CFString: Any]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ExtractionError.writeFailed }
    }

    enum ExtractionError: LocalizedError {
        case tooShort, writeFailed
        case notEnoughFrames(Int)

        var errorDescription: String? {
            switch self {
            case .tooShort: return "视频太短了，至少需要绕物体拍十几秒。"
            case .writeFailed: return "保存帧图片失败，可能是存储空间不足。"
            case .notEnoughFrames(let n): return "只抽到 \(n) 张可用画面，至少需要 20 张。请重新拍一段更长、更稳的视频。"
            }
        }
    }
}
