import Foundation
import XCTest
@testable import MindmapCore

final class MindmapCoreTests: XCTestCase {

    // MARK: - 1. map.json Format v1 Codable Roundtrip

    func testCodableRoundtripFormatV1() throws {
        let jsonString = """
        {
          "formatVersion": 1,
          "id": "mechanik-ws26",
          "title": "Experimentalphysik I",
          "createdAt": "2026-10-18T09:00:00.000Z",
          "updatedAt": "2026-12-28T18:30:00.000Z",
          "revision": 3,
          "rootId": "root",
          "layout": {
            "direction": "balanced",
            "horizontalGap": 72,
            "verticalGap": 20
          },
          "nodes": {
            "root": {
              "id": "root",
              "parentId": null,
              "childIds": ["n_1", "n_2"],
              "text": "Mechanik",
              "color": null,
              "collapsed": false,
              "side": "center",
              "task": null,
              "position": { "x": 0, "y": 0 },
              "size": { "width": 160, "height": 56 },
              "attachments": [],
              "paperlessLinks": [],
              "note": "Hauptmap",
              "createdAt": "2026-10-18T09:00:00.000Z",
              "updatedAt": "2026-12-28T18:30:00.000Z"
            },
            "n_1": {
              "id": "n_1",
              "parentId": "root",
              "childIds": [],
              "text": "Newton II",
              "color": "blue",
              "collapsed": false,
              "side": "right",
              "task": { "checked": true },
              "position": { "x": 220, "y": -40 },
              "size": { "width": 130, "height": 44 },
              "attachments": [
                {
                  "id": "att_01",
                  "type": "image",
                  "filename": "skizze-01.png",
                  "mimeType": "image/png",
                  "width": 640,
                  "height": 480,
                  "alt": "Systemskizze",
                  "createdAt": "2026-12-28T12:00:00.000Z"
                }
              ],
              "paperlessLinks": [
                {
                  "documentId": 128,
                  "title": "Skript Woche 3",
                  "correspondent": "Uni",
                  "documentType": "Skript"
                }
              ],
              "createdAt": "2026-10-18T09:05:00.000Z",
              "updatedAt": "2026-12-28T18:30:00.000Z"
            },
            "n_2": {
              "id": "n_2",
              "parentId": "root",
              "childIds": [],
              "text": "Impuls",
              "color": "teal",
              "collapsed": false,
              "side": "left",
              "task": { "checked": false },
              "position": { "x": -220, "y": 0 },
              "size": { "width": 112, "height": 44 },
              "attachments": [],
              "paperlessLinks": [],
              "createdAt": "2026-10-18T09:06:00.000Z",
              "updatedAt": "2026-12-28T18:30:00.000Z"
            }
          },
          "crossLinks": [
            {
              "id": "link_01",
              "fromId": "n_1",
              "toId": "n_2",
              "label": "F = dp/dt",
              "color": "amber"
            }
          ]
        }
        """

        let data = try XCTUnwrap(jsonString.data(using: .utf8))
        let decoded = try JSONDecoder().decode(MindmapDocument.self, from: data)
        XCTAssertEqual(decoded.formatVersion, 1)
        XCTAssertEqual(decoded.id, "mechanik-ws26")
        XCTAssertEqual(decoded.nodes["root"]?.parentId, nil)
        XCTAssertEqual(decoded.nodes["n_1"]?.attachments.first?.filename, "skizze-01.png")
        XCTAssertEqual(decoded.nodes["n_1"]?.paperlessLinks.first?.documentId, 128)
        XCTAssertEqual(decoded.crossLinks.count, 1)

        // Re-encode and verify explicit null keys exist for parentId, color and task (required by server validator).
        let encoded = try JSONEncoder().encode(decoded)
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let nodesObj = try XCTUnwrap(jsonObj["nodes"] as? [String: [String: Any]])
        let rootObj = try XCTUnwrap(nodesObj["root"])
        XCTAssertTrue(rootObj["parentId"] is NSNull, "root.parentId must encode as explicit JSON null")
        XCTAssertTrue(rootObj["color"] is NSNull, "root.color must encode as explicit JSON null")
        XCTAssertTrue(rootObj["task"] is NSNull, "root.task must encode as explicit JSON null")

        let redecoded = try JSONDecoder().decode(MindmapDocument.self, from: encoded)
        XCTAssertEqual(redecoded, decoded)
    }

