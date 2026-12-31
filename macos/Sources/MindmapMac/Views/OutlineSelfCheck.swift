#if DEBUG
import AppKit
import MindmapCore

/// Plays through the outline in the CI screenshot run: real window, real `AppState`, invented maps and events
/// that never came from a keyboard. After every step each row on the screen has to match the document, and
/// now and then the picture has to match a completely new outline. Only part of debug builds.
final class OutlineSelfCheck {
    /// What a row shows, read from its views.
    struct Row: Equatable {
        var id = ""
        var title = ""
        var fontSize: CGFloat = 0
        var badge = ""
        var isCheckboxShown = false
        var isChecked = false
        var isCollapseShown = false
        var isExpandIcon = false
        var indent: CGFloat = 0
        var dot: CGColor?
        var background: CGColor?
        var isHovered = false
    }

    /// What VoiceOver gets for a row.
    struct SpokenRow: Equatable {
        let label: String
        let isSelected: Bool
    }

    private static let size = NSSize(width: 1100, height: 700)

    private let controller: MainWindowController
    private let state: AppState
    private let window: NSWindow
    private let directory: URL
    private var outline: OutlineView { controller.benchmarkOutlineView }
    private var label = ""
    private var steps = 0
    private var failures = 0
    private var random = SplitMix(seed: 7)

    static func run(savingTo directory: URL) -> Bool {
        guard let check = OutlineSelfCheck(directory: directory) else { return false }
        defer { check.controller.benchmarkTeardown() }
        check.run(nodeCount: 30, randomSteps: 150)
        check.run(nodeCount: 1000, randomSteps: 60)
        fputs("[outline-check] \(check.steps) steps, \(check.failures) failures\n", stderr)
        return check.failures == 0
    }

