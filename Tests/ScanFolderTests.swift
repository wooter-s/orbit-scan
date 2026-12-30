import XCTest
@testable import ScanCore

final class ScanFolderTests: XCTestCase {
    func testLayout() {
        let folder = ScanFolder(root: URL(fileURLWithPath: "/tmp/Scans/scan-1"))
        XCTAssertEqual(folder.id, "scan-1")
        XCTAssertEqual(folder.imagesURL.lastPathComponent, "Images")
        XCTAssertEqual(folder.modelURL.lastPathComponent, "Model.usdz")
    }

    func testNames() {
        XCTAssertEqual(ScanFolder.makeID(date: Date(timeIntervalSince1970: 0)), "scan-19700101-000000")
        XCTAssertEqual(ScanFolder.frameFileName(index: 0), "frame_0001.jpg")
        XCTAssertEqual(ScanFolder.frameFileName(index: 41), "frame_0042.jpg")
    }

    func testInfoRoundTrip() throws {
        let info = ScanInfo(name: "杯子", createdAt: Date(timeIntervalSince1970: 100), mode: .importedVideo, imageCount: 80, hasModel: true)
        let data = try JSONEncoder().encode(info)
        XCTAssertEqual(try JSONDecoder().decode(ScanInfo.self, from: data), info)
        XCTAssertTrue(info.mode.usesVideo)
        XCTAssertFalse(CaptureMode.guided.usesVideo)
    }

    func testFormatting() {
        XCTAssertNil(ScanFormatting.remaining(nil))
        XCTAssertEqual(ScanFormatting.remaining(30), "不到 1 分钟")
        XCTAssertEqual(ScanFormatting.remaining(180), "约 3 分钟")
        XCTAssertEqual(ScanFormatting.remaining(3600), "约 1 小时")
        XCTAssertEqual(ScanFormatting.remaining(5400), "约 1 小时 30 分钟")
        XCTAssertEqual(ScanFormatting.percent(0.456), "45%")
        XCTAssertEqual(ScanFormatting.count(900), "900")
        XCTAssertEqual(ScanFormatting.count(48213), "4.8 万")
        XCTAssertEqual(ScanFormatting.count(2_500_000), "250 万")
    }
}
