import Foundation
import XCTest
@testable import MindmapCore

private func rename(_ document: MindmapDocument, _ value: String) -> MindmapDocument {
    MindmapOperations.renameNode(in: document, nodeId: document.rootId, text: value)
}

private func text(_ document: MindmapDocument) -> String { document.nodes[document.rootId]?.text ?? "" }

/// Drafts are written in the background. Nothing may get lost or come back because of that.
final class DraftQueueTests: XCTestCase {
    private var directory: URL!
    private var cache: DraftCache!
    private let base = MindmapOperations.createMindmap(id: "m", title: "Start")
    /// What really went to the disk, in this order.
    private var written: [String] = []
    private let disk = DispatchSemaphore(value: 0)
    private let started = DispatchSemaphore(value: 0)
    private var isFull = false

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("queue-\(UUID().uuidString)")
        cache = DraftCache(directoryURL: directory, server: "https://mindmap.example")
        written = []
        isFull = false
    }

    override func tearDownWithError() throws {
        cache.waitUntilWritten()
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private func draft(_ value: String, id: String = "m", stamp: String? = nil) -> PendingDraft {
        var map = rename(base, value)
        map.id = id
        return PendingDraft(map: map, expectedRevision: 1, stamp: stamp ?? value)
    }

    /// Every write stops until `disk` is signalled.
    private func makeDiskSlow() {
        cache.writeFile = { data, target in
            self.started.signal()
            self.disk.wait()
            if self.isFull { throw NSError(domain: NSPOSIXErrorDomain, code: 28) }
            self.written.append(text(try JSONDecoder().decode(PendingDraft.self, from: data).map))
            return try LocalStorage.writeAtomically(data, to: target)
        }
    }

    private func onDisk(_ id: String = "m") -> String? {
        // A new cache, as after a restart.
        DraftCache(directoryURL: directory, server: "https://mindmap.example").load(mapId: id).map { text($0.map) }
    }

    // MARK: - Order

    func testOnlyTheNewestWaitingVersionIsWritten() {
        makeDiskSlow()
        var results: [String: Bool] = [:]
        cache.saveLater(draft("A")) { results["A"] = $0 }
        started.wait() // A is being written
        for value in ["B", "C", "D"] { cache.saveLater(draft(value)) { results[value] = $0 } }
        cache.saveLater(draft("Andere", id: "n")) { results["n"] = $0 }
        XCTAssertEqual(results, [:])
        for _ in 0..<3 { disk.signal() }
        cache.waitUntilWritten()
        XCTAssertEqual(written, ["A", "D", "Andere"])
        XCTAssertEqual(results, ["A": true, "D": true, "n": true])
        XCTAssertEqual([onDisk(), onDisk("n")], ["D", "Andere"])
    }

    func testResultsArriveOnTheMainQueueWithoutWaiting() {
        let done = expectation(description: "written")
        cache.saveLater(draft("A")) { isWritten in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(isWritten)
            done.fulfill()
        }
        waitForExpectations(timeout: 5)
        XCTAssertEqual(onDisk(), "A")
    }

    /// The server confirms A while B is already waiting.
    func testConfirmingAnOldVersionKeepsTheNewerOne() {
        makeDiskSlow()
        cache.saveLater(draft("A")) { _ in }
        started.wait()
        cache.saveLater(draft("B")) { _ in }
        cache.clear(mapId: "m", ifStamp: "A")
        for _ in 0..<2 { disk.signal() }
        cache.waitUntilWritten()
        XCTAssertEqual(onDisk(), "B")
    }

    func testNothingComesBackAfterClearing() {
        makeDiskSlow()
        for clear in [{ self.cache.clear(mapId: "m") }, { self.cache.clear(mapId: "m", ifStamp: "B") }] {
            cache.saveLater(draft("A")) { _ in }
            started.wait()
            cache.saveLater(draft("B")) { _ in XCTFail("was cleared") }
            clear() // A is still being written, B has not even started
            disk.signal()
            cache.waitUntilWritten()
            XCTAssertNil(onDisk())
        }
        XCTAssertEqual(written, ["A", "A"])
    }

    func testAChangeAfterClearingIsKept() {
        makeDiskSlow()
        cache.saveLater(draft("A")) { _ in }
        started.wait()
        cache.saveLater(draft("B")) { _ in }
        cache.clear(mapId: "m", ifStamp: "B")
        cache.saveLater(draft("C")) { _ in }
        for _ in 0..<2 { disk.signal() }
        cache.waitUntilWritten()
        XCTAssertEqual(written, ["A", "C"])
        XCTAssertEqual(onDisk(), "C")
    }

    func testAFailedWriteLeavesNoOlderVersionBehindAfterClearing() {
        XCTAssertTrue(cache.save(draft("A")))
        makeDiskSlow()
        isFull = true
        var results: [Bool] = []
        cache.saveLater(draft("B")) { results.append($0) }
        disk.signal()
        cache.waitUntilWritten()
        XCTAssertEqual(results, [false])
        XCTAssertEqual(onDisk(), "A") // better than nothing, as long as the server has neither
        cache.clear(mapId: "m", ifStamp: "B") // now it has B
        XCTAssertNil(onDisk())
    }

    func testClearingKeepsWhatSomebodyElseWrote() {
        cache.saveLater(draft("A")) { _ in }
        cache.waitUntilWritten()
        let other = DraftCache(directoryURL: directory, server: "https://mindmap.example")
        XCTAssertTrue(other.save(draft("Anderer")))
        cache.clear(mapId: "m", ifStamp: "A")
        XCTAssertEqual(onDisk(), "Anderer")
        XCTAssertEqual(cache.mapIds(), ["m"])
    }

    private func times(_ path: String) -> [timespec] {
        var info = stat()
        XCTAssertEqual(stat(path, &info), 0)
        #if os(Linux)
        return [info.st_atim, info.st_mtim]
        #else
        return [info.st_atimespec, info.st_mtimespec]
        #endif
    }

    /// Changes the content in place, so that it is still the same file.
    private func overwrite(_ path: String, with data: Data) throws {
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        handle.truncateFile(atOffset: 0)
        handle.write(data)
        handle.closeFile()
    }

    /// The content is unreadable here, so only a cache that does not read it removes the file.
    func testOwnFileIsRemovedWithoutReadingIt() throws {
        XCTAssertTrue(cache.save(draft("A")))
        let path = try XCTUnwrap(cache.draftURL(for: "m")?.path)
        let size = try Data(contentsOf: URL(fileURLWithPath: path)).count
        let before = times(path)
        try overwrite(path, with: Data(repeating: 0x20, count: size))
        XCTAssertEqual(utimensat(AT_FDCWD, path, before, 0), 0)
        cache.clear(mapId: "m", ifStamp: "A")
        cache.waitUntilWritten()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    /// Size, date and file number each decide on their own that the stamp has to be read.
    func testAnyDoubtAboutTheFileReadsTheStamp() throws {
        let path = try XCTUnwrap(cache.draftURL(for: "m")?.path)
        let foreign = try draft("B").json() // as long as A

        // Same file and size, other date
        XCTAssertTrue(cache.save(draft("A")))
        let size = try Data(contentsOf: URL(fileURLWithPath: path)).count
        XCTAssertEqual(foreign.count, size)
        try overwrite(path, with: foreign)
        var dates = times(path)
        dates[1].tv_sec += 1
        XCTAssertEqual(utimensat(AT_FDCWD, path, dates, 0), 0)
        cache.clear(mapId: "m", ifStamp: "A")
        cache.waitUntilWritten()
        XCTAssertEqual(onDisk(), "B")

        // Same file and date, other size
        XCTAssertTrue(cache.save(draft("A")))
        dates = times(path)
        try overwrite(path, with: foreign + Data(" ".utf8))
        XCTAssertEqual(utimensat(AT_FDCWD, path, dates, 0), 0)
        cache.clear(mapId: "m", ifStamp: "A")
        cache.waitUntilWritten()
        XCTAssertEqual(onDisk(), "B")

        // Same size and date, other file
        XCTAssertTrue(cache.save(draft("A")))
        dates = times(path)
        let next = path + ".next"
        try foreign.write(to: URL(fileURLWithPath: next))
        XCTAssertEqual(utimensat(AT_FDCWD, next, dates, 0), 0)
        XCTAssertEqual(rename(next, path), 0)
        cache.clear(mapId: "m", ifStamp: "A")
        cache.waitUntilWritten()
        XCTAssertEqual(onDisk(), "B")
    }

    /// Somebody else's draft that was read and sent goes the old way, and so does ours after a touched date.
    func testReadStampStillDecidesWithoutAnOwnFile() throws {
        let other = DraftCache(directoryURL: directory, server: "https://mindmap.example")
        XCTAssertTrue(other.save(draft("B")))
        XCTAssertEqual(cache.load(mapId: "m").map { text($0.map) }, "B")
        cache.clear(mapId: "m", ifStamp: "B")
        XCTAssertNil(onDisk())

        XCTAssertTrue(cache.save(draft("A")))
        let path = try XCTUnwrap(cache.draftURL(for: "m")?.path)
        var dates = times(path)
        dates[1].tv_sec += 1
        XCTAssertEqual(utimensat(AT_FDCWD, path, dates, 0), 0)
        cache.clear(mapId: "m", ifStamp: "A")
        XCTAssertNil(onDisk())
    }

    /// Old versions wrote indented JSON without a stamp.
    func testDraftsOfOldVersionsAreReadAndClearedOnceTheyArrived() throws {
        let map = rename(base, "Alt")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let json = String(data: try encoder.encode(map), encoding: .utf8) ?? ""
        let old = "{\n  \"map\" : \(json),\n  \"expectedRevision\" : 1,\n  \"savedAt\" : \"2026-12-01T10:00:00.000Z\",\n  \"isNewMap\" : false\n}"
        let file = try XCTUnwrap(cache.draftURL(for: "m"))
        try FileManager.default.createDirectory(at: cache.directoryURL, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: file)

        let server = FakeServer()
        _ = server.add(base)
        let saver = MapSaver(transport: server, store: cache, clock: TestClock())
        saver.resume()
        XCTAssertEqual(server.rootText(), "Alt")
        XCTAssertNil(onDisk())
    }

    /// The first draft for a server may never be written, because the server was faster.
    func testSentFingerprintsNeedNoDraft() {
        cache.saveSent(mapId: "m", fingerprints: ["a"])
        XCTAssertEqual(cache.loadSent(mapId: "m"), ["a"])
    }

    func testSentFingerprintsStayInOrderWithTheDraft() {
        makeDiskSlow()
        cache.saveLater(draft("A")) { _ in }
        started.wait()
        cache.saveSent(mapId: "m", fingerprints: ["a"])
        cache.clear(mapId: "m", ifStamp: "A")
        cache.saveSent(mapId: "m", fingerprints: ["b"])
        disk.signal()
        cache.waitUntilWritten()
        XCTAssertEqual(cache.loadSent(mapId: "m"), ["b"])
    }

    // MARK: - Together with the saver

    private func startSaver(_ server: FakeServer) -> (MapSaver, TestClock) {
        let clock = TestClock()
        let saver = MapSaver(transport: server, store: cache, clock: clock)
        saver.track(base)
        return (saver, clock)
    }

    /// The server is faster than the disk, and a newer change is made in between.
    func testAServerFasterThanTheDiskNeverCostsAChange() {
        let server = FakeServer()
        _ = server.add(base)
        let (saver, clock) = startSaver(server)
        makeDiskSlow()
        server.holds = true
        saver.change(rename(base, "A"))
        started.wait()
        clock.advance(0.5)
        saver.change(rename(base, "A+B"))
        server.isOffline = true
        server.release() // confirms A, the attempt with A+B fails
        XCTAssertTrue(saver.hasUnsecured)
        for _ in 0..<5 { disk.signal() }
        saver.waitUntilStored()
        XCTAssertFalse(saver.hasUnsecured)
        XCTAssertEqual(onDisk(), "A+B")
        XCTAssertEqual(cache.load(mapId: "m")?.expectedRevision, base.revision + 1)
        XCTAssertEqual(server.rootText(), "A")
        while disk.wait(timeout: .now()) == .success {}
    }

    func testNothingIsLeftOnceEverythingArrived() {
        let server = FakeServer()
        _ = server.add(base)
        let (saver, clock) = startSaver(server)
        makeDiskSlow()
        saver.change(rename(base, "A"))
        started.wait()
        saver.change(rename(base, "B"))
        clock.advance(0.5) // B arrives while A is still being written
        XCTAssertEqual(saver.state(mapId: "m").status, .saved)
        XCTAssertFalse(saver.hasUnsecured)
        disk.signal()
        saver.waitUntilStored()
        XCTAssertEqual(written, ["A"])
        XCTAssertNil(onDisk())
        XCTAssertEqual(cache.loadSent(mapId: "m"), [])
    }

    /// S5-01: the status follows the disk, although the disk answers later.
    func testNotSecuredAppearsAndDisappearsLater() {
        let server = FakeServer()
        _ = server.add(base)
        server.isOffline = true
        let (saver, clock) = startSaver(server)
        var statuses: [MapSaveStatus] = []
        saver.onChange = { state, _ in statuses.append(state.status) }
        makeDiskSlow()
        isFull = true
        saver.change(rename(base, "A"))
        clock.advance(0.5)
        XCTAssertEqual(statuses.last, .offline)
        disk.signal()
        saver.waitUntilStored()
        XCTAssertEqual(statuses.last, .unsecured)
        XCTAssertTrue(saver.hasUnsecured)

        clock.advance(2) // the next attempt also tries the disk again
        XCTAssertEqual(statuses.last, .unsecured)
        started.wait()
        started.wait()
        isFull = false
        disk.signal()
        saver.waitUntilStored()
        XCTAssertEqual(statuses.last, .offline)
        XCTAssertFalse(saver.hasUnsecured)
        XCTAssertEqual(onDisk(), "A")
    }

    func testClosingWaitsForTheDisk() {
        let server = FakeServer()
        _ = server.add(base)
        server.isOffline = true
        let (saver, _) = startSaver(server)
        saver.change(rename(base, "A"))
        saver.close()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.draftURL(for: "m")?.path ?? ""))
    }

    /// The same server again while the session that was left still gets its answer.
    func testALeftSessionNeverRemovesTheDraftOfItsSuccessor() {
        let server = FakeServer()
        _ = server.add(base)
        server.holds = true
        let (first, _) = startSaver(server)
        first.change(rename(base, "A"))
        first.close()
        cache = DraftCache(directoryURL: directory, server: "https://mindmap.example")
        let second = MapSaver(transport: server, store: cache, clock: TestClock())
        XCTAssertEqual(second.unsent(mapId: "m").map(text), "A")
        second.change(rename(base, "A+B"))
        server.release()
        second.waitUntilStored()
        XCTAssertEqual(onDisk(), "A+B")
    }
}

