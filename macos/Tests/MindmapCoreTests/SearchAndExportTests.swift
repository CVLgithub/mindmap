import Foundation
import XCTest
@testable import MindmapCore

final class SearchAndExportTests: XCTestCase {
    private let now = "2026-12-31T12:00:00.000Z"

    func testSearchAnswersLikeLowercasedContains() {
        let texts = [
            "Kraft", "KRAFT UND ENERGIE", "Übung", "U\u{308}bung", "Kelvin \u{212A}", "İstanbul", "e\u{301}cole", "Maß – „groß“",
            "a\r\nb", "ω und Ω", "x ∈ M", "🚀 Start", "", "Straße\nZeile"
        ]
        let queries = ["kraft", "k", "ü", "u", "übung", "i", "e", "ß", "b", "ω", "start", "zeile", "m", "–", "energie"]
        for query in queries {
            let search = CaseInsensitiveSearch(lowercased: query)
            for text in texts {
                XCTAssertEqual(search.matches(text), text.lowercased().contains(query), "\(query) in \(text.debugDescription)")
            }
        }
    }

    func testSearchKeepsTreeOrder() {
        var doc = MindmapOperations.createMindmap(id: "suche", title: "Treffer", now: now)
        for id in ["a", "b", "c"] {
            doc = MindmapOperations.addChild(in: doc, parentId: "root", text: "Treffer", now: now, idGenerator: { id })!.document
        }
        doc = MindmapOperations.addChild(in: doc, parentId: "a", text: "auch TREFFER", now: now, idGenerator: { "a1" })!.document
        XCTAssertEqual(MindmapOperations.searchNodes(in: doc, query: " treffer "), ["root", "a", "a1", "b", "c"])
    }

    func testFreeplaneExportKeepsLinksAndSpecialCharacters() throws {
        var doc = MindmapOperations.createMindmap(id: "export", title: "A & B", now: now)
        for (id, text) in [("a", "x < y"), ("b", "\"Zitat\"\nzwei")] {
            doc = MindmapOperations.addChild(in: doc, parentId: "root", text: text, now: now, idGenerator: { id })!.document
        }
        for (link, from, to) in [("l1", "a", "b"), ("l2", "a", "root")] {
            doc = MindmapOperations.addCrossLink(in: doc, fromId: from, toId: to, label: "führt zu", now: now, idGenerator: { link })!.document
        }
        let xml = ImportExport.exportToFreeplaneXml(doc)
        XCTAssertTrue(xml.contains("TEXT=\"A &amp; B\""))
        XCTAssertTrue(xml.contains("TEXT=\"&quot;Zitat&quot;&#xa;zwei\""))

        let imported = try ImportExport.importFromFreeplaneXml(xml, id: "zurueck", now: now)
        XCTAssertEqual(imported.nodes["a"]?.text, "x < y")
        XCTAssertEqual(imported.nodes["root"]?.childIds, ["a", "b"])
        XCTAssertEqual(imported.crossLinks.map { "\($0.fromId)-\($0.toId)" }, ["a-b", "a-root"])
    }

    func testPreviewMarksRowsWithoutComparingTheWholeMap() {
        var version = MindmapOperations.createMindmap(id: "alt", title: "Karte", now: now)
        for (id, parent) in [("a", "root"), ("a1", "a"), ("b", "root"), ("c", "root")] {
            version = MindmapOperations.addChild(in: version, parentId: parent, text: id, now: now, idGenerator: { id })!.document
        }
        var current = MindmapOperations.deleteNode(in: version, nodeId: "a", now: now).document
        current = MindmapOperations.renameNode(in: current, nodeId: "b", text: "neu", now: now)

        let history = VersionCompare.buildTreePreview(for: version, comparingWith: current, mode: .history)
        XCTAssertEqual(history.rows.map { $0.nodeId }, ["root", "a", "a1", "b", "c"])
        XCTAssertEqual(history.rows.map { $0.marker }, [.unchanged, .removed, .removed, .changed, .unchanged])
        XCTAssertEqual(history.rows.filter { $0.isMissingTop }.map { $0.nodeId }, ["a"])
        XCTAssertEqual(history.firstMissingRowIndex, 1)

        let conflict = VersionCompare.buildTreePreview(for: version, comparingWith: current, mode: .conflict)
        XCTAssertEqual(conflict.rows.map { $0.marker }, [.unchanged, .added, .added, .changed, .unchanged])
    }
}
