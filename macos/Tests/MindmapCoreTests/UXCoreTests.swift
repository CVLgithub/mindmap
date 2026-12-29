import Foundation
import XCTest
@testable import MindmapCore

final class UXCoreTests: XCTestCase {

    // MARK: - CameraMath (D-02, S5-09, S6-02, S6-11)

    func testInitialCameraAndFitZoomLimits() {
        let small = MindmapOperations.createMindmap(id: "small", title: "Kurz")
        let viewport = CanvasSize(width: 1280, height: 800)
        let insets = CameraMath.Insets(top: 64, left: 260, bottom: 76, right: 32)
        let smallCam = CameraMath.initialCamera(for: small, viewport: viewport, insets: insets)
        XCTAssertGreaterThanOrEqual(smallCam.zoom, 0.60)
        XCTAssertLessThanOrEqual(smallCam.zoom, 1.0)

        // Build a wide/tall map whose full fit would be ~18%
        var huge = MindmapOperations.createMindmap(id: "huge", title: "Sehr groß")
        for b in 1...16 {
            let br = MindmapOperations.addChild(in: huge, parentId: huge.rootId, text: "Hauptast \(b)")!
            huge = br.document
            for c in 1...8 {
                let ch = MindmapOperations.addChild(in: huge, parentId: br.newNodeId, text: "Detailpunkt \(b).\(c) mit Text")!
                huge = ch.document
            }
        }
        let hugeInitial = CameraMath.initialCamera(for: huge, viewport: viewport, insets: insets)
        XCTAssertEqual(hugeInitial.zoom, 0.60, accuracy: 0.001, "Initial view never goes below 60%")
        // Root (0, 0) must sit in the center of the visible area
        let expectedCenterX = insets.left + (viewport.width - insets.left - insets.right) / 2
        let expectedCenterY = insets.top + (viewport.height - insets.top - insets.bottom) / 2
        XCTAssertEqual(hugeInitial.origin.x, expectedCenterX, accuracy: 0.5)
        XCTAssertEqual(hugeInitial.origin.y, expectedCenterY, accuracy: 0.5)

        // Explicit "Einpassen" may go down to 10%
        let box = LayoutEngine.boundingBox(of: huge)
        let hugeFit = CameraMath.fitCamera(bounds: box, viewport: viewport, insets: insets)
        XCTAssertLessThan(hugeFit.zoom, 0.60)
        XCTAssertGreaterThanOrEqual(hugeFit.zoom, 0.10)
    }

    func testManualZoomStepsBelowMinimum() {
        // From below 25% (after fit), zoom in goes to 25% and zoom out does nothing (D-02)
        XCTAssertEqual(CameraMath.stepZoomIn(from: 0.15), 0.25, accuracy: 0.001)
        XCTAssertEqual(CameraMath.stepZoomOut(from: 0.15), 0.15, accuracy: 0.001)
        XCTAssertEqual(CameraMath.stepZoomOut(from: 0.25), 0.25, accuracy: 0.001)
        XCTAssertEqual(CameraMath.stepZoomIn(from: 1.0), 1.25, accuracy: 0.001)
        XCTAssertEqual(CameraMath.stepZoomOut(from: 1.0), 0.75, accuracy: 0.001)
    }

    func testWheelZoomFactorClampingAndNotches() {
        XCTAssertEqual(CameraMath.wheelZoomFactor(deltaY: 500, hasPreciseDeltas: true), 1.25, accuracy: 0.001)
        XCTAssertEqual(CameraMath.wheelZoomFactor(deltaY: -500, hasPreciseDeltas: true), 0.80, accuracy: 0.001)
        XCTAssertEqual(CameraMath.wheelZoomFactor(deltaY: 1, hasPreciseDeltas: false), 1.1, accuracy: 0.001)
        XCTAssertEqual(CameraMath.wheelZoomFactor(deltaY: -1, hasPreciseDeltas: false), 1.0 / 1.1, accuracy: 0.001)
    }

