import Foundation
import XCTest
@testable import MindmapCore

/// The optimised functions against the versions from before (`Referenz/`): same input, same result.
final class PerformanceParityTests: XCTestCase {
    private let now = "2026-12-31T12:00:00.000Z"
    private let later = "2026-12-31T12:00:01.000Z"

    private static let texts = [
        "Kraft", "Übung 3", "Zeile eins\nZeile zwei", "Windows\r\nUmbruch\r\n", "", " ", "a\rb",
        "Ein ziemlich langer Text, der auf jeden Fall umbrechen muss, weil er breiter als der Knoten ist",
        "Energie $E = m c^2$", "$$\\int_{0}^{\\infty} x \\, dx$$", "Ohne Formel \\frac{1}{2}", "Preis 5 $", "Größe 🚀 läuft"
    ]

    // MARK: - Random maps

    private func randomMap(_ rng: inout SeededGenerator, nodeCount: Int, manualPercent: Int) -> MindmapDocument {
        var nodes: [String: MindmapNode] = [:]
        var ids = ["root"]
        nodes["root"] = MindmapNode(
            id: "root", parentId: nil, text: "Testkarte", collapsed: rng.chance(3), side: .center,
            position: .zero, size: CanvasSize(width: 176, height: 58), createdAt: now, updatedAt: now
        )
        for i in 1..<max(2, nodeCount) {
            let id = "n\(i)"
            let parentId = rng.chance(20) ? "root" : ids[Int.random(in: max(0, ids.count - 12)..<ids.count, using: &rng)]
            let side: NodeSide? = parentId == "root"
                ? rng.pick([.left, .right, .right, .left, nil])
                : nodes[parentId]?.side
            var node = MindmapNode(
                id: id, parentId: parentId, text: rng.pick(Self.texts), side: side,
                position: .zero, size: CanvasSize(width: 140, height: 42), createdAt: now, updatedAt: now
            )
            node.collapsed = rng.chance(12)
            if rng.chance(20) { node.task = NodeTask(checked: rng.chance(50)) }
            if rng.chance(10) { node.color = rng.pick(NodeColorId.allCases) }
            if rng.chance(10) { node.note = "Notiz zu \(id)" }
            if rng.chance(8) { node.paperlessLinks = [PaperlessLink(documentId: i, title: "Dokument \(i)")] }
            if rng.chance(manualPercent) {
                node.manualPosition = true
                node.position = CanvasPoint(
                    x: Double.random(in: -900...900, using: &rng), y: Double.random(in: -900...900, using: &rng)
                )
            }
            nodes[id] = node
            nodes[parentId]?.childIds.append(id)
            ids.append(id)
        }
        if rng.chance(manualPercent) {
            nodes["root"]?.manualPosition = true
            nodes["root"]?.position = CanvasPoint(x: 37.5, y: -12.25)
        }
        var doc = MindmapDocument(
            id: "paritaet", title: "Testkarte", createdAt: now, updatedAt: now, rootId: "root", nodes: nodes
        )
        doc.layout.direction = rng.chance(70) ? .balanced : .right
        doc.layout.verticalGap = rng.pick([4, 16, 21.3])
        doc.layout.horizontalGap = rng.pick([10, 48, 88.7])
        for id in ids {
            guard let node = nodes[id] else { continue }
            let size = LegacyLayoutEngine.estimateNodeSize(
                text: node.text,
                depth: LegacyMindmapOperations.nodeDepth(in: doc, nodeId: id),
                hasTask: node.task != nil,
                hasProgressPill: LegacyMindmapOperations.taskProgress(in: doc, for: id).total > 0,
                attachmentCount: node.attachments.count,
                paperlessLinkCount: node.paperlessLinks.count
            )
            doc.nodes[id]?.size = size
        }
        return doc
    }

