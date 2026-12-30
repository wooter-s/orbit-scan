import Foundation

/// 读 USDZ 包里的文件。USDZ 是不压缩（stored）的 zip，按规范每个文件都以 64 字节对齐存放，
/// 所以只需解析本地文件头，不需要解压库。用来把模型贴图解出来，配合导出的 OBJ 一起分享。
enum USDZArchive {
    struct Entry: Equatable {
        let name: String
        let data: Data
    }

    enum ArchiveError: Error, Equatable {
        case compressedEntry(String)
        case truncated
    }

    static func entries(in data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        var result: [Entry] = []
        var offset = 0
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }

        while offset + 30 <= bytes.count, u32(offset) == 0x0403_4B50 {
            let flags = u16(offset + 6)
            let method = u16(offset + 8)
            let compressedSize = u32(offset + 18)
            let nameLength = u16(offset + 26)
            let extraLength = u16(offset + 28)
            let nameStart = offset + 30
            let dataStart = nameStart + nameLength + extraLength
            guard dataStart + compressedSize <= bytes.count, nameStart + nameLength <= bytes.count else {
                throw ArchiveError.truncated
            }
            let name = String(decoding: bytes[nameStart..<(nameStart + nameLength)], as: UTF8.self)
            // 带"数据描述符"的条目大小写在后面，USDZ 不会这样存；遇到就停止。
            guard flags & 0x08 == 0 else { break }
            guard method == 0 else { throw ArchiveError.compressedEntry(name) }
            result.append(Entry(name: name, data: Data(bytes[dataStart..<(dataStart + compressedSize)])))
            offset = dataStart + compressedSize
        }
        return result
    }

    static func textures(in data: Data) throws -> [Entry] {
        try entries(in: data).filter {
            let ext = ($0.name as NSString).pathExtension.lowercased()
            return ["png", "jpg", "jpeg", "exr"].contains(ext)
        }
    }
}

/// 给 ModelIO 导出的 .mtl 补上贴图引用。
/// Object Capture 的贴图文件名通常带 tex / norm / ao / roughness 之类的后缀，按名字分配到对应的 MTL 字段。
enum MTLPatcher {
    static func role(of textureName: String) -> String? {
        let name = (textureName as NSString).lastPathComponent.lowercased()
        if name.contains("norm") { return "norm" }
        if name.contains("ao") && !name.contains("tex") { return nil }
        if name.contains("rough") { return "map_Pr" }
        if name.contains("metal") { return "map_Pm" }
        if name.contains("disp") { return "disp" }
        return "map_Kd"
    }

    /// 在每个 newmtl 段里补上缺少的贴图行；没有任何材质时新建一个默认材质。
    static func patch(mtl: String, textures: [String]) -> String {
        let assignments: [(key: String, file: String)] = textures.compactMap { file in
            role(of: file).map { ($0, (file as NSString).lastPathComponent) }
        }
        var seen = Set<String>()
        let unique = assignments.filter { seen.insert($0.key).inserted }
        guard !unique.isEmpty else { return mtl }

        var lines = mtl.components(separatedBy: "\n")
        if !lines.contains(where: { $0.hasPrefix("newmtl") }) {
            lines = ["newmtl material0", "Kd 1.0 1.0 1.0"] + lines
        }
        var output: [String] = []
        var block: [String] = []
        func flush() {
            guard !block.isEmpty else { return }
            output += block
            if block.first?.hasPrefix("newmtl") == true {
                for item in unique where !block.contains(where: { $0.hasPrefix(item.key + " ") }) {
                    output.append("\(item.key) \(item.file)")
                }
            }
            block = []
        }
        for line in lines {
            if line.hasPrefix("newmtl") { flush() }
            block.append(line)
        }
        flush()
        return output.joined(separator: "\n")
    }
}
