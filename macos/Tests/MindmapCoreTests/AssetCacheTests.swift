import Foundation
import XCTest
@testable import MindmapCore

final class AssetCacheTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("assets-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func cache(_ server: String = "https://eins.example", maxBytes: Int = 1000) -> AssetCache {
        AssetCache(directoryURL: directory, server: server, maxBytes: maxBytes)
    }

    private func load(_ cache: AssetCache, _ mapId: String, _ filename: String) -> Data? {
        let done = expectation(description: "geladen")
        var loaded: Data?
        cache.load(mapId: mapId, filename: filename) {
            loaded = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return loaded
    }

    func testKeepsFilesForTheNextStart() {
        let first = cache()
        XCTAssertNil(load(first, "map-a", "bild.png"))
        first.save(Data("bild".utf8), mapId: "map-a", filename: "bild.png")
        XCTAssertEqual(load(first, "map-a", "bild.png"), Data("bild".utf8))
        XCTAssertEqual(load(cache(), "map-a", "bild.png"), Data("bild".utf8))
        XCTAssertNil(load(first, "map-b", "bild.png"))
    }

    func testServersNeverShareFiles() {
        let one = cache("https://eins.example")
        one.save(Data("eins".utf8), mapId: "map-a", filename: "bild.png")
        one.waitUntilWritten()
        XCTAssertNil(load(cache("https://zwei.example"), "map-a", "bild.png"))
        XCTAssertNil(load(cache("https://eins.example:8443"), "map-a", "bild.png"))
        XCTAssertEqual(load(cache("https://eins.example/"), "map-a", "bild.png"), Data("eins".utf8))
    }

    func testNamesStayInTheFolderAndApart() {
        let assets = cache()
        let folder = assets.url(mapId: "map-a", filename: "x")!.deletingLastPathComponent().standardizedFileURL.path
        let names = ["../../fremd.png", "/etc/passwd", "..", ".", "a/b.png", "a~b", "a%2Fb.png", "Ä.png", "Bild.png", "bild.png"]
        var paths: Set<String> = []
        for name in names {
            guard let url = assets.url(mapId: "map-a", filename: name) else { continue }
            XCTAssertEqual(url.standardizedFileURL.deletingLastPathComponent().path, folder, name)
            // Most Macs do not tell capital letters from small ones.
            XCTAssertTrue(paths.insert(url.path.lowercased()).inserted, name)
        }
        XCTAssertEqual(paths.count, names.count)
        XCTAssertNil(assets.url(mapId: "map-a", filename: ""))
        XCTAssertNil(assets.url(mapId: "../map", filename: "bild.png"))
        XCTAssertNil(assets.url(mapId: "map-a", filename: String(repeating: "ü", count: 100)))
        XCTAssertNil(load(assets, "map-a", ""))
    }

    func testDropsWhatWasNotUsedForLongest() throws {
        let assets = cache()
        for (index, name) in ["alt", "gebraucht", "neu"].enumerated() {
            assets.save(Data(count: 200), mapId: "map-a", filename: name)
            assets.waitUntilWritten()
            let url = try XCTUnwrap(assets.url(mapId: "map-a", filename: name))
            let date = Date(timeIntervalSinceNow: Double(index - 10) * 3600)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        XCTAssertNotNil(load(assets, "map-a", "gebraucht"))

        let smaller = cache(maxBytes: 500)
        XCTAssertNil(load(smaller, "map-a", "alt"))
        XCTAssertNotNil(load(smaller, "map-a", "gebraucht"))
        XCTAssertNotNil(load(smaller, "map-a", "neu"))
    }

    func testStaysBelowTheLimitWhileRunning() throws {
        let assets = cache()
        for index in 0..<20 { assets.save(Data(count: 200), mapId: "map-a", filename: "bild-\(index)") }
        assets.save(Data(count: 251), mapId: "map-a", filename: "zu-gross")
        assets.waitUntilWritten()
        let folder = try XCTUnwrap(assets.url(mapId: "map-a", filename: "x")).deletingLastPathComponent()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        // Up to a quarter more until the next look
        XCTAssertLessThanOrEqual(names.count * 200, 1250)
        XCTAssertFalse(names.isEmpty)
        XCTAssertNil(load(assets, "map-a", "zu-gross"))
    }
}