    func testRevealCameraShiftsMinimallyAndRespectsMinZoom() {
        let viewport = CanvasSize(width: 1000, height: 700)
        let insets = CameraMath.Insets(top: 64, left: 260, bottom: 76, right: 32)
        let cam = CameraMath.Camera(origin: CanvasPoint(x: 600, y: 350), zoom: 1.0)

        // Already inside -> returns nil
        let insideRect = CanvasRect(left: -50, top: -20, right: 50, bottom: 20)
        XCTAssertNil(CameraMath.revealCamera(current: cam, nodeRect: insideRect, viewport: viewport, insets: insets))

        // Far right -> shifts left just enough so right edge sits at (1000 - 32 - 24) = 944
        let farRight = CanvasRect(left: 500, top: -20, right: 640, bottom: 20)
        let moved = CameraMath.revealCamera(current: cam, nodeRect: farRight, viewport: viewport, insets: insets)
        XCTAssertNotNil(moved)
        XCTAssertEqual(moved!.zoom, 1.0)
        let newScreenRight = farRight.right * moved!.zoom + moved!.origin.x
        XCTAssertEqual(newScreenRight, 1000 - 32 - 24, accuracy: 0.5)

        // Zoomed out -> minZoom 0.75 raises zoom
        let lowCam = CameraMath.Camera(origin: CanvasPoint(x: 600, y: 350), zoom: 0.4)
        let jumped = CameraMath.revealCamera(current: lowCam, nodeRect: insideRect, viewport: viewport, insets: insets, minZoom: 0.75)
        XCTAssertEqual(jumped?.zoom ?? 0, 0.75, accuracy: 0.001)
    }

    func testClampOriginKeepsMapVisible() {
        let docBounds = CanvasRect(left: -200, top: -100, right: 200, bottom: 100)
        let viewport = CanvasSize(width: 1000, height: 700)
        let farOff = CanvasPoint(x: -5000, y: 5000)
        let clamped = CameraMath.clampOrigin(farOff, zoom: 1.0, docBounds: docBounds, viewport: viewport, minVisible: 80)
        XCTAssertGreaterThanOrEqual(clamped.x + docBounds.right, 80)
        XCTAssertLessThanOrEqual(clamped.y + docBounds.top, viewport.height - 80)
    }

    func testToolbarCenterXNeverEntersSidebar() {
        XCTAssertEqual(CameraMath.toolbarCenterX(windowWidth: 900, toolbarWidth: 436), 478, accuracy: 0.1)
        XCTAssertEqual(CameraMath.toolbarCenterX(windowWidth: 1280, toolbarWidth: 436), 640, accuracy: 0.1)
    }

    // MARK: - ServerURLNormalizer (S6-04)

    func testServerURLNormalizationAndValidation() {
        XCTAssertEqual(ServerURLNormalizer.normalize("  mindmap.example/  "), .success("https://mindmap.example"))
        XCTAssertEqual(ServerURLNormalizer.normalize("http://127.0.0.1:8198///"), .success("http://127.0.0.1:8198"))
        XCTAssertEqual(ServerURLNormalizer.normalize("localhost:8109"), .success("https://localhost:8109"))
        XCTAssertEqual(ServerURLNormalizer.normalize("abc"), .failure(.invalidHost))
        XCTAssertEqual(ServerURLNormalizer.normalize(""), .failure(.empty))
        XCTAssertEqual(ServerURLNormalizer.normalize("ftp://example.com"), .failure(.invalidScheme))
        XCTAssertEqual(ServerURLNormalizer.normalize("https://my server.example"), .failure(.invalidHost))
    }

    // MARK: - VersionCompare & RestoreBranch (S6-06)

