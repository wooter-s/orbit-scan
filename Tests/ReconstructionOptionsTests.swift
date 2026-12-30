import XCTest
@testable import ScanCore

final class ReconstructionOptionsTests: XCTestCase {
    func testAttemptsDifferAndRunOut() {
        for isVideo in [true, false] {
            let attempts = (0..<3).compactMap { ReconstructionOptions.attempt($0, isVideo: isVideo) }
            XCTAssertEqual(attempts.count, 3)
            XCTAssertEqual(Set(attempts.map(\.summary)).count, 3)
            XCTAssertNil(ReconstructionOptions.attempt(3, isVideo: isVideo))
            XCTAssertEqual(ReconstructionOptions.attemptCount(isVideo: isVideo), 3)
        }
    }

    func testDefaults() {
        let video = ReconstructionOptions.attempt(0, isVideo: true)!
        XCTAssertTrue(video.sequential && video.highFeatureSensitivity && video.objectMasking)
        let photos = ReconstructionOptions.attempt(0, isVideo: false)!
        XCTAssertFalse(photos.sequential || photos.highFeatureSensitivity)
        XCTAssertTrue(photos.objectMasking)
    }
}
