import Foundation

/// 记录拍摄时手机朝向（偏航角）覆盖了多少度，用来画"绕一圈"的进度环。
///
/// 绕物体走一圈时，手机始终朝向物体，所以偏航角也会转过约 360°。
/// 角度按 `binCount` 个扇区统计，同时按时间算角速度，转太快时提示放慢。
struct OrbitCoverage {
    let binCount: Int
    /// 超过这个角速度（度/秒）认为太快，视频帧容易糊。
    let maxComfortableSpeed: Double

    private(set) var visited: [Bool]
    private(set) var totalTurned: Double = 0
    private(set) var currentSpeed: Double = 0
    private var lastYaw: Double?
    private var lastTime: Double?

    private var forward = ForwardRotation()

    /// 默认 18°/秒，约 20 秒绕一圈。再快视频帧容易有运动模糊。
    init(binCount: Int = 36, maxComfortableSpeed: Double = 18) {
        self.binCount = max(1, binCount)
        self.maxComfortableSpeed = maxComfortableSpeed
        visited = Array(repeating: false, count: max(1, binCount))
    }

    /// 0～1，已经覆盖的扇区比例。
    var fraction: Double {
        Double(visited.filter { $0 }.count) / Double(binCount)
    }

    var isMovingTooFast: Bool { currentSpeed > maxComfortableSpeed }

    /// 至少覆盖 95% 的扇区就算完成一圈。
    var isLapComplete: Bool { fraction >= 0.95 }

    /// 已绕完几圈。第一圈以扇区覆盖为准，之后按累计转角计（留 5% 余量）。
    var completedLaps: Int {
        guard isLapComplete else { return 0 }
        return max(1, Int((totalTurned + 18) / 360))
    }

    /// - Parameters:
    ///   - yawDegrees: 当前偏航角，任意范围（会归一化）。
    ///   - time: 时间戳（秒）。
    mutating func add(yawDegrees: Double, time: Double) {
        let yaw = Self.normalized(yawDegrees)
        if let previous = lastYaw, let previousTime = lastTime {
            let delta = Self.shortestDelta(from: previous, to: yaw)
            let dt = time - previousTime
            if dt > 0 {
                // 简单低通，避免陀螺仪抖动让提示一闪一闪。
                let instant = abs(delta) / dt
                currentSpeed = currentSpeed * 0.8 + instant * 0.2
            }
            markArc(from: previous, delta: delta)
        } else {
            mark(yaw)
        }
        lastYaw = yaw
        lastTime = time
        // 圈数只算沿主方向真正绕过去的角度，手抖来回晃不计入。用未归一化的输入，跨过 360° 不会断。
        totalTurned = forward.add(yawDegrees)
    }

    /// 暂停累计（例如换到别的高度时），下次 add 不会把中间转过的角度补记进去。
    mutating func pause() {
        lastYaw = nil
        lastTime = nil
        currentSpeed = 0
    }

    mutating func reset() {
        forward.reset()
        visited = Array(repeating: false, count: binCount)
        totalTurned = 0
        currentSpeed = 0
        lastYaw = nil
        lastTime = nil
    }

    private mutating func markArc(from start: Double, delta: Double) {
        let step = 360.0 / Double(binCount) / 2
        let steps = max(1, Int((abs(delta) / step).rounded(.up)))
        for i in 0...steps {
            mark(start + delta * Double(i) / Double(steps))
        }
    }

    private mutating func mark(_ yaw: Double) {
        let bin = Int(Self.normalized(yaw) / 360.0 * Double(binCount)) % binCount
        visited[bin] = true
    }

    static func normalized(_ degrees: Double) -> Double {
        let r = degrees.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// 从 a 转到 b 的最短有向角度，范围 (-180, 180]。
    static func shortestDelta(from a: Double, to b: Double) -> Double {
        var d = normalized(b) - normalized(a)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }
}
