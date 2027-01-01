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

    func testExtendLastStepKeepsOneStep() {
        var history = UndoHistory(initial: "")
        // Nothing to extend yet, so this becomes the first step.
        history.extendLastStep(to: "Ast")
        XCTAssertEqual(history.undoCount, 1)
        history.push("N")
        history.extendLastStep(to: "No")
        history.extendLastStep(to: "Notiz")
        XCTAssertFalse(history.extendLastStep(to: "Notiz"))
        XCTAssertEqual(history.undoCount, 2)
        XCTAssertEqual(history.undo(), "Ast")
        XCTAssertEqual(history.redo(), "Notiz")
        // Typing on after undo drops the redo steps.
        _ = history.undo()
        history.extendLastStep(to: "Zweig")
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.undo(), "")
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

        // Demo history order is newest-first (A-2 #7)
        let hist = store.listHistory(mapId: "demo-mechanik-1")
        XCTAssertGreaterThanOrEqual(hist.count, 2)
        XCTAssertGreaterThan(hist[0].revision, hist[1].revision)
        XCTAssertGreaterThan(hist[0].savedAt, hist[1].savedAt)
    }

    func testDesignTokensMeetWCAGContrast() {
        for isDark in [false, true] {
            let p = MindmapPalette.palette(isDark: isDark)
            XCTAssertGreaterThanOrEqual(p.text.contrast(to: p.canvas), 4.5)
            XCTAssertGreaterThanOrEqual(p.nodeText.contrast(to: p.nodeBg), 4.5)
            XCTAssertGreaterThanOrEqual(p.nodeRootText.contrast(to: p.nodeRootBg), 4.5)
            XCTAssertGreaterThanOrEqual(p.pillDoneRootText.contrast(to: p.pillDoneRootBg), 4.5, "Root done pill contrast (F6-15)")
            XCTAssertGreaterThanOrEqual(p.link.contrast(to: p.canvas), 3.0)

            for color in NodeColorId.allCases {
                let branch = BranchColorTokens.tokens(for: color, isDark: isDark)
                XCTAssertGreaterThanOrEqual(branch.text.contrast(to: branch.fill), 4.5, "Branch \(color) text/fill contrast")
                XCTAssertGreaterThanOrEqual(branch.line.contrast(to: p.canvas), 3.0, "Branch \(color) line/canvas contrast")
            }
        }
    }

    // MARK: - 9. Etappe 2: Math Parsing, Unicode Rendering & LaTeX Validation

    func testMathSegmentsUnicodeAndValidation() {
        let text = "Energie $$E_{\\text{kin}} = \\frac{1}{2} m v^2$$ und Impuls $\\vec{p} = m \\cdot \\vec{v}$ für 5\\$."
        let segs = MathSupport.parseMathSegments(text)
        XCTAssertEqual(segs.count, 5)
        XCTAssertEqual(segs[0], .text("Energie "))
        XCTAssertEqual(segs[1], .displayMath("E_{\\text{kin}} = \\frac{1}{2} m v^2"))
        XCTAssertEqual(segs[2], .text(" und Impuls "))
        XCTAssertEqual(segs[3], .inlineMath("\\vec{p} = m \\cdot \\vec{v}"))
        XCTAssertEqual(segs[4], .text(" für 5$."))

        // Unclosed $ safely stays text
        let unclosed = MathSupport.parseMathSegments("Offen $F = ma")
        XCTAssertEqual(unclosed, [.text("Offen $F = ma")])

        // Typographic Unicode rendering
        let renderedEnergy = MathSupport.renderMathUnicode("E_{\\text{kin}} = \\frac{1}{2} m v^2")
        XCTAssertTrue(renderedEnergy.contains("1/2"))
        XCTAssertTrue(renderedEnergy.contains("v²"))

        let renderedGreek = MathSupport.renderMathUnicode("\\alpha + \\Delta \\theta = \\int_0^\\infty \\partial x")
        XCTAssertTrue(renderedGreek.contains("α"))
        XCTAssertTrue(renderedGreek.contains("Δ"))
        XCTAssertTrue(renderedGreek.contains("θ"))
        XCTAssertTrue(renderedGreek.contains("∫"))
        XCTAssertTrue(renderedGreek.contains("∞"))
        XCTAssertTrue(renderedGreek.contains("∂"))

        // Validation catches unbalanced braces & incomplete \frac
        XCTAssertNil(MathSupport.validateLatex("\\frac{1}{2} m v^2"))
        XCTAssertNotNil(MathSupport.validateLatex("\\frac{1}{2"))
        XCTAssertNotNil(MathSupport.validateLatex("\\frac{1}"))
        XCTAssertNotNil(MathSupport.validateLatex("x}"))
        XCTAssertFalse(MathSupport.physicsSnippets.isEmpty)
    }

    // MARK: - 10. Etappe 5: Exact Markdown & Freeplane (.mm) Roundtrip

    func testMarkdownAndFreeplaneExactRoundtrip() throws {
        var doc = MindmapOperations.createMindmap(id: "rt-test", title: "Übung Mechanik & Optik")
        let b1 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Kräfte & Impuls"))
        doc = b1.document
        let c1 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: b1.newNodeId, text: "Formel $\\int_0^\\infty e^{-x^2}\\,dx$"))
        doc = c1.document
        doc = MindmapOperations.toggleTaskChecked(in: doc, nodeId: c1.newNodeId)
        doc = MindmapOperations.setNodeNote(in: doc, nodeId: c1.newNodeId, note: "Wichtig für Klausur <2026> & \"Übung\"")

        let c2 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: b1.newNodeId, text: "Sonderzeichen <a & b>"))
        doc = c2.document
        doc = MindmapOperations.toggleNodeTask(in: doc, nodeId: c2.newNodeId)

        let b2 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Schwingungen"))
        doc = b2.document
        let linkRes = try XCTUnwrap(MindmapOperations.addCrossLink(in: doc, fromId: c1.newNodeId, toId: b2.newNodeId, label: "Energie"))
        doc = linkRes.document

        // 1) Markdown Roundtrip
        let md = MindmapOperations.generateMarkdown(doc)
        let mdImported = ImportExport.parseMarkdownToMindmap(md)
        XCTAssertEqual(mdImported.nodes[mdImported.rootId]?.text, "Übung Mechanik & Optik")
        XCTAssertEqual(mdImported.nodes.count, doc.nodes.count)
        let mdTexts = Set(mdImported.nodes.values.map { $0.text })
        XCTAssertTrue(mdTexts.contains("Formel $\\int_0^\\infty e^{-x^2}\\,dx$"))
        XCTAssertTrue(mdTexts.contains("Sonderzeichen <a & b>"))
        XCTAssertEqual(mdImported.crossLinks.count, 1)
        XCTAssertEqual(mdImported.crossLinks.first?.label, "Energie")

        // 2) Freeplane (.mm) XML Roundtrip
        let xml = ImportExport.exportToFreeplaneXml(doc)
        let fpImported = try ImportExport.importFromFreeplaneXml(xml)
        XCTAssertEqual(fpImported.nodes[fpImported.rootId]?.text, "Übung Mechanik & Optik")
        XCTAssertEqual(fpImported.nodes.count, doc.nodes.count)
        let fpTexts = Set(fpImported.nodes.values.map { $0.text })
        XCTAssertTrue(fpTexts.contains("Formel $\\int_0^\\infty e^{-x^2}\\,dx$"))
        XCTAssertTrue(fpTexts.contains("Sonderzeichen <a & b>"))
        XCTAssertEqual(fpImported.nodes[c1.newNodeId]?.task?.checked, true)
        XCTAssertEqual(fpImported.nodes[c2.newNodeId]?.task?.checked, false)
        XCTAssertEqual(fpImported.nodes[c1.newNodeId]?.note, "Wichtig für Klausur <2026> & \"Übung\"")
        XCTAssertEqual(fpImported.crossLinks.count, 1)
        XCTAssertEqual(fpImported.crossLinks.first?.label, "Energie")
    }

    // MARK: - 11. Regressions found in the Etappe 2–5 review

    func testArrowCommandsSurviveLeftRightRemoval() {
        XCTAssertEqual(MathSupport.renderMathUnicode("a \\rightarrow b \\leftarrow c"), "a → b ← c")
        XCTAssertEqual(MathSupport.renderMathUnicode("\\left(x\\right)"), "(x)")
    }

    func testEndsInsideMath() {
        XCTAssertFalse(MathSupport.endsInsideMath(""))
        XCTAssertFalse(MathSupport.endsInsideMath("Text 5\\$"))
        XCTAssertTrue(MathSupport.endsInsideMath("Text $a + "))
        XCTAssertFalse(MathSupport.endsInsideMath("Text $a$ "))
        XCTAssertTrue(MathSupport.endsInsideMath("$$a + "))
        XCTAssertFalse(MathSupport.endsInsideMath("$$a$$"))
    }

    func testSnippetCaretLandsInFirstPlaceholder() throws {
        for (id, prefix) in [("frac", "\\frac{"), ("sqrt", "\\sqrt{"), ("int", "\\int_{")] {
            let snippet = try XCTUnwrap(MathSupport.physicsSnippets.first { $0.id == id })
            XCTAssertEqual(String(snippet.latex.dropLast(snippet.cursorBackOffset)), prefix)
        }
    }

    func testQueryValueEncodingKeepsWholeTerm() {
        XCTAssertEqual(MindmapAPIClient.encodeQueryValue("A & B+C=ü"), "A%20%26%20B%2BC%3D%C3%BC")
    }

    func testFreeplaneColorsRichTextAndDuplicateIds() throws {
        let xml = """
        <map version="freeplane 1.11.5">
          <node ID="r" TEXT="Wurzel">
            <node ID="a" TEXT="A" COLOR="#2563EB"><arrowlink DESTINATION="b" MIDDLE_LABEL="zu" COLOR="#DC2626"/></node>
            <node ID="a" TEXT="A2"/>
            <node ID="b"><richcontent TYPE="NODE"><html><body><p>Reicher Text</p></body></html></richcontent></node>
          </node>
        </map>
        """
        let doc = try ImportExport.importFromFreeplaneXml(xml)
        XCTAssertEqual(doc.nodes.count, 4)
        XCTAssertEqual(doc.nodes["a"]?.color, .blue)
        XCTAssertEqual(doc.nodes["b"]?.text, "Reicher Text")
        XCTAssertNil(doc.nodes["b"]?.note)
        XCTAssertEqual(doc.crossLinks.first?.fromId, "a")
        XCTAssertEqual(doc.crossLinks.first?.color, .red)

        let again = try ImportExport.importFromFreeplaneXml(ImportExport.exportToFreeplaneXml(doc))
        XCTAssertEqual(again.nodes["a"]?.color, .blue)
        XCTAssertEqual(again.crossLinks.first?.color, .red)
        XCTAssertThrowsError(try ImportExport.importFromFreeplaneXml("<map></map>"))
    }

    func testMarkdownSectionHeadingsBecomeBranches() {
        let doc = ImportExport.parseMarkdownToMindmap("# Physik\n\n## Mechanik\n- Kraft\n  - Masse\n\n## Optik\n- Licht\n")
        let texts = doc.nodes[doc.rootId]?.childIds.compactMap { doc.nodes[$0]?.text }
        XCTAssertEqual(texts, ["Mechanik", "Optik"])
        XCTAssertEqual(doc.nodes.count, 6)
        XCTAssertEqual(doc.nodes.values.first { $0.text == "Masse" }?.parentId, doc.nodes.values.first { $0.text == "Kraft" }?.id)
    }

    func testFreePositioningSubtreeMoveAndResetLayout() throws {
        var doc = MindmapOperations.createMindmap(id: "free-pos-mac", title: "Root")
        let a = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "A"))
        doc = a.document
        let a1 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: a.newNodeId, text: "A1"))
        doc = a1.document
        let a2 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: a.newNodeId, text: "A2"))
        doc = a2.document

        XCTAssertFalse(MindmapOperations.hasManualPositions(in: doc))

        let origA = try XCTUnwrap(doc.nodes[a.newNodeId]?.position)
        let origA1 = try XCTUnwrap(doc.nodes[a1.newNodeId]?.position)
        let origA2 = try XCTUnwrap(doc.nodes[a2.newNodeId]?.position)

        // Move a1 freely
        doc = MindmapOperations.setNodePosition(
            in: doc,
            nodeId: a1.newNodeId,
            position: CanvasPoint(x: origA1.x + 60, y: origA1.y - 40)
        )
        XCTAssertTrue(MindmapOperations.hasManualPositions(in: doc))
        XCTAssertEqual(doc.nodes[a1.newNodeId]?.manualPosition, true)
        XCTAssertEqual(doc.nodes[a1.newNodeId]?.position, CanvasPoint(x: origA1.x + 60, y: origA1.y - 40))

        // Move parent a with subtree -> both manual a1 and auto a2 shift by (+90, +30)
        doc = MindmapOperations.setNodePosition(
            in: doc,
            nodeId: a.newNodeId,
            position: CanvasPoint(x: origA.x + 90, y: origA.y + 30),
            moveSubtree: true
        )
        XCTAssertEqual(doc.nodes[a1.newNodeId]?.position, CanvasPoint(x: origA1.x + 150, y: origA1.y - 10))
        XCTAssertEqual(doc.nodes[a2.newNodeId]?.position, CanvasPoint(x: origA2.x + 90, y: origA2.y + 30))

        // Codable roundtrip preserves manualPosition
        let encoded = try JSONEncoder().encode(doc)
        let decoded = try JSONDecoder().decode(MindmapDocument.self, from: encoded)
        XCTAssertEqual(decoded.nodes[a.newNodeId]?.manualPosition, true)
        XCTAssertNil(decoded.nodes[doc.rootId]?.manualPosition)

        // Reset layout restores all nodes and clears manualPosition
        doc = MindmapOperations.resetLayout(in: doc)
        XCTAssertFalse(MindmapOperations.hasManualPositions(in: doc))
        XCTAssertEqual(doc.nodes[doc.rootId]?.position, .zero)
    }
}
