import XCTest
@testable import MindmapCore

final class PixelSizeTests: XCTestCase {
    /// A photo on the map is 144 x 74 points, at 300 % on a Retina display 864 x 444 pixels.
    private func onMap(_ width: Double, _ height: Double) -> Int {
        PixelSize.longSide(width: width, height: height, covering: (864, 444), atLeast: 1152, atMost: 3200)
    }

    func testPhotosAreLargeEnoughForTheMap() {
        XCTAssertEqual(onMap(4032, 3024), 1152)
        XCTAssertEqual(onMap(3024, 4032), 1152)
        XCTAssertEqual(onMap(3000, 3000), 1152)
        // 9:16 upright needs more: 1152 would only be 648 pixels across
        XCTAssertEqual(onMap(2268, 4032), 1536)
        // A panorama needs its height
        XCTAssertEqual(onMap(8000, 2000), 1776)
    }

    func testEveryShapeCoversTheAreaOrIsAtItsLimit() {
        for (width, height) in [(4032.0, 3024.0), (3024, 4032), (2268, 4032), (1242, 2688), (8000, 2000), (900, 12000), (12000, 700), (1000, 1000)] {
            let long = Double(onMap(width, height)), scale = long / max(width, height)
            let covers = width * scale >= 863.5 && height * scale >= 443.5
            XCTAssertTrue(covers || long == min(3200, max(width, height)), "\(width) x \(height): \(long)")
        }
    }

    func testExportOfSmallMapsHasExactlyTwoPixelsPerPoint() {
        for (width, height) in [(640.0, 420.0), (2771, 4210), (5000, 5000)] {
            let size = PixelSize.export(width: width, height: height)
            XCTAssertEqual(size.width, Int(width * 2))
            XCTAssertEqual(size.height, Int(height * 2))
            XCTAssertFalse(size.isReduced)
        }
    }

    func testExportOfLargeMapsStaysBelowTheLimit() {
        // The sizes of invented maps with 300, 1000 and 5000 nodes, and the first one above the limit
        for (width, height) in [(3217.0, 10977.0), (3694, 34722), (5431, 156_612), (5000, 5001)] {
            let size = PixelSize.export(width: width, height: height)
            let pixels = Double(size.width) * Double(size.height)
            XCTAssertLessThanOrEqual(pixels, 100_000_000)
            XCTAssertGreaterThan(pixels, 99_000_000)
            XCTAssertEqual(Double(size.width) / Double(size.height), width / height, accuracy: width / height * 0.001)
            XCTAssertTrue(size.isReduced)
        }
        XCTAssertEqual(PixelSize.export(width: 10, height: 20, atMost: 50).width, 5)
        XCTAssertEqual(PixelSize.export(width: 0, height: 0).width, 1)
    }

    func testNeverLargerThanThePhotoOrTheLimit() {
        XCTAssertEqual(onMap(640, 480), 640)
        XCTAssertEqual(onMap(900, 20000), 3200)
        XCTAssertEqual(PixelSize.longSide(width: 4032, height: 3024, covering: (0, 0), atLeast: 3200, atMost: 3200), 3200)
        XCTAssertEqual(PixelSize.longSide(width: 0, height: 0, covering: (1, 1), atLeast: 10, atMost: 10), 1)
    }
}
