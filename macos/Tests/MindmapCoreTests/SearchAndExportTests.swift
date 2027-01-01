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

    /// F6-07: lost branches past row 400 still appear with gap rows and accurate missing count.
    func testHistoryPreviewIncludesLostBranchesBeyond400Rows() {
        var version = MindmapOperations.createMindmap(id: "lang", title: "Lang", now: now)
        for i in 1...450 {
            version = MindmapOperations.addChild(in: version, parentId: "root", text: "Ast \(i)", now: now, idGenerator: { "b\(i)" })!.document
        }
        let current = MindmapOperations.deleteNode(in: version, nodeId: "b431", now: now).document
        let preview = VersionCompare.buildTreePreview(for: version, comparingWith: current, mode: .history)
        XCTAssertEqual(preview.totalMissingCount, 1)
        XCTAssertTrue(preview.rows.contains { $0.nodeId == "b431" && $0.marker == .removed && $0.isMissingTop })
        XCTAssertTrue(preview.rows.contains { $0.isGap })
        XCTAssertNotNil(preview.firstMissingRowIndex)
    }

    /// A-2 #3, #4, #11 & F6-11: diffDocuments reorder+add, layout fallback with attachments, no-op move/note, cross-link arch bounds.
    func testDiffReorderWithAddLayoutFallbackNoOpEditsAndCrossLinkBounds() {
        // A-2 #3: reorder together with adding a new child under the same parent
        var base = MindmapOperations.createMindmap(id: "m", title: "M", now: now)
        base = MindmapOperations.addChild(in: base, parentId: "root", text: "A", now: now, idGenerator: { "a" })!.document
        base = MindmapOperations.addChild(in: base, parentId: "root", text: "B", now: now, idGenerator: { "b" })!.document
        var local = MindmapOperations.moveNode(in: base, nodeId: "b", toParentId: "root", index: 0, side: .right, now: now)!
        local = MindmapOperations.addChild(in: local, parentId: "root", text: "C", now: now, idGenerator: { "c" })!.document
        let diff = MindmapOperations.diffDocuments(local: local, server: base)
        XCTAssertTrue(diff.changedIds.contains("root"))
        XCTAssertTrue(diff.addedIds.contains("c"))

        // A-2 #11 (F1-06): moving to same place and empty note -> empty note are no-ops
        XCTAssertNil(MindmapOperations.moveNode(in: base, nodeId: "a", toParentId: "root", index: 0, side: base.nodes["a"]?.side, now: now))
        let unchangedNote = MindmapOperations.setNodeNote(in: base, nodeId: "a", note: "", now: "2099-01-01T00:00:00.000Z")
        XCTAssertEqual(unchangedNote, base)

        // A-2 #4: layout fallback for zero-sized node includes attachments & paperless links
        var withAtt = base
        withAtt.nodes["a"]?.size = CanvasSize(width: 0, height: 0)
        withAtt.nodes["a"]?.attachments = [NodeAttachment(id: "att1", type: .image, filename: "x.png", mimeType: "image/png", createdAt: now)]
        withAtt.nodes["a"]?.paperlessLinks = [PaperlessLink(documentId: 1, title: "Doc")]
        let laidOut = LayoutEngine.computeLayout(withAtt)
        let expected = LayoutEngine.estimateNodeSize(text: "A", depth: 1, attachmentCount: 1, paperlessLinkCount: 1)
        XCTAssertEqual(laidOut.nodes["a"]?.size, expected)

        // F6-11: tall cross-link arch expands boundingBoxIncludingCrossLinks beyond node-only boundingBox
        var wide = MindmapOperations.createMindmap(id: "w", title: "W", now: now)
        wide = MindmapOperations.addChild(in: wide, parentId: "root", text: "L", now: now, idGenerator: { "l" })!.document
        wide = MindmapOperations.addChild(in: wide, parentId: "root", text: "R", now: now, idGenerator: { "r" })!.document
        wide.nodes["l"]?.position = CanvasPoint(x: -1000, y: 0)
        wide.nodes["l"]?.manualPosition = true
        wide.nodes["r"]?.position = CanvasPoint(x: 1000, y: 0)
        wide.nodes["r"]?.manualPosition = true
        wide = MindmapOperations.addCrossLink(in: wide, fromId: "l", toId: "r", label: "Weit", now: now)!.document
        let nodesOnly = LayoutEngine.boundingBox(of: wide)
        let withArches = LayoutEngine.boundingBoxIncludingCrossLinks(of: wide)
        XCTAssertLessThan(withArches.top, nodesOnly.top - 200)
    }
}
