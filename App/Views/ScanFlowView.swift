import SwiftUI
import UIKit

/// 一次扫描的完整流程：拍摄 →（视频）抽帧 → 拍摄体检 → 本机重建 → 预览，可以再追加补拍一段。
struct ScanFlow: Identifiable {
    enum Start {
        case guidedCapture
        case recordVideo
        case arCapture
        case extract(video: URL)
        case reconstruct
        /// 在已有扫描上追加补拍一段（录视频或 AR 采集，按原来的方式）。
        case append
    }

    let record: ScanRecord
    let start: Start
    var id: String { record.id }
}

@MainActor
struct ScanFlowView: View {
    let flow: ScanFlow
    let onClose: () -> Void

    @Environment(ScanLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var stage: Stage = .starting
    @State private var extractProgress: Double = 0
    @State private var reconstructor = Reconstructor()
    @State private var work: Task<Void, Never>?
    @State private var wentToBackground = false
    /// 第几次尝试重建（换参数重试时递增）。
    @State private var attempt = 0

    enum Stage: Equatable {
        case starting, guidedCapture, extracting, reconstructing, preview, framesReady
        case recordVideo(segment: Int)
        case arCapture(segment: Int)
        case review(CaptureReport, segment: Int)
        case failed(String)
    }

    private var folder: ScanFolder { flow.record.folder }
    private var mode: CaptureMode { flow.record.info.mode }
    private var isVideo: Bool { mode.usesVideo }

    var body: some View {
        Group {
            switch stage {
            case .starting:
                ProgressView()
            case .guidedCapture:
                GuidedCaptureView(folder: folder, onCompleted: { reconstruct(attempt: 0) }, onCancel: { close() })
            case .recordVideo(let segment):
                VideoCaptureView(folder: folder, segment: segment,
                                 onFinished: { extract(video: $0, segment: segment) },
                                 onCancel: { segment > 0 ? stageAfterCancelledAppend() : close() })
            case .arCapture(let segment):
                ARCaptureView(folder: folder, segment: segment,
                              startIndex: segment > 0 ? nextFrameIndex() : 0,
                              maxKeyframes: Capability.reconstructionLimits?.maximumImages ?? 300,
                              maxDimension: CGFloat(Capability.reconstructionLimits?.maximumDimension ?? 0),
                              onFinished: { arFinished(count: $0, segment: segment) },
                              onCancel: { segment > 0 ? stageAfterCancelledAppend() : close() })
            case .extracting:
                ProgressStageView(title: "正在挑选清晰的画面",
                                  detail: currentRecord.info.turntable == true || !FileManager.default.fileExists(atPath: folder.motionURL.path)
                                      ? "从视频里均匀取画面，每段挑最清晰的一张，停顿处的重复画面会去掉。"
                                      : "按拍摄时转过的角度均匀取画面，每处挑最清晰的一张。",
                                  fraction: extractProgress, remaining: nil, warning: nil, onCancel: { cancelWork() })
            case .review(let report, let segment):
                NavigationStack {
                    CaptureReviewView(report: report, record: currentRecord,
                                      canReconstruct: Capability.onDeviceReconstruction,
                                      canRetake: mode == .recordedVideo || mode == .arCapture,
                                      onReconstruct: { reconstruct(attempt: 0) },
                                      onRetake: { retake(segment: segment) })
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { close() } } }
                }
            case .reconstructing:
                ProgressStageView(title: reconstructor.stage,
                                  detail: "重建在本机完成，期间请保持应用在前台。大约需要几分钟到十几分钟。",
                                  fraction: reconstructor.fraction,
                                  remaining: ScanFormatting.remaining(reconstructor.remaining),
                                  warning: wentToBackground ? "刚才切到了后台，如果进度不动了，可以取消后在历史记录里重新建模，会接着上次的进度算。" : nil,
                                  onCancel: { cancelWork() })
            case .preview:
                NavigationStack {
                    ModelPreviewView(record: currentRecord,
                                     onAppend: mode.supportsAppend ? { beginAppend() } : nil)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { close() } } }
                }
            case .framesReady:
                NavigationStack {
                    FramesReadyView(record: currentRecord)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { close() } } }
                }
            case .failed(let message):
                failureView(message)
            }
        }
        .task { begin() }
        .interactiveDismissDisabled()
        // 拍摄和重建可能要十几分钟，期间不让屏幕自动锁定，否则重建会被挂起。
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && stage == .reconstructing { wentToBackground = true }
        }
    }

    private func failureView(_ message: String) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 48))
                    .foregroundStyle(.orange)
                Text("没能完成").font(.title2.bold())
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                VStack(spacing: 10) {
                    if canRetryReconstruction, let next = ReconstructionOptions.attempt(attempt + 1, isVideo: isVideo) {
                        Button {
                            reconstruct(attempt: attempt + 1)
                        } label: {
                            Label("换参数重试", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Text("下一次用：\(next.summary)").font(.caption).foregroundStyle(.secondary)
                    }
                    if mode.supportsAppend && library.imageCount(in: folder) > 0 {
                        Button {
                            beginAppend()
                        } label: {
                            Label("补拍一段再试", systemImage: "plus.viewfinder").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    if mode == .recordedVideo {
                        Button {
                            retake(segment: 0)
                        } label: {
                            Label("全部重拍", systemImage: "video").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    if library.imageCount(in: folder) >= 20 {
                        SendToMacButton(record: currentRecord)
                    }
                    Button("关闭") { close() }
                        .padding(.top, 4)
                }
                .padding(.horizontal, 24)
            }
            .padding(.vertical, 40)
            .padding(.horizontal)
        }
    }

    private var canRetryReconstruction: Bool {
        Capability.onDeviceReconstruction && library.imageCount(in: folder) >= 20
    }

    private var currentRecord: ScanRecord {
        library.records.first { $0.folder == folder } ?? flow.record
    }

    private func begin() {
        guard stage == .starting else { return }
        switch flow.start {
        case .guidedCapture: stage = .guidedCapture
        case .recordVideo: stage = .recordVideo(segment: 0)
        case .arCapture: stage = .arCapture(segment: 0)
        case .extract(let video): extract(video: video, segment: 0)
        case .reconstruct: reconstruct(attempt: 0)
        case .append: beginAppend()
        }
    }

    /// 追加补拍：用原来的拍摄方式再拍一段，照片接着编号放进同一个扫描。
    private func beginAppend() {
        let segment = currentRecord.info.segmentCount
        switch mode {
        case .arCapture: stage = .arCapture(segment: segment)
        default: stage = .recordVideo(segment: segment)
        }
    }

    /// 补拍时取消：已有的模型或照片还在，回到预览或体检，而不是关掉整个扫描。
    private func stageAfterCancelledAppend() {
        if currentRecord.info.hasModel {
            stage = .preview
        } else {
            close()
        }
    }

    private func retake(segment: Int) {
        if segment == 0 {
            // 全部重拍：清掉旧照片和中间结果，避免新旧混在一起。
            try? FileManager.default.removeItem(at: folder.imagesURL)
            try? FileManager.default.createDirectory(at: folder.imagesURL, withIntermediateDirectories: true)
            resetCheckpoint()
        }
        switch mode {
        case .arCapture: stage = .arCapture(segment: segment)
        default: stage = .recordVideo(segment: segment)
        }
    }

    private func nextFrameIndex() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.imagesURL.path)) ?? []
        return ScanFolder.nextFrameIndex(existing: names)
    }

    private func loadTrack(segment: Int) -> MotionTrack? {
        (try? Data(contentsOf: folder.motionURL(segment: segment)))
            .flatMap { try? JSONDecoder().decode(MotionTrack.self, from: $0) }
    }

    private var isHot: Bool {
        [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
    }

    private func extract(video: URL, segment: Int) {
        stage = .extracting
        extractProgress = 0
        let appending = segment > 0
        let startIndex = appending ? nextFrameIndex() : nil
        work = Task {
            do {
                let info = currentRecord.info
                var extractor = FrameExtractor()
                extractor.focalLength35mm = info.focalLength35mm
                let track = loadTrack(segment: segment)
                extractor.motionTrack = track
                extractor.sampleByTimeEvenWithTrack = info.turntable == true
                extractor.appendStartIndex = startIndex
                extractor.segment = segment
                if let limits = Capability.reconstructionLimits {
                    extractor.maxDimension = CGFloat(limits.maximumDimension)
                    extractor.maxCount = limits.maximumImages
                }
                // 照片变了，旧的重建中间结果不能再用。
                resetCheckpoint()
                let output = try await extractor.extract(video: video, into: folder.imagesURL) { value in
                    Task { @MainActor in extractProgress = value }
                }
                let total = library.imageCount(in: folder)
                library.update(folder) {
                    $0.imageCount = total
                    $0.segments = max($0.segmentCount, segment + 1)
                }
                let report = CaptureReport(frameCount: appending ? total : output.count,
                                           blurryRemoved: output.blurryRemoved,
                                           videoDuration: output.videoDuration,
                                           track: info.turntable == true ? nil : track, isHot: isHot)
                stage = .review(report, segment: segment)
            } catch is CancellationError {
                close()
            } catch {
                stage = .failed(error.localizedDescription)
            }
        }
    }

    private func arFinished(count: Int, segment: Int) {
        resetCheckpoint()
        let total = library.imageCount(in: folder)
        library.update(folder) {
            $0.imageCount = total
            $0.segments = max($0.segmentCount, segment + 1)
            if Capability.arDepth { $0.hasDepth = true }
        }
        let track = loadTrack(segment: segment)
        let duration = track?.duration ?? 0
        stage = .review(CaptureReport(frameCount: total, blurryRemoved: 0, videoDuration: duration,
                                      track: track, isHot: isHot), segment: segment)
    }

    private func reconstruct(attempt: Int) {
        guard let options = ReconstructionOptions.attempt(attempt, isVideo: isVideo) else { return }
        self.attempt = attempt
        stage = .reconstructing
        wentToBackground = false
        let count = library.imageCount(in: folder)
        library.update(folder) { $0.imageCount = count }
        work = Task {
            do {
                let limit = mode == .guided ? Capability.reconstructionLimits?.maximumImages : nil
                let input = try library.reconstructionInput(for: folder, limit: limit)
                // 换参数重试时旧的中间结果不能复用。
                if attempt > 0 { resetCheckpoint(input.checkpoint) }
                try await reconstructor.run(images: input.images, checkpoint: input.checkpoint,
                                            output: folder.modelURL, options: options)
                var notes = reconstructor.notes
                if input.images == folder.deviceImagesURL {
                    let used = (try? FileManager.default.contentsOfDirectory(atPath: input.images.path).count) ?? 0
                    notes.insert("照片超过本机上限，从各圈均匀挑了 \(used) 张建模。全部照片可以打包发到 Mac 上，建出更完整的模型。", at: 0)
                }
                notes += gapNotes(images: input.images)
                library.update(folder) {
                    $0.hasModel = true
                    $0.qualityNotes = notes.isEmpty ? nil : notes
                }
                stage = .preview
            } catch is CancellationError {
                close()
            } catch {
                stage = .failed(error.localizedDescription)
            }
        }
    }

    /// 根据重建算出的相机位置，指出哪个方向、哪个高度的照片没对上。
    private func gapNotes(images: URL) -> [String] {
        guard let aligned = reconstructor.alignedImageNames else { return [] }
        let files = SampleLoader.imageFiles(in: images)
        guard !files.isEmpty else { return [] }
        let frames = files.map { url -> GapAnalysis.Frame in
            let sidecar = SampleSidecar.load(forImage: url)
            return GapAnalysis.Frame(name: url.lastPathComponent, heading: sidecar?.heading,
                                     tilt: sidecar?.tilt, segment: sidecar?.segment ?? 0)
        }
        var notes: [String] = []
        let ratio = GapAnalysis.unalignedRatio(total: files.count, aligned: aligned.count)
        if ratio >= 0.1 {
            notes.append("有 \(ScanFormatting.percent(ratio)) 的照片没能确定拍摄位置，没用上。")
        }
        let gaps = GapAnalysis.gaps(frames: frames, aligned: aligned)
        notes += gaps.prefix(3).map { $0.description + "。" }
        if !gaps.isEmpty && mode.supportsAppend {
            notes.append("可以点「补拍一段」，只拍上面这些角度，追加到这次扫描后重新建模。")
        }
        return notes
    }

    private func resetCheckpoint(_ url: URL? = nil) {
        let target = url ?? folder.checkpointURL
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    }

    private func cancelWork() {
        reconstructor.cancel()
        work?.cancel()
    }

    private func close() {
        work?.cancel()
        library.removeIfEmpty(folder)
        library.reload()
        onClose()
    }
}