    func testVersionCompareAndRestoreBranch() throws {
        var base = MindmapOperations.createMindmap(id: "m1", title: "Physik")
        let b1 = try XCTUnwrap(MindmapOperations.addChild(in: base, parentId: base.rootId, text: "Mechanik"))
        base = b1.document
        let c1 = try XCTUnwrap(MindmapOperations.addChild(in: base, parentId: b1.newNodeId, text: "Kinematik"))
        base = c1.document
        let c2 = try XCTUnwrap(MindmapOperations.addChild(in: base, parentId: b1.newNodeId, text: "Dynamik"))
        base = c2.document
        let c3 = try XCTUnwrap(MindmapOperations.addChild(in: base, parentId: c2.newNodeId, text: "Newton"))
        base = c3.document

        // Current deleted c2 (and child c3) and renamed c1
        var current = MindmapOperations.deleteNode(in: base, nodeId: c2.newNodeId).document
        current = MindmapOperations.renameNode(in: current, nodeId: c1.newNodeId, text: "Kinematik neu")

        let cmp = VersionCompare.compare(here: current, there: base)
        XCTAssertTrue(cmp.onlyThere.contains(c2.newNodeId))
        XCTAssertTrue(cmp.onlyThere.contains(c3.newNodeId))
        XCTAssertTrue(cmp.different.contains(c1.newNodeId))
        XCTAssertTrue(cmp.summary.contains("nur dort: 2 Knoten"))
        XCTAssertTrue(cmp.summary.contains("verschieden: 1 Knoten"))

        // Missing nodes from base compared to current
        let missing = VersionCompare.missingNodes(in: base, comparedTo: current)
        XCTAssertEqual(missing.all, Set([c2.newNodeId, c3.newNodeId]))
        XCTAssertEqual(missing.tops, Set([c2.newNodeId]))

        // History preview marks c2 as removed & missingTop
        let preview = VersionCompare.buildTreePreview(for: base, comparingWith: current, mode: .history)
        let c2Row = preview.rows.first(where: { $0.nodeId == c2.newNodeId })
        XCTAssertEqual(c2Row?.marker, .removed)
        XCTAssertEqual(c2Row?.isMissingTop, true)
        XCTAssertNotNil(preview.firstMissingRowIndex)

        // Restore branch brings c2 + c3 back right after c1
        let restored = VersionCompare.restoreBranch(into: current, from: base, nodeId: c2.newNodeId)
        XCTAssertNotNil(restored.nodes[c2.newNodeId])
        XCTAssertNotNil(restored.nodes[c3.newNodeId])
        XCTAssertEqual(restored.nodes[b1.newNodeId]?.childIds, [c1.newNodeId, c2.newNodeId])
        // Current's rename of c1 is untouched
        XCTAssertEqual(restored.nodes[c1.newNodeId]?.text, "Kinematik neu")
    }

