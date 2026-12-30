import SwiftUI
import UIKit

/// 应用内录制环绕视频的界面：取景参考框、三个高度的进度环、速度条和提示。
@MainActor
struct VideoCaptureView: View {
    let folder: ScanFolder
    /// 第几段拍摄；追加补拍时大于 0。
    var segment = 0
    let onFinished: (URL) -> Void
    let onCancel: () -> Void

    @Environment(ScanLibrary.self) private var library
    @Environment(\.openURL) private var openURL
    @AppStorage("hasSeenVideoTutorial") private var hasSeenTutorial = false
    @State private var recorder = VideoRecorder()
    @State private var showTutorial = false
    /// 转台模式：手机固定在三脚架上，物体放在转台上转。这时陀螺仪测不到转动，改为按时长计。
    @State private var turntable = false
    private let turntableTarget: Double = 45

    var body: some View {
        ZStack {
            CameraPreview(session: recorder.session) { point in
                recorder.focus(at: point)
            }
            .ignoresSafeArea()

            // 参考框：让物体尽量占满它，物体在画面里越大细节越多。
            if recorder.state == .ready || recorder.state == .recording {
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [10, 8]))
                    .foregroundStyle(.white.opacity(0.7))
                    .aspectRatio(0.8, contentMode: .fit)
                    .padding(40)
                    .allowsHitTesting(false)
            }

