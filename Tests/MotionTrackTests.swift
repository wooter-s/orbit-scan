import XCTest
@testable import ScanCore

final class MotionTrackTests: XCTestCase {
    /// 12 秒匀速转一圈，60Hz 采样。
    private func steadyLap(pauseAt pause: Double? = nil, pauseLength: Double = 0) -> MotionTrack {
        var track = MotionTrack()
        var t = 0.0
        var heading = 0.0
        while heading <= 360 {
            track.append(time: t, heading: heading)
            t += 1.0 / 60
            if let pause, t >= pause, t < pause + pauseLength { continue }
            heading += 30.0 / 60
        }
        return track
    }

    func testUniformAngleSlots() throws {
        let track = steadyLap()
        XCTAssertEqual(track.totalRotation, 360, accuracy: 0.6)
        let plan = try XCTUnwrap(FrameSamplingPlan(track: track, duration: 13, stepDegrees: 5))
        XCTAssertEqual(plan.frameCount, 73)
        let centers = plan.slots.map { $0[1] }
        XCTAssertEqual(centers[1] - centers[0], 5.0 / 30.0, accuracy: 0.02)
    }

    func testPauseDoesNotAddFrames() throws {
        let steady = try XCTUnwrap(FrameSamplingPlan(track: steadyLap(), duration: 20, stepDegrees: 5))
        let paused = try XCTUnwrap(FrameSamplingPlan(track: steadyLap(pauseAt: 4, pauseLength: 3), duration: 20, stepDegrees: 5))
        XCTAssertEqual(steady.frameCount, paused.frameCount)
    }

    func testMaxCountWidensStep() throws {
        let plan = try XCTUnwrap(FrameSamplingPlan(track: steadyLap(), duration: 13, stepDegrees: 1, maxCount: 50))
        XCTAssertLessThanOrEqual(plan.frameCount, 50)
        XCTAssertGreaterThanOrEqual(plan.frameCount, 45)
    }

    func testTooLittleRotationFallsBack() {
        var track = MotionTrack()
        for i in 0..<100 { track.append(time: Double(i) * 0.1, heading: Double(i) * 0.3) }
        XCTAssertNil(FrameSamplingPlan(track: track, duration: 10, stepDegrees: 4))
    }

    func testCandidatesStayInsideVideo() throws {
        let plan = try XCTUnwrap(FrameSamplingPlan(track: steadyLap(), duration: 12.05, stepDegrees: 5))
        let all = plan.slots.flatMap { $0 }
        XCTAssertTrue(all.allSatisfy { $0 >= 0 && $0 <= 12.0 + 1e-9 })
    }

    func testIgnoresNonIncreasingTime() {
        var track = MotionTrack()
        track.append(time: 1, heading: 0)
        track.append(time: 1, heading: 5)
        track.append(time: 0.5, heading: 5)
        XCTAssertEqual(track.times, [1])
    }

    /// 匀速转动叠加正弦晃动。
    private func wobblyTrack(rate: Double, amplitude: Double, frequency: Double, duration: Double = 12) -> MotionTrack {
        var track = MotionTrack()
        for i in 0...Int(duration * 60) {
            let t = Double(i) / 60
            track.append(time: t, heading: rate * t + amplitude * sin(2 * .pi * frequency * t))
        }
        return track
    }

    func testHandShakeDoesNotInflateRotation() throws {
        // 30°/秒绕一圈，同时以 2Hz、±5° 来回晃：逐次绝对值相加会算出约 536°。
        let track = wobblyTrack(rate: 30, amplitude: 5, frequency: 2)
        XCTAssertEqual(track.totalRotation, 360, accuracy: 5)
        let plan = try XCTUnwrap(FrameSamplingPlan(track: track, duration: 13, stepDegrees: 5))
        XCTAssertTrue((71...73).contains(plan.frameCount))
    }

    func testStandingStillWithShakeProducesNoSlots() {
        let track = wobblyTrack(rate: 0, amplitude: 2, frequency: 1.5)
        XCTAssertEqual(track.totalRotation, 0)
        XCTAssertNil(FrameSamplingPlan(track: track, duration: 13, stepDegrees: 4))
    }

    func testAdjacentSlotsDoNotOverlapWhenFast() throws {
        let track = wobblyTrack(rate: 90, amplitude: 0, frequency: 1, duration: 4)
        let plan = try XCTUnwrap(FrameSamplingPlan(track: track, duration: 5, stepDegrees: 4))
        for i in 0..<(plan.slots.count - 1) {
            XCTAssertLessThan(plan.slots[i].last!, plan.slots[i + 1].first!)
        }
    }

    func testTiltsAreRecorded() {
        var track = MotionTrack()
        track.append(time: 0, heading: 0)
        track.append(time: 0.1, heading: 1, downwardTilt: 20)
        track.append(time: 0.2, heading: 2, downwardTilt: 40)
        XCTAssertEqual(track.tilts, [20, 20, 40])
        XCTAssertEqual(track.duration, 0.2, accuracy: 1e-9)
    }
}
