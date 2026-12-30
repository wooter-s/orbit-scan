import SwiftUI
#if !targetEnvironment(simulator)
import RealityKit

/// 包装 RealityKit 的 ObjectCaptureSession：检测物体 → 框选 → 自动连拍 → 完成。
/// 拍出的 HEIC 照片带深度和重力信息，重建质量最好。
@MainActor
@Observable
final class GuidedCaptureModel {
    enum Phase: Equatable {
        case starting, ready, detecting, capturing, finishing, completed
        case failed(String)
    }

    private(set) var session: ObjectCaptureSession?
    private(set) var phase: Phase = .starting
    private(set) var hints: [String] = []
    private(set) var passCount = 1
    /// 当前这一圈的拨盘已经填满，等用户决定下一步。
    private(set) var passCompleted = false
    private(set) var shotsTaken = 0
    private(set) var maximumShots = 0
    /// 拍摄中出现过"不建议翻面"的反馈后，就不再提供翻面选项。
    private(set) var canFlip = true
    /// 相机跟踪不正常时，系统会自动显示 ARKit 的引导层，这时把我们自己的提示收起来。
    private(set) var trackingNormal = true
    private(set) var canRequestImageCapture = false
    let folder: ScanFolder

    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    init(folder: ScanFolder) {
        self.folder = folder
    }

    func start() {
        guard session == nil else { return }
        let session = ObjectCaptureSession()
        var configuration = ObjectCaptureSession.Configuration()
        configuration.checkpointDirectory = folder.checkpointURL
        configuration.isOverCaptureEnabled = true
        session.start(imagesDirectory: folder.imagesURL, configuration: configuration)
        self.session = session
        maximumShots = session.maximumNumberOfInputImages

        tasks.append(Task { [weak self] in
            for await state in session.stateUpdates {
                self?.apply(state)
            }
        })
        tasks.append(Task { [weak self] in
            for await feedback in session.feedbackUpdates {
                if feedback.contains(.objectNotFlippable) { self?.canFlip = false }
                self?.hints = Self.describe(feedback)
            }
        })
        tasks.append(Task { [weak self] in
            for await count in session.numberOfShotsTakenUpdates {
                self?.shotsTaken = count
            }
        })
        tasks.append(Task { [weak self] in
            for await completed in session.userCompletedScanPassUpdates {
                self?.passCompleted = completed
            }
        })
        tasks.append(Task { [weak self] in
            for await tracking in session.cameraTrackingUpdates {
                self?.trackingNormal = tracking == .normal
            }
        })
        tasks.append(Task { [weak self] in
            for await available in session.canRequestImageCaptureUpdates {
                self?.canRequestImageCapture = available
            }
        })
    }

    func startDetecting() {
        if session?.startDetecting() == false {
            hints = ["没能开始检测，请把物体放在画面中央再试一次"]
        }
    }

    func startCapturing() {
        session?.startCapturing()
    }

    func resetDetection() {
        _ = session?.resetDetection()
    }

    /// 换个高度再拍一圈。
    func beginNewPass() {
        session?.beginNewScanPass()
        passCount += 1
        passCompleted = false
    }

    /// 把物体翻过来拍底部。纹理少的物体翻面后很难拼接，canFlip 为 false 时不提供。
    func beginNewPassAfterFlip() {
        session?.beginNewScanPassAfterFlip()
        passCount += 1
        passCompleted = false
    }

    func finish() {
        session?.finish()
    }

    /// 手动补拍一张，用来补物体的细节或自动连拍没覆盖到的角度。
    func captureImage() {
        guard canRequestImageCapture else { return }
        session?.requestImageCapture()
    }

    /// 切到后台时暂停跟踪和自动连拍，回到前台再继续。
    func pause() { session?.pause() }
    func resume() { session?.resume() }

    /// 第一圈还没拍满、或者照片太少时提前完成，模型很可能不完整。
    var finishingEarlyIsRisky: Bool {
        (passCount == 1 && !passCompleted) || shotsTaken < 30
    }

    func cancel() {
        session?.cancel()
        teardown()
    }

    /// 端上重建前必须释放采集会话，两者不能同时占用相机和内存。
    func teardown() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        session = nil
    }

    private func apply(_ state: ObjectCaptureSession.CaptureState) {
        switch state {
        case .initializing: phase = .starting
        case .ready: phase = .ready
        case .detecting: phase = .detecting
        case .capturing: phase = .capturing
        case .finishing: phase = .finishing
        case .completed:
            phase = .completed
            teardown()
        case .failed(let error):
            phase = .failed(error.localizedDescription)
            teardown()
        @unknown default:
            break
        }
    }

    private static func describe(_ feedback: Set<ObjectCaptureSession.Feedback>) -> [String] {
        feedback.compactMap { item in
            switch item {
            case .objectTooClose: return "离物体太近了，退后一点"
            case .objectTooFar: return "离物体太远了，靠近一点"
            case .movingTooFast: return "移动太快，放慢脚步"
            case .environmentLowLight: return "光线偏暗，开灯效果更好"
            case .environmentTooDark: return "太暗了，无法拍摄"
            case .outOfFieldOfView: return "物体超出画面，把它放回中间"
            case .objectNotDetected: return "没认出物体，请手动拖动框包住它"
            case .overCapturing: return "照片已超过本机重建上限，多出的照片只能在 Mac 上用"
            case .objectNotFlippable: return "这个物体纹理太少，不建议翻面，换个高度再绕一圈"
            default: return nil
            }
        }.sorted()
    }
}