/// 抽帧后的拍摄体检：列出各项指标，不合格的标出原因，让用户决定重拍还是继续建模。
struct CaptureReviewView: View {
    let report: CaptureReport
    let record: ScanRecord
    let canReconstruct: Bool
    let canRetake: Bool
    let onReconstruct: () -> Void
    let onRetake: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(report.items, id: \.title) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: item.problem == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.problem == nil ? Color.green : Color.orange)
                            Text(item.title)
                            Spacer()
                            Text(item.value).foregroundStyle(.secondary).monospacedDigit()
                        }
                        if let problem = item.problem {
                            Text(problem).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text(report.hasProblems ? "有几项可以拍得更好" : "拍得不错")
            } footer: {
                Text(report.hasProblems
                     ? "可以直接建模看看效果；不满意再按提示重拍。"
                     : "可以开始建模了。")
            }

            Section {
                if canReconstruct {
                    Button {
                        onReconstruct()
                    } label: {
                        Label(report.hasProblems ? "仍然建模" : "开始建模", systemImage: "cube")
                    }
                } else {
                    Text("这台设备不能在本机建模，可以把照片打包发到 Mac 上用 Tools/MacReconstruct 生成模型。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    SendToMacButton(record: record, prominent: true)
                }
                if canRetake {
                    Button {
                        onRetake()
                    } label: {
                        Label("重新拍一段", systemImage: "video")
                    }
                }
            }
        }
        .navigationTitle("拍摄体检")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ProgressStageView: View {
    let title: String
    let detail: String
    let fraction: Double
    let remaining: String?
    let warning: String?
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "cube.transparent")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
                .symbolEffect(.pulse)
            Text(title).font(.title2.bold())
            ProgressView(value: fraction)
                .padding(.horizontal, 40)
            HStack {
                Text(ScanFormatting.percent(fraction))
                if let remaining { Text("· 剩余\(remaining)") }
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 32)
            }
            Spacer()
            Button("取消", role: .cancel, action: onCancel)
                .padding(.bottom, 32)
        }
    }
}

/// 设备不能本机重建时，告诉用户怎么在 Mac 上生成模型。
struct FramesReadyView: View {
    let record: ScanRecord

    var body: some View {
        List {
            Section {
                Label("已抽出 \(record.info.imageCount) 张画面", systemImage: "photo.stack")
                SendToMacButton(record: record, prominent: true)
            } footer: {
                Text("这台设备不能在本机重建，照片已经保存好。打包后可以隔空投送到 Mac。")
            }
            Section("在 Mac 上生成模型") {
                Text("1. 解压收到的 zip，得到 Images 文件夹。")
                Text("2. 在 Mac 上运行 Tools/MacReconstruct，生成高精度 USDZ 或带贴图的 OBJ。")
                Text("也可以在「文件」App → 我的 iPhone → 环拍建模 → Scans → \(record.folder.id) 里找到照片。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(record.info.name)
    }
}
