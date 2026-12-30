import Foundation
import SwiftUI

/// 把一次扫描的 Images 文件夹打成 zip，方便隔空投送到 Mac 上用 Tools/MacReconstruct 重建。
enum ImagesArchiver {
    /// 用 NSFileCoordinator 的 forUploading 选项让系统直接生成 zip，不需要第三方库。
    static func zip(folder: URL, name: String) throws -> URL {
        var coordinatorError: NSError?
        var result: Result<URL, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinatorError) { zipURL in
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent(name)
                .appendingPathExtension("zip")
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: zipURL, to: destination)
                result = .success(destination)
            } catch {
                result = .failure(error)
            }
        }
        if let coordinatorError { throw coordinatorError }
        return try result.get()
    }
}

/// "打包照片发到 Mac"按钮：后台打包，完成后弹出系统分享面板（可选隔空投送）。
/// 视频扫描还可以选"原分辨率"：从原视频重新抽帧，不受手机重建的尺寸和张数上限限制，
/// 角度也取得更密，在 Mac 上用 full / raw 精度重建能出更多细节。
@MainActor
struct SendToMacButton: View {
    let record: ScanRecord
    var prominent = false

    @Environment(ScanLibrary.self) private var library
    @State private var archive: ShareFiles?
    @State private var working: String?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if prominent {
                content.buttonStyle(.borderedProminent)
            } else {
                content.buttonStyle(.bordered)
            }
        }
        .disabled(working != nil)
        .sheet(item: $archive) { files in
            ActivityView(items: files.urls)
                .presentationDetents([.medium, .large])
        }
        .alert("打包失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var videos: [(url: URL, segment: Int)] {
        let folder = record.folder
        if record.info.mode == .importedVideo {
            return library.videoURL(in: folder).map { [($0, 0)] } ?? []
        }
        guard record.info.mode == .recordedVideo else { return [] }
        return (0..<record.info.segmentCount)
            .map { (folder.videoURL(segment: $0), $0) }
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    @ViewBuilder
    private var content: some View {
        if videos.isEmpty {
            Button { packCurrent() } label: { label }
        } else {
            Menu {
                Button("打包现有照片（较快）") { packCurrent() }
                Button("原分辨率重新抽帧后打包（更清晰）") { packFullResolution() }
            } label: { label }
        }
    }

    private var label: some View {
        Group {
            if let working {
                Label(working, systemImage: "hourglass")
            } else {
                Label("打包照片发到 Mac", systemImage: "laptopcomputer.and.arrow.down")
            }
        }
    }

    private func packCurrent() {
        pack(folder: record.folder.imagesURL, status: "正在打包…")
    }

    private func pack(folder: URL, status: String) {
        working = status
        let name = "\(ModelExporter.sanitized(record.info.name))-Images"
        Task {
            defer { working = nil }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try ImagesArchiver.zip(folder: folder, name: name)
                }.value
                archive = ShareFiles(urls: [url])
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func packFullResolution() {
        let folder = record.folder
        let info = record.info
        let sources = videos
        working = "正在按原分辨率抽帧…"
        Task {
            do {
                try? FileManager.default.removeItem(at: folder.macImagesURL)
                for (index, source) in sources.enumerated() {
                    var extractor = FrameExtractor()
                    extractor.maxDimension = 0
                    extractor.maxCount = 400
                    extractor.stepDegrees = 2.5
                    extractor.focalLength35mm = info.focalLength35mm
                    extractor.motionTrack = (try? Data(contentsOf: folder.motionURL(segment: source.segment)))
                        .flatMap { try? JSONDecoder().decode(MotionTrack.self, from: $0) }
                    extractor.sampleByTimeEvenWithTrack = info.turntable == true
                    extractor.segment = source.segment
                    if index > 0 {
                        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.macImagesURL.path)) ?? []
                        extractor.appendStartIndex = ScanFolder.nextFrameIndex(existing: names)
                    }
                    let total = sources.count
                    _ = try await extractor.extract(video: source.url, into: folder.macImagesURL) { value in
                        Task { @MainActor in
                            working = "正在按原分辨率抽帧 \(ScanFormatting.percent((Double(index) + value) / Double(total)))"
                        }
                    }
                }
                pack(folder: folder.macImagesURL, status: "正在打包…")
            } catch {
                working = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}
