import Foundation
import Observation
#if !targetEnvironment(simulator)
import RealityKit
#endif

/// 用 RealityKit 的 PhotogrammetrySession 把一组照片重建成 USDZ。
/// 在 iPhone / iPad 上只能输出 reduced 精度；需要更高精度时把 Images 目录拷到 Mac，
/// 用 Tools/MacReconstruct 生成 full 或 raw 精度的模型。
@MainActor
@Observable
final class Reconstructor {
    private(set) var fraction: Double = 0
    private(set) var stage: String = "准备中"
    private(set) var remaining: Double?
    private(set) var skippedImages = 0
    /// 重建结束后给用户看的质量提示。
    private(set) var notes: [String] = []
    @ObservationIgnored private var stitchingIncomplete = false
    @ObservationIgnored private var downsampled = false
    @ObservationIgnored private var invalidReasons: [String] = []
    /// 重建算出了相机位置的照片文件名；没算出位置的就是"没对上"的照片，用来定位缺角。
    private(set) var alignedImageNames: Set<String>?
    /// 本次重建是否用了照片附加数据（重力 / 深度）。
    private(set) var usedSidecars = false

    #if !targetEnvironment(simulator)
    @ObservationIgnored private var session: PhotogrammetrySession?
    #endif

    func run(images: URL, checkpoint: URL, output: URL, options: ReconstructionOptions) async throws {
        #if targetEnvironment(simulator)
        throw ReconstructionError.unsupported
        #else
        guard PhotogrammetrySession.isSupported else { throw ReconstructionError.unsupported }

        var configuration = PhotogrammetrySession.Configuration()
        configuration.checkpointDirectory = checkpoint
        configuration.sampleOrdering = options.sequential ? .sequential : .unordered
        configuration.featureSensitivity = options.highFeatureSensitivity ? .high : .normal
        configuration.isObjectMaskingEnabled = options.objectMasking

        fraction = 0
        remaining = nil
        stage = "准备中"
        skippedImages = 0
        notes = []
        invalidReasons = []
        alignedImageNames = nil
        stitchingIncomplete = false
        downsampled = false
        try? FileManager.default.removeItem(at: output)
        // 照片带重力 / 深度附加数据时逐张构造样本，模型能自动正立（ARKit 采集还能得到真实尺寸）。
        let files = SampleLoader.imageFiles(in: images)
        usedSidecars = SampleLoader.hasSidecars(in: images)
        let session: PhotogrammetrySession
        do {
            if usedSidecars {
                session = try PhotogrammetrySession(input: SampleLoader.samples(for: files), configuration: configuration)
            } else {
                session = try PhotogrammetrySession(input: images, configuration: configuration)
            }
        } catch {
            throw ReconstructionError.failed(error.localizedDescription)
        }
        self.session = session
        defer { self.session = nil }

        // 顺带请求每张照片的相机位置，没算出位置的照片就是没对上的，用来告诉用户哪个角度没拍好。
        let modelRequest = PhotogrammetrySession.Request.modelFile(url: output)
        try session.process(requests: [modelRequest, .poses])
        stage = "分析照片"
        try await withTaskCancellationHandler {
            for try await message in session.outputs {
                switch message {
                case .requestProgress(let request, let fractionComplete):
                    if request == modelRequest { fraction = fractionComplete }
                case .requestProgressInfo(_, let info):
                    remaining = info.estimatedRemainingTime
                    if let processingStage = info.processingStage {
                        stage = Self.describe(processingStage)
                    }
                case .skippedSample:
                    skippedImages += 1
                case .invalidSample(_, let reason):
                    skippedImages += 1
                    if invalidReasons.count < 3, !invalidReasons.contains(reason) { invalidReasons.append(reason) }
                case .stitchingIncomplete:
                    stitchingIncomplete = true
                case .automaticDownsampling:
                    downsampled = true
                case .requestError(let request, let error):
                    // 相机位置只用于提示，拿不到不影响模型。
                    if request == modelRequest {
                        throw ReconstructionError.failed(error.localizedDescription)
                    }
                case .requestComplete(_, .poses(let poses)):
                    var names = Set<String>()
                    for id in poses.posesBySample.keys {
                        if let url = poses.urlsBySample[id] {
                            names.insert(url.lastPathComponent)
                        } else if id >= 0, id < files.count {
                            names.insert(files[id].lastPathComponent)
                        }
                    }
                    alignedImageNames = names
                case .requestComplete(let request, _):
                    if request == modelRequest {
                        fraction = 1
                        stage = "完成"
                    }
                case .processingCancelled:
                    throw CancellationError()
                case .processingComplete:
                    // 只有真的写出了模型文件才算成功。
                    guard FileManager.default.fileExists(atPath: output.path) else {
                        throw ReconstructionError.incomplete
                    }
                    notes = makeNotes()
                    return
                default:
                    break
                }
            }
            // 序列在没有 processingComplete 的情况下结束：被取消，或者会话异常退出。
            try Task.checkCancellation()
            throw ReconstructionError.incomplete
        } onCancel: {
            session.cancel()
        }
        #endif
    }

    private func makeNotes() -> [String] {
        var result: [String] = []
        if stitchingIncomplete {
            result.append("部分照片没能拼接上，模型可能有缺口。补拍时让相邻画面重叠更多、走得更慢。")
        }
        if skippedImages > 0 {
            result.append("有 \(skippedImages) 张照片没用上，通常是模糊或和其他照片对不上。")
        }
        if !invalidReasons.isEmpty {
            result.append("无效照片的原因：" + invalidReasons.joined(separator: "；"))
        }
        if downsampled {
            result.append("内存不足，照片被自动缩小了，细节会少一些。可以把照片拷到 Mac 上重建。")
        }
        return result
    }

    func cancel() {
        #if !targetEnvironment(simulator)
        session?.cancel()
        #endif
    }

    #if !targetEnvironment(simulator)
    private static func describe(_ stage: PhotogrammetrySession.Output.ProcessingStage) -> String {
        switch stage {
        case .preProcessing: return "预处理照片"
        case .imageAlignment: return "对齐照片"
        case .pointCloudGeneration: return "生成点云"
        case .meshGeneration: return "生成网格"
        case .textureMapping: return "贴图"
        case .optimization: return "优化模型"
        @unknown default: return "处理中"
        }
    }
    #endif

    enum ReconstructionError: LocalizedError {
        case unsupported
        case incomplete
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .unsupported:
                return "这台设备不能在本机重建（需要 iOS 17、LiDAR 和 A14 及以上芯片）。可以把照片打包发到 Mac 上重建。"
            case .incomplete:
                return "建模中途停止了，没有生成模型。可以重试；如果反复出现，试试换参数或发到 Mac 上重建。"
            case .failed(let detail):
                return """
                建模没成功。常见原因：照片太少、相邻画面重叠不够、物体纹理太少或反光、背景太杂。\
                可以换一组参数重试、补拍，或把照片发到 Mac 上重建。

                详细信息：\(detail)
                """
            }
        }
    }
}
