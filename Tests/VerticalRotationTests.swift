import XCTest
@testable import ScanCore

final class VerticalRotationTests: XCTestCase {
    func testUprightPhoneTurningAroundGravity() {
        // 竖拿手机：重力沿设备 -y。绕设备 y 轴转就是绕竖直方向转。
        let rate = VerticalRotation.degreesPerSecond(rotationRate: (0, 1, 0), gravity: (0, -1, 0))
        XCTAssertEqual(rate, 180 / .pi, accuracy: 1e-9)
    }

    func testTiltingIsNotCounted() {
        let rate = VerticalRotation.degreesPerSecond(rotationRate: (1, 0, 0), gravity: (0, -1, 0))
        XCTAssertEqual(rate, 0, accuracy: 1e-9)
    }

    func testGravityMagnitudeDoesNotMatter() {
        let a = VerticalRotation.degreesPerSecond(rotationRate: (0.2, 0.5, 0.1), gravity: (0.1, -0.9, 0.3))
        let b = VerticalRotation.degreesPerSecond(rotationRate: (0.2, 0.5, 0.1), gravity: (0.2, -1.8, 0.6))
        XCTAssertEqual(a, b, accuracy: 1e-9)
    }

    func testIntegration() {
        var integrator = HeadingIntegrator()
        for t in 0...12 {
            integrator.add(degreesPerSecond: 30, time: Double(t) * 0.25)
        }
        XCTAssertEqual(integrator.heading, 90, accuracy: 1e-9)
    }

    func testLongGapIsSkipped() {
        var integrator = HeadingIntegrator()
        integrator.add(degreesPerSecond: 30, time: 0)
        integrator.add(degreesPerSecond: 30, time: 5)
        XCTAssertEqual(integrator.heading, 0)
    }
}

final class CameraIntrinsicsTests: XCTestCase {
    func testFocalLength() {
        XCTAssertEqual(CameraIntrinsics.focalLength35mm(horizontalFieldOfViewDegrees: 90)!, 18, accuracy: 1e-9)
        // iPhone 主摄 4K 视频约 69.4°，等效约 26mm。
        XCTAssertEqual(CameraIntrinsics.focalLength35mm(horizontalFieldOfViewDegrees: 69.4)!, 26, accuracy: 0.1)
        XCTAssertNil(CameraIntrinsics.focalLength35mm(horizontalFieldOfViewDegrees: 0))
    }
}
