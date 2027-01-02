import Foundation
import XCTest
@testable import MindmapCore

final class EffectiveColorSharedFixturesTests: XCTestCase {

    private struct FixtureFile: Decodable {
        let cases: [FixtureCase]
    }

    private struct FixtureNode: Decodable {
        let id: String
        let parent: String
        let color: NodeColorId?
    }

    private struct FixtureCase: Decodable {
        let name: String
        let rootColor: NodeColorId?
        let nodes: [FixtureNode]
        let expectedColors: [String: NodeColorId?]
        let expectedBranchColors: [NodeColorId]
    }

    private func buildDocument(for entry: FixtureCase) throws -> MindmapDocument {
        var doc = MindmapOperations.createMindmap(id: "map_\(entry.name)", title: entry.name)
        doc = MindmapOperations.setNodeColor(in: doc, nodeId: doc.rootId, color: entry.rootColor)
        for spec in entry.nodes {
            let parentId = spec.parent == "root" ? doc.rootId : spec.parent
            let res = try XCTUnwrap(MindmapOperations.addChild(
                in: doc,
                parentId: parentId,
                text: spec.id,
                idGenerator: { spec.id }
            ))
            doc = MindmapOperations.setNodeColor(in: res.document, nodeId: spec.id, color: spec.color)
        }
        return doc
    }

    func testSharedEffectiveColorFixturesMatchWeb() throws {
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
            .appendingPathComponent("effective-color-cases.json")

        let data = try Data(contentsOf: fixtureURL)
        let file = try JSONDecoder().decode(FixtureFile.self, from: data)
        XCTAssertEqual(file.cases.count, 5)

        for entry in file.cases {
            let doc = try buildDocument(for: entry)
            let scene = CanvasScene(document: doc)
            let outline = OutlineModel(document: doc)
            let sceneById: [String: NodeColorId?] = Dictionary(uniqueKeysWithValues: scene.items.map { ($0.node.id, $0.color) })
            let outlineById: [String: NodeColorId?] = Dictionary(uniqueKeysWithValues: outline.rows.map { ($0.id, $0.color) })

            for (alias, expected) in entry.expectedColors {
                let nodeId = alias == "root" ? doc.rootId : alias
                XCTAssertEqual(
                    MindmapOperations.effectiveColor(in: doc, for: nodeId),
                    expected,
                    "effectiveColor mismatch in \(entry.name) for \(alias)"
                )
                XCTAssertEqual(
                    sceneById[nodeId] ?? nil,
                    expected,
                    "CanvasScene color mismatch in \(entry.name) for \(alias)"
                )
                XCTAssertEqual(
                    outlineById[nodeId] ?? nil,
                    expected,
                    "OutlineModel color mismatch in \(entry.name) for \(alias)"
                )
            }

            XCTAssertEqual(
                MapSummary(doc).branchColors,
                entry.expectedBranchColors,
                "MapSummary.branchColors mismatch in \(entry.name)"
            )
        }
    }
}