    func testHistoryChangesTextAndDayGrouping() {
        XCTAssertEqual(
            VersionCompare.changesText(for: HistoryChanges(removed: 12, added: 3, changed: 0)),
            "danach 12 Knoten entfernt, 3 hinzugefügt"
        )
        XCTAssertNil(VersionCompare.changesText(for: HistoryChanges(removed: 0, added: 0, changed: 0)))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = MindmapIdentifiers.parseISOTimestamp("2026-12-29T15:00:00.000Z")!
        let versions = [
            HistoryVersionInfo(versionId: "v3", revision: 3, savedAt: "2026-12-29T14:00:00.000Z", title: "M", nodeCount: 10),
            HistoryVersionInfo(versionId: "v2", revision: 2, savedAt: "2026-12-28T18:00:00.000Z", title: "M", nodeCount: 12),
            HistoryVersionInfo(versionId: "v1", revision: 1, savedAt: "2026-12-26T10:00:00.000Z", title: "M", nodeCount: 8)
        ]
        let groups = VersionCompare.groupByDay(versions, now: now, calendar: cal)
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups[0].dayLabel, "Heute")
        XCTAssertEqual(groups[1].dayLabel, "Gestern")
        XCTAssertTrue(groups[2].dayLabel.contains("26.12.2026"))
    }

    // MARK: - MapList, Pinning & Dot Color (S6-09)

    func testMapSummaryBackwardCompatAndDotColor() throws {
        // Older server response without pinned/branchColors/taskDone/taskTotal
        let legacyJSON = """
        {"id":"map_alpha","title":"Mechanik","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-02T00:00:00Z","revision":2,"nodeCount":5}
        """
        let legacy = try JSONDecoder().decode(MapSummary.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacy.pinned)
        XCTAssertTrue(legacy.branchColors.isEmpty)
        XCTAssertEqual(legacy.dotColor, MapList.stableColor(forMapId: "map_alpha"))

        // New server response with branchColors
        let modernJSON = """
        {"id":"map_alpha","title":"Mechanik","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-02T00:00:00Z","revision":2,"nodeCount":5,"pinned":true,"branchColors":["green","red"],"taskDone":3,"taskTotal":5}
        """
        let modern = try JSONDecoder().decode(MapSummary.self, from: Data(modernJSON.utf8))
        XCTAssertTrue(modern.pinned)
        XCTAssertEqual(modern.dotColor, .green)
        XCTAssertEqual(modern.taskDone, 3)
        XCTAssertEqual(modern.taskTotal, 5)
    }

    func testMapSectionsOrderingAndNumericSort() {
        let maps = [
            MapSummary(id: "k10", title: "Kapitel 10", createdAt: "", updatedAt: "2026-01-01T00:00:00Z", revision: 1, nodeCount: 2),
            MapSummary(id: "k2", title: "Kapitel 2", createdAt: "", updatedAt: "2026-01-02T00:00:00Z", revision: 1, nodeCount: 2),
            MapSummary(id: "pin1", title: "Z-Klausur", createdAt: "", updatedAt: "2026-01-03T00:00:00Z", revision: 1, nodeCount: 2, pinned: true),
            MapSummary(id: "schnellnotizen", title: "Schnellnotizen", createdAt: "", updatedAt: "2026-01-04T00:00:00Z", revision: 1, nodeCount: 2),
            MapSummary(id: "a1", title: "Analysis", createdAt: "", updatedAt: "2026-01-05T00:00:00Z", revision: 1, nodeCount: 2),
            MapSummary(id: "o1", title: "Optik", createdAt: "", updatedAt: "2026-01-06T00:00:00Z", revision: 1, nodeCount: 2)
        ]
        let sections = MapList.sections(maps: maps, openedIds: ["pin1", "o1", "k2"])
        XCTAssertEqual(sections.pinned.map { $0.id }, ["schnellnotizen", "pin1"])
        // pin1 is pinned so excluded from recent; total >= 6 so recent is shown
        XCTAssertEqual(sections.recent.map { $0.id }, ["o1", "k2"])
        // Numeric sort: Kapitel 2 before Kapitel 10
        let k2Idx = sections.all.firstIndex(where: { $0.id == "k2" })!
        let k10Idx = sections.all.firstIndex(where: { $0.id == "k10" })!
        XCTAssertLessThan(k2Idx, k10Idx)
    }

    // MARK: - Operations: Root Title Preservation, Search, Outline Indent/Outdent, Copy/Paste/Duplicate

    func testRootRenameDoesNotOverwriteCustomMapTitle() {
        var doc = MindmapOperations.createMindmap(id: "m1", title: "Eigener Titel", rootText: "Zentrum")
        doc = MindmapOperations.renameNode(in: doc, nodeId: doc.rootId, text: "Zentrum neu")
        XCTAssertEqual(doc.title, "Eigener Titel", "Custom map title must stay unchanged")

        var synced = MindmapOperations.createMindmap(id: "m2", title: "Mechanik")
        synced = MindmapOperations.renameNode(in: synced, nodeId: synced.rootId, text: "Mechanik II")
        XCTAssertEqual(synced.title, "Mechanik II", "Synced title follows root rename")
    }

    func testSearchNodesFindsCollapsedAndNotesAndExpandsAncestors() throws {
        var doc = MindmapOperations.createMindmap(id: "s", title: "Physik")
        let b = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Optik"))
        doc = b.document
        let c = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: b.newNodeId, text: "Linse"))
        doc = c.document
        doc = MindmapOperations.setNodeNote(in: doc, nodeId: c.newNodeId, note: "Brennweite f")
        doc = MindmapOperations.setCollapsed(in: doc, nodeId: b.newNodeId, collapsed: true)

        XCTAssertEqual(MindmapOperations.searchNodes(in: doc, query: "brennweite"), [c.newNodeId])
        XCTAssertFalse(MindmapOperations.visibleNodeIds(in: doc).contains(c.newNodeId))

        let expanded = MindmapOperations.expandAncestors(of: c.newNodeId, in: doc)
        XCTAssertTrue(expanded.didExpand)
        XCTAssertTrue(MindmapOperations.visibleNodeIds(in: expanded.document).contains(c.newNodeId))
    }

    func testOutlineIndentAndOutdent() throws {
        var doc = MindmapOperations.createMindmap(id: "o", title: "Root")
        let a = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "A"))
        doc = a.document
        let b = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "B"))
        doc = b.document

        XCTAssertNil(MindmapOperations.indentNode(in: doc, nodeId: a.newNodeId), "First child cannot indent")
        let indented = try XCTUnwrap(MindmapOperations.indentNode(in: doc, nodeId: b.newNodeId))
        XCTAssertEqual(indented.nodes[b.newNodeId]?.parentId, a.newNodeId)

        let outdented = try XCTUnwrap(MindmapOperations.outdentNode(in: indented, nodeId: b.newNodeId))
        XCTAssertEqual(outdented.nodes[b.newNodeId]?.parentId, doc.rootId)
        XCTAssertEqual(outdented.nodes[doc.rootId]?.childIds, [a.newNodeId, b.newNodeId])
    }

    func testSubtreeCopyPasteDuplicateAndPasteTextLines() throws {
        var doc = MindmapOperations.createMindmap(id: "cp", title: "Root")
        let a = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Ast A"))
        doc = a.document
        let a1 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: a.newNodeId, text: "Kind 1"))
        doc = a1.document
        doc = MindmapOperations.toggleTaskChecked(in: doc, nodeId: a1.newNodeId)
        doc = MindmapOperations.setNodeNote(in: doc, nodeId: a1.newNodeId, note: "Wichtig")

        // Tab-indented plain text
        XCTAssertEqual(MindmapOperations.serializeSubtreeAsText(in: doc, nodeId: a.newNodeId), "Ast A\n\tKind 1")

        // Duplicate
        let dup = try XCTUnwrap(MindmapOperations.duplicateNode(in: doc, nodeId: a.newNodeId))
        doc = dup.document
        XCTAssertEqual(doc.nodes[doc.rootId]?.childIds.count, 2)
        let dupChildId = try XCTUnwrap(doc.nodes[dup.newNodeId]?.childIds.first)
        XCTAssertEqual(doc.nodes[dupChildId]?.text, "Kind 1")
        XCTAssertEqual(doc.nodes[dupChildId]?.task?.checked, true)
        XCTAssertEqual(doc.nodes[dupChildId]?.note, "Wichtig")

        // Paste plain text lines with checkboxes and indentation
        let pastedText = """
        - [x] Eins
          - [ ] Unterpunkt
        • Zwei
        """
        let res = MindmapOperations.pasteTextLines(into: doc, parentId: a.newNodeId, text: pastedText)
        XCTAssertEqual(res.insertedCount, 3)
        let firstId = try XCTUnwrap(res.firstInsertedId)
        XCTAssertEqual(res.document.nodes[firstId]?.text, "Eins")
        XCTAssertEqual(res.document.nodes[firstId]?.task?.checked, true)
        let subId = try XCTUnwrap(res.document.nodes[firstId]?.childIds.first)
        XCTAssertEqual(res.document.nodes[subId]?.text, "Unterpunkt")
        XCTAssertEqual(res.document.nodes[subId]?.task?.checked, false)
    }

    func testUndoHistoryActionNamesSelectionAndDiscardLastStep() {
        var h = UndoHistory(initial: "v0")
        h.push("v1", actionName: "Umbenennen", selectionBefore: "n1", selectionAfter: "n1")
        h.push("v2", actionName: "Löschen", selectionBefore: "n2", selectionAfter: "root")

        XCTAssertEqual(h.undoActionName, "Löschen")
        let u1 = h.undoWithSelection()
        XCTAssertEqual(u1?.value, "v1")
        XCTAssertEqual(u1?.selection, "n2")
        XCTAssertEqual(h.redoActionName, "Löschen")
        XCTAssertEqual(h.undoActionName, "Umbenennen")

        let r1 = h.redoWithSelection()
        XCTAssertEqual(r1?.value, "v2")
        XCTAssertEqual(r1?.selection, "root")

        // Discard last step removes without leaving redo
        let discarded = h.discardLastStep()
        XCTAssertEqual(discarded?.value, "v1")
        XCTAssertEqual(discarded?.selection, "n2")
        XCTAssertFalse(h.canRedo)
    }

    func testRootNodeCanBeCollapsedAndExpandedAndDuplicateCrossLinksAreRejected() throws {
        var doc = MindmapOperations.createMindmap(id: "m1", title: "Mechanik")
        let a = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "A"))
        doc = a.document
        let b = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "B"))
        doc = b.document

        // S7-05: A map collapsed on the root node in Web can be expanded (and collapsed) on Mac.
        let collapsed = MindmapOperations.setCollapsed(in: doc, nodeId: doc.rootId, collapsed: true)
        XCTAssertEqual(collapsed.nodes[doc.rootId]?.collapsed, true)
        XCTAssertEqual(MindmapOperations.visibleNodeIds(in: collapsed), Set([doc.rootId]))

        let reopened = MindmapOperations.toggleCollapse(in: collapsed, nodeId: doc.rootId)
        XCTAssertEqual(reopened.nodes[doc.rootId]?.collapsed, false)
        XCTAssertTrue(MindmapOperations.visibleNodeIds(in: reopened).contains(a.newNodeId))

        // S7-10: Duplicate cross-link in either direction is rejected.
        let firstLink = try XCTUnwrap(MindmapOperations.addCrossLink(in: reopened, fromId: a.newNodeId, toId: b.newNodeId))
        XCTAssertNil(MindmapOperations.addCrossLink(in: firstLink.document, fromId: a.newNodeId, toId: b.newNodeId))
        XCTAssertNil(MindmapOperations.addCrossLink(in: firstLink.document, fromId: b.newNodeId, toId: a.newNodeId))
    }

    func testAccessibleNodeLabelAndTooltipSplitMatchWeb() throws {
        var doc = MindmapOperations.createMindmap(id: "m1", title: "Mechanik")
        let branch = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Kraft $F = m \\cdot a$"))
        doc = MindmapOperations.toggleNodeTask(in: branch.document, nodeId: branch.newNodeId)
        doc = MindmapOperations.setNodeNote(in: doc, nodeId: branch.newNodeId, note: "Wichtig")

        let c1 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: branch.newNodeId, text: "Reibung"))
        doc = MindmapOperations.toggleNodeTask(in: c1.document, nodeId: c1.newNodeId)
        doc = MindmapOperations.toggleTaskChecked(in: doc, nodeId: c1.newNodeId)

        let c2 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: branch.newNodeId, text: "Federkraft"))
        doc = MindmapOperations.toggleNodeTask(in: c2.document, nodeId: c2.newNodeId)

        let c3 = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: c2.newNodeId, text: "Hooke"))
        doc = MindmapOperations.setCollapsed(in: c3.document, nodeId: branch.newNodeId, collapsed: true)

        XCTAssertEqual(
            MindmapOperations.accessibleNodeLabel(in: doc, nodeId: branch.newNodeId),
            "Kraft F = m \\cdot a, Aufgabe offen, 1 von 2 erledigt, Notiz, eingeklappt, 3 verborgen"
        )
        XCTAssertEqual(
            MindmapOperations.accessibleNodeLabel(in: doc, nodeId: c1.newNodeId),
            "Reibung, Aufgabe erledigt"
        )

        let split = MindmapOperations.splitTooltip("Rückgängig (⌘Z)")
        XCTAssertEqual(split.label, "Rückgängig")
        XCTAssertEqual(split.shortcut, "⌘Z")

        let plain = MindmapOperations.splitTooltip("Verlauf")
        XCTAssertEqual(plain.label, "Verlauf")
        XCTAssertNil(plain.shortcut)
    }
}
