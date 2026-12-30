import Foundation

/// 录制视频时同步记下的转角轨迹：每个元素是（相对视频开头的秒数，累计转角度数）。
/// 有了它就能按角度而不是按时间抽帧：停下来不动的几秒不会产生一堆重复画面，
/// 走得快的地方也不会漏掉角度。
struct MotionTrack: Codable, Equatable {
    var times: [Double] = []
    var headings: [Double] = []
    /// 每个采样点相机的俯视角（度），用来统计不同高度的覆盖。旧数据没有这一项。
    var tilts: [Double]?
    /// 每个采样点的重力向量（设备坐标系，单位 g），抽帧时写进照片的附加数据。旧数据没有这一项。
    var gravities: [[Double]]?

    mutating func append(time: Double, heading: Double, downwardTilt: Double? = nil, gravity: [Double]? = nil) {
        guard time >= 0 else { return }
        if let last = times.last, time <= last { return }
        times.append(time)
        headings.append(heading)
        if let downwardTilt {
            var list = tilts ?? Array(repeating: downwardTilt, count: headings.count - 1)
            list.append(downwardTilt)
            tilts = list
        }
        if let gravity {
            var list = gravities ?? Array(repeating: gravity, count: headings.count - 1)
            list.append(gravity)
            gravities = list
        }
    }

    /// 沿主方向真正绕过去的角度，手抖来回晃不计入。
    var totalRotation: Double {
        ForwardRotation.series(headings).last ?? 0
    }

    var duration: Double { (times.last ?? 0) - (times.first ?? 0) }
}

extension FrameSamplingPlan {
    /// 按转角均匀抽帧：每转过 `stepDegrees` 度取一个时间槽，槽内在前后 `window` 秒取候选帧。
    /// 帧数超过 `maxCount` 时自动加大步长。转角太少（少于 20 个槽）时返回 nil，调用方改用按时间抽帧。
    init?(track: MotionTrack, duration: Double, stepDegrees: Double = 4,
          maxCount: Int = 200, candidatesPerSlot: Int = 3, window: Double = 0.12) {
        guard duration > 0, track.times.count >= 2, stepDegrees > 0 else { return nil }
        // 用有效前进角度（单调不减）找刻度，手抖和停顿都不会产生额外的抽帧位置。
        let progress = ForwardRotation.series(track.headings)
        let total = progress.last ?? 0
        let step = max(stepDegrees, total / Double(max(maxCount - 1, 1)))
        let safeEnd = max(0, duration - 0.05)

        var targets: [Double] = [min(track.times[0], safeEnd)]
        var accumulated = 0.0
        var nextMark = step
        for i in 1..<track.times.count {
            let delta = progress[i] - progress[i - 1]
            guard delta > 0 else { continue }
            let before = accumulated
            accumulated += delta
            while accumulated >= nextMark {
                // 在两次采样之间按比例插值出越过刻度的时间。
                let ratio = (nextMark - before) / delta
                let t = track.times[i - 1] + (track.times[i] - track.times[i - 1]) * ratio
                if t <= safeEnd { targets.append(t) }
                nextMark += step
            }
        }
        guard targets.count >= 20 else { return nil }

        let candidates = max(1, candidatesPerSlot)
        // 候选窗口不超过与相邻刻度间隔的 35%，转得快时相邻两处不会挑到几乎一样的画面。
        let slots: [[Double]] = targets.indices.map { i in
            let center = targets[i]
            if candidates == 1 { return [center] }
            let before = i > 0 ? center - targets[i - 1] : .infinity
            let after = i + 1 < targets.count ? targets[i + 1] - center : .infinity
            let halfWidth = min(window, 0.35 * min(before, after))
            return (0..<candidates).map { c in
                let offset = halfWidth * (Double(c) / Double(candidates - 1) * 2 - 1)
                return min(max(center + offset, 0), safeEnd)
            }
        }
        self.init(slots: slots)
    }
}
