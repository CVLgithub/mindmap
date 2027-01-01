import Foundation
import XCTest
@testable import MindmapCore

final class NodeRulesSharedFixturesTests: XCTestCase {

    private func resolveId(_ doc: MindmapDocument, _ alias: String) -> String {
        alias == "root" ? doc.rootId : alias
    }

    private func runSteps(on initial: MindmapDocument, steps: [[String: Any]]) throws -> MindmapDocument {
        var doc = initial
        for step in steps {
            let op = try XCTUnwrap(step["op"] as? String)
            switch op {
            case "addChild":
                let parent = resolveId(doc, try XCTUnwrap(step["parent"] as? String))
                let text = step["text"] as? String ?? ""
                let customId = step["id"] as? String
                let res = try XCTUnwrap(MindmapOperations.addChild(
                    in: doc,
                    parentId: parent,
                    text: text,
                    idGenerator: customId.map { id in { id } } ?? { MindmapIdentifiers.generateId(prefix: "n") }
                ))
                doc = res.document
            case "setCollapsed":
                let id = resolveId(doc, try XCTUnwrap(step["node"] as? String))
                let collapsed = try XCTUnwrap(step["collapsed"] as? Bool)
                doc = MindmapOperations.setCollapsed(in: doc, nodeId: id, collapsed: collapsed)
            case "toggleCollapse":
                let id = resolveId(doc, try XCTUnwrap(step["node"] as? String))
                doc = MindmapOperations.toggleCollapse(in: doc, nodeId: id)
            case "setMapTitle":
                doc.title = step["title"] as? String ?? ""
            case "renameMap":
                doc = MindmapOperations.renameMap(in: doc, title: step["title"] as? String ?? "")
            case "addMainBranch":
                let id = try XCTUnwrap(step["id"] as? String)
                doc = try XCTUnwrap(MindmapOperations.addChild(
                    in: doc, parentId: doc.rootId, text: step["text"] as? String ?? "", idGenerator: { id }
                )).document
            case "duplicateNode":
                let id = try XCTUnwrap(step["node"] as? String)
                doc = try XCTUnwrap(MindmapOperations.duplicateNode(in: doc, nodeId: id)).document
            case "setNodePosition":
                let id = try XCTUnwrap(step["node"] as? String)
                let x = try XCTUnwrap(step["x"] as? Double), y = try XCTUnwrap(step["y"] as? Double)
                doc = MindmapOperations.setNodePosition(in: doc, nodeId: id, position: CanvasPoint(x: x, y: y))
            case "renameNode":
                let id = resolveId(doc, try XCTUnwrap(step["node"] as? String))
                let text = step["text"] as? String ?? ""
                doc = MindmapOperations.renameNode(in: doc, nodeId: id, text: text)
            case "setNodeColor":
                let id = resolveId(doc, try XCTUnwrap(step["node"] as? String))
                let rawColor = step["color"] as? String
                let color = rawColor.flatMap(NodeColorId.init(rawValue:))
                doc = MindmapOperations.setNodeColor(in: doc, nodeId: id, color: color)
            case "addCrossLink":
                let from = resolveId(doc, try XCTUnwrap(step["from"] as? String))
                let to = resolveId(doc, try XCTUnwrap(step["to"] as? String))
                let label = step["label"] as? String ?? ""
                let res = MindmapOperations.addCrossLink(in: doc, fromId: from, toId: to, label: label)
                if let expectedSuccess = step["expectSuccess"] as? Bool {
                    XCTAssertEqual(res != nil, expectedSuccess, "Cross-link \(from)->\(to) expectation failed")
                }
                if let res = res { doc = res.document }
            case "deleteNode":
                let id = resolveId(doc, try XCTUnwrap(step["node"] as? String))
                doc = MindmapOperations.deleteNode(in: doc, nodeId: id).document
            case "toggleNodeTask":
                let id = resolveId(doc, try XCTUnwrap(step["node"] as? String))
                doc = MindmapOperations.toggleNodeTask(in: doc, nodeId: id)
            case "toggleTaskChecked":
                let id = resolveId(doc, try XCTUnwrap(step["node"] as? String))
                doc = MindmapOperations.toggleTaskChecked(in: doc, nodeId: id)
            case "setNodeNote":
                let id = resolveId(doc, try XCTUnwrap(step["node"] as? String))
                let note = step["note"] as? String ?? ""
                doc = MindmapOperations.setNodeNote(in: doc, nodeId: id, note: note)
            default:
                XCTFail("Unknown fixture op: \(op)")
            }
        }
        return doc
    }