            VStack {
                topBar.padding()
                Spacer()
                if recorder.state == .recording && turntable {
                    ZStack {
                        Circle().stroke(.white.opacity(0.3), lineWidth: 10)
                        Circle()
                            .trim(from: 0, to: min(recorder.elapsed / turntableTarget, 1))
                            .stroke(.green, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("转台").font(.headline).foregroundStyle(.white)
                    }
                    .frame(width: 160, height: 160)
                } else if recorder.state == .recording {
                    LayeredCoverageRings(coverage: recorder.coverage)
                        .frame(width: 200, height: 200)
                    SpeedBar(speed: recorder.speed, limit: recorder.coverage.overall.maxComfortableSpeed)
                        .frame(width: 200)
                        .padding(.top, 8)
                }
                Spacer()
                hintView
                recordButton.padding(.vertical, 24)
            }
        }
        .task {
            if !hasSeenTutorial { showTutorial = true }
            await recorder.prepare()
        }
        .onDisappear { recorder.shutdown() }
        // 绕完一圈、转太快时震动提示，拍摄时不用一直盯着屏幕。
        .onChange(of: recorder.coverage.overall.completedLaps) { old, new in
            if new > old { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
        .onChange(of: recorder.coverage.overall.isMovingTooFast) { _, tooFast in
            if tooFast && !turntable { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
        }
        .sheet(isPresented: $showTutorial, onDismiss: { hasSeenTutorial = true }) {
            VideoTutorialView { showTutorial = false }
                .presentationDetents([.medium, .large])
        }
    }

    private var topBar: some View {
        HStack {
            Button("取消") {
                recorder.shutdown()
                onCancel()
            }
            .buttonStyle(.bordered)
            Spacer()
            if recorder.state == .ready {
                Toggle(isOn: $turntable) {
                    Label("转台", systemImage: "rotate.3d")
                }
                .toggleStyle(.button)
                .buttonStyle(.bordered)
                Button {
                    showTutorial = true
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("拍摄说明")
            }
            if recorder.state == .recording {
                if recorder.coverage.overall.completedLaps > 0 {
                    Text("已绕 \(recorder.coverage.overall.completedLaps) 圈")
                        .font(.footnote.bold())
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.green, in: Capsule())
                        .foregroundStyle(.white)
                }
                Text(timeText)
                    .font(.footnote.monospacedDigit().bold())
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.red, in: Capsule())
                    .foregroundStyle(.white)
            }
        }
    }

    @ViewBuilder
    private var hintView: some View {
        VStack(spacing: 10) {
            Text(hint)
                .font(.callout)
                .multilineTextAlignment(.center)
            if case .failed = recorder.state {
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }

    private var timeText: String {
        let seconds = Int(recorder.elapsed)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var hint: String {
        switch recorder.state {
        case .idle, .preparing: return "正在打开相机…"
        case .ready:
            return turntable
                ? "转台模式：手机固定在三脚架上，物体放在转台中央并占满虚线框，用纯色背景效果更好。点红点开始。"
                : "把物体放在中间，走近到它占满虚线框。点一下画面可以对焦。点红点开始，绕着物体慢慢走。"
        case .recording where turntable:
            return recorder.elapsed < turntableTarget
                ? "保持手机不动，让转台慢慢转满一圈。"
                : "已经拍够一圈的时长了，可以停止；想拍顶部就调高手机再录一段。"
        case .recording:
            let overall = recorder.coverage.overall
            if overall.isMovingTooFast { return "转得太快了，放慢一点画面才清晰" }
            guard overall.isLapComplete else { return "继续绕着物体走，保持物体在框里" }
            if let next = recorder.coverage.missingBands.first {
                return "很好。接下来\(next.advice)。"
            }
            return "三个高度都拍到了，点停止开始建模。"
        case .saving: return "正在保存视频…"
        case .finished: return "录制完成"
        case .failed(let message): return message
        }
    }

    private var recordButton: some View {
        Button {
            switch recorder.state {
            case .ready:
                let focalLength = recorder.focalLength35mm
                let isTurntable = turntable
                recorder.startRecording(to: folder.videoURL(segment: segment), motionURL: folder.motionURL(segment: segment)) { url in
                    recorder.shutdown()
                    library.update(folder) {
                        $0.focalLength35mm = focalLength
                        if isTurntable { $0.turntable = true }
                    }
                    onFinished(url)
                }
            case .recording:
                recorder.stopRecording()
            default:
                break
            }
        } label: {
            ZStack {
                Circle().stroke(.white, lineWidth: 4).frame(width: 76, height: 76)
                if recorder.state == .recording {
                    RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                } else {
                    Circle().fill(.red).frame(width: 62, height: 62)
                }
            }
        }
        .disabled(recorder.state != .ready && recorder.state != .recording)
        .accessibilityLabel(recorder.state == .recording ? "停止录制" : "开始录制")
    }
}

/// 三个同心环：外圈平视、中圈俯拍、内圈低角度，各自显示这一高度绕过的角度。
struct LayeredCoverageRings: View {
    let coverage: LayeredCoverage

    private func inset(for band: ElevationBand) -> CGFloat {
        switch band {
        case .level: return 0
        case .high: return 26
        case .low: return 52
        }
    }

    var body: some View {
        ZStack {
            ForEach([ElevationBand.level, .high, .low], id: \.self) { band in
                CoverageRing(coverage: coverage.bands[band] ?? OrbitCoverage(),
                             highlighted: coverage.currentBand == band)
                    .padding(inset(for: band))
            }
            VStack(spacing: 2) {
                Text(coverage.currentBand.title)
                    .font(.headline)
                Text(ScanFormatting.percent(coverage.fraction(of: coverage.currentBand)))
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(.white)
            .shadow(radius: 3)
        }
    }
}

/// 36 段的环形进度，每段代表 10°。
struct CoverageRing: View {
    let coverage: OrbitCoverage
    var highlighted = true

    var body: some View {
        ZStack {
            ForEach(0..<coverage.binCount, id: \.self) { index in
                let segment = 1.0 / Double(coverage.binCount)
                Circle()
                    .trim(from: Double(index) * segment + 0.004, to: Double(index + 1) * segment - 0.004)
                    .stroke(coverage.visited[index] ? Color.green : Color.white.opacity(highlighted ? 0.45 : 0.2),
                            style: StrokeStyle(lineWidth: highlighted ? 10 : 6, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}

/// 实时转速：绿色合适，橙色偏快，红色太快。
struct SpeedBar: View {
    let speed: Double
    let limit: Double

    private var ratio: Double { min(speed / (limit * 1.5), 1) }
    private var color: Color {
        speed > limit ? .red : (speed > limit * 0.75 ? .orange : .green)
    }
    private var label: String {
        speed > limit ? "太快" : (speed > limit * 0.75 ? "偏快" : "速度合适")
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(color).frame(width: proxy.size.width * ratio)
                }
            }
            .frame(height: 6)
            Text(label).font(.caption2.bold()).foregroundStyle(color)
        }
    }
}

/// 首次录制前的三步说明。
struct VideoTutorialView: View {
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("这样拍，模型更完整").font(.title3.bold())
            step(1, "square.dashed", "物体放在纹理简单、不反光的桌面上，四周留出走动空间，光线均匀。")
            step(2, "viewfinder", "走近到物体占满虚线框。物体在画面里越大，细节越多。")
            step(3, "arrow.triangle.2.circlepath", "平视、俯拍、低角度各绕一圈，每圈 20 秒以上。速度条保持绿色。")
            Button("知道了", action: onDone)
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
        }
        .padding(24)
    }

    private func step(_ number: Int, _ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 32)
            Text("\(number). \(text)").font(.callout)
        }
    }
}
