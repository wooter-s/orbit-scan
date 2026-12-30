import XCTest
@testable import ScanCore

final class ForwardRotationTests: XCTestCase {
    func testDeadbandThenMonotonic() {
        var forward = ForwardRotation(deadband: 3)
        XCTAssertEqual(forward.add(0), 0)
        XCTAssertEqual(forward.add(2), 0)
        XCTAssertEqual(forward.add(-1), 0)
        XCTAssertEqual(forward.add(10), 10)
        XCTAssertEqual(forward.add(6), 10)
        XCTAssertEqual(forward.add(15), 15)
    }

    func testNegativeDirection() {
        let series = ForwardRotation.series([0, -5, -3, -20])
        XCTAssertEqual(series, [0, 5, 5, 20])
    }

    func testCoverageLapsIgnoreShake() {
        var coverage = OrbitCoverage()
        for i in 0...(12 * 60) {
            let t = Double(i) / 60
            coverage.add(yawDegrees: 30 * t + 5 * sin(2 * .pi * 2 * t), time: t)
        }
        XCTAssertEqual(coverage.completedLaps, 1)
        XCTAssertEqual(coverage.totalTurned, 360, accuracy: 5)
    }
}

final class FrameSelectionTests: XCTestCase {
    func testEvenlySpaced() {
        XCTAssertEqual(FrameSelection.evenlySpacedIndices(count: 5, limit: 10), [0, 1, 2, 3, 4])
        XCTAssertEqual(FrameSelection.evenlySpacedIndices(count: 10, limit: 4), [0, 3, 6, 9])
        XCTAssertEqual(FrameSelection.evenlySpacedIndices(count: 300, limit: 200).count, 200)
        XCTAssertEqual(FrameSelection.evenlySpacedIndices(count: 300, limit: 200).last, 299)
        XCTAssertEqual(FrameSelection.evenlySpacedIndices(count: 0, limit: 4), [])
    }

    func testBlurryOutliers() {
        var scores = [Double](repeating: 100, count: 30)
        scores[5] = 20
        scores[12] = 35
        scores[20] = 60
        XCTAssertEqual(FrameSelection.blurryOutliers(scores: scores), [5, 12])
    }

    func testBlurryOutliersKeepsMinimum() {
        var scores = [Double](repeating: 100, count: 22)
        scores[3] = 10
        scores[8] = 5
        scores[15] = 20
        // 22 张最多剔除 2 张，优先剔除最糊的。
        XCTAssertEqual(FrameSelection.blurryOutliers(scores: scores, minimumKept: 20), [3, 8])
        XCTAssertEqual(FrameSelection.blurryOutliers(scores: Array(scores.prefix(20)), minimumKept: 20), [])
    }
}

final class ElevationTests: XCTestCase {
    func testTilt() {
        XCTAssertEqual(CameraTilt.downwardDegrees(gravity: (0, -1, 0)), 0, accuracy: 1e-9)
        XCTAssertEqual(CameraTilt.downwardDegrees(gravity: (0, 0, -1)), 90, accuracy: 1e-9)
        XCTAssertEqual(CameraTilt.downwardDegrees(gravity: (0, -0.5, -0.5)), 45, accuracy: 1e-9)
    }

    func testBands() {
        XCTAssertEqual(ElevationBand(downwardTilt: -10), .low)
        XCTAssertEqual(ElevationBand(downwardTilt: 20), .level)
        XCTAssertEqual(ElevationBand(downwardTilt: 50), .high)
    }

    func testLayeredCoverage() {
        var layered = LayeredCoverage()
        for (i, yaw) in stride(from: 0.0, through: 350.0, by: 10.0).enumerated() {
            layered.add(yawDegrees: yaw, time: Double(i), downwardTilt: 20)
        }
        XCTAssertEqual(layered.fraction(of: .level), 1, accuracy: 1e-9)
        XCTAssertEqual(layered.fraction(of: .high), 0)
        XCTAssertEqual(layered.missingBands, [.high, .low])
    }
}

final class CaptureReportTests: XCTestCase {
    func testGoodCapture() {
        var track = MotionTrack()
        for i in 0...(44 * 60) {
            let t = Double(i) / 60
            // 前 22 秒平视绕一圈多，后 22 秒俯拍再绕一圈多，17°/秒。
            track.append(time: t, heading: 17 * t, downwardTilt: t < 22 ? 20 : 45)
        }
        let report = CaptureReport(frameCount: 150, blurryRemoved: 5, videoDuration: 44, track: track, isHot: false)
        XCTAssertFalse(report.hasProblems, "\(report.items)")
    }

    func testPoorCapture() {
        var track = MotionTrack()
        for i in 0...(8 * 60) {
            let t = Double(i) / 60
            track.append(time: t, heading: 30 * t, downwardTilt: 20)
        }
        let report = CaptureReport(frameCount: 30, blurryRemoved: 20, videoDuration: 8, track: track, isHot: true)
        let problems = report.items.filter { $0.problem != nil }.map(\.title)
        XCTAssertEqual(Set(problems), ["可用照片", "模糊画面", "视频时长", "绕过的角度", "平均转速", "拍摄高度", "手机温度"])
    }

    func testImportedVideoHasNoMotionItems() {
        let report = CaptureReport(frameCount: 80, blurryRemoved: 0, videoDuration: 30, track: nil, isHot: false)
        XCTAssertEqual(report.items.map(\.title), ["可用照片", "模糊画面", "视频时长"])
        XCTAssertEqual(ScanFormatting.duration(65), "1 分 05 秒")
        XCTAssertEqual(ScanFormatting.duration(42), "42 秒")
    }
}