    private func assertExpectations(
        doc: MindmapDocument,
        expected: [String: Any],
        caseName: String
    ) throws {
        if let expectedVisible = expected["visibleIds"] as? [String] {
            let actual = Set(MindmapOperations.visibleNodeIds(in: doc).map { $0 == doc.rootId ? "root" : $0 })
            XCTAssertEqual(actual, Set(expectedVisible), "visibleIds mismatch in \(caseName)")
        }
        if let rootCollapsed = expected["rootCollapsed"] as? Bool {
            XCTAssertEqual(doc.nodes[doc.rootId]?.collapsed, rootCollapsed, "rootCollapsed mismatch in \(caseName)")
        }
        if let mapTitle = expected["mapTitle"] as? String {
            XCTAssertEqual(doc.title, mapTitle, "mapTitle mismatch in \(caseName)")
        }
        if let nodeTexts = expected["nodeTexts"] as? [String: String] {
            for (alias, text) in nodeTexts {
                XCTAssertEqual(doc.nodes[resolveId(doc, alias)]?.text, text, "nodeText mismatch in \(caseName)")
            }
        }
        if let nodeColors = expected["nodeColors"] as? [String: Any] {
            for (alias, raw) in nodeColors {
                let expectedColor = (raw as? String).flatMap(NodeColorId.init(rawValue:))
                XCTAssertEqual(doc.nodes[resolveId(doc, alias)]?.color, expectedColor, "nodeColor mismatch in \(caseName)")
            }
        }
        for (alias, note) in expected["nodeNotes"] as? [String: Any] ?? [:] {
            XCTAssertEqual(doc.nodes[resolveId(doc, alias)]?.note, note as? String, "nodeNote mismatch in \(caseName)")
        }
        let branches = try XCTUnwrap(doc.nodes[doc.rootId]).childIds.compactMap { doc.nodes[$0] }
        if let texts = expected["mainBranches"] as? [String] {
            XCTAssertEqual(branches.map(\.text), texts, "mainBranches mismatch in \(caseName)")
        }
        if let colors = expected["mainBranchColors"] as? [Any] {
            XCTAssertEqual(branches.map { $0.color?.rawValue }, colors.map { $0 as? String }, "mainBranchColors mismatch in \(caseName)")
        }
        if let sides = expected["mainBranchSides"] as? [String] {
            XCTAssertEqual(branches.map { $0.side?.rawValue }, sides, "mainBranchSides mismatch in \(caseName)")
        }
        if let placed = expected["placedByHand"] as? [Bool] {
            XCTAssertEqual(branches.map { $0.manualPosition == true }, placed, "placedByHand mismatch in \(caseName)")
        }
        if let crossLinkCount = expected["crossLinkCount"] as? Int {
            XCTAssertEqual(doc.crossLinks.count, crossLinkCount, "crossLinkCount mismatch in \(caseName)")
        }
        if let labels = expected["accessibleLabels"] as? [String: String] {
            for (alias, label) in labels {
                let actual = MindmapOperations.accessibleNodeLabel(in: doc, nodeId: resolveId(doc, alias))
                XCTAssertEqual(actual, label, "accessibleLabel mismatch in \(caseName) for \(alias)")
            }
        }
    }

    func testSharedNodeRulesFixturesMatchWeb() throws {
        let testFile = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtureURL = repoRoot
            .appendingPathComponent("packages")
            .appendingPathComponent("core")
            .appendingPathComponent("test-fixtures")
            .appendingPathComponent("node-rules-cases.json")

        let data = try Data(contentsOf: fixtureURL)
        let rootObj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try XCTUnwrap(rootObj["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 12)

        for entry in cases {
            let name = try XCTUnwrap(entry["name"] as? String)
            let initialTitle = try XCTUnwrap(entry["initialTitle"] as? String)
            let steps = try XCTUnwrap(entry["steps"] as? [[String: Any]])
            let expected = try XCTUnwrap(entry["expect"] as? [String: Any])

            var doc = MindmapOperations.createMindmap(id: "fixture-map", title: initialTitle)
            doc = try runSteps(on: doc, steps: steps)
            try assertExpectations(doc: doc, expected: expected, caseName: name)

            if let afterSteps = entry["after"] as? [[String: Any]],
               let expectAfter = entry["expectAfter"] as? [String: Any] {
                doc = try runSteps(on: doc, steps: afterSteps)
                try assertExpectations(doc: doc, expected: expectAfter, caseName: "\(name).after")
            }
        }
    }
}
