#if DEBUG
import AppKit
import MindmapCore

/// Checks in the CI screenshot run that a partly redrawn canvas looks like a completely redrawn one, and that
/// dragging ends in the right command. Uses an invented map and events that never came from a mouse.
/// Only part of debug builds.
final class CanvasSelfCheck {
    /// Called by the views of the canvas for each area they want to draw again.
    static var onInvalidate: ((NSView, CGRect) -> Void)?

    private static let size = CGSize(width: 1200, height: 800)
    private static let scale: CGFloat = 2

    private let directory: URL
    private let window: NSWindow
    private let canvas = MindmapCanvasView(frame: CGRect(origin: .zero, size: CanvasSelfCheck.size))
    private let recorder = Recorder()
    private var document = MindmapOperations.createMindmap(title: "Test")
    /// What the screen would show: one image for each view, updated only where a view asked for it.
    private var images: [ObjectIdentifier: CGContext] = [:]
    private var invalid: [(view: NSView, area: CGRect)] = []
    private var failures = 0
    private var comparisons = 0
    private var label = ""

    static func run(savingTo directory: URL) -> Bool {
        let check = CanvasSelfCheck(directory: directory)
        onInvalidate = { [weak check] view, area in check?.invalid.append((view, area)) }
        defer { onInvalidate = nil }
        check.run(appearance: .aqua, zoom: 0.8, nodeCount: 30, name: "hell")
        check.run(appearance: .darkAqua, zoom: 0.5, nodeCount: 100, name: "dunkel")
        check.run(appearance: .aqua, zoom: 0.2, nodeCount: 100, name: "klein")
        check.checkNodeTextNoClipping()
        fputs("[canvas-check] \(check.comparisons) comparisons, \(check.failures) failures\n", stderr)
        return check.failures == 0
    }