final class MapFingerprintTests: XCTestCase {
    /// Has a value in every field.
    private let document: MindmapDocument = {
        var map = MindmapOperations.createMindmap(id: "m", title: "Mechanik", now: "2026-12-01T10:00:00.000Z")
        map = MindmapOperations.addChild(in: map, parentId: map.rootId, text: "Kraft").map { result in
            var next = result.document
            var node = next.nodes[result.newNodeId]!
            node.color = .teal
            node.side = .left
            node.task = NodeTask(checked: false)
            node.manualPosition = true
            node.note = "Notiz"
            node.attachments = [NodeAttachment(
                id: "att", type: .image, filename: "a.png", mimeType: "image/png",
                width: 10, height: 20, alt: "Bild", createdAt: "2026-12-01T10:00:00.000Z"
            )]
            node.paperlessLinks = [PaperlessLink(documentId: 7, title: "Beleg", correspondent: "Firma", documentType: "Rechnung")]
            next.nodes["kind"] = node
            next.nodes[result.newNodeId] = nil
            next.nodes["kind"]?.id = "kind"
            next.nodes[next.rootId]?.childIds = ["kind"]
            next.crossLinks = [CrossLink(id: "l", fromId: next.rootId, toId: "kind", label: "führt zu", color: .red)]
            return next
        }!
        return map
    }()

