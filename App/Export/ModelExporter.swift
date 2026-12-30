import Foundation
import ModelIO

/// 把 USDZ 导出成分享用的文件，文件名用物体名称。
/// - USDZ：Apple 原生格式，Quick Look、Reality Composer、Blender 4 都能直接打开。
/// - OBJ：ModelIO 转出几何和 .mtl，再从 USDZ 包里把贴图解出来、补进 .mtl，整个文件夹打成 zip。
/// - USDA：文本格式的 USD，方便查看和修改。
/// 都比较耗时，调用方应放在后台执行。
enum ModelExporter {
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case usdz, obj, usda
        var id: String { rawValue }
        var title: String { rawValue.uppercased() }
    }

    /// 返回要分享的文件。
    static func export(model: URL, format: Format, name: String, into directory: URL) throws -> [URL] {
        let fileManager = FileManager.default
        let safeName = sanitized(name)
        let target = directory.appendingPathComponent(format.rawValue, isDirectory: true)
        try? fileManager.removeItem(at: target)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)

        switch format {
        case .usdz:
            let output = target.appendingPathComponent("\(safeName).usdz")
            try fileManager.copyItem(at: model, to: output)
            return [output]

        case .usda:
            guard MDLAsset.canExportFileExtension("usda") else { throw ExportError.unsupported(format.title) }
            let asset = MDLAsset(url: model)
            let output = target.appendingPathComponent("\(safeName).usda")
            try asset.export(to: output)
            return [output]

        case .obj:
            guard MDLAsset.canExportFileExtension("obj") else { throw ExportError.unsupported(format.title) }
            let folder = target.appendingPathComponent(safeName, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let asset = MDLAsset(url: model)
            asset.loadTextures()
            let objURL = folder.appendingPathComponent("\(safeName).obj")
            try asset.export(to: objURL)

            // 贴图：USDZ 是不压缩的 zip，直接解出来放在 OBJ 旁边。
            let archive = try Data(contentsOf: model, options: .mappedIfSafe)
            var textureNames: [String] = []
            for entry in try USDZArchive.textures(in: archive) {
                let fileName = (entry.name as NSString).lastPathComponent
                try entry.data.write(to: folder.appendingPathComponent(fileName))
                textureNames.append(fileName)
            }

            // 补全 .mtl 的贴图引用；ModelIO 没写 .mtl 时新建一个并在 .obj 里引用它。
            let mtlURL = folder.appendingPathComponent("\(safeName).mtl")
            let existing = (try? String(contentsOf: mtlURL, encoding: .utf8)) ?? ""
            let patched = MTLPatcher.patch(mtl: existing, textures: textureNames)
            try patched.write(to: mtlURL, atomically: true, encoding: .utf8)
            if var obj = try? String(contentsOf: objURL, encoding: .utf8), !obj.contains("mtllib") {
                obj = "mtllib \(safeName).mtl\nusemtl material0\n" + obj
                try obj.write(to: objURL, atomically: true, encoding: .utf8)
            }
            return [try ImagesArchiver.zip(folder: folder, name: safeName)]
        }
    }

    /// 文件名里去掉系统不允许的字符。
    static func sanitized(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines)
        let cleaned = name.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Model" : cleaned
    }

    enum ExportError: LocalizedError {
        case unsupported(String)
        var errorDescription: String? {
            switch self {
            case .unsupported(let name): return "这台设备不支持导出 \(name)。"
            }
        }
    }
}
