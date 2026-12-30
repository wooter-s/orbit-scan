import Foundation

/// 从一段环绕视频里挑选用于摄影测量的帧。
///
/// 把视频均匀切成 `targetCount` 个时间槽，每个槽内取几个候选时间点，
/// 后续按清晰度在槽内挑最好的一帧。这样既保证角度分布均匀，
/// 又能避开手抖造成的模糊帧。
struct FrameSamplingPlan: Equatable {
    /// 每个元素是一个时间槽内的候选时间（秒），按时间升序。
    let slots: [[Double]]

    var frameCount: Int { slots.count }

    init(slots: [[Double]]) {
        self.slots = slots
    }

    /// - Parameters:
    ///   - duration: 视频时长（秒）。
    ///   - targetCount: 想要的帧数。Apple 建议 Object Capture 输入 20～200 张。
    ///   - candidatesPerSlot: 每个槽里评估几帧，越多越慢、越不容易挑到糊帧。
    ///   - minimumSpacing: 两帧之间至少相隔多少秒，避免短视频挤出大量近似帧。
    init(duration: Double, targetCount: Int, candidatesPerSlot: Int = 3, minimumSpacing: Double = 0.15) {
        guard duration > 0, targetCount > 0 else {
            slots = []
            return
        }
        let candidates = max(1, candidatesPerSlot)
        let spacingLimited = Int((duration / max(minimumSpacing, 0.001)).rounded(.down))
        let count = max(1, min(targetCount, spacingLimited))
        let slotLength = duration / Double(count)
        // 末尾留一点余量，有些编码器在最后几毫秒取不到帧。
        let safeEnd = max(0, duration - 0.05)
        slots = (0..<count).map { index in
            let start = Double(index) * slotLength
            return (0..<candidates).map { c in
                let t = start + slotLength * (Double(c) + 0.5) / Double(candidates)
                return min(t, safeEnd)
            }
        }
    }

    /// 根据环绕一圈大概需要的帧数推荐 targetCount：每 3～4 度一帧，限制在 Apple 建议范围内。
    static func recommendedFrameCount(orbitDegrees: Double, laps: Int = 1) -> Int {
        let degrees = max(orbitDegrees, 90) * Double(max(laps, 1))
        let frames = Int((degrees / 3.5).rounded())
        return min(max(frames, 40), 200)
    }
}

/// 在一组候选里挑分数最高的下标；分数相同取更靠中间的那个。
func bestCandidateIndex(scores: [Double]) -> Int? {
    guard !scores.isEmpty else { return nil }
    let middle = Double(scores.count - 1) / 2
    var best = 0
    for i in scores.indices.dropFirst() {
        if scores[i] > scores[best] ||
            (scores[i] == scores[best] && abs(Double(i) - middle) < abs(Double(best) - middle)) {
            best = i
        }
    }
    return best
}
