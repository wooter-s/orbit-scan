import Foundation

/// 手机绕竖直方向转了多少度。
///
/// 竖着拿手机拍摄时俯仰角接近 90°，CMAttitude 的欧拉角 yaw 会出现万向锁、来回跳变，
/// 所以不用 yaw，而是把陀螺仪角速度投影到重力方向上再积分。两者都在设备坐标系里，
/// 和手机怎么握、参考系怎么定都无关。
enum VerticalRotation {
    /// - Parameters:
    ///   - rotationRate: 陀螺仪角速度（弧度/秒，设备坐标系）。
    ///   - gravity: 重力向量（设备坐标系，任意长度）。
    /// - Returns: 绕竖直轴的角速度（度/秒）。从上往下看逆时针为正。
    static func degreesPerSecond(rotationRate r: (x: Double, y: Double, z: Double),
                                 gravity g: (x: Double, y: Double, z: Double)) -> Double {
        let norm = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        guard norm > 1e-6 else { return 0 }
        let along = (r.x * g.x + r.y * g.y + r.z * g.z) / norm
        return -along * 180 / .pi
    }
}

/// 把角速度积分成累计转角（度）。两次采样间隔过长（比如应用被挂起）时跳过这一段，避免跳变。
struct HeadingIntegrator {
    private(set) var heading: Double = 0
    private var lastTime: Double?
    var maximumGap: Double = 0.5

    mutating func add(degreesPerSecond rate: Double, time: Double) {
        if let lastTime {
            let dt = time - lastTime
            if dt > 0, dt <= maximumGap {
                heading += rate * dt
            }
        }
        lastTime = time
    }

    mutating func reset() {
        heading = 0
        lastTime = nil
    }
}