    /// Reports the first differing node instead of printing two whole maps.
    private func assertSame(
        _ new: MindmapDocument, _ old: MindmapDocument, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard new != old else { return }
        let ids = Set(new.nodes.keys).union(old.nodes.keys).sorted()
        let first = ids.first { new.nodes[$0] != old.nodes[$0] }
        XCTFail(
            "\(what): \(first ?? "Kopfdaten") neu \(String(describing: first.flatMap { new.nodes[$0] })) "
                + "alt \(String(describing: first.flatMap { old.nodes[$0] }))",
            file: file, line: line
        )
    }

    // MARK: - Layout

    func testLayoutMatchesReferenceWithAndWithoutManualPositions() {
        for manualPercent in [0, 15, 60] {
            var rng = SeededGenerator(seed: UInt64(100 + manualPercent))
            for round in 0..<60 {
                let doc = randomMap(&rng, nodeCount: Int.random(in: 1...140, using: &rng), manualPercent: manualPercent)
                let old = LegacyLayoutEngine.computeLayout(doc)
                let shared = LayoutEngine.computeLayout(doc)
                assertSame(shared, old, "Layout \(manualPercent) % frei, Runde \(round)")
                // Storage that nobody else holds takes another path when writing
                var own = doc
                own.nodes["root"]?.updatedAt = later
                own.nodes["root"]?.updatedAt = now
                LayoutEngine.computeLayout(in: &own)
                assertSame(own, old, "Layout an Ort und Stelle, Runde \(round)")
                XCTAssertEqual(LayoutEngine.computeLayout(old), old, "Ein zweites Layout ändert nichts")

                XCTAssertEqual(LayoutEngine.boundingBox(of: old), LegacyLayoutEngine.boundingBox(of: old))
                XCTAssertEqual(MindmapOperations.visibleNodeIds(in: old), LegacyMindmapOperations.visibleNodeIds(in: old))
            }
        }
    }

    func testLayoutEstimatesMissingSizesLikeReference() {
        var rng = SeededGenerator(seed: 7)
        for _ in 0..<30 {
            var doc = randomMap(&rng, nodeCount: 50, manualPercent: 10)
            for id in doc.nodes.keys.sorted() where rng.chance(30) { doc.nodes[id]?.size = CanvasSize(width: 0, height: 0) }
            assertSame(LayoutEngine.computeLayout(doc), LegacyLayoutEngine.computeLayout(doc), "Fehlende Größen")
        }
    }

    func testEstimateNodeSizeMatchesReference() {
        var rng = SeededGenerator(seed: 11)
        var texts = Self.texts + ["\n", "\r\n", "\r\r\n", "ä\r\nö", "\\sum ohne Dollar", "\\$5 und $x$", "e\u{301}\nx"]
        let parts = texts
        for _ in 0..<600 {
            texts.append((0..<Int.random(in: 1...6, using: &rng)).map { _ in rng.pick(parts) }.joined())
        }
        for text in texts {
            for depth in 0...2 {
                XCTAssertEqual(
                    LayoutEngine.estimateNodeSize(text: text, depth: depth, hasTask: depth == 1, hasProgressPill: true),
                    LegacyLayoutEngine.estimateNodeSize(text: text, depth: depth, hasTask: depth == 1, hasProgressPill: true),
                    text.debugDescription
                )
            }
        }
    }

    // MARK: - Tree operations

    func testTreeMetricsMatchReference() {
        var rng = SeededGenerator(seed: 21)
        for _ in 0..<40 {
            var doc = randomMap(&rng, nodeCount: 90, manualPercent: 0)
            // A branch that is not connected to the root
            doc.nodes["lose"] = MindmapNode(id: "lose", parentId: nil, childIds: ["lose2"], text: "", createdAt: now, updatedAt: now)
            doc.nodes["lose2"] = MindmapNode(
                id: "lose2", parentId: "lose", text: "", task: NodeTask(checked: true), createdAt: now, updatedAt: now
            )
            let metrics = MindmapOperations.computeTreeMetrics(for: doc)
            XCTAssertEqual(metrics.count, doc.nodes.count)
            for id in doc.nodes.keys {
                let progress = LegacyMindmapOperations.taskProgress(in: doc, for: id)
                XCTAssertEqual(metrics[id]?.depth, LegacyMindmapOperations.nodeDepth(in: doc, nodeId: id), id)
                XCTAssertEqual(metrics[id]?.progress, progress, id)
                XCTAssertEqual(MindmapOperations.hasTaskDescendant(in: doc, for: id), progress.total > 0, id)
            }
        }
    }