    private init?(directory: URL) {
        self.directory = directory
        state = AppState()
        state.activateDemoModeForScreenshots()
        controller = MainWindowController(state: state)
        guard let window = controller.window else { return nil }
        self.window = window
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(Self.size)
        window.orderFrontRegardless()
        controller.setDisplayMode(.outline)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func run(nodeCount: Int, randomSteps: Int) {
        label = "\(nodeCount)"
        state.importDocument(SyntheticMindmapGenerator.generate(nodeCount: nodeCount).document)
        window.makeFirstResponder(outline)
        step("opened", picture: true)
        checkKeys()
        checkScrolling()
        checkEditing()
        checkChangesWhileEditing()
        checkVoiceOver()
        for index in 1...randomSteps {
            let name = randomStep()
            step("random \(index) \(name)", picture: index % 25 == 0, isLogged: false)
        }
        checkAnotherMap()
    }

    // MARK: - Script

    private func checkKeys() {
        key(125); step("down")
        for _ in 0..<4 { key(125) }
        step("down 4")
        key(126); step("up")
        expect(state.selectedNodeId == visibleOrder[4], "arrows lead to the wrong row")
        let parent = visibleOrder.first { id in
            id != root && node(id)?.collapsed == false && node(id)?.childIds.isEmpty == false
        }
        if let parent = parent {
            state.selectNode(parent)
            key(123); step("left collapses", picture: true)
            expect(node(parent)?.collapsed == true, "← did not collapse")
            key(124); step("right expands", picture: true)
            expect(node(parent)?.collapsed == false, "→ did not expand")
            key(124); step("right to child")
            expect(state.selectedNodeId == node(parent)?.childIds.first, "→ did not go to the first child")
            key(123); key(123); step("left to parent")
        }
        if let pair = siblings() {
            state.selectNode(pair.1)
            key(126, [.option]); step("⌥↑", picture: true)
            expect(order(pair.1) < order(pair.0), "⌥↑ did not move the node up")
            key(125, [.option]); step("⌥↓")
            expect(order(pair.1) > order(pair.0), "⌥↓ did not move the node down")
            key(48); step("tab indents", picture: true)
            expect(node(pair.1)?.parentId == pair.0, "Tab did not indent")
            key(48, [.shift]); step("⇧tab outdents", picture: true)
            expect(node(pair.1)?.parentId == node(pair.0)?.parentId, "⇧Tab did not outdent")
            key(36, [.command]); step("⌘↵", picture: true)
            key(19, "2"); step("color")
            expect(node(pair.1)?.color == NodeColorId.allCases[1], "2 did not set the color")
            let count = state.currentDocument.nodes.count
            key(51); step("deleted", picture: true)
            expect(node(pair.1) == nil && state.currentDocument.nodes.count < count, "⌫ did not delete")
            state.undo(); step("undo", picture: true)
            expect(node(pair.1) != nil, "undo did not bring the node back")
        }
        key(53); step("esc")
        expect(state.selectedNodeId == nil, "Esc did not clear the selection")
        key(125); step("selection back")
        expect(state.selectedNodeId != nil, "↓ did not restore the selection")
    }

    private func checkScrolling() {
        for part in [0.5, 1, 0.25, 0] as [CGFloat] {
            scroll(to: part)
            step("scrolled to \(part)", picture: true)
        }
        // A row below the pointer that scrolls away must not leave its look to another node.
        outline.checkHover(visibleOrder[1])
        expect(outline.checkRows.contains { $0.isHovered }, "hover does not show")
        scroll(to: 1)
        step("scrolled with hover", picture: true)
        scroll(to: 0)
        step("back at the top", picture: true)
        select(visibleOrder[visibleOrder.count - 1])
        outline.scrollToSelectedRow()
        step("last row", picture: true)
        expect(isOnScreen(visibleOrder[visibleOrder.count - 1]), "the selected row is not on the screen")
        select(root)
        outline.scrollToSelectedRow()
        step("first row", picture: true)
    }

    private func checkEditing() {
        let first = visibleOrder[1]
        select(first)
        key(49)
        expect(isEditing, "space did not start editing")
        OutlineView.checkIsTracing = nodeIsSmall
        type("Größe à la carte")
        OutlineView.checkIsTracing = false
        step("typed")
        command(#selector(NSResponder.insertNewline(_:)))
        step("enter", picture: false)
        expect(node(first)?.text == "Größe à la carte", "Enter did not take over the text")
        expect(isEditing && node(state.selectedNodeId)?.text == "", "Enter did not start a new row")
        command(#selector(NSResponder.insertNewline(_:)))
        step("enter on empty row", picture: true)
        expect(!isEditing && window.firstResponder === outline, "the empty row still has the keyboard")

        select(first)
        key(36)
        type("Neu")
        command(#selector(NSResponder.insertTab(_:)))
        step("tab while typing")
        expect(isEditing, "Tab ended typing")
        let indented = state.selectedNodeId
        expect(node(indented)?.parentId == first && node(indented)?.text == "Neu", "Tab did not indent the typed row")
        command(#selector(NSResponder.insertBacktab(_:)))
        step("⇧tab while typing")
        expect(isEditing && node(indented)?.parentId == node(first)?.parentId, "⇧Tab did not outdent the typed row")
        command(#selector(NSResponder.cancelOperation(_:)))
        step("esc while typing", picture: true)
        expect(!isEditing && window.firstResponder === outline, "Esc did not give the keyboard back")

        // Typing without a selection of text replaces it
        key(7, "x")
        step("typed x: \(editor?.string ?? "-")")
        expect(isEditing, "a letter did not start editing")
        command(#selector(NSResponder.cancelOperation(_:)))
        step("esc", picture: true)
    }

    private func checkChangesWhileEditing() {
        // Scrolled out of sight while typing
        let edited = visibleOrder[1]
        select(edited)
        outline.scrollToSelectedRow()
        key(49)
        type("Weit weg")
        scroll(to: 1)
        expect(isEditing && editor?.string == "Weit weg", "scrolling away lost the text")
        type("er")
        step("typed out of sight")
        scroll(to: 0)
        step("scrolled back while typing")
        expect(editor?.string == "Weit weger", "scrolling back lost the text")

        // The map changes in another place, for example through another device
        editor?.setSelectedRange(NSRange(location: 4, length: 0))
        editor?.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        expect(editor?.hasMarkedText() == true, "no composed character")
        if let other = visibleOrder.last { state.setNodeColor(other, color: .red) }
        step("changed elsewhere")
        expect(isEditing && editor?.hasMarkedText() == true, "a change elsewhere ended the composed character")
        expect(editor?.string == "Weit´ weger", "a change elsewhere lost the text: \(editor?.string ?? "-")")
        editor?.insertText("á", replacementRange: NSRange(location: NSNotFound, length: 0))
        expect(editor?.selectedRange().location == 5, "the cursor moved")
        state.addSibling(of: edited, before: true, text: "Davor")
        step("row above added while typing")
        expect(editor?.string == "Weitá weger", "a row above lost the text")
        // A command from the menu takes over the text first
        controller.toggleSelectedTaskChecked()
        step("command while typing", picture: true)
        expect(node(edited)?.text == "Weitá weger", "a command lost the text")

        // The edited node disappears
        select(edited)
        key(49)
        type("Verloren")
        state.deleteNode(edited)
        step("edited node deleted", picture: true)
        expect(!isEditing && !contains(text: "Verloren"), "typing went on without a node")
        state.undo()
        step("deletion undone", picture: true)

        // The mouse on another row
        let other = visibleOrder[3]
        select(edited)
        key(49)
        type("Mit Maus")
        outline.checkClick(other)
        step("clicked another row", picture: true)
        expect(node(edited)?.text == "Mit Maus" && state.selectedNodeId == other, "a click lost the text")
    }

    private func checkVoiceOver() {
        let doc = state.currentDocument
        let expected = visibleOrder.map {
            SpokenRow(label: MindmapOperations.accessibleNodeLabel(in: doc, nodeId: $0), isSelected: $0 == state.selectedNodeId)
        }
        let spoken = outline.checkSpokenRows
        expect(spoken == expected, "VoiceOver gets \(spoken.count) rows instead of \(expected.count), or the wrong ones")
        let shown = outline.checkScrollView.documentVisibleRect
        for (index, id) in visibleOrder.enumerated() where shown.contains(NSPoint(x: shown.midX, y: OutlineView.checkRowY(index) + 20)) {
            expect(outline.checkSpokenId(at: id) == id, "VoiceOver finds another row below the pointer")
        }
        guard let last = visibleOrder.last else { return }
        outline.checkPress(last)
        step("pressed with VoiceOver")
        expect(state.selectedNodeId == last, "VoiceOver did not select the last row")
    }

    private func checkAnotherMap() {
        select(visibleOrder[1])
        key(49)
        type("Falsche Karte")
        scroll(to: 1)
        state.importDocument(SyntheticMindmapGenerator.generate(nodeCount: 12).document)
        step("another map while typing", picture: true)
        expect(!isEditing && !contains(text: "Falsche Karte"), "the text went into another map")
    }

    private func randomStep() -> String {
        let order = visibleOrder
        let target = order[random.next(order.count)]
        switch random.next(12) {
        case 0: scroll(to: CGFloat(random.next(101)) / 100); return "scroll"
        case 1: select(target); outline.scrollToSelectedRow(); return "select"
        case 2: state.toggleCollapse(target); return "collapse"
        case 3: state.toggleNodeTask(target); return "task"
        case 4: state.toggleTaskChecked(target); return "check"
        case 5: state.setNodeColor(target, color: NodeColorId.allCases[random.next(NodeColorId.allCases.count)]); return "color"
        case 6: select(target); key(48); command(#selector(NSResponder.cancelOperation(_:))); return "tab"
        case 7: state.reorderSibling(target, moveUp: random.next(2) == 0); return "reorder"
        case 8: if target != root, order.count > 12 { state.deleteNode(target) }; return "delete"
        case 9: state.undo(); return "undo"
        case 10: outline.checkHover(target); return "hover"
        default:
            select(target)
            outline.scrollToSelectedRow()
            key(49)
            type("Zufall \(random.next(1000))")
            scroll(to: CGFloat(random.next(101)) / 100)
            command(#selector(NSResponder.cancelOperation(_:)))
            return "edit"
        }
    }

    // MARK: - Steps

    private var root: String { state.currentDocument.rootId }
    private var visibleOrder: [String] { MindmapOperations.visibleOutlineOrder(in: state.currentDocument) }
    private func node(_ id: String?) -> MindmapNode? { id.flatMap { state.currentDocument.nodes[$0] } }
    private func order(_ id: String) -> Int { visibleOrder.firstIndex(of: id) ?? -1 }
    private func contains(text: String) -> Bool { state.currentDocument.nodes.values.contains { $0.text == text } }
    private func select(_ id: String) { state.selectNode(id) }

    /// Two neighbours, the first of which shows its children.
    private func siblings() -> (String, String)? {
        for id in visibleOrder {
            guard let children = node(id)?.childIds, node(id)?.collapsed == false else { continue }
            for (first, second) in zip(children, children.dropFirst())
            where node(first)?.collapsed == false && node(second)?.childIds.isEmpty == true { return (first, second) }
        }
        return nil
    }

    private var editor: NSTextView? {
        guard let editor = window.firstResponder as? NSTextView, editor.isDescendant(of: outline) else { return nil }
        return editor
    }
    private var isEditing: Bool { editor != nil }
    private var nodeIsSmall: Bool { state.currentDocument.nodes.count < 100 }

    private func key(_ code: UInt16, _ characters: String = "\u{F700}", _ flags: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return }
        window.firstResponder?.keyDown(with: event)
    }
    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags) { key(code, "\u{F700}", flags) }

    private func type(_ text: String) { editor?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    private func command(_ selector: Selector) { editor?.doCommand(by: selector) }

    private func scroll(to part: CGFloat) {
        let view = outline.checkScrollView
        let room = max(0, (view.documentView?.frame.height ?? 0) - view.contentView.bounds.height)
        view.contentView.scroll(to: NSPoint(x: 0, y: (room * part).rounded()))
        view.reflectScrolledClipView(view.contentView)
    }

    private func isOnScreen(_ id: String) -> Bool {
        let shown = outline.checkScrollView.documentVisibleRect
        let y = OutlineView.checkRowY(order(id))
        return y >= shown.minY && y + 40 <= shown.maxY
    }

    private func expect(_ isTrue: Bool, _ message: String) {
        if !isTrue { fail(message) }
    }

    private func fail(_ message: String) {
        failures += 1
        fputs("ERROR: [outline-check] \(label): \(message)\n", stderr)
    }

    private func step(_ name: String, picture: Bool = false, isLogged: Bool = true) {
        steps += 1
        window.contentView?.layoutSubtreeIfNeeded()
        let failuresBefore = failures
        checkRows()
        if picture, !isEditing { comparePicture(name) }
        if isLogged || failures > failuresBefore {
            let keyboard = window.firstResponder === outline ? "outline" : (isEditing ? "text" : "elsewhere")
            fputs("[outline-check] \(label) \(name): \(visibleOrder.count) rows, selected \(state.selectedNodeId.map(order) ?? -1), "
                + "scrolled \(Int(outline.checkScrollView.documentVisibleRect.minY)), keyboard \(keyboard), "
                + "\(outline.checkViewCount) row views\n", stderr)
        }
    }

    /// Every row on the screen, against the document.
    private func checkRows() {
        let doc = state.currentDocument
        let shown = outline.checkScrollView.documentVisibleRect
        let palette = MindmapTheme.palette(for: outline.effectiveAppearance)
        if outline.checkViewCount > 45 { fail("\(outline.checkViewCount) row views") }
        var rows: [String: Row] = [:]
        for row in outline.checkRows {
            if rows[row.id] != nil { fail("two rows for one node") }
            rows[row.id] = row
        }
        for (index, id) in visibleOrder.enumerated() {
            let y = OutlineView.checkRowY(index)
            guard y + 40 > shown.minY, y < shown.maxY, let node = doc.nodes[id] else { continue }
            guard let row = rows[id] else {
                fail("row \(index) is missing")
                continue
            }
            if outline.checkRowFrame(id)?.minY != y { fail("row \(index) is at the wrong place") }
            var depth = 0
            var parent = node.parentId
            while let id = parent { depth += 1; parent = doc.nodes[id]?.parentId }
            let progress = MindmapOperations.taskProgress(in: doc, for: id)
            let hidden = MindmapOperations.hiddenDescendantCount(in: doc, for: id)
            var badge: [String] = []
            if progress.total > 0 { badge.append(progress.label) }
            if hidden > 0 { badge.append("+\(hidden)") }
            if !node.attachments.isEmpty { badge.append(node.attachments.count == 1 ? "1 Anhang" : "\(node.attachments.count) Anhänge") }
            if !node.paperlessLinks.isEmpty { badge.append("\(node.paperlessLinks.count) Dok.") }
            let color = MindmapOperations.effectiveColor(in: doc, for: id) ?? .slate
            let isSelected = id == state.selectedNodeId
            let expected = Row(
                id: id,
                title: node.text.isEmpty ? "Neuer Knoten" : MathSupport.displayText(for: node.text),
                fontSize: depth == 0 ? 15.5 : (depth == 1 ? 14 : 13.5),
                badge: badge.joined(separator: " · "),
                isCheckboxShown: node.task != nil,
                isChecked: node.task?.checked == true,
                isCollapseShown: !((id == doc.rootId && !node.collapsed) || node.childIds.isEmpty),
                isExpandIcon: node.collapsed,
                indent: 10 + CGFloat(min(depth, 8)) * 22,
                dot: (id == doc.rootId ? palette.nodeRootBg : MindmapTheme.branchTokens(for: color, appearance: outline.effectiveAppearance).line).cgColor,
                background: (isSelected ? palette.nodeSelectedBg : (row.isHovered ? palette.surfaceHover : palette.surface)).cgColor,
                isHovered: row.isHovered
            )
            if row != expected { fail("row \(index) shows \(row) instead of \(expected)") }
        }
    }

    /// The same part of the map in an outline that has never shown anything else.
    private func comparePicture(_ name: String) {
        guard let root = window.contentView else { return }
        outline.checkHover(nil)
        let new = OutlineView(frame: outline.frame)
        root.addSubview(new, positioned: .below, relativeTo: root.subviews.first)
        defer { new.removeFromSuperview() }
        new.update(document: state.currentDocument, selectedNodeId: state.selectedNodeId, insets: outline.checkInsets)
        new.layoutSubtreeIfNeeded()
        let origin = outline.checkScrollView.contentView.bounds.origin
        new.checkScrollView.contentView.scroll(to: origin)
        new.layoutSubtreeIfNeeded()
        guard let actual = picture(of: outline), let expected = picture(of: new),
              let a = actual.bitmapData, let b = expected.bitmapData,
              actual.bytesPerRow == expected.bytesPerRow, actual.pixelsHigh == expected.pixelsHigh else { return fail("no picture") }
        var different = 0
        for index in 0..<(actual.bytesPerRow * actual.pixelsHigh) where abs(Int(a[index]) - Int(b[index])) > 8 { different += 1 }
        guard different > 40 else { return }
        fail("\(name): the picture differs in \(different) values")
        for (rep, kind) in [(actual, "actual"), (expected, "expected")] {
            let file = "check-outline-\(label)-\(name.filter { $0.isLetter || $0.isNumber })-\(kind).png"
            try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(file))
        }
    }

    private func picture(of view: NSView) -> NSBitmapImageRep? {
        // The scroll bar fades in and out
        outline.checkScrollView.hasVerticalScroller = false
        defer { outline.checkScrollView.hasVerticalScroller = true }
        (view as? OutlineView)?.checkScrollView.hasVerticalScroller = false
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// Nothing of a check may be left for the next start of the app.
    static func leavingNoTraces(_ check: () -> Bool) -> Bool {
        let defaults = UserDefaults.standard
        let before = defaults.dictionaryRepresentation() as NSDictionary
        let isOk = check()
        for (key, value) in defaults.dictionaryRepresentation() {
            if let old = before[key] {
                if !(old as AnyObject).isEqual(value) { defaults.set(old, forKey: key) }
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        return isOk
    }
}

/// The same "random" numbers in every run.
private struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next(_ limit: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(max(1, limit)))
    }
}
#endif
