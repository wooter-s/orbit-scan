import XCTest
@testable import ScanCore

final class SharpnessTests: XCTestCase {
    func testFlatImageHasNoSharpness() {
        let pixels = [UInt8](repeating: 128, count: 16 * 16)
        XCTAssertEqual(Sharpness.laplacianVariance(pixels: pixels, width: 16, height: 16), 0)
    }

    func testCheckerboardIsSharperThanBlur() {
        let size = 16
        var sharp = [UInt8](repeating: 0, count: size * size)
        var soft = [UInt8](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                sharp[y * size + x] = (x + y) % 2 == 0 ? 255 : 0
                soft[y * size + x] = UInt8(x * 255 / (size - 1))
            }
        }
        let a = Sharpness.laplacianVariance(pixels: sharp, width: size, height: size)
        let b = Sharpness.laplacianVariance(pixels: soft, width: size, height: size)
        XCTAssertGreaterThan(a, b * 10)
    }

    func testTooSmallInput() {
        XCTAssertEqual(Sharpness.laplacianVariance(pixels: [1, 2, 3, 4], width: 2, height: 2), 0)
    }
}
