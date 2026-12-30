import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct HomeView: View {
    @Environment(ScanLibrary.self) private var library
    @State private var flow: ScanFlow?
    @State private var pickerItem: PhotosPickerItem?
    @State private var importing = false
    @State private var errorMessage: String?
    @State private var importCandidate: ImportCandidate?

    var body: some View {
        NavigationStack {
            List {
                newScanSection
                tipsSection
                scansSection
            }
            .navigationTitle("环拍建模")
            .refreshable { library.reload() }
            .overlay {
                if importing {
                    ProgressView("正在导入视频…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .fullScreenCover(item: $flow) { flow in
            ScanFlowView(flow: flow) { self.flow = nil }
        }
        .sheet(item: $importCandidate) { candidate in
            ImportCheckView(candidate: candidate) { url in
                importCandidate = nil
                startImported(url)
            } onCancel: {
                importCandidate = nil
            }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            importVideo(item)
        }
        .alert("出错了", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var newScanSection: some View {
        Section {
            Button {
                startFlow(mode: .guided, start: .guidedCapture)
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text("引导拍摄（推荐）")
                        Text("LiDAR 机型，自动连拍带深度的照片，精度最高")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: "viewfinder.circle") }
            }
            .disabled(!Capability.guidedCapture)

            Button {
                startFlow(mode: .arCapture, start: .arCapture)
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text("AR 采集")
                        Text(arSubtitle)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: "arkit") }
            }
            .disabled(!Capability.arCapture)

            Button {
                startFlow(mode: .recordedVideo, start: .recordVideo)
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text("录制环绕视频")
                        Text(Capability.onDeviceReconstruction
                             ? "开着相机绕物体走一圈，自动挑清晰的画面"
                             : "仅抽帧，需在 Mac 上建模")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: "video.circle") }
            }
            .disabled(!Capability.camera)

            PhotosPicker(selection: $pickerItem, matching: .videos) {
                Label {
                    VStack(alignment: .leading) {
                        Text("导入已有视频")
                        Text(Capability.onDeviceReconstruction
                             ? "从相册选一段绕物体拍摄的视频，拍时请关闭防抖、不要变焦"
                             : "仅抽帧，需在 Mac 上建模")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: "photo.on.rectangle.angled") }
            }
        } header: {
            Text("新建扫描")
        } footer: {
            Text(Capability.summary)
        }
    }

    private var arSubtitle: String {
        guard Capability.onDeviceReconstruction else { return "仅采集照片，需在 Mac 上建模" }
        return Capability.arDepth
            ? "按真实位置自动挑关键帧，带 LiDAR 深度，模型是真实尺寸"
            : "按真实位置自动挑关键帧，带重力方向，模型自动摆正"
    }

    private var tipsSection: some View {
        Section {
            DisclosureGroup("怎样拍出好模型") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("• 物体放在纹理简单、不反光的桌面上，四周留出走动空间。")
                    Text("• 光线均匀明亮，避免强烈阴影和逆光。")
                    Text("• 走近到物体占满取景框，绕物体慢慢走一整圈，每圈 20 秒以上。")
                    Text("• 换高一点和低一点的角度各绕一圈，顶部和侧面会更完整。")
                    Text("• 透明、镜面、纯色无纹理的物体很难重建。")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var scansSection: some View {
        Section("我的模型") {
            if library.records.isEmpty {
                Text("还没有扫描").foregroundStyle(.secondary)
            }
            ForEach(library.records) { record in
                NavigationLink {
                    ScanDetailView(record: record,
                                   onReconstruct: { flow = ScanFlow(record: record, start: .reconstruct) },
                                   onReextract: { flow = ScanFlow(record: record, start: .extract(video: $0)) },
                                   onAppend: { flow = ScanFlow(record: record, start: .append) })
                } label: {
                    ScanRow(record: record)
                }
            }
            .onDelete { offsets in
                let targets = offsets.map { library.records[$0] }
                for record in targets { library.delete(record) }
            }
        }
    }

    private func startFlow(mode: CaptureMode, start: ScanFlow.Start) {
        do {
            let record = try library.create(mode: mode)
            flow = ScanFlow(record: record, start: start)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importVideo(_ item: PhotosPickerItem) {
        importing = true
        Task {
            defer {
                importing = false
                pickerItem = nil
            }
            do {
                guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                    errorMessage = "没能读取这段视频。"
                    return
                }
                // 先检查时长、分辨率、帧率，可以裁剪后再抽帧。
                importCandidate = await ImportCandidate.load(movie.url)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startImported(_ url: URL) {
        do {
            let record = try library.create(mode: .importedVideo)
            let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
            let destination = record.folder.root.appendingPathComponent("imported").appendingPathExtension(ext)
            try FileManager.default.moveItem(at: url, to: destination)
            flow = ScanFlow(record: record, start: .extract(video: destination))
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ScanRow: View {
    let record: ScanRecord

    var body: some View {
        HStack {
            Image(systemName: record.info.hasModel ? "cube.fill" : "photo.stack")
                .foregroundStyle(record.info.hasModel ? Color.accentColor : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading) {
                Text(record.info.name)
                Text("\(record.info.mode.title) · \(record.info.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !record.info.hasModel {
                Text("未建模").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// 相册里选出的视频，复制到临时目录后交给抽帧。
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(ext)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}
