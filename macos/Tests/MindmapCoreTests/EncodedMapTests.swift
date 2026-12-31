import Foundation
import XCTest
@testable import MindmapCore

final class EncodedMapTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("encoded-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    /// As the server writes it: another order, a field this app does not know, and text that ends like the frame.
    private func serverJSON(_ document: MindmapDocument) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(document), as: UTF8.self)
        return #"{"neu":{"a":[1,{}]},"# + json.dropFirst()
    }

    private func map() -> MindmapDocument {
        var map = SyntheticMindmapGenerator.generate(nodeCount: 50).document
        map.title = #"Klammern }} und "Zitat" 😀 / {"map":{"#
        return map
    }

    func testCacheGetsTheBytesOfTheAnswer() throws {
        let document = map(), json = try serverJSON(map())
        let answer = try EncodedMap(answer: Data(#"{"map":\#(json)}"#.utf8))
        XCTAssertEqual(answer.document, document)
        XCTAssertEqual(try answer.json(), Data(json.utf8))

        let cache = MapCache(directoryURL: folder, server: "https://eins.example")
        cache.save(answer)
        cache.waitUntilWritten()
        let file = folder.appendingPathComponent("\(LocalStorage.folderName(server: "https://eins.example"))/\(document.id).map.json")
        XCTAssertEqual(try Data(contentsOf: file), Data(json.utf8))
        XCTAssertEqual(MapCache(directoryURL: folder, server: "https://eins.example").load(mapId: document.id), document)
    }

    func testAnswersInAnotherFrameAreEncodedAgain() throws {
        let document = map(), json = try serverJSON(map())
        for frame in [
            #"{"map":\#(json),"weiteres":{}}"#, #"{"vorher":1,"map":\#(json)}"#, #"{"map": \#(json)}"#, #"{ "map":\#(json)}"#,
            "{\"map\":\(json)}\n", #"{"map":\#(json) }"#, #"{"map":\#(json),"x":{"y":{}}}"#
        ] {
            let answer = try EncodedMap(answer: Data(frame.utf8))
            XCTAssertEqual(answer.document, document)
            XCTAssertNotEqual(try answer.json(), Data(json.utf8), String(frame.prefix(20)))
            XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: answer.json()), document)
        }
        for broken in ["", "{}", #"{"map":{}}"#, #"{"map":\#(json)"#, "<html></html>"] {
            XCTAssertThrowsError(try EncodedMap(answer: Data(broken.utf8)), String(broken.prefix(20)))
        }
    }

    func testSavedVersionIsTheSentOneWithWhatTheServerSets() throws {
        let sent = EncodedMap(map())
        var saved = sent.document
        saved.revision = 8
        saved.updatedAt = "2026-12-31T10:00:00.000Z"
        let json = try serverJSON(saved)
        let answer = try EncodedMap(answer: Data(#"{"map":\#(json)}"#.utf8), to: sent)
        XCTAssertEqual(answer.document, saved)
        XCTAssertEqual(try answer.json(), Data(json.utf8))

        // Another frame: nothing changes for the map, only its JSON is made here
        let framed = try EncodedMap(answer: Data(#"{"map":\#(json),"x":1}"#.utf8), to: sent)
        XCTAssertEqual(framed.document, saved)
        XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: framed.json()), saved)
    }

    func testAnAnswerWithAnotherMapIsReadCompletely() throws {
        let sent = EncodedMap(map())
        var other = sent.document
        other.id = "andere"
        other.title = "Andere"
        var smaller = sent.document
        smaller.title = "Kleiner"
        smaller.nodes.removeValue(forKey: try XCTUnwrap(smaller.nodes.keys.first { $0 != smaller.rootId }))
        for document in [other, smaller] {
            let answer = try EncodedMap(answer: Data(#"{"map":\#(try serverJSON(document))}"#.utf8), to: sent)
            XCTAssertEqual(answer.document, document)
        }
        // As before, these are no successful saves
        for broken in ["", "{}", #"{"map":{}}"#, #"{"map":{"id":"\#(sent.document.id)","revision":2,"updatedAt":""}}"#, "<html></html>"] {
            XCTAssertThrowsError(try EncodedMap(answer: Data(broken.utf8), to: sent), broken)
        }
    }

    /// The same fields as before, for the server and for older versions of this app.
    func testFramesHaveEveryFieldAndTheSameMap() throws {
        let map = EncodedMap(map())
        func fields(_ data: Data) throws -> [String: Any] {
            XCTAssertNotNil(data.range(of: try map.json()), "the map was encoded again")
            var all = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let inside = try JSONSerialization.data(withJSONObject: XCTUnwrap(all.removeValue(forKey: "map")))
            XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: inside), map.document)
            return all
        }
        XCTAssertTrue(try fields(map.json(with: [String: Int]())).isEmpty)
        XCTAssertEqual(try fields(map.json(with: ["expectedRevision": 7])) as? [String: Int], ["expectedRevision": 7])

        let draft = PendingDraft(map: map, expectedRevision: 3, savedAt: "2026-12-01T10:00:00.000Z", isNewMap: true, stamp: "s")
        let stored = try fields(draft.json())
        XCTAssertEqual(stored.keys.sorted(), ["expectedRevision", "isNewMap", "savedAt", "stamp"])
        XCTAssertEqual(try JSONDecoder().decode(PendingDraft.self, from: draft.json()), draft)
        let old = PendingDraft(map: map, expectedRevision: 3, savedAt: "2026-12-01T10:00:00.000Z")
        XCTAssertEqual(try fields(old.json()).keys.sorted(), ["expectedRevision", "isNewMap", "savedAt"])
        XCTAssertNotEqual(old, draft)
    }

    func testIsEncodedOnceAlsoOnSeveralThreads() throws {
        let map = EncodedMap(map())
        let lock = NSLock()
        var found: Set<Data> = []
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let json = try? map.json()
            lock.lock()
            found.insert(json ?? Data())
            lock.unlock()
        }
        // The order of the nodes can be different each time a map is encoded
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: map.json()), map.document)
    }

    func testFingerprintIsTheOneOfTheDocument() {
        var document = map()
        for title in ["Eins", "Zwei"] {
            document.title = title
            let map = EncodedMap(document)
            XCTAssertEqual(map.fingerprint, MapFingerprint.of(document))
            XCTAssertEqual(map.fingerprint, MapFingerprint.of(document))
        }
    }
}
