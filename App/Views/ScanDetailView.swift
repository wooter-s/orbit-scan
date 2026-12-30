import SwiftUI

/// 历史扫描：有模型就预览；没有就提供重建、重新抽帧和发到 Mac 的入口。
@MainActor
struct ScanDetailView: View {
    let record: ScanRecord
    let onReconstruct: () -> Void
    let onReextract: (URL) -> Void
    let onAppend: () -> Void

    @Environment(ScanLibrary.self) private var library
    @State private var name = ""

    var body: some View {
        Group {
            if current.info.hasModel {
                ModelPreviewView(record: current, onAppend: current.info.mode.supportsAppend ? onAppend : nil)
            } else {
                List {
                    Section("名称") {
                        TextField("物体名称", text: $name)
                            .onSubmit { rename() }
                    }
                    Section {
                        Label("\(photoCount) 张照片", systemImage: "photo.stack")
                        if Capability.onDeviceReconstruction {
                            Button("在本机重建", action: onReconstruct)
                                .disabled(photoCount < 20)
                        }
                        if let video = library.videoURL(in: record.folder) {
                            Button("重新抽帧") { onReextract(video) }
                        }
                        if photoCount >= 20 {
                            SendToMacButton(record: current)
                        }
                    } footer: {
                        Text(footerText)
                    }
                }
                .navigationTitle(current.info.name)
            }
        }
        .onAppear { name = current.info.name }
    }

    private var photoCount: Int { library.imageCount(in: record.folder) }

    private var footerText: String {
        if photoCount < 20 {
            return library.videoURL(in: record.folder) != nil
                ? "照片不足 20 张。原视频还在，可以重新抽帧。"
                : "照片不足 20 张，没法建模，可以删掉这条重新拍。"
        }
        return Capability.onDeviceReconstruction
            ? "建模会复用上次的中间结果。也可以打包发到 Mac 上建出更高精度的模型。"
            : "这台设备不能在本机重建，可以打包照片发到 Mac 上用 Tools/MacReconstruct 生成模型。"
    }

    private var current: ScanRecord {
        library.records.first { $0.folder == record.folder } ?? record
    }

    private func rename() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        library.update(record.folder) { $0.name = trimmed }
    }
}