    /// Verifies that tight node boxes (e.g. maps saved in Web with narrower font metrics) never silently clip text lines.
    private func checkNodeTextNoClipping() {
        label = "node-text"
        let cases: [(String, Int, CGFloat, CGFloat)] = [
            ("Querverbindungen", 0, 160, 28),
            ("Rechts (Wirkung)", 1, 128, 24)
        ]
        for (text, depth, w, h) in cases {
            let key = NodeText.Key(
                text: text, depth: depth,
                color: RGBAColor(0x111111), errorColor: RGBAColor(0xCC2222),
                isCentered: depth == 0, width: w, height: h
            )
            let built = NodeText(key)
            let full = built.attributed.boundingRect(
                with: NSSize(width: w, height: h + 120),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            comparisons += 1
            if ceil(full.height) > h + 1 {
                fail("text '\(text)' clipped: needed \(ceil(full.height)) pt in \(h) pt box")
            }
        }
    }

    private init(directory: URL) {
        self.directory = directory
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(canvas)
        recorder.canvas = canvas
        canvas.delegate = recorder
    }

    private func run(appearance: NSAppearance.Name, zoom: CGFloat, nodeCount: Int, name: String) {
        label = name
        canvas.appearance = NSAppearance(named: appearance)
        document = SyntheticMindmapGenerator.generate(nodeCount: nodeCount).document
        canvas.update(document: document, selectedNodeId: nil)
        canvas.applyInitialView(insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0))
        canvas.setZoom(zoom, allowFitMin: true)
        let branches = mainBranchesInView()
        guard branches.count > 1, let moved = branches[0].childIds.first.flatMap({ document.nodes[$0] }) else {
            return fail("too few nodes in view")
        }
        let first = branches[0], second = branches[1]
        // One node placed by hand, further away from the root
        document = MindmapOperations.setNodePosition(
            in: document, nodeId: moved.id,
            position: CanvasPoint(x: moved.position.x + (moved.position.x < 0 ? -90 : 90), y: moved.position.y - 20)
        )
        canvas.update(document: document, selectedNodeId: nil)
        images.removeAll()
        invalid = [(canvas, canvas.bounds)]
        compare("start")
        compareStrips()

        // A note is not on the canvas, but one behind a changed color is no reason to forget the color
        document = MindmapOperations.setNodeNote(in: document, nodeId: first.id, note: "Notiz")
        canvas.update(document: document, selectedNodeId: nil)
        if !invalid.isEmpty { fail("a note draws the map again") }
        compare("note")
        var both = MindmapOperations.setNodeNote(in: document, nodeId: first.id, note: "Andere Notiz")
        both = MindmapOperations.setNodeColor(in: both, nodeId: second.id, color: second.color == .green ? .amber : .green)
        canvas.update(document: both, selectedNodeId: nil)
        if invalid.isEmpty { fail("a color does not draw the map again") }
        compare("note-and-color")
        canvas.update(document: document, selectedNodeId: nil)
        compare("color-back")

        // Selection (nodes and cross-links)
        canvas.update(document: document, selectedNodeId: first.id)
        compare("selected")
        canvas.update(document: document, selectedNodeId: second.id)
        compare("other-selected")
        if let firstLink = document.crossLinks.first {
            canvas.update(document: document, selectedNodeId: nil, selectedLinkId: firstLink.id)
            compare("link-selected")
            canvas.update(document: document, selectedNodeId: second.id, selectedLinkId: nil)
            compare("link-deselected")
        }

        // Drop on another node
        let target = viewPoint(of: second)
        beginDrag(first)
        compare("drag-start")
        guard let free = emptyPoint() else { return fail("no empty place") }
        drag(to: free)
        compare("drag-free")
        drag(to: target)
        compare("drag-target")
        if label == "hell" { save(screen(), as: "macos-canvas-drag.png") }
        drag(to: CGPoint(x: free.x + 7, y: free.y + 5))
        compare("drag-target-left")
        drag(to: target)
        drop(expecting: "move \(first.id) to \(second.id) index nil")

        // Drop at an empty place, with the camera and the map changing on the way
        beginDrag(first)
        drag(to: free)
        canvas.setZoom(zoom * 1.25, anchorViewPoint: free, allowFitMin: true)
        compare("drag-zoom")
        canvas.setZoom(zoom, anchorViewPoint: free, allowFitMin: true)
        canvas.otherMouseDown(with: event(at: free))
        canvas.otherMouseDragged(with: event(at: CGPoint(x: free.x - 30, y: free.y + 20)))
        canvas.otherMouseUp(with: event(at: CGPoint(x: free.x - 30, y: free.y + 20)))
        compare("drag-pan")
        let changed = MindmapOperations.setNodeColor(in: document, nodeId: second.id, color: .red)
        canvas.update(document: changed, selectedNodeId: first.id)
        compare("drag-changed-map")
        canvas.update(document: document, selectedNodeId: first.id)
        compare("drag-map-back")
        document = MindmapOperations.setNodeNote(in: document, nodeId: second.id, note: "Notiz beim Ziehen")
        canvas.update(document: document, selectedNodeId: first.id)
        compare("drag-note")
        recorder.document = document
        drag(to: free)
        drop(expecting: "place \(first.id) with children")
        // The camera has moved
        let newTarget = viewPoint(of: second)

        // ⌥ moves only the node itself, also when pressed on the way
        beginDrag(first)
        drag(to: free)
        drag(to: CGPoint(x: free.x + 4, y: free.y), flags: .option)
        compare("drag-option")
        drop(expecting: "place \(first.id) alone")

        // Between two siblings
        if let gap = gapAboveFirstSibling() {
            beginDrag(gap.node)
            drag(to: gap.point)
            compare("drag-between")
            drop(expecting: "move \(gap.node.id) to \(gap.parentId) index 0")
        } else {
            fail("no siblings to reorder")
        }

        // Esc
        beginDrag(first)
        drag(to: newTarget)
        if let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ) { canvas.keyDown(with: escape) }
        compare("drag-cancelled")
        drop(expecting: nil)

        // New link
        canvas.startCrossLinkMode(from: first.id)
        canvas.mouseMoved(with: event(at: free))
        compare("link-free")
        canvas.mouseMoved(with: event(at: newTarget))
        compare("link-target")
        recorder.last = nil
        canvas.mouseDown(with: event(at: newTarget))
        canvas.mouseUp(with: event(at: newTarget))
        expect("link \(first.id) to \(second.id)")
        compare("link-done")