    private func change(_ body: (inout MindmapDocument) -> Void) -> MindmapDocument {
        var copy = document
        body(&copy)
        return copy
    }

    private func fields(_ value: Any) -> Set<String> { Set(Mirror(reflecting: value).children.compactMap { $0.label }) }

    /// Every stored field, except the two the server sets. A new field in the model fails here until it is
    /// in the fingerprint and in this list.
    func testEveryFieldCounts() throws {
        func onNode(_ body: @escaping (inout MindmapNode) -> Void) -> MindmapDocument {
            change { if var node = $0.nodes["kind"] { body(&node); $0.nodes["kind"] = node } }
        }
        func onImage(_ body: @escaping (inout NodeAttachment) -> Void) -> MindmapDocument {
            onNode { body(&$0.attachments[0]) }
        }
        func onDocument(_ body: @escaping (inout PaperlessLink) -> Void) -> MindmapDocument {
            onNode { body(&$0.paperlessLinks[0]) }
        }
        let maps: [String: [MindmapDocument]] = [
            "formatVersion": [change { $0.formatVersion = 2 }],
            "id": [change { $0.id = "n" }],
            "title": [change { $0.title = "Mechanik2" }],
            "createdAt": [change { $0.createdAt = "x" }],
            "rootId": [change { $0.rootId = "kind" }],
            "layout": [
                change { $0.layout.direction = .right },
                change { $0.layout.horizontalGap = 1 },
                change { $0.layout.verticalGap = 1 }
            ],
            "nodes": [
                change { $0.nodes["kind"] = nil },
                change { $0.nodes["neu"] = $0.nodes["kind"]; $0.nodes["kind"] = nil }
            ],
            "crossLinks": [change { $0.crossLinks = [] }]
        ]
        let nodes: [String: [MindmapDocument]] = [
            "id": [onNode { $0.id = "x" }],
            "parentId": [onNode { $0.parentId = nil }, onNode { $0.parentId = "x" }],
            "childIds": [onNode { $0.childIds = ["x"] }, onNode { $0.childIds = ["x", "y"] }, onNode { $0.childIds = ["y", "x"] }],
            "text": [onNode { $0.text = "Kräfte" }, onNode { $0.text = "" }],
            "color": [onNode { $0.color = nil }, onNode { $0.color = .blue }],
            "collapsed": [onNode { $0.collapsed = true }],
            "side": [onNode { $0.side = nil }, onNode { $0.side = .right }],
            "task": [onNode { $0.task = nil }, onNode { $0.task = NodeTask(checked: true) }],
            "position": [onNode { $0.position.x += 1 }, onNode { $0.position.y += 1 }, onNode { $0.position.x += 1e-9 }],
            "manualPosition": [onNode { $0.manualPosition = nil }],
            "size": [onNode { $0.size.width += 1 }, onNode { $0.size.height += 1 }],
            "attachments": [onNode { $0.attachments = [] }, onNode { $0.attachments += $0.attachments }],
            "paperlessLinks": [onNode { $0.paperlessLinks = [] }, onNode { $0.paperlessLinks += $0.paperlessLinks }],
            "note": [onNode { $0.note = nil }, onNode { $0.note = "" }, onNode { $0.note = "Notizen" }],
            "createdAt": [onNode { $0.createdAt = "x" }],
            "updatedAt": [onNode { $0.updatedAt = "x" }]
        ]
        let images: [String: [MindmapDocument]] = [
            "id": [onImage { $0.id = "x" }],
            "type": [onImage { $0.type = .sketch }],
            "filename": [onImage { $0.filename = "b.png" }],
            "mimeType": [onImage { $0.mimeType = "image/gif" }],
            "width": [onImage { $0.width = nil }, onImage { $0.width = 11 }],
            "height": [onImage { $0.height = nil }, onImage { $0.height = 21 }],
            "alt": [onImage { $0.alt = nil }, onImage { $0.alt = "x" }],
            "createdAt": [onImage { $0.createdAt = "x" }]
        ]
        let papers: [String: [MindmapDocument]] = [
            "documentId": [onDocument { $0.documentId = 8 }],
            "title": [onDocument { $0.title = "x" }],
            "correspondent": [onDocument { $0.correspondent = nil }, onDocument { $0.correspondent = "x" }],
            "documentType": [onDocument { $0.documentType = nil }, onDocument { $0.documentType = "x" }]
        ]
        let links: [String: [MindmapDocument]] = [
            "id": [change { $0.crossLinks[0].id = "x" }],
            "fromId": [change { $0.crossLinks[0].fromId = "x" }],
            "toId": [change { $0.crossLinks[0].toId = "x" }],
            "label": [change { $0.crossLinks[0].label = "" }],
            "color": [change { $0.crossLinks[0].color = nil }, change { $0.crossLinks[0].color = .blue }]
        ]

        let node = try XCTUnwrap(document.nodes["kind"])
        XCTAssertEqual(fields(document).subtracting(["revision", "updatedAt"]), Set(maps.keys))
        XCTAssertEqual(fields(node), Set(nodes.keys))
        XCTAssertEqual(fields(node.attachments[0]), Set(images.keys))
        XCTAssertEqual(fields(node.paperlessLinks[0]), Set(papers.keys))
        XCTAssertEqual(fields(document.crossLinks[0]), Set(links.keys))
        XCTAssertEqual(fields(document.layout), ["direction", "horizontalGap", "verticalGap"])
        XCTAssertEqual(fields(node.position), ["x", "y"])
        XCTAssertEqual(fields(node.size), ["width", "height"])
        XCTAssertEqual(fields(NodeTask()), ["checked"])

        var seen = [MapFingerprint.of(document): "unverändert"]
        for (kind, group) in [("map", maps), ("node", nodes), ("image", images), ("paper", papers), ("link", links)] {
            for (field, variants) in group {
                for variant in variants {
                    let fingerprint = MapFingerprint.of(variant)
                    XCTAssertNil(seen[fingerprint], "\(kind).\(field) = \(seen[fingerprint] ?? "")")
                    seen[fingerprint] = "\(kind).\(field)"
                }
            }
        }
    }

