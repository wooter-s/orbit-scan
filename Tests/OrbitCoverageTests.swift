import XCTest
@testable import ScanCore

final class OrbitCoverageTests: XCTestCase {
    func testFullSlowLap() {
        var coverage = OrbitCoverage()
        for (i, yaw) in stride(from: 0.0, through: 350.0, by: 10.0).enumerated() {
            coverage.add(yawDegrees: yaw, time: Double(i))
        }
        XCTAssertEqual(coverage.fraction, 1, accuracy: 1e-9)
        XCTAssertTrue(coverage.isLapComplete)
        XCTAssertEqual(coverage.totalTurned, 350, accuracy: 1e-9)
        XCTAssertFalse(coverage.isMovingTooFast)
        XCTAssertEqual(coverage.completedLaps, 1)
    }

    func testSecondLap() {
        var coverage = OrbitCoverage()
        for (i, yaw) in stride(from: 0.0, through: 710.0, by: 10.0).enumerated() {
            coverage.add(yawDegrees: yaw, time: Double(i))
        }
        XCTAssertEqual(coverage.completedLaps, 2)
    }

    func testHalfLap() {
        var coverage = OrbitCoverage()
        for (i, yaw) in stride(from: 0.0, through: 180.0, by: 10.0).enumerated() {
            coverage.add(yawDegrees: yaw, time: Double(i))
        }
        XCTAssertGreaterThan(coverage.fraction, 0.5)
        XCTAssertLessThan(coverage.fraction, 0.56)
        XCTAssertFalse(coverage.isLapComplete)
        XCTAssertEqual(coverage.completedLaps, 0)
    }

    func testWrapAround() {
        XCTAssertEqual(OrbitCoverage.shortestDelta(from: 350, to: 10), 20, accuracy: 1e-9)
        XCTAssertEqual(OrbitCoverage.shortestDelta(from: 10, to: 350), -20, accuracy: 1e-9)
        XCTAssertEqual(OrbitCoverage.normalized(-30), 330, accuracy: 1e-9)
    }

    func testFastTurnWarns() {
        var coverage = OrbitCoverage()
        coverage.add(yawDegrees: 0, time: 0)
        coverage.add(yawDegrees: 90, time: 0.5)
        XCTAssertTrue(coverage.isMovingTooFast)
    }

    func testReset() {
        var coverage = OrbitCoverage()
        coverage.add(yawDegrees: 0, time: 0)
        coverage.add(yawDegrees: 40, time: 1)
        coverage.reset()
        XCTAssertEqual(coverage.fraction, 0)
        XCTAssertEqual(coverage.totalTurned, 0)
    }
}
