import AVFoundation
import SwiftUI
import UIKit

/// 导入视频前的检查：时长、分辨率、帧率，以及拍摄建议；可以先裁掉开头结尾。
struct ImportCandidate: Identifiable {
    let id = UUID()
    var url: URL
    var info: ImportCheck.Info?

    var issues: [String] { info.map(ImportCheck.issues) ?? [] }

    static func load(_ url: URL) async -> ImportCandidate {
        ImportCandidate(url: url, info: await videoInfo(url))
    }

    static func videoInfo(_ url: URL) async -> ImportCheck.Info? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let loaded = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate) else { return nil }
        let rect = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
        return ImportCheck.Info(duration: duration, width: Int(abs(rect.width)), height: Int(abs(rect.height)),
                                frameRate: Double(loaded.2))
    }
}

@MainActor
struct ImportCheckView: View {
    @State var candidate: ImportCandidate
    let onStart: (URL) -> Void
    let onCancel: () -> Void

    @State private var trimming = false

    var body: some View {
        NavigationStack {
            List {
                if let info = candidate.info {
                    Section("视频信息") {
                        LabeledContent("时长", value: ScanFormatting.duration(info.duration))
                        LabeledContent("分辨率", value: "\(info.width)×\(info.height)")
                        LabeledContent("帧率", value: String(format: "%.0f fps", info.frameRate))
                    }
                }
                if !candidate.issues.isEmpty {
                    Section("可能影响效果") {
                        ForEach(candidate.issues, id: \.self) { issue in
                            Label(issue, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    }
                }
                Section {
                    Text("系统相机拍的视频通常开着防抖，会让每帧被裁切变形；拍摄时也不要变焦或切换到 0.5×。按时间抽帧时，停顿处的重复画面会自动去掉。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    if UIVideoEditorController.canEditVideo(atPath: candidate.url.path) {
                        Button {
                            trimming = true
                        } label: {
                            Label("裁掉开头结尾", systemImage: "scissors")
                        }
                    }
                    Button {
                        onStart(candidate.url)
                    } label: {
                        Label("开始抽帧", systemImage: "photo.stack")
                    }
                }
            }
            .navigationTitle("检查视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onCancel) }
            }
            .sheet(isPresented: $trimming) {
                VideoTrimmer(url: candidate.url) { trimmed in
                    trimming = false
                    guard let trimmed else { return }
                    Task { candidate = await ImportCandidate.load(trimmed) }
                }
                .ignoresSafeArea()
            }
        }
    }
}

/// 系统的视频裁剪界面。裁剪后的视频会重新编码保存到临时目录。
struct VideoTrimmer: UIViewControllerRepresentable {
    let url: URL
    let onDone: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIViewController(context: Context) -> UIVideoEditorController {
        let controller = UIVideoEditorController()
        controller.videoPath = url.path
        controller.videoQuality = .typeHigh
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIVideoEditorController, context: Context) {}

    final class Coordinator: NSObject, UIVideoEditorControllerDelegate, UINavigationControllerDelegate {
        let onDone: (URL?) -> Void
        init(onDone: @escaping (URL?) -> Void) { self.onDone = onDone }

        func videoEditorController(_ editor: UIVideoEditorController, didSaveEditedVideoToPath editedVideoPath: String) {
            // 系统会把结果放到会被清理的临时位置，先复制出来。
            let source = URL(fileURLWithPath: editedVideoPath)
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(source.pathExtension.isEmpty ? "mov" : source.pathExtension)
            if (try? FileManager.default.copyItem(at: source, to: copy)) != nil {
                onDone(copy)
            } else {
                onDone(source)
            }
        }

        func videoEditorControllerDidCancel(_ editor: UIVideoEditorController) {
            onDone(nil)
        }

        func videoEditorController(_ editor: UIVideoEditorController, didFailWithError error: Error) {
            onDone(nil)
        }
    }
}
