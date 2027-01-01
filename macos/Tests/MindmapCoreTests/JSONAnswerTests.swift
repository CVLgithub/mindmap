import Foundation
import XCTest
@testable import MindmapCore

/// Also runs on macOS, whose JSON decoder is another one than on Linux.
final class JSONAnswerTests: XCTestCase {
    private func whole(_ json: String) -> String? {
        JSONAnswer.withWholeCharacters(Data(json.utf8)).map { String(decoding: $0, as: UTF8.self) }
    }

    func testHalfCharactersAreReplacedAndNothingElse() {
        XCTAssertEqual(whole(#"["a\ud83d","\ude00b","\ud83d\ud83d\ude00"]"#), #"["a\ufffd","\ufffdb","\ufffd\ud83d\ude00"]"#)
        XCTAssertEqual(whole(#"["\ud83d\n","\uD83Dx\uDE00"]"#), #"["\ufffd\n","\ufffdx\ufffd"]"#)
        // Whole ones, text that only looks like it, and what is no number at all
        for fine in [#"["\ud83d\ude00 😀 \u00e4"]"#, #"["\\ud83d"]"#, #"["\ud8"#, #"["\uzzzz"]"#, #"["\"#, ""] {
            XCTAssertNil(whole(fine), fine)
        }
    }

    func testAnswersWithHalfCharactersCanBeRead() throws {
        var map = MindmapOperations.createMindmap(id: "m", title: "HIER und 😀")
        map.nodes[map.rootId]?.note = "Notiz HIER"
        let json = String(decoding: try MapJSON.data(of: map), as: UTF8.self).replacingOccurrences(of: "HIER", with: #"\ud83d"#)
        let answer = try EncodedMap(answer: Data(#"{"map":\#(json)}"#.utf8))
        XCTAssertEqual(answer.document.title, "\u{FFFD} und 😀")
        XCTAssertEqual(answer.document.nodes[map.rootId]?.note, "Notiz \u{FFFD}")
        // This is what the cache keeps, and that has to be readable as well
        XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: answer.json()), answer.document)

        let conflict = #"{"error":"conflict","serverRevision":1,"expectedRevision":2,"serverMap":\#(json)}"#
        guard case .conflict(let details) = MindmapAPIClient.parseErrorResponse(statusCode: 409, data: Data(conflict.utf8)) else {
            return XCTFail("the other version is lost")
        }
        XCTAssertEqual(details.serverMap, answer.document)
    }

    func testOneBrokenEntryDoesNotHideTheOthers() throws {
        func hits(_ json: String) throws -> [String] {
            try JSONAnswer.decode(ReadableItems<SearchResultItem>.self, from: Data(json.utf8)).value.items.map { $0.snippet }
        }
        func hit(_ snippet: String) -> String {
            #"{"mapId":"m","mapTitle":"t","nodeId":"n","nodeText":"x","matchType":"note","breadcrumb":["t"],"snippet":"\#(snippet)"}"#
        }
        XCTAssertEqual(try hits(#"[\#(hit("eins")),\#(hit(#"… \ude00 zwei"#))]"#), ["eins", "… \u{FFFD} zwei"])
        XCTAssertEqual(try hits(#"[\#(hit("eins")),{"mapId":7},null,\#(hit("zwei"))]"#), ["eins", "zwei"])
        XCTAssertEqual(try hits("[]"), [])
        XCTAssertThrowsError(try hits(#"[{"mapId":7}]"#))
        XCTAssertThrowsError(try hits("{}"))
    }
}