    func testWhatIsStoredAlikeCountsAsEqual() throws {
        let original = MapFingerprint.of(document)
        XCTAssertEqual(MapFingerprint.of(change { $0.revision = 9; $0.updatedAt = "x" }), original)
        XCTAssertEqual(
            MapFingerprint.of(change { $0.nodes["kind"]?.manualPosition = false }),
            MapFingerprint.of(change { $0.nodes["kind"]?.manualPosition = nil })
        )
        XCTAssertEqual(
            MapFingerprint.of(change { $0.nodes["kind"]?.position = CanvasPoint(x: -0.0, y: -0.0) }),
            MapFingerprint.of(change { $0.nodes["kind"]?.position = .zero })
        )
        let copy = try JSONDecoder().decode(MindmapDocument.self, from: JSONEncoder().encode(document))
        XCTAssertEqual(MapFingerprint.of(copy), original)
        XCTAssertEqual(MapFingerprint.of(document), original)
    }

    /// Two signs that change at once, and text that moves from one field to the next.
    func testDifferencesDoNotCancelEachOther() {
        XCTAssertNotEqual(
            MapFingerprint.of(change { $0.nodes["kind"]?.position = CanvasPoint(x: 5, y: 7) }),
            MapFingerprint.of(change { $0.nodes["kind"]?.position = CanvasPoint(x: -5, y: -7) })
        )
        XCTAssertNotEqual(
            MapFingerprint.of(change { $0.id = "ab"; $0.title = "c" }),
            MapFingerprint.of(change { $0.id = "a"; $0.title = "bc" })
        )
    }

