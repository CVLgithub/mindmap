import Foundation
import XCTest
@testable import MindmapCore

/// The outline built in one go against the functions that answer the same questions node by node.
final class OutlineModelTests: XCTestCase {
    private let now = "2026-12-31T12:00:00.000Z"

    private func assertMatchesTheFunctions(_ doc: MindmapDocument, file: StaticString = #filePath, line: UInt = #line) {
        let model = OutlineModel(document: doc)
        XCTAssertEqual(model.rows.map { $0.id }, MindmapOperations.visibleOutlineOrder(in: doc), file: file, line: line)
        for (index, row) in model.rows.enumerated() {
            XCTAssertEqual(model.index(of: row.id), index, file: file, line: line)
            XCTAssertEqual(row.depth, MindmapOperations.nodeDepth(in: doc, nodeId: row.id), file: file, line: line)
            XCTAssertEqual(row.color, MindmapOperations.effectiveColor(in: doc, for: row.id), file: file, line: line)
            XCTAssertEqual(row.progress, MindmapOperations.taskProgress(in: doc, for: row.id), file: file, line: line)
            XCTAssertEqual(row.hiddenCount, MindmapOperations.hiddenDescendantCount(in: doc, for: row.id), file: file, line: line)
        }
    }

    func testRowsMatchTheFunctionsForSingleNodes() {
        var rng = SeededGenerator(seed: 71)
        for _ in 0..<40 {
            var doc = MindmapOperations.createMindmap(id: "gliederung", title: "Gliederung", now: now)
            var ids = ["root"]
            for i in 0..<90 {
                let id = "n\(Int.random(in: 0..<1_000_000, using: &rng))_\(i)"
                doc = MindmapOperations.addChild(in: doc, parentId: rng.pick(ids), text: "Knoten \(i)", now: now, idGenerator: { id })!.document
                ids.append(id)
                if rng.chance(30) { doc.nodes[id]?.task = NodeTask(checked: rng.chance(60)) }
                if rng.chance(20) { doc.nodes[id]?.color = rng.pick(NodeColorId.allCases) }
            }
            for id in ids where rng.chance(12) { doc.nodes[id]?.collapsed = true }
            assertMatchesTheFunctions(doc)
        }
    }

    func testHiddenAndUnknownNodesHaveNoRow() {
        var doc = MindmapOperations.createMindmap(id: "m", title: "M", now: now)
        doc = MindmapOperations.addChild(in: doc, parentId: "root", text: "A", now: now, idGenerator: { "a" })!.document
        doc = MindmapOperations.addChild(in: doc, parentId: "a", text: "B", now: now, idGenerator: { "b" })!.document
        doc.nodes["a"]?.collapsed = true
        let model = OutlineModel(document: doc)
        XCTAssertNil(model.index(of: "b"))
        XCTAssertNil(model.index(of: "gibt es nicht"))
        XCTAssertEqual(model.rows.map { $0.hiddenCount }, [0, 1])
        XCTAssertTrue(OutlineModel().rows.isEmpty)
    }

    func testBrokenLinksDoNotLoop() {
        var doc = MindmapOperations.createMindmap(id: "m", title: "M", now: now)
        doc = MindmapOperations.addChild(in: doc, parentId: "root", text: "A", now: now, idGenerator: { "a" })!.document
        doc.nodes["a"]?.childIds = ["root", "a", "fehlt"]
        XCTAssertEqual(OutlineModel(document: doc).rows.map { $0.id }, ["root", "a"])
    }

    func testVeryDeepMap() {
        var doc = MindmapOperations.createMindmap(id: "m", title: "M", now: now)
        var node = doc.nodes["root"]!
        for i in 0..<20_000 {
            node.childIds = ["n\(i)"]
            doc.nodes[node.id] = node
            let parentId = node.id
            node.id = "n\(i)"
            node.parentId = parentId
            node.childIds = []
        }
        doc.nodes[node.id] = node
        let model = OutlineModel(document: doc)
        XCTAssertEqual(model.rows.count, 20_001)
        XCTAssertEqual(model.rows.last?.depth, 20_000)
    }
}
