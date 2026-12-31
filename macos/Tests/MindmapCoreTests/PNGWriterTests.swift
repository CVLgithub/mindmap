import CZlib
import Foundation
import XCTest
@testable import MindmapCore

final class PNGWriterTests: XCTestCase {
    /// Four bytes per pixel: areas, thin lines and noise, as in a map with photos.
    private func pixels(_ width: Int, _ height: Int, seed: UInt64) -> [UInt8] {
        var rng = SeededGenerator(seed: seed)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let at = (y * width + x) * 4
                if x % 37 == 5 || y % 41 == 7 { bytes[at] = 10; bytes[at + 1] = UInt8(x % 256); bytes[at + 2] = 200 }
                if x > width / 2 && y > height / 2 { for channel in 0..<3 { bytes[at + channel] = UInt8.random(in: 0...255, using: &rng) } }
                // Has to be ignored
                bytes[at + 3] = UInt8(y % 256)
            }
        }
        return bytes
    }

    private func write(_ bytes: [UInt8], _ width: Int, _ height: Int, rowsAtOnce: Int) throws -> [UInt8] {
        var file: [UInt8] = []
        let writer = try PNGWriter(width: width, height: height, pixelsPerPoint: 2) { file.append(contentsOf: $0) }
        try bytes.withUnsafeBytes { buffer in
            for first in stride(from: 0, to: height, by: rowsAtOnce) {
                try writer.append(buffer.baseAddress! + first * width * 4, bytesPerRow: width * 4, rows: min(rowsAtOnce, height - first))
            }
        }
        try writer.finish()
        return file
    }

    private func number(_ bytes: [UInt8], _ at: Int) -> Int {
        bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
    }

    /// Checks every chunk on the way.
    private func chunks(_ file: [UInt8]) -> [(name: String, data: [UInt8])] {
        XCTAssertEqual(Array(file[0..<8]), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var found: [(String, [UInt8])] = []
        var at = 8
        while at < file.count {
            let count = number(file, at)
            let named = Array(file[at + 4..<at + 8 + count])
            XCTAssertEqual(number(file, at + 8 + count), Int(crc32(0, named, UInt32(named.count))))
            found.append((String(decoding: named[0..<4], as: UTF8.self), Array(named[4...])))
            at += 12 + count
        }
        XCTAssertEqual(at, file.count)
        return found
    }

    /// Reads the picture back as the standard describes it, without the code of the writer.
    private func decode(_ file: [UInt8], _ width: Int, _ height: Int) -> [UInt8] {
        let packed = chunks(file).filter { $0.name == "IDAT" }.flatMap { $0.data }
        let stride = width * 3 + 1
        var raw = [UInt8](repeating: 0, count: stride * height + 1)
        var size = uLongf(raw.count)
        XCTAssertEqual(uncompress(&raw, &size, packed, uLong(packed.count)), Z_OK)
        XCTAssertEqual(Int(size), stride * height)
        for y in 0..<height {
            let filter = raw[y * stride]
            XCTAssertTrue(filter == 1 || filter == 2, "filter \(filter)")
            for x in 0..<width * 3 {
                let at = y * stride + 1 + x
                let before: UInt8 = filter == 1 ? (x >= 3 ? raw[at - 3] : 0) : (y > 0 ? raw[at - stride] : 0)
                raw[at] = raw[at] &+ before
            }
        }
        return (0..<height).flatMap { raw[$0 * stride + 1..<($0 + 1) * stride] }
    }

    func testEveryPixelSurvivesHoweverManyRowsComeAtOnce() throws {
        // The noise of the last one fills the buffer several times
        for (width, height, rows) in [(1, 1, 1), (2, 3, 1), (300, 200, 64), (300, 200, 200), (900, 700, 33)] {
            let bytes = pixels(width, height, seed: UInt64(width * rows))
            let expected = (0..<width * height).flatMap { bytes[$0 * 4..<$0 * 4 + 3] }
            let file = try write(bytes, width, height, rowsAtOnce: rows)
            XCTAssertTrue(decode(file, width, height) == expected, "\(width) x \(height), \(rows) rows at once")
        }
    }

    func testHeaderSaysHowToShowThePicture() throws {
        let found = chunks(try write(pixels(300, 200, seed: 1), 300, 200, rowsAtOnce: 50))
        XCTAssertEqual(found.map { $0.name }, ["IHDR", "sRGB", "gAMA", "pHYs", "IDAT", "IEND"])
        XCTAssertEqual(found[0].data, [0, 0, 1, 44, 0, 0, 0, 200, 8, 2, 0, 0, 0])
        XCTAssertEqual(found[1].data, [0])
        // 144 dpi are 5669 pixels per meter
        XCTAssertEqual(number(found[3].data, 0), 5669)
        XCTAssertEqual(number(found[3].data, 4), 5669)
        XCTAssertEqual(found[3].data[8], 1)
    }

    func testWrongNumberOfRowsIsRefused() throws {
        let bytes = pixels(10, 10, seed: 2)
        let writer = try PNGWriter(width: 10, height: 9, pixelsPerPoint: 1) { _ in }
        XCTAssertThrowsError(try writer.append(bytes, bytesPerRow: 40, rows: 10))
        try writer.append(bytes, bytesPerRow: 40, rows: 8)
        XCTAssertThrowsError(try writer.finish())
        try writer.append(bytes, bytesPerRow: 40, rows: 1)
        try writer.finish()
    }

    func testFullDiskLeavesNothingBehind() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("karte.png"), bytes = pixels(900, 700, seed: 3)

        // The system refuses to make a file longer than this
        var before = rlimit()
        #if os(Linux)
        let kind = __rlimit_resource_t(RLIMIT_FSIZE.rawValue)
        #else
        let kind = RLIMIT_FSIZE
        #endif
        let handler = signal(SIGXFSZ, SIG_IGN)
        XCTAssertEqual(getrlimit(kind, &before), 0)
        var small = before
        small.rlim_cur = 300_000
        XCTAssertEqual(setrlimit(kind, &small), 0)
        let result = Result {
            try LocalStorage.create(file) { write in
                let writer = try PNGWriter(width: 900, height: 700, pixelsPerPoint: 2, output: write)
                try writer.append(bytes, bytesPerRow: 3600, rows: 700)
                try writer.finish()
            }
        }
        XCTAssertEqual(setrlimit(kind, &before), 0)
        signal(SIGXFSZ, handler)
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual(($0 as NSError).code, Int(EFBIG)) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])

        try LocalStorage.create(file) { write in try [1, 2, 3].withUnsafeBytes { try write(UnsafeRawBufferPointer(rebasing: $0[0..<1])) } }
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
        XCTAssertThrowsError(try LocalStorage.create(file) { _ in }, "never writes over a file")
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }
}