    /// The last save before the update of the app arrived, but its answer was lost. Then the user typed on.
    func testRecognisesASaveOfAnOlderAppVersion() {
        let base = MindmapOperations.createMindmap(id: "m", title: "Start")
        let sent = rename(base, "A")
        let server = FakeServer()
        _ = server.add(base)
        server.save(sent, basedOn: base) { _ in }
        let onServer = server.maps["m"]

        for fingerprints in [[MapFingerprint.version1(of: sent)], ["12-abc", MapFingerprint.version1(of: sent)]] {
            let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sent-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let cache = DraftCache(directoryURL: directory, server: "https://mindmap.example")
            XCTAssertTrue(cache.save(PendingDraft(map: rename(base, "A+B"), expectedRevision: base.revision)))
            cache.saveSent(mapId: "m", fingerprints: fingerprints)
            server.maps["m"] = onServer

            let saver = MapSaver(transport: server, store: cache, clock: TestClock())
            saver.resume()
            XCTAssertEqual(saver.state(mapId: "m").status, .saved)
            XCTAssertEqual(server.rootText(), "A+B")
        }

        // A version of another device is still a conflict.
        server.maps["m"]?.nodes[base.rootId]?.text = "Vom iPhone"
        let details = server.maps["m"]!
        XCTAssertFalse(MapFingerprint.list(
            [MapFingerprint.version1(of: sent)], contains: details, fingerprint: MapFingerprint.of(details)
        ))
    }

    func testDamagedDraftIsQuarantinedInsteadOfDeleted() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("damaged-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let notified = expectation(description: "damaged draft callback")
        var notifiedCount = 0
        let damagedCache = DraftCache(directoryURL: dir, server: "https://mindmap.example")
        damagedCache.onDamagedDraft = { count in
            notifiedCount = count
            notified.fulfill()
        }
        let url = try XCTUnwrap(damagedCache.draftURL(for: "kaputt"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let broken = Data("{not valid json".utf8)
        try broken.write(to: url)

        XCTAssertNil(damagedCache.load(mapId: "kaputt"))
        XCTAssertEqual(damagedCache.damagedDraftCount, 1)
        waitForExpectations(timeout: 2)
        XCTAssertEqual(notifiedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        let files = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let quarantined = files.filter { $0.lastPathComponent.hasPrefix("kaputt.damaged-") && $0.pathExtension == "json" }
        XCTAssertEqual(quarantined.count, 1)
        XCTAssertEqual(try Data(contentsOf: quarantined[0]), broken)
        // Normal mapIds listing ignores quarantined files.
        XCTAssertEqual(damagedCache.mapIds(), [])
    }
}