    func testKeyboardNavigationMatchesReference() {
        var rng = SeededGenerator(seed: 31)
        for _ in 0..<40 {
            let doc = randomMap(&rng, nodeCount: 80, manualPercent: 10)
            for id in doc.nodes.keys {
                for direction in [NavigationDirection.up, .down, .left, .right] {
                    XCTAssertEqual(
                        MindmapOperations.findNextNode(in: doc, from: id, direction: direction),
                        LegacyMindmapOperations.findNextNode(in: doc, from: id, direction: direction)
                    )
                }
            }
        }
    }

    /// Long random editing sessions. Every step is compared, and the next one builds on its result.
    func testRandomEditingSessionsMatchReference() {
        for manualPercent in [0, 25] {
            for session in 0..<12 {
                var rng = SeededGenerator(seed: UInt64(1000 * manualPercent + session))
                var doc = LegacyLayoutEngine.computeLayout(randomMap(&rng, nodeCount: 60, manualPercent: manualPercent))
                for step in 0..<60 {
                    let (name, new, old) = randomEdit(on: doc, step: step, manual: manualPercent > 0, rng: &rng)
                    assertSame(new, old, "\(name), Sitzung \(session), Schritt \(step)")
                    guard new == old else { return }
                    doc = old
                }
            }
        }
    }

    // MARK: - Undo history

    /// Runs the same random session through both histories and compares everything they answer.
    func testDocumentUndoHistoryMatchesWholeCopies() {
        for (session, capacity) in [200, 200, 200, 7, 1].enumerated() {
            var rng = SeededGenerator(seed: UInt64(77 + session))
            let start = LayoutEngine.computeLayout(randomMap(&rng, nodeCount: 60, manualPercent: 25))
            var new = DocumentUndoHistory(initial: start, capacity: capacity)
            var old = UndoHistory(initial: start, capacity: capacity)

            for step in 0..<260 {
                let selection: String? = rng.chance(80) ? rng.pick(old.current.nodes.keys.sorted()) : nil
                let name: String? = rng.chance(80) ? "Schritt \(step)" : nil
                let info = "Sitzung \(session), Schritt \(step)"
                switch Int.random(in: 0..<20, using: &rng) {
                case 0..<9:
                    let next = randomEdit(on: old.current, step: step, manual: true, rng: &rng).2
                    let known = next != old.current && rng.chance(50)
                    XCTAssertEqual(
                        new.push(next, actionName: name, selectionBefore: selection, selectionAfter: next.rootId, assumeChanged: known),
                        old.push(next, actionName: name, selectionBefore: selection, selectionAfter: next.rootId), info)
                case 9, 10:
                    let next = randomEdit(on: old.current, step: step, manual: true, rng: &rng).2
                    XCTAssertEqual(new.extendLastStep(to: next, actionName: name, selectionAfter: selection),
                                   old.extendLastStep(to: next, actionName: name, selectionAfter: selection), info)
                case 11:
                    var next = old.current
                    next.revision += 1
                    new.replaceCurrent(next)
                    old.replaceCurrent(next)
                case 12:
                    assertSameStep(new.discardLastStep(), old.discardLastStep(), info)
                case 13..<17:
                    for _ in 0..<Int.random(in: 1...12, using: &rng) {
                        assertSameStep(new.undoWithSelection(), old.undoWithSelection(), info)
                    }
                case 17, 18:
                    for _ in 0..<Int.random(in: 1...12, using: &rng) {
                        assertSameStep(new.redoWithSelection(), old.redoWithSelection(), info)
                    }
                default:
                    guard rng.chance(10) else { continue }
                    new.reset(to: start)
                    old.reset(to: start)
                }
                XCTAssertTrue(new.current == old.current, info)
                XCTAssertEqual([new.undoCount, new.redoCount], [old.undoCount, old.redoCount], info)
                XCTAssertEqual([new.undoActionName, new.redoActionName], [old.undoActionName, old.redoActionName], info)
                XCTAssertEqual([new.canUndo, new.canRedo], [old.canUndo, old.canRedo], info)
            }
            while old.canUndo { assertSameStep(new.undoWithSelection(), old.undoWithSelection(), "Ende") }
            XCTAssertFalse(new.canUndo)
            while old.canRedo { assertSameStep(new.redoWithSelection(), old.redoWithSelection(), "Ende") }
            XCTAssertFalse(new.canRedo)
        }
    }

