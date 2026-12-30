import Foundation

/// 导入视频前的检查：太短、分辨率太低、帧率太低都会影响建模，先告诉用户。
enum ImportCheck {
    struct Info: Equatable {
        let duration: Double
        let width: Int
        let height: Int
        let frameRate: Double
    }

    static func issues(_ info: Info) -> [String] {
        var result: [String] = []
        if info.duration < 15 {
            result.append("视频只有 \(ScanFormatting.duration(info.duration))，绕一圈通常需要 20 秒以上。")
        }
        if min(info.width, info.height) < 1080 {
            result.append("分辨率是 \(info.width)×\(info.height)，低于 1080p，模型细节会少。")
        }
        if info.frameRate > 0, info.frameRate < 24 {
            result.append(String(format: "帧率只有 %.0f fps，转动时容易糊。", info.frameRate))
        }
        if info.duration > 180 {
            result.append("视频超过 3 分钟，可以裁掉开头结尾没对准物体的部分。")
        }
        return result
    }
}