@MainActor
struct GuidedCaptureView: View {
    @State private var model: GuidedCaptureModel
    @State private var confirmEarlyFinish = false
    @Environment(\.scenePhase) private var scenePhase
    let onCompleted: () -> Void
    let onCancel: () -> Void

    init(folder: ScanFolder, onCompleted: @escaping () -> Void, onCancel: @escaping () -> Void) {
        _model = State(initialValue: GuidedCaptureModel(folder: folder))
        self.onCompleted = onCompleted
        self.onCancel = onCancel
    }

    var body: some View {
        ZStack {
            if let session = model.session {
                ObjectCaptureView(session: session)
                    .ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
                ProgressView().tint(.white)
            }
            VStack {
                HStack {
                    Button("取消") {
                        model.cancel()
                        onCancel()
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    if model.phase == .capturing {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("第 \(model.passCount) 圈")
                                .font(.footnote.bold())
                            Text(shotText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(model.maximumShots > 0 && model.shotsTaken > model.maximumShots ? Color.orange : Color.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding()
                ForEach(model.trackingNormal ? model.hints : [], id: \.self) { hint in
                    Text(hint)
                        .font(.callout)
                        .padding(8)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
                Spacer()
                // 跟踪受限时系统会显示自己的引导层，我们的卡片和按钮先让开。
                if model.trackingNormal {
                    if model.phase == .capturing && model.passCompleted {
                        passCompletedCard
                    } else {
                        instructions
                        controls.padding(.bottom, 24)
                    }
                }
            }
        }
        .task { model.start() }
        .onChange(of: model.phase) { _, phase in
            if phase == .completed { onCompleted() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.pause()
            case .active: model.resume()
            default: break
            }
        }
        .confirmationDialog("现在结束拍摄？", isPresented: $confirmEarlyFinish, titleVisibility: .visible) {
            Button("结束并建模") { model.finish() }
            Button("继续拍", role: .cancel) {}
        } message: {
            Text("第一圈还没拍满或照片偏少（已拍 \(model.shotsTaken) 张），模型可能会缺一块。")
        }
    }

    private var shotText: String {
        model.maximumShots > 0 ? "已拍 \(model.shotsTaken) / \(model.maximumShots) 张" : "已拍 \(model.shotsTaken) 张"
    }

    /// 一圈拍满后的选择。Apple 建议至少三圈：平视、俯视、低角度，必要时翻面拍底部。
    private var passCompletedCard: some View {
        VStack(spacing: 12) {
            Text("第 \(model.passCount) 圈拍完了")
                .font(.headline)
            Text(passAdvice)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                model.beginNewPass()
            } label: {
                Label("换个高度再绕一圈", systemImage: "arrow.up.and.down.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            if model.canFlip {
                Button {
                    model.beginNewPassAfterFlip()
                } label: {
                    Label("翻面拍底部", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            Button {
                model.finish()
            } label: {
                Label("完成，开始建模", systemImage: "cube")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    private var passAdvice: String {
        switch model.passCount {
        case 1: return "把手机举高，从上往下俯拍再绕一圈，顶部会更完整。"
        case 2: return "再放低手机，从低角度绕一圈，侧面和底边会更完整。"
        default: return model.canFlip ? "如果底部也要建出来，可以把物体翻过来再拍一圈。" : "已经拍得很充分了，可以开始建模。"
        }
    }

    private var instructions: some View {
        Text(instructionText)
            .font(.callout)
            .multilineTextAlignment(.center)
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
    }

    private var instructionText: String {
        switch model.phase {
        case .starting: return "正在启动相机…"
        case .ready: return "把物体放在纹理简单的桌面上，对准物体后点「检测物体」。"
        case .detecting: return "拖动框的边缘让它刚好包住物体，然后点「开始拍摄」。"
        case .capturing: return "绕着物体慢慢走一圈，保持物体在画面中。底部的圆环填满就是拍完一圈。"
        case .finishing: return "正在保存照片…"
        case .completed: return "拍摄完成。"
        case .failed(let message): return "拍摄失败：\(message)"
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch model.phase {
        case .ready:
            Button("检测物体") { model.startDetecting() }
                .buttonStyle(.borderedProminent)
        case .detecting:
            HStack {
                Button("重新检测") { model.resetDetection() }.buttonStyle(.bordered)
                Button("开始拍摄") { model.startCapturing() }.buttonStyle(.borderedProminent)
            }
        case .capturing:
            // 一圈拍满后会弹出下一步的选择；这里保留手动补拍和提前结束。
            HStack {
                Button {
                    model.captureImage()
                } label: {
                    Label("补拍一张", systemImage: "camera")
                }
                .buttonStyle(.bordered)
                .disabled(!model.canRequestImageCapture)
                Button("提前完成") {
                    if model.finishingEarlyIsRisky {
                        confirmEarlyFinish = true
                    } else {
                        model.finish()
                    }
                }
                .buttonStyle(.bordered)
            }
        default:
            EmptyView()
        }
    }
}
#else
/// 模拟器没有 Object Capture，只保留占位界面便于调 UI。
@MainActor
struct GuidedCaptureView: View {
    let folder: ScanFolder
    let onCompleted: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ContentUnavailableView("模拟器不支持引导拍摄", systemImage: "camera.metering.unknown",
                               description: Text("请在带 LiDAR 的 iPhone 或 iPad 上运行。"))
            .toolbar { Button("返回", action: onCancel) }
    }
}
#endif