    func testDocumentUndoHistoryStoresOnlyWhatChanged() {
        var rng = SeededGenerator(seed: 5)
        var doc = LayoutEngine.computeLayout(randomMap(&rng, nodeCount: 300, manualPercent: 0))
        var history = DocumentUndoHistory(initial: doc)
        for step in 0..<50 {
            doc.nodes["root"]?.note = "Notiz \(step)"
            history.push(doc)
        }
        // The newest of the 50 steps is kept whole, all others only store the changed root
        XCTAssertEqual(history.storedNodeCount, 49)
        for _ in 0..<50 { history.undo() }
        XCTAssertEqual(history.storedNodeCount, 49)
    }

    /// Growing arrays reserve up to twice of what they hold, and each of them stays for many steps.
    func testPatchReservesOnlyWhatItStores() {
        let source = SyntheticMindmapGenerator.generate(nodeCount: 3000).document
        var target = source
        for (index, id) in source.nodes.keys.sorted().enumerated() where id != source.rootId {
            switch index {
            case 0..<700: target.nodes[id]?.text += "!"
            case 700..<1400: target.nodes[id]?.position.x += 1
            case 1400..<2100: target.nodes[id] = nil
            default: break
            }
        }
        let patch = MindmapDocumentPatch(from: source, to: target)
        XCTAssertGreaterThan(patch.storedNodeCount, 2000)
        XCTAssertLessThan(patch.reservedNodeCount, patch.storedNodeCount * 9 / 8 + 24)
        XCTAssertTrue(patch.apply(to: source) == target)
    }

    private func assertSameStep(
        _ new: (value: MindmapDocument, selection: String?)?,
        _ old: (value: MindmapDocument, selection: String?)?,
        _ info: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(new?.value == old?.value, info, file: file, line: line)
        XCTAssertEqual(new?.selection, old?.selection, info, file: file, line: line)
    }

