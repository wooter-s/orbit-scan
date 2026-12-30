import Foundation

/// 沿主方向"真正绕过去"的角度。
///
/// 手持行走时手机会绕竖直轴来回晃几度，如果把每次变化的绝对值都加起来，
/// 一圈会被算成两三圈，站着不动也会不停产生新的抽帧位置。
/// 这里先等转角离开起点超过 `deadband` 度确定主方向，之后只记录沿主方向创出的新高，
/// 往回晃的部分不计入。
struct ForwardRotation {
    var deadband: Double = 3
    private(set) var progress: Double = 0
    private var origin: Double?
    private var direction: Double = 0

    init(deadband: Double = 3) {
        self.deadband = deadband
    }

    /// 输入累计转角（度，可以超过 360），返回到目前为止的有效前进角度。
    @discardableResult
    mutating func add(_ heading: Double) -> Double {
        guard let origin else {
            self.origin = heading
            return progress
        }
        let offset = heading - origin
        if direction == 0 {
            guard abs(offset) >= deadband else { return progress }
            direction = offset > 0 ? 1 : -1
        }
        progress = max(progress, offset * direction)
        return progress
    }

    mutating func reset() {
        self = ForwardRotation(deadband: deadband)
    }

    /// 对整段转角序列逐点求有效前进角度。
    static func series(_ headings: [Double], deadband: Double = 3) -> [Double] {
        var forward = ForwardRotation(deadband: deadband)
        return headings.map { forward.add($0) }
    }
}
