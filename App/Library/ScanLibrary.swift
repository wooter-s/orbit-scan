import Foundation
import Observation

struct ScanRecord: Identifiable, Hashable {
    let folder: ScanFolder
    var info: ScanInfo
    var id: String { folder.id }
}

/// 管理 Documents/Scans 下的所有扫描。
@MainActor
@Observable
final class ScanLibrary {
    private(set) var records: [ScanRecord] = []
    private let fileManager = FileManager.default

    let rootURL: URL = {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Scans", isDirectory: true)
    }()

    init() {
        reload()
    }

    func reload() {
        try? fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let folders = (try? fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)) ?? []
        records = folders
            .compactMap { url in
                let folder = ScanFolder(root: url)
                guard let data = try? Data(contentsOf: folder.infoURL),
                      var info = try? JSONDecoder.scan.decode(ScanInfo.self, from: data) else { return nil }
                info.hasModel = fileManager.fileExists(atPath: folder.modelURL.path)
                return ScanRecord(folder: folder, info: info)
            }
            .sorted { $0.info.createdAt > $1.info.createdAt }
    }

    /// 新建一次扫描的目录和 scan.json。
    func create(mode: CaptureMode) throws -> ScanRecord {
        let now = Date()
        var id = ScanFolder.makeID(date: now)
        var suffix = 1
        while fileManager.fileExists(atPath: rootURL.appendingPathComponent(id).path) {
            suffix += 1
            id = ScanFolder.makeID(date: now) + "-\(suffix)"
        }
        let folder = ScanFolder(root: rootURL.appendingPathComponent(id, isDirectory: true))
        for url in [folder.root, folder.imagesURL, folder.checkpointURL] {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let info = ScanInfo(name: ScanInfo.defaultName(index: records.count + 1), createdAt: now, mode: mode)
        let record = ScanRecord(folder: folder, info: info)
        try save(record)
        reload()
        return record
    }

    func save(_ record: ScanRecord) throws {
        let data = try JSONEncoder.scan.encode(record.info)
        try data.write(to: record.folder.infoURL, options: .atomic)
    }

    func update(_ folder: ScanFolder, _ change: (inout ScanInfo) -> Void) {
        guard var record = records.first(where: { $0.folder == folder }) ?? load(folder) else { return }
        change(&record.info)
        try? save(record)
        reload()
    }

    func delete(_ record: ScanRecord) {
        try? fileManager.removeItem(at: record.folder.root)
        reload()
    }

    func imageCount(in folder: ScanFolder) -> Int {
        let files = (try? fileManager.contentsOfDirectory(atPath: folder.imagesURL.path)) ?? []
        return files.filter { name in
            let ext = (name as NSString).pathExtension.lowercased()
            return ["jpg", "jpeg", "heic", "png"].contains(ext)
        }.count
    }

    /// 这次扫描留下的原始视频（应用内录制的 capture.mov 或导入的 imported.*）。
    func videoURL(in folder: ScanFolder) -> URL? {
        if fileManager.fileExists(atPath: folder.videoURL.path) { return folder.videoURL }
        let files = (try? fileManager.contentsOfDirectory(at: folder.root, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.deletingPathExtension().lastPathComponent == "imported" }
    }

    /// 取消或失败后，没有照片、视频和模型的空记录直接删掉，不在列表里留一条"未建模"。
    func removeIfEmpty(_ folder: ScanFolder) {
        let hasModel = fileManager.fileExists(atPath: folder.modelURL.path)
        guard !hasModel, imageCount(in: folder) == 0, videoURL(in: folder) == nil else { return }
        try? fileManager.removeItem(at: folder.root)
        reload()
    }

    /// 引导拍摄的照片超过本机上限时，均匀挑出不超过上限的一组，硬链接到 Images-Device 作为重建输入。
    /// 否则本机重建只用前面拍的照片，后面几圈（俯拍、低角度、翻面）会被丢掉。
    /// 返回实际用于重建的照片目录和 Checkpoint 目录。
    func reconstructionInput(for folder: ScanFolder, limit: Int?) throws -> (images: URL, checkpoint: URL) {
        let names = ((try? fileManager.contentsOfDirectory(atPath: folder.imagesURL.path)) ?? [])
            .filter { ["jpg", "jpeg", "heic", "png"].contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted()
        guard let limit, names.count > limit else {
            return (folder.imagesURL, folder.checkpointURL)
        }
        try? fileManager.removeItem(at: folder.deviceImagesURL)
        try? fileManager.removeItem(at: folder.deviceCheckpointURL)
        try fileManager.createDirectory(at: folder.deviceImagesURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: folder.deviceCheckpointURL, withIntermediateDirectories: true)
        for index in FrameSelection.evenlySpacedIndices(count: names.count, limit: limit) {
            let source = folder.imagesURL.appendingPathComponent(names[index])
            let target = folder.deviceImagesURL.appendingPathComponent(names[index])
            do {
                try fileManager.linkItem(at: source, to: target)
            } catch {
                try fileManager.copyItem(at: source, to: target)
            }
        }
        return (folder.deviceImagesURL, folder.deviceCheckpointURL)
    }

    private func load(_ folder: ScanFolder) -> ScanRecord? {
        guard let data = try? Data(contentsOf: folder.infoURL),
              let info = try? JSONDecoder.scan.decode(ScanInfo.self, from: data) else { return nil }
        return ScanRecord(folder: folder, info: info)
    }
}

extension JSONEncoder {
    static var scan: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var scan: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
