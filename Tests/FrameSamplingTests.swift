import XCTest
@testable import ScanCore

final class FrameSamplingTests: XCTestCase {
    func testSlotsAreEvenAndAscending() {
        let plan = FrameSamplingPlan(duration: 10, targetCount: 5, candidatesPerSlot: 3)
        XCTAssertEqual(plan.frameCount, 5)
        XCTAssertEqual(plan.slots[0][0], 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(plan.slots[0][1], 1.0, accuracy: 1e-9)
        let flat = plan.slots.flatMap { $0 }
        XCTAssertEqual(flat, flat.sorted())
        XCTAssertTrue(flat.allSatisfy { $0 >= 0 && $0 <= 9.95 })
    }

    func testShortVideoIsLimitedByMinimumSpacing() {
        let plan = FrameSamplingPlan(duration: 1, targetCount: 100)
        XCTAssertEqual(plan.frameCount, 6)
    }

    func testEmptyInputs() {
        XCTAssertEqual(FrameSamplingPlan(duration: 0, targetCount: 10).frameCount, 0)
        XCTAssertEqual(FrameSamplingPlan(duration: 5, targetCount: 0).frameCount, 0)
    }

    func testRecommendedFrameCount() {
        XCTAssertEqual(FrameSamplingPlan.recommendedFrameCount(orbitDegrees: 360), 103)
        XCTAssertEqual(FrameSamplingPlan.recommendedFrameCount(orbitDegrees: 360, laps: 2), 200)
        XCTAssertEqual(FrameSamplingPlan.recommendedFrameCount(orbitDegrees: 30), 40)
    }

    func testBestCandidate() {
        XCTAssertEqual(bestCandidateIndex(scores: [1, 5, 3]), 1)
        XCTAssertEqual(bestCandidateIndex(scores: [2, 2, 2]), 1)
        XCTAssertNil(bestCandidateIndex(scores: []))
    }
}
