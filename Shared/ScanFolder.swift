import Foundation

/// 一次扫描在磁盘上的目录结构：
///
///     Documents/Scans/<id>/
///       scan.json        扫描信息
///       Images/          摄影测量输入（引导拍摄的照片或视频抽出的帧）
///       Checkpoint/      重建中间结果，可断点续算
///       capture.mov      视频模式的原始视频
///       motion.json      录制时的转角轨迹，用来按角度抽帧
///       Model.usdz       重建结果
///       Export/          导出的 OBJ 等格式
///
/// Documents 在"文件"App 里可见，方便把 Images 拷到 Mac 上做高精度重建。
struct ScanFolder: Hashable, Identifiable {
    let root: URL

    var id: String { root.lastPathComponent }
    var infoURL: URL { root.appendingPathComponent("scan.json") }
    var imagesURL: URL { root.appendingPathComponent("Images", isDirectory: true) }
    var checkpointURL: URL { root.appendingPathComponent("Checkpoint", isDirectory: true) }
    var videoURL: URL { root.appendingPathComponent("capture.mov") }
    var motionURL: URL { root.appendingPathComponent("motion.json") }
    /// 为 Mac 准备的原分辨率照片（不受手机重建上限限制）。
    var macImagesURL: URL { root.appendingPathComponent("Images-Mac", isDirectory: true) }

    /// 第 `segment` 段拍摄的视频和转角轨迹。第 0 段沿用 capture.mov / motion.json，追加补拍依次编号。
    func videoURL(segment: Int) -> URL {
        segment == 0 ? videoURL : root.appendingPathComponent("capture-\(segment + 1).mov")
    }

    func motionURL(segment: Int) -> URL {
        segment == 0 ? motionURL : root.appendingPathComponent("motion-\(segment + 1).json")
    }
    /// 引导拍摄超过本机张数上限时，均匀挑出的子集（硬链接）和它专用的 Checkpoint。
    var deviceImagesURL: URL { root.appendingPathComponent("Images-Device", isDirectory: true) }
    var deviceCheckpointURL: URL { root.appendingPathComponent("Checkpoint-Device", isDirectory: true) }
    var modelURL: URL { root.appendingPathComponent("Model.usdz") }
    var exportURL: URL { root.appendingPathComponent("Export", isDirectory: true) }

    /// 目录名用时间戳，排序即时间顺序，也不会和中文名冲突。
    static func makeID(date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "scan-" + formatter.string(from: date)
    }

    /// 抽帧文件名，按顺序编号，配合 PhotogrammetrySession 的 sequential 采样顺序。
    static func frameFileName(index: Int) -> String {
        String(format: "frame_%04d.jpg", index + 1)
    }

    /// 已有照片之后的下一个编号（追加补拍时接着编，中间被剔除留下的空号不复用）。
    static func nextFrameIndex(existing names: [String]) -> Int {
        let numbers = names.compactMap { name -> Int? in
            guard name.hasPrefix("frame_") else { return nil }
            return Int(name.dropFirst(6).prefix { $0.isNumber })
        }
        return numbers.max() ?? 0
    }
}

enum CaptureMode: String, Codable, CaseIterable {
    /// RealityKit ObjectCaptureSession 引导拍摄（LiDAR 机型）。
    case guided
    /// 应用内录制环绕视频。
    case recordedVideo
    /// 从相册导入已有视频。
    case importedVideo
    /// 用 ARKit 采集：按真实相机位置挑关键帧，带重力和 LiDAR 深度。
    case arCapture

    var title: String {
        switch self {
        case .guided: return "引导拍摄"
        case .recordedVideo: return "录制视频"
        case .importedVideo: return "导入视频"
        case .arCapture: return "AR 采集"
        }
    }

    /// 照片是按拍摄顺序连续取的（视频帧、AR 关键帧），重建时按顺序匹配。
    var usesVideo: Bool { self != .guided }

    /// 可以在原扫描上追加补拍一段。
    var supportsAppend: Bool { self == .recordedVideo || self == .arCapture }
}

struct ScanInfo: Codable, Hashable {
    var name: String
    var createdAt: Date
    var mode: CaptureMode
    var imageCount: Int = 0
    var hasModel: Bool = false
    /// 录制视频时相机的 35mm 等效焦距，抽帧时写进 EXIF。导入的视频没有。
    var focalLength35mm: Double?
    /// 重建时发现的质量问题，例如有照片没用上、拼接不完整。
    var qualityNotes: [String]?
    /// 拍了几段（追加补拍会增加）。旧数据没有这一项，视为 1。
    var segments: Int?
    /// 转台模式：手机不动、物体在转。
    var turntable: Bool?
    /// 照片带 LiDAR 深度（AR 采集），模型是真实尺寸。
    var hasDepth: Bool?

    var segmentCount: Int { segments ?? 1 }
    var hasRealScale: Bool { mode == .guided || hasDepth == true }

    static func defaultName(index: Int) -> String { "物体 \(index)" }
}
