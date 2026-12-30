import ARKit
import SceneKit
import SwiftUI
import UIKit

/// AR 采集界面：相机画面 + 中心十字 + 三个高度的进度环 + 距离和速度提示。
@MainActor
struct ARCaptureView: View {
    let onFinished: (Int) -> Void
    let onCancel: () -> Void

    @State private var model: ARCaptureModel

    init(folder: ScanFolder, segment: Int, startIndex: Int, maxKeyframes: Int, maxDimension: CGFloat,
         onFinished: @escaping (Int) -> Void, onCancel: @escaping () -> Void) {
        _model = State(initialValue: ARCaptureModel(folder: folder, segment: segment, startIndex: startIndex,
                                                    maxKeyframes: maxKeyframes, maxDimension: maxDimension))
        self.onFinished = onFinished
        self.onCancel = onCancel
    }

    var body: some View {
        ZStack {
            ARPreview(session: model.session).ignoresSafeArea()
            if model.state == .aiming {
                Image(systemName: "plus.viewfinder")
                    .font(.system(size: 64, weight: .thin))
                    .foregroundStyle(.white)
                    .shadow(radius: 4)
                    .allowsHitTesting(false)
            }
            VStack {
                HStack {
                    Button("取消") {
                        model.shutdown()
                        onCancel()
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    if model.state == .capturing {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("已存 \(model.keyframeCount) 张").font(.footnote.bold().monospacedDigit())
                            if let distance = model.distance {
                                Text(String(format: "距离 %.0f 厘米", distance * 100))
                                    .font(.caption2.monospacedDigit())
                            }
                            if model.hasDepth {
                                Text("带 LiDAR 深度").font(.caption2).foregroundStyle(.green)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding()
                Spacer()
                if model.state == .capturing {
                    LayeredCoverageRings(coverage: model.coverage)
                        .frame(width: 200, height: 200)
                    SpeedBar(speed: model.coverage.overall.currentSpeed, limit: model.coverage.overall.maxComfortableSpeed)
                        .frame(width: 200)
                        .padding(.top, 8)
                }
                Spacer()
                Text(model.hint)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                controls.padding(.vertical, 24)
            }
        }
        .task { model.start() }
        .onDisappear { model.shutdown() }
        .onChange(of: model.coverage.overall.completedLaps) { old, new in
            if new > old { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch model.state {
        case .aiming:
            Button("开始") { model.beginCapture() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .capturing:
            Button("完成") {
                model.finish { count in onFinished(count) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.keyframeCount < 20)
        case .saving:
            ProgressView()
        default:
            EmptyView()
        }
    }
}

/// 显示 AR 会话的相机画面。
struct ARPreview: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = session
        view.automaticallyUpdatesLighting = false
        view.scene = SCNScene()
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