        // Scrolling, also where the map does not move any further
        scroll(x: 0, y: 0)
        if !invalid.isEmpty { fail("scrolling by nothing draws the map again") }
        scroll(x: 15, y: -10)
        if invalid.isEmpty { fail("scrolling does not draw the map again") }
        compare("scrolled")
        for _ in 0..<3 { scroll(x: 20_000, y: 20_000) }
        compare("scrolled-to-the-edge")
        scroll(x: 20_000, y: 20_000)
        if !invalid.isEmpty { fail("scrolling at the edge draws the map again") }
        compare("scrolled-at-the-edge")
    }

    private func scroll(x: Int32, y: Int32) {
        guard let source = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0
        ) else { return fail("no scroll event") }
        source.flags = []
        guard let event = NSEvent(cgEvent: source) else { return fail("no scroll event") }
        canvas.scrollWheel(with: event)
    }

    // MARK: - Steps

    /// Main branches with children, those next to the middle of the view first.
    private func mainBranchesInView() -> [MindmapNode] {
        func distance(_ node: MindmapNode) -> CGFloat { abs(viewPoint(of: node).y - canvas.bounds.midY) }
        return (document.nodes[document.rootId]?.childIds ?? []).compactMap { document.nodes[$0] }
            .filter { !$0.childIds.isEmpty && !$0.collapsed && canvas.bounds.insetBy(dx: 20, dy: 20).contains(viewPoint(of: $0)) }
            .sorted { distance($0) < distance($1) }
    }

    private func visibleRects() -> [String: CGRect] {
        var rects: [String: CGRect] = [:]
        for id in MindmapOperations.visibleNodeIds(in: document) {
            if let node = document.nodes[id] { rects[id] = CGRect(LayoutEngine.nodeRect(for: node)) }
        }
        return rects
    }

    private func emptyPoint() -> CGPoint? {
        let rects = visibleRects().values.map { canvas.worldRectToViewRect($0.insetBy(dx: -40, dy: -40)) }
        for y in stride(from: CGFloat(200), to: 780, by: 20) {
            for x in stride(from: CGFloat(200), to: 1180, by: 20) where !rects.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) {
                return CGPoint(x: x, y: y)
            }
        }
        return nil
    }

    private func gapAboveFirstSibling() -> (node: MindmapNode, parentId: String, point: CGPoint)? {
        let rects = visibleRects()
        for parent in document.nodes.values.sorted(by: { $0.id < $1.id }) {
            guard parent.id != document.rootId, parent.childIds.count > 1, let last = parent.childIds.last.flatMap({ document.nodes[$0] }),
                  last.manualPosition != true, let first = rects[parent.childIds[0]], rects[last.id] != nil else { continue }
            let area = CGRect(x: first.midX - 2, y: first.minY - 8, width: 4, height: 4).insetBy(dx: -5, dy: -5)
            let view = canvas.worldRectToViewRect(CGRect(x: first.midX, y: first.minY - 8, width: 0, height: 0)).origin
            let point = CGPoint(x: view.x.rounded(), y: view.y.rounded())
            if canvas.bounds.contains(point), canvas.bounds.contains(viewPoint(of: last)),
               !rects.contains(where: { $0.key != parent.childIds[0] && $0.key != last.id && $0.value.intersects(area) }) {
                return (last, parent.id, point)
            }
        }
        return nil
    }

    private func viewPoint(of node: MindmapNode) -> CGPoint {
        let rect = canvas.worldRectToViewRect(CGRect(LayoutEngine.nodeRect(for: node)))
        return CGPoint(x: rect.midX.rounded(), y: rect.midY.rounded())
    }

    private func event(at point: CGPoint, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDragged, location: canvas.convert(point, to: nil), modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { fatalError("no mouse event") }
        return event
    }

    private func beginDrag(_ node: MindmapNode) {
        recorder.document = document
        recorder.last = nil
        let point = viewPoint(of: node)
        canvas.mouseDown(with: event(at: point))
        drag(to: CGPoint(x: point.x + 9, y: point.y + 6))
    }

    private func drag(to point: CGPoint, flags: NSEvent.ModifierFlags = []) {
        canvas.mouseDragged(with: event(at: point, flags: flags))
        flush()
    }

    private func drop(expecting command: String?) {
        canvas.mouseUp(with: event(at: .zero))
        expect(command)
        compare("dropped")
    }

    private func expect(_ command: String?) {
        guard recorder.last != command else { return }
        fail("expected \(command ?? "nothing"), got \(recorder.last ?? "nothing")")
    }

    private func fail(_ message: String) {
        failures += 1
        fputs("ERROR: [canvas-check] \(label): \(message)\n", stderr)
    }

    // MARK: - Images

    private func makeContext(_ size: CGSize) -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(
            data: nil, width: max(1, Int((size.width * Self.scale).rounded())), height: max(1, Int((size.height * Self.scale).rounded())),
            bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { fatalError("no bitmap") }
        // From the top down like the views
        ctx.scaleBy(x: Self.scale, y: Self.scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        return ctx
    }

    private func draw(in ctx: CGContext, clippedTo area: CGRect, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        ctx.saveGState()
        ctx.clip(to: area)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        ctx.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Does what AppKit does before the next frame: draws the areas the views asked for.
    private func flush() {
        let areas = invalid
        invalid.removeAll()
        for (view, area) in areas where view === canvas || view.superview === canvas {
            let key = ObjectIdentifier(view)
            let size = view.bounds.size
            var ctx = images[key]
            if ctx?.width != max(1, Int((size.width * Self.scale).rounded())) || ctx?.height != max(1, Int((size.height * Self.scale).rounded())) {
                ctx = nil
            }
            let target = ctx ?? makeContext(size)
            images[key] = target
            let dirty = area.intersection(view.bounds)
            guard !dirty.isEmpty else { continue }
            draw(in: target, clippedTo: dirty) {
                target.clear(dirty)
                view.draw(dirty)
            }
        }
    }

    /// All views on top of each other.
    private func screen() -> CGContext {
        flush()
        let result = makeContext(canvas.bounds.size)
        result.interpolationQuality = .none
        for view in [canvas] + canvas.subviews.filter({ $0 is CanvasPartView }) {
            guard let image = images[ObjectIdentifier(view)]?.makeImage() else {
                fail("a view was never drawn")
                continue
            }
            let origin = view === canvas ? CGPoint.zero : view.frame.origin
            result.saveGState()
            result.translateBy(x: origin.x, y: origin.y + view.bounds.height)
            result.scaleBy(x: 1, y: -1)
            result.draw(image, in: CGRect(origin: .zero, size: view.bounds.size))
            result.restoreGState()
        }
        return result
    }

    private func compare(_ step: String) {
        let actual = screen()
        let expected = makeContext(canvas.bounds.size)
        draw(in: expected, clippedTo: canvas.bounds) {
            canvas.draw(.everything, dirtyRect: canvas.bounds, offset: .zero, in: expected)
        }
        compare(actual, expected, step)
    }

    /// Draws the map strip by strip, which must not cut off anything at the seams.
    private func compareStrips() {
        let strips = makeContext(canvas.bounds.size)
        for x in stride(from: CGFloat(0), to: canvas.bounds.width, by: 150) {
            for y in stride(from: CGFloat(0), to: canvas.bounds.height, by: 100) {
                let area = CGRect(x: x, y: y, width: 150, height: 100)
                draw(in: strips, clippedTo: area) { canvas.draw(area) }
            }
        }
        compare(strips, screen(), "strips")
    }

    private func compare(_ actual: CGContext, _ expected: CGContext, _ step: String) {
        comparisons += 1
        guard let a = actual.data, let b = expected.data, actual.bytesPerRow == expected.bytesPerRow else { return fail("no pixels") }
        let rowBytes = actual.bytesPerRow
        var different = 0
        var largest = 0
        var box = CGRect.null
        for y in 0..<actual.height where memcmp(a + y * rowBytes, b + y * rowBytes, actual.width * 4) != 0 {
            let rowA = (a + y * rowBytes).assumingMemoryBound(to: UInt8.self)
            let rowB = (b + y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<actual.width {
                var difference = 0
                for channel in 0..<3 { difference = max(difference, abs(Int(rowA[x * 4 + channel]) - Int(rowB[x * 4 + channel]))) }
                largest = max(largest, difference)
                // Blending in two steps rounds twice
                guard difference > 8 else { continue }
                different += 1
                box = box.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        fputs("[canvas-check] \(label) \(step): \(different) pixels differ, at most by \(largest)\n", stderr)
        // Strokes that end right at the edge of an image differ in single pixels. A forgotten area, a cut off
        // shadow or a node that stays behind are hundreds.
        guard different > 12 else { return }
        fail("\(step): \(different) pixels differ in \(box)")
        save(actual, as: "check-\(label)-\(step)-actual.png")
        save(expected, as: "check-\(label)-\(step)-expected.png")
    }

    private func save(_ ctx: CGContext, as name: String) {
        guard let image = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? png.write(to: directory.appendingPathComponent(name))
    }
}

/// Notes what the canvas asks for instead of changing the map.
private final class Recorder: MindmapCanvasDelegate {
    weak var canvas: MindmapCanvasView?
    var document: MindmapDocument?
    var last: String?

    func canvasDidSelectNode(_ nodeId: String?) {
        guard let canvas = canvas else { return }
        canvas.update(document: document ?? canvas.document, selectedNodeId: nodeId)
    }
    func canvasDidMoveNode(_ nodeId: String, toParentId: String, index: Int?, side: NodeSide?) {
        last = "move \(nodeId) to \(toParentId) index \(index.map(String.init) ?? "nil")"
    }
    func canvasDidSetNodePosition(_ nodeId: String, position: CanvasPoint, moveSubtree: Bool) {
        last = "place \(nodeId) \(moveSubtree ? "with children" : "alone")"
    }
    func canvasDidCreateCrossLink(from fromId: String, to toId: String) { last = "link \(fromId) to \(toId)" }
    func canvasDidToggleCollapse(_ nodeId: String) { last = "collapse \(nodeId)" }
    func canvasDidToggleTaskChecked(_ nodeId: String) { last = "check \(nodeId)" }

    func canvasDidSelectNodeByKeyboard(_ nodeId: String) {}
    func canvasDidChangeZoom(_ zoom: CGFloat) {}
    func canvasDidAddChild(parentId: String) {}
    func canvasDidAddSibling(siblingId: String, before: Bool) {}
    func canvasDidRenameNode(_ nodeId: String, text: String) {}
    func canvasDidChangeOpenNodeText(_ nodeId: String, text: String) {}
    func canvasDidEndOpenNodeText() {}
    func canvasDidDiscardEmptyFreshNode(_ nodeId: String) {}
    func canvasIsFreshEmptyNode(_ nodeId: String) -> Bool { false }
    func canvasDidRejectEmptyRename() {}
    func canvasLastSelectedNodeId() -> String? { nil }
    func canvasDidDeleteNode(_ nodeId: String) {}
    func canvasDidResetNodePosition(_ nodeId: String) {}
    func canvasDidResetLayout() {}
    func canvasDidReorderSibling(_ nodeId: String, moveUp: Bool) {}
    func canvasDidSetCollapsed(_ nodeId: String, collapsed: Bool) {}
    func canvasDidToggleNodeTask(_ nodeId: String) {}
    func canvasDidSetColor(_ nodeId: String, color: NodeColorId?) {}
    func canvasDidRequestStartCrossLink(from nodeId: String) {}
    func canvasDidCancelCrossLink() {}
    func canvasDidSelectCrossLink(_ linkId: String?) {
        guard let canvas = canvas else { return }
        canvas.update(document: document ?? canvas.document, selectedNodeId: nil, selectedLinkId: linkId)
    }
    func canvasDidUpdateCrossLinkLabel(_ linkId: String, label: String) {}
    func canvasDidReconnectCrossLink(_ linkId: String, end: CrossLinkEnd, toNodeId: String) {}
    func canvasDidDeleteCrossLink(_ linkId: String) {}
    func canvasDidRequestFit() {}
    func canvasDidRequestShortcutsHelp() {}
    func canvasDidClickAttachment(nodeId: String, attachment: NodeAttachment) {}
    func canvasDidClickPaperlessLink(_ link: PaperlessLink) {}
    func canvasDidPasteImage(nodeId: String, data: Data) {}
    func canvasDidRequestCopy() {}
    func canvasDidRequestCut() {}
    func canvasDidRequestPaste() {}
    func canvasDidRequestDuplicate() {}
    func canvasDidRequestExpandAll() {}
    func canvasDidRequestAddMainBranch() {}
}
#endif
