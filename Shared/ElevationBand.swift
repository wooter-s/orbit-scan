import Foundation

/// 拍摄高度分三档，按相机向下俯视的角度划分。Apple 建议在不同高度各绕一圈。
enum ElevationBand: Int, CaseIterable, Codable {
    case low, level, high

    var title: String {
        switch self {
        case .low: return "低角度"
        case .level: return "平视"
        case .high: return "俯拍"
        }
    }

    /// 让用户去补这一档时说的话。
    var advice: String {
        switch self {
        case .low: return "把手机放低、几乎平视或略微仰拍，再绕一圈"
        case .level: return "手机略高于物体、稍微向下看，绕一圈"
        case .high: return "把手机举高，从上往下俯拍再绕一圈"
        }
    }

    /// - Parameter downwardTilt: 相机向下俯视的角度（度），负数表示仰拍。
    init(downwardTilt: Double) {
        switch downwardTilt {
        case ..<10: self = .low
        case ..<35: self = .level
        default: self = .high
        }
    }
}

enum CameraTilt {
    /// 后置相机光轴是设备 -Z 方向。它和水平面的夹角就是俯视角：
    /// 手机竖直拿时重力沿 -Y，结果为 0；手机平放屏幕朝上、相机朝下时重力沿 -Z，结果为 90。
    static func downwardDegrees(gravity g: (x: Double, y: Double, z: Double)) -> Double {
        let norm = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        guard norm > 1e-6 else { return 0 }
        let sine = min(max(-g.z / norm, -1), 1)
        return asin(sine) * 180 / .pi
    }
}

/// 三个高度各自的环绕覆盖，外加一个不分高度的总覆盖。
struct LayeredCoverage {
    private(set) var overall = OrbitCoverage()
    private(set) var bands: [ElevationBand: OrbitCoverage] =
        Dictionary(uniqueKeysWithValues: ElevationBand.allCases.map { ($0, OrbitCoverage()) })
    private(set) var currentBand: ElevationBand = .level

    mutating func add(yawDegrees: Double, time: Double, downwardTilt: Double) {
        overall.add(yawDegrees: yawDegrees, time: time)
        currentBand = ElevationBand(downwardTilt: downwardTilt)
        for band in ElevationBand.allCases {
            // 每档只在处于该档时累计；离开再回来时不要把中间转过的角度补记进去。
            if band == currentBand {
                bands[band]?.add(yawDegrees: yawDegrees, time: time)
            } else {
                bands[band]?.pause()
            }
        }
    }

    func fraction(of band: ElevationBand) -> Double { bands[band]?.fraction ?? 0 }

    /// 还没拍够（覆盖不到 80%）的高度，按建议顺序：平视、俯拍、低角度。
    var missingBands: [ElevationBand] {
        [ElevationBand.level, .high, .low].filter { fraction(of: $0) < 0.8 }
    }

    mutating func reset() {
        self = LayeredCoverage()
    }
}