    private func randomEdit(
        on doc: MindmapDocument, step: Int, manual: Bool, rng: inout SeededGenerator
    ) -> (String, MindmapDocument, MindmapDocument) {
        typealias New = MindmapOperations
        typealias Old = LegacyMindmapOperations
        let ids = doc.nodes.keys.sorted()
        let id = rng.pick(ids)
        let other = rng.pick(ids)
        let text = rng.pick(Self.texts)
        let time = later
        func generator() -> () -> String {
            var n = 0
            return { n += 1; return "s\(step)_\(n)" }
        }
        switch Int.random(in: 0..<(manual ? 18 : 13), using: &rng) {
        case 0, 1:
            return ("Kind",
                    New.addChild(in: doc, parentId: id, text: text, now: time, idGenerator: generator())!.document,
                    Old.addChild(in: doc, parentId: id, text: text, now: time, idGenerator: generator())!.document)
        case 2:
            let before = rng.chance(50)
            return ("Daneben",
                    New.addSibling(in: doc, siblingId: id, before: before, text: text, now: time, idGenerator: generator())!.document,
                    Old.addSibling(in: doc, siblingId: id, before: before, text: text, now: time, idGenerator: generator())!.document)
        case 3:
            return ("Umbenennen", New.renameNode(in: doc, nodeId: id, text: text, now: time),
                    Old.renameNode(in: doc, nodeId: id, text: text, now: time))
        case 4:
            // Keep the map large enough
            guard doc.nodes.count > 25 else { return ("nichts", doc, doc) }
            let new = New.deleteNode(in: doc, nodeId: id, now: time)
            let old = Old.deleteNode(in: doc, nodeId: id, now: time)
            XCTAssertEqual(new.deletedCount, old.deletedCount)
            XCTAssertEqual(new.nextSelectionId, old.nextSelectionId)
            return ("Löschen", new.document, old.document)
        case 5, 6:
            let index: Int? = rng.chance(50) ? Int.random(in: 0...4, using: &rng) : nil
            let side: NodeSide? = rng.pick([nil, .left, .right])
            let new = New.moveNode(in: doc, nodeId: id, toParentId: other, index: index, side: side, now: time)
            let old = Old.moveNode(in: doc, nodeId: id, toParentId: other, index: index, side: side, now: time)
            XCTAssertEqual(new == nil, old == nil)
            return ("Umhängen", new ?? doc, old ?? doc)
        case 7:
            return ("Aufgabe", New.toggleNodeTask(in: doc, nodeId: id, now: time), Old.toggleNodeTask(in: doc, nodeId: id, now: time))
        case 8:
            return ("Abhaken", New.toggleTaskChecked(in: doc, nodeId: id, now: time), Old.toggleTaskChecked(in: doc, nodeId: id, now: time))
        case 9:
            return ("Einklappen", New.toggleCollapse(in: doc, nodeId: id, now: time), Old.toggleCollapse(in: doc, nodeId: id, now: time))
        case 10:
            guard doc.nodes.count < 160, let clip = New.copySubtree(in: doc, nodeId: id) else { return ("nichts", doc, doc) }
            let new = New.pasteSubtree(into: doc, parentId: other, afterSiblingId: nil, clipboard: clip, now: time, idGenerator: generator())!
            let old = Old.pasteSubtree(into: doc, parentId: other, afterSiblingId: nil, clipboard: clip, now: time, idGenerator: generator())!
            XCTAssertEqual(new.newRootId, old.newRootId)
            return ("Ast einfügen", new.document, old.document)
        case 11:
            let lines = "- eins\n  - [ ] zwei\n    drei\n  - vier\n- [x] fünf\n\t\tsechs\nsieben"
            let new = New.pasteTextLines(into: doc, parentId: id, text: lines, now: time, idGenerator: generator())
            let old = Old.pasteTextLines(into: doc, parentId: id, text: lines, now: time, idGenerator: generator())
            XCTAssertEqual(new.insertedCount, old.insertedCount)
            XCTAssertEqual(new.firstInsertedId, old.firstInsertedId)
            return ("Zeilen einfügen", new.document, old.document)
        case 12:
            let link = PaperlessLink(documentId: 9000 + step, title: "Beleg")
            return ("Dokument", New.addPaperlessLink(in: doc, nodeId: id, link: link, now: time),
                    Old.addPaperlessLink(in: doc, nodeId: id, link: link, now: time))
        case 13, 14:
            let position = CanvasPoint(x: Double.random(in: -700...700, using: &rng), y: Double.random(in: -700...700, using: &rng))
            let subtree = rng.chance(60)
            return ("Frei verschieben",
                    New.setNodePosition(in: doc, nodeId: id, position: position, moveSubtree: subtree, now: time),
                    Old.setNodePosition(in: doc, nodeId: id, position: position, moveSubtree: subtree, now: time))
        case 15:
            let subtree = rng.chance(50)
            return ("Position zurücksetzen",
                    New.resetNodePosition(in: doc, nodeId: id, includeSubtree: subtree, now: time),
                    Old.resetNodePosition(in: doc, nodeId: id, includeSubtree: subtree, now: time))
        case 16:
            let up = rng.chance(50)
            return ("Umsortieren", New.reorderSibling(in: doc, nodeId: id, moveUp: up, now: time),
                    Old.reorderSibling(in: doc, nodeId: id, moveUp: up, now: time))
        default:
            guard rng.chance(20) else { return ("nichts", doc, doc) }
            return ("Automatisch anordnen", New.resetLayout(in: doc, now: time), Old.resetLayout(in: doc, now: time))
        }
    }
}
