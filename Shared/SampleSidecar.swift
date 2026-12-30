import Foundation

/// 和每张照片放在一起的附加数据：frame_0001.jpg 旁边的 frame_0001.json（和可选的 frame_0001.depth）。
///
/// - 重力方向：重建时写进 PhotogrammetrySample.gravity，模型能自动正立、底面朝下。
/// - 深度：ARKit 模式下 LiDAR 的深度图（Float32，米），写进 depthDataMap，模型有真实尺寸。
/// - 拍摄位置：转角、俯视角、第几段拍摄，用来在建模后指出哪个角度没拍好。
///
/// Mac 上的 Tools/MacReconstruct 也读同样的文件，所以格式保持简单。
struct SampleSidecar: Codable, Equatable {
    /// 重力向量（单位 g），和照片的坐标系一致：x 向右、y 向上、z 指向屏幕外。
    var gravity: [Double]?
    /// 深度图尺寸，深度数据在同名 .depth 文件里，按行存 Float32。
    var depthWidth: Int?
    var depthHeight: Int?
    /// 这一段拍摄中，从起点开始绕过的角度（度）。
    var heading: Double?
    /// 相机俯视角（度）。
    var tilt: Double?
    /// 第几段拍摄（追加补拍时递增），从 0 开始。
    var segment: Int?

    static func url(forImage image: URL) -> URL {
        image.deletingPathExtension().appendingPathExtension("json")
    }

    static func depthURL(forImage image: URL) -> URL {
        image.deletingPathExtension().appendingPathExtension("depth")
    }

    static func load(forImage image: URL) -> SampleSidecar? {
        guard let data = try? Data(contentsOf: url(forImage: image)) else { return nil }
        return try? JSONDecoder().decode(SampleSidecar.self, from: data)
    }

    func save(forImage image: URL) throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: Self.url(forImage: image), options: .atomic)
    }
}

extension MotionTrack {
    /// 视频里某个时刻的转角、俯视角和重力，取最近的采样点。
    func sample(at time: Double) -> (heading: Double, tilt: Double?, gravity: [Double]?)? {
        guard !times.isEmpty else { return nil }
        var low = 0
        var high = times.count - 1
        while low < high {
            let mid = (low + high) / 2
            if times[mid] < time { low = mid + 1 } else { high = mid }
        }
        var index = low
        if index > 0, abs(times[index - 1] - time) < abs(times[index] - time) { index -= 1 }
        let tilt = tilts.flatMap { index < $0.count ? $0[index] : nil }
        let gravity = gravities.flatMap { index < $0.count ? $0[index] : nil }
        return (headings[index], tilt, gravity)
    }
}
