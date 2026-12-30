import Foundation

/// 一次重建用的参数。第一次失败后可以换一组参数再试，每次都应清空 Checkpoint。
struct ReconstructionOptions: Equatable {
    /// 视频帧是连续拍摄的，按顺序匹配更快更稳。
    var sequential: Bool
    /// 提高特征敏感度，帮助纹理少的物体对齐，但更慢。
    var highFeatureSensitivity: Bool
    /// 自动抠出前景物体。抠图失败时关掉可能反而成功（代价是背景也会建进模型）。
    var objectMasking: Bool

    /// 第 `attempt` 次尝试的参数（从 0 开始），用完返回 nil。
    static func attempt(_ attempt: Int, isVideo: Bool) -> ReconstructionOptions? {
        switch attempt {
        case 0:
            return ReconstructionOptions(sequential: isVideo, highFeatureSensitivity: isVideo, objectMasking: true)
        case 1:
            // 视频：保持按顺序，降低敏感度并关掉抠图；照片：先只提高敏感度，仍然抠图。
            return isVideo
                ? ReconstructionOptions(sequential: true, highFeatureSensitivity: false, objectMasking: false)
                : ReconstructionOptions(sequential: false, highFeatureSensitivity: true, objectMasking: true)
        case 2:
            return ReconstructionOptions(sequential: false, highFeatureSensitivity: true, objectMasking: false)
        default:
            return nil
        }
    }

    static func attemptCount(isVideo: Bool) -> Int {
        var n = 0
        while attempt(n, isVideo: isVideo) != nil { n += 1 }
        return n
    }

    var summary: String {
        [sequential ? "按顺序匹配" : "不按顺序匹配",
         highFeatureSensitivity ? "高特征敏感度" : "普通特征敏感度",
         objectMasking ? "自动抠图" : "不抠图"].joined(separator: "、")
    }
}