    // MARK: - 2. Tree Operations, Root Protection, CrossLink Cleanup & Cycle Guard

    func testTreeOperationsAndCycleGuard() throws {
        var doc = MindmapOperations.createMindmap(id: "ops-test", title: "Physik")
        let c1 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Mechanik"))
        doc = c1.document
        let c2 = try XCTUnwrap(MindmapOperations.addSibling(in: doc, siblingId: c1.newNodeId, text: "Optik"))
        doc = c2.document
        let sub1 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: c1.newNodeId, text: "Kinematik"))
        doc = sub1.document
        let sub2 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: sub1.newNodeId, text: "Bahnkurve"))
        doc = sub2.document

        // Rename
        doc = MindmapOperations.renameNode(in: doc, nodeId: sub2.newNodeId, text: "Bahnkurve r(t)")
        XCTAssertEqual(doc.nodes[sub2.newNodeId]?.text, "Bahnkurve r(t)")

        // Cycle protection: cannot move c1 under its own descendant sub2 or under itself
        XCTAssertNil(MindmapOperations.moveNode(in: doc, nodeId: c1.newNodeId, toParentId: sub2.newNodeId))
        XCTAssertNil(MindmapOperations.moveNode(in: doc, nodeId: c1.newNodeId, toParentId: c1.newNodeId))

        // Valid move: move sub2 under c2
        let moved = try XCTUnwrap(MindmapOperations.moveNode(in: doc, nodeId: sub2.newNodeId, toParentId: c2.newNodeId))
        doc = moved
        XCTAssertEqual(doc.nodes[sub2.newNodeId]?.parentId, c2.newNodeId)
        XCTAssertTrue(doc.nodes[c2.newNodeId]?.childIds.contains(sub2.newNodeId) == true)

        // CrossLink creation & update
        let linkRes = try XCTUnwrap(MindmapOperations.addCrossLink(in: doc, fromId: sub1.newNodeId, toId: sub2.newNodeId, label: "hängt ab von"))
        doc = linkRes.document
        XCTAssertEqual(doc.crossLinks.count, 1)

        doc = MindmapOperations.updateCrossLink(in: doc, linkId: linkRes.linkId, label: "ergänzt", color: .green)
        XCTAssertEqual(doc.crossLinks.first?.label, "ergänzt")
        XCTAssertEqual(doc.crossLinks.first?.color, .green)

        // Root cannot be deleted
        let rootDelete = MindmapOperations.deleteNode(in: doc, nodeId: doc.rootId)
        XCTAssertEqual(rootDelete.deletedCount, 0)
        XCTAssertNotNil(rootDelete.document.nodes[doc.rootId])

        // Deleting c2 deletes sub2 too and cleans up crossLinks referencing sub2
        let delC2 = MindmapOperations.deleteNode(in: doc, nodeId: c2.newNodeId)
        XCTAssertEqual(delC2.deletedCount, 2)
        XCTAssertNil(delC2.document.nodes[c2.newNodeId])
        XCTAssertNil(delC2.document.nodes[sub2.newNodeId])
        XCTAssertTrue(delC2.document.crossLinks.isEmpty)
    }

    // MARK: - 3. Task Progress ("3/5") & Collapse Badge Count

    func testTaskProgressAndHiddenDescendantCount() throws {
        var doc = MindmapOperations.createMindmap(id: "tasks-test", title: "Übungsblatt")
        let branch = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Aufgabe 1"))
        doc = branch.document

        var childIds: [String] = []
        for i in 1...5 {
            let res = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: branch.newNodeId, text: "Teil \(i)"))
            doc = res.document
            doc = MindmapOperations.toggleNodeTask(in: doc, nodeId: res.newNodeId)
            childIds.append(res.newNodeId)
        }

        // Check 3 of 5
        for id in childIds.prefix(3) {
            doc = MindmapOperations.toggleTaskChecked(in: doc, nodeId: id)
        }

        let progress = MindmapOperations.taskProgress(in: doc, for: branch.newNodeId)
        XCTAssertEqual(progress, TaskProgress(done: 3, total: 5))
        XCTAssertEqual(progress.label, "3/5")
        XCTAssertFalse(progress.isAllDone)

        // Collapse branch -> 5 hidden descendants
        doc = MindmapOperations.toggleCollapse(in: doc, nodeId: branch.newNodeId)
        XCTAssertEqual(MindmapOperations.hiddenDescendantCount(in: doc, for: branch.newNodeId), 5)
        XCTAssertEqual(MindmapOperations.visibleNodeIds(in: doc).count, 2) // root + branch
    }

    // MARK: - 4. Layout Engine Overlap-Free Guarantee (including 300-node tree!)

    func testLayoutEngine300NodesNoOverlapBalancedAndRight() throws {
        for direction in [LayoutDirection.balanced, LayoutDirection.right] {
            var doc = MindmapOperations.createMindmap(
                id: "large-\(direction.rawValue)",
                title: "Großer Baum",
                layout: LayoutSettings(direction: direction, horizontalGap: 72, verticalGap: 16)
            )

            // Build 300 nodes: 1 root + 10 main branches + 60 level-2 + 229 level-3
            var branchIds: [String] = []
            for b in 1...10 {
                let res = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Hauptast \(b)"))
                doc = res.document
                branchIds.append(res.newNodeId)
            }

            var level2Ids: [String] = []
            for i in 0..<60 {
                let parent = branchIds[i % branchIds.count]
                let res = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: parent, text: "Thema \(i + 1)"))
                doc = res.document
                level2Ids.append(res.newNodeId)
            }

            for j in 0..<229 {
                let parent = level2Ids[j % level2Ids.count]
                let res = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: parent, text: "Detailpunkt \(j + 1)"))
                doc = res.document
            }

            XCTAssertEqual(doc.nodes.count, 300)
            let laidOut = LayoutEngine.computeLayout(doc)
            let visible = Array(MindmapOperations.visibleNodeIds(in: laidOut))
            XCTAssertEqual(visible.count, 300)

            let rects: [(String, CanvasRect)] = visible.compactMap { id in
                laidOut.nodes[id].map { (id, LayoutEngine.nodeRect(for: $0)) }
            }

            for i in 0..<rects.count {
                for j in (i + 1)..<rects.count {
                    XCTAssertFalse(
                        rects[i].1.intersects(rects[j].1, tolerance: 0.5),
                        "Overlap in \(direction) layout between \(rects[i].0) and \(rects[j].0)"
                    )
                }
            }
        }
    }

    // MARK: - 5. Undo/Redo >= 150 Steps

    func testUndoHistorySupportsAtLeast150Steps() {
        var history = UndoHistory(initial: 0, capacity: 200)
        for step in 1...180 {
            history.push(step)
        }
        XCTAssertEqual(history.current, 180)
        XCTAssertEqual(history.undoCount, 180)

        for expected in stride(from: 179, through: 0, by: -1) {
            XCTAssertEqual(history.undo(), expected)
        }
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.redoCount, 180)

        for expected in 1...180 {
            XCTAssertEqual(history.redo(), expected)
        }
        XCTAssertEqual(history.current, 180)

        // Branching clears redo stack
        _ = history.undo()
        history.push(999)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.current, 999)
    }

    // MARK: - 6. Conflict Parsing & German TLS Error Message

    func testConflictParsingAndTLSErrorMessage() throws {
        let serverDoc = MindmapOperations.createMindmap(id: "conflict-1", title: "Server-Stand")
        struct Payload: Encodable {
            let error: String
            let serverMap: MindmapDocument
            let serverRevision: Int
            let expectedRevision: Int
        }
        let data = try JSONEncoder().encode(
            Payload(error: "conflict", serverMap: serverDoc, serverRevision: 5, expectedRevision: 4)
        )
        let parsed = MindmapAPIClient.parseErrorResponse(statusCode: 409, data: data)
        switch parsed {
        case .conflict(let details):
            XCTAssertEqual(details.serverRevision, 5)
            XCTAssertEqual(details.expectedRevision, 4)
            XCTAssertEqual(details.serverMap.id, "conflict-1")
        default:
            XCTFail("Expected conflict error, got \(parsed)")
        }

        let tlsErr = NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted, userInfo: nil)
        let classified = MindmapAPIClient.classifyTransportError(tlsErr, host: "mindmap.pi")
        if case .tlsCertificate(let msg) = classified {
            XCTAssertTrue(msg.contains("mindmap.pi"))
            XCTAssertTrue(msg.contains("Schlüsselbund"))
        } else {
            XCTFail("Expected tlsCertificate error")
        }
    }

    // MARK: - 7. DraftCache Atomic Roundtrip

    func testDraftCacheAtomicSaveLoadAndRemove() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mindmap-draft-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = DraftCache(directoryURL: tempDir)
        let doc = MindmapOperations.createMindmap(id: "draft-map-1", title: "Offline Entwurf")
        let draft = PendingDraft(map: doc, expectedRevision: 3, isNewMap: false)

        try cache.saveDraft(draft)
        let loaded = cache.loadDraft(for: "draft-map-1")
        XCTAssertEqual(loaded, draft)
        XCTAssertEqual(cache.allDrafts().count, 1)

        cache.removeDraft(for: "draft-map-1")
        XCTAssertNil(cache.loadDraft(for: "draft-map-1"))
    }

    // MARK: - 8. DemoStore, Markdown Export & WCAG Contrast Checks

    func testDemoStoreAndMarkdownExport() throws {
        let store = DemoStore()
        let summaries = store.listMaps()
        XCTAssertEqual(summaries.count, 3)

        let uebung = try XCTUnwrap(store.getMap(id: "demo-uebungsblatt-4"))
        let progress = MindmapOperations.taskProgress(in: uebung, for: "u_a1")
        XCTAssertEqual(progress.label, "3/5")

        let mechanik = try XCTUnwrap(store.getMap(id: "demo-mechanik-1"))
        let md = MindmapOperations.generateMarkdown(mechanik)
        XCTAssertTrue(md.hasPrefix("# Experimentalphysik I – Mechanik\n"))
        XCTAssertTrue(md.contains("- [x] "))
        XCTAssertTrue(md.contains("- [ ] "))
        XCTAssertTrue(md.contains("## Querverbindungen"))
        XCTAssertTrue(md.contains("→"))

        // Trash & restore cycle
        let trashed = try XCTUnwrap(store.deleteMap(id: "demo-analysis-1"))
        XCTAssertNil(store.getMap(id: "demo-analysis-1"))
        let restored = try XCTUnwrap(store.restoreTrash(id: trashed.id))
        XCTAssertEqual(restored.map.title, "Analysis I – Überblick")
        XCTAssertNotNil(store.getMap(id: restored.map.id))
    }

    func testDesignTokensMeetWCAGContrast() {
        for isDark in [false, true] {
            let p = MindmapPalette.palette(isDark: isDark)
            XCTAssertGreaterThanOrEqual(p.text.contrast(to: p.canvas), 4.5)
            XCTAssertGreaterThanOrEqual(p.nodeText.contrast(to: p.nodeBg), 4.5)
            XCTAssertGreaterThanOrEqual(p.nodeRootText.contrast(to: p.nodeRootBg), 4.5)
            XCTAssertGreaterThanOrEqual(p.link.contrast(to: p.canvas), 3.0)

            for color in NodeColorId.allCases {
                let branch = BranchColorTokens.tokens(for: color, isDark: isDark)
                XCTAssertGreaterThanOrEqual(branch.text.contrast(to: branch.fill), 4.5, "Branch \(color) text/fill contrast")
                XCTAssertGreaterThanOrEqual(branch.line.contrast(to: p.canvas), 3.0, "Branch \(color) line/canvas contrast")
            }
        }
    }
}
