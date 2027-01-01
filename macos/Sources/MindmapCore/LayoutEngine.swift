import Foundation

/// Automatic, overlap-free tree layout engine supporting `balanced` and `right` directions.
public enum LayoutEngine {

    /// Estimates node bounding box dimensions from text, math formulas, attachments, and paperless chips.
    public static func estimateNodeSize(
        text: String,
        depth: Int,
        hasTask: Bool = false,
        hasProgressPill: Bool = false,
        attachmentCount: Int = 0,
        paperlessLinkCount: Int = 0
    ) -> CanvasSize {
        let minWidth: Double
        let minHeight: Double
        let maxTextWidth: Double
        let padH: Double
        let padV: Double
        let charWidth: Double
        let lineHeight: Double

        let rendered: String
        let hasDisplayMath: Bool
        if text.utf8.contains(UInt8(ascii: "$")) {
            let segments = MathSupport.parseMathSegments(text)
            hasDisplayMath = segments.contains {
                if case .displayMath = $0 { return true }
                return false
            }
            rendered = MathSupport.displayText(for: text, segments: segments)
        } else {
            hasDisplayMath = false
            rendered = text
        }
        let hasTallMath = hasDisplayMath || (text.utf8.contains(UInt8(ascii: "\\"))
            && (text.contains("\\frac") || text.contains("\\int") || text.contains("\\sum")))

        if depth == 0 {
            minWidth = 176
            minHeight = 58
            maxTextWidth = hasDisplayMath ? 460 : 360
            padH = 22
            padV = 14
            charWidth = 12.2
            lineHeight = 29
        } else if depth == 1 {
            minWidth = 124
            minHeight = 46
            maxTextWidth = hasDisplayMath ? 420 : 320
            padH = 16
            padV = 10
            charWidth = 10.2
            lineHeight = 23
        } else {
            minWidth = 68
            minHeight = 38
            maxTextWidth = hasDisplayMath ? 380 : 280
            padH = 13
            padV = 8
            charWidth = 9.4
            lineHeight = 23
        }

        // Generous reserve for checkbox (28 pt) and "3/5" progress pill (62 pt) so text never crowds them.
        let extraWidth: Double = (hasTask ? 28 : 0) + (hasProgressPill ? 62 : 0)
        var maxLinePixelWidth: Double = 0
        var wrappedLineCount = 0

        for lineLength in lineLengths(of: rendered) {
            let lineWidth = Double(lineLength) * charWidth
            if lineWidth <= maxTextWidth {
                wrappedLineCount += 1
                maxLinePixelWidth = max(maxLinePixelWidth, lineWidth)
            } else {
                let wraps = Int(ceil(lineWidth / maxTextWidth))
                wrappedLineCount += max(1, wraps)
                maxLinePixelWidth = maxTextWidth
            }
        }

        var extraHeight: Double = 0
        if hasTallMath { extraHeight += 12 }
        if attachmentCount > 0 { extraHeight += 88 }
        if paperlessLinkCount > 0 { extraHeight += Double(min(paperlessLinkCount, 2)) * 28 + 8 }

        var contentMinWidth = minWidth
        if attachmentCount > 0 { contentMinWidth = max(contentMinWidth, 176) }
        if paperlessLinkCount > 0 { contentMinWidth = max(contentMinWidth, 200) }

        let width = max(contentMinWidth, ceil(maxLinePixelWidth + padH * 2 + extraWidth))
        let height = max(minHeight, ceil(Double(max(1, wrappedLineCount)) * lineHeight + padV * 2 + extraHeight))
        return CanvasSize(width: width, height: height)
    }

    /// Number of characters in each line. `\r\n` counts as one line break.
    private static func lineLengths(of text: String) -> [Int] {
        var isASCII = true
        var hasBreak = false
        for byte in text.utf8 {
            if byte >= 0x80 { isASCII = false }
            if byte == 10 || byte == 13 { hasBreak = true }
        }
        guard hasBreak else { return [isASCII ? text.utf8.count : text.count] }
        guard isASCII else {
            return text.replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.count }
        }
        var lengths: [Int] = []
        var current = 0
        var previousWasCR = false
        for byte in text.utf8 {
            if byte == 10 {
                lengths.append(previousWasCR ? current - 1 : current)
                current = 0
            } else {
                current += 1
            }
            previousWasCR = byte == 13
        }
        lengths.append(current)
        return lengths
    }

    public static func nodeRect(for node: MindmapNode) -> CanvasRect {
        let halfW = node.size.width / 2
        let halfH = node.size.height / 2
        return CanvasRect(
            left: node.position.x - halfW,
            top: node.position.y - halfH,
            right: node.position.x + halfW,
            bottom: node.position.y + halfH
        )
    }

    /// Computes bounding box covering all visible nodes in the document.
    public static func boundingBox(of doc: MindmapDocument) -> CanvasRect {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude

        var visited: Set<String> = []
        visited.reserveCapacity(doc.nodes.count)
        var stack: [String] = [doc.rootId]
        while let id = stack.popLast() {
            guard let node = doc.nodes[id], visited.insert(id).inserted else { continue }
            let r = nodeRect(for: node)
            minX = min(minX, r.left)
            minY = min(minY, r.top)
            maxX = max(maxX, r.right)
            maxY = max(maxY, r.bottom)
            if !node.collapsed { stack.append(contentsOf: node.childIds) }
        }

        if minX == Double.greatestFiniteMagnitude {
            return CanvasRect(left: -100, top: -50, right: 100, bottom: 50)
        }
        return CanvasRect(left: minX, top: minY, right: maxX, bottom: maxY)
    }

    /// Bounding box covering all visible nodes AND all visible cross-link arches and label pills (F6-11).
    public static func boundingBoxIncludingCrossLinks(of doc: MindmapDocument) -> CanvasRect {
        var box = boundingBox(of: doc)
        guard !doc.crossLinks.isEmpty else { return box }

        var visible: Set<String> = []
        visible.reserveCapacity(doc.nodes.count)
        var stack: [String] = [doc.rootId]
        while let id = stack.popLast() {
            guard let node = doc.nodes[id], visible.insert(id).inserted else { continue }
            if !node.collapsed { stack.append(contentsOf: node.childIds) }
        }
        let rootRect = doc.nodes[doc.rootId].map { nodeRect(for: $0) }
        for link in doc.crossLinks where visible.contains(link.fromId) && visible.contains(link.toId) {
            guard let from = doc.nodes[link.fromId], let to = doc.nodes[link.toId] else { continue }
            let arch = CrossLinkArch.compute(
                from: nodeRect(for: from),
                to: nodeRect(for: to),
                rootRect: rootRect,
                label: link.label
            )
            box = CanvasRect(
                left: min(box.left, arch.bounds.left),
                top: min(box.top, arch.bounds.top),
                right: max(box.right, arch.bounds.right),
                bottom: max(box.bottom, arch.bounds.bottom)
            )
        }
        return box
    }

    /// Recomputes `position` (center) and `side` for every node in `doc` without overlap.
    /// Existing `node.size` values are preserved (only clamped to positive minimums).
    public static func computeLayout(_ doc: MindmapDocument) -> MindmapDocument {
        var updated = doc
        computeLayout(in: &updated)
        return updated
    }

    /// One node in the flat list the layout works on. The children of a node are neighbours in that list,
    /// and every parent comes before its children.
    private struct Slot {
        let index: Dictionary<String, MindmapNode>.Index
        let width: Double
        let height: Double
        let isManual: Bool
        let isCollapsed: Bool
        let oldSide: NodeSide?
        let oldPosition: CanvasPoint
        /// Slot of the collapsed node that hides this one, or -1 if it is visible.
        let hiddenBy: Int
        var firstChild = 0
        var childCount = 0
        /// Height of the node with everything below it.
        var slotHeight: Double
        var position: CanvasPoint
        var side: NodeSide

        init(_ node: MindmapNode, index: Dictionary<String, MindmapNode>.Index, hiddenBy: Int, side: NodeSide) {
            self.index = index
            width = node.size.width
            height = node.size.height
            isManual = node.manualPosition == true
            isCollapsed = node.collapsed
            oldSide = node.side
            oldPosition = node.position
            self.hiddenBy = hiddenBy
            slotHeight = node.size.height
            position = node.position
            self.side = side
        }
    }

    /// Like `computeLayout(_:)`, but changes `doc` directly and writes only nodes that really move.
    public static func computeLayout(in doc: inout MindmapDocument) {
        guard doc.nodes[doc.rootId] != nil else { return }

        let verticalGap = max(8.0, doc.layout.verticalGap)
        let horizontalGap = max(24.0, doc.layout.horizontalGap)
        let subHorizontalGap = max(24.0, min(horizontalGap, 56.0))

        // Ensure positive sizes for all nodes.
        if doc.nodes.values.contains(where: { $0.size.width < 40 || $0.size.height < 28 }) {
            estimateMissingSizes(in: &doc)
        }

        guard let rootIndex = doc.nodes.index(forKey: doc.rootId) else { return }
        let root = doc.nodes[rootIndex].value
        let rootPos: CanvasPoint = root.manualPosition == true ? root.position : .zero
        if root.position != rootPos { doc.nodes.values[rootIndex].position = rootPos }
        if root.side != .center { doc.nodes.values[rootIndex].side = .center }
        if root.collapsed { return }

        // 1. Flat list of all nodes below the root: one dictionary lookup per node.
        var slots: [Slot] = []
        slots.reserveCapacity(doc.nodes.count)
        var visited: Set<String> = [doc.rootId]
        visited.reserveCapacity(doc.nodes.count)
        var pending: [[String]] = []
        pending.reserveCapacity(doc.nodes.count)
        var rightBranches: [Int] = []
        var leftBranches: [Int] = []

        for childId in root.childIds {
            guard let index = doc.nodes.index(forKey: childId), visited.insert(childId).inserted else { continue }
            let node = doc.nodes[index].value
            let side: NodeSide
            switch doc.layout.direction {
            case .right:
                side = .right
            case .balanced:
                if node.side == .right || node.side == .left {
                    side = node.side ?? .right
                } else {
                    side = rightBranches.count <= leftBranches.count ? .right : .left
                }
            }
            if side == .left { leftBranches.append(slots.count) } else { rightBranches.append(slots.count) }
            slots.append(Slot(node, index: index, hiddenBy: -1, side: side))
            pending.append(node.childIds)
        }

        var current = 0
        while current < slots.count {
            let childIds = pending[current]
            let hiddenBy = slots[current].hiddenBy >= 0 ? slots[current].hiddenBy : (slots[current].isCollapsed ? current : -1)
            let side = slots[current].side
            let firstChild = slots.count
            for childId in childIds {
                guard let index = doc.nodes.index(forKey: childId), visited.insert(childId).inserted else { continue }
                let node = doc.nodes[index].value
                slots.append(Slot(node, index: index, hiddenBy: hiddenBy, side: side))
                pending.append(node.childIds)
            }
            slots[current].firstChild = firstChild
            // Hidden nodes only get the position of the node that hides them
            slots[current].childCount = hiddenBy >= 0 ? 0 : slots.count - firstChild
            current += 1
        }

        // 2. Heights from the leaves up. Children come after their parent in the list.
        for i in slots.indices.reversed() where slots[i].childCount > 0 {
            let count = slots[i].childCount
            var childrenTotal: Double = 0
            for child in slots[i].firstChild..<(slots[i].firstChild + count) {
                childrenTotal += slots[child].slotHeight
            }
            if count > 1 { childrenTotal += Double(count - 1) * verticalGap }
            slots[i].slotHeight = max(slots[i].height, childrenTotal)
        }

        // 3. Positions from the root down.
        func place(_ i: Int, edgeX: Double, topY: Double) {
            guard !slots[i].isManual else { return }
            let halfWidth = slots[i].width / 2.0
            slots[i].position = CanvasPoint(
                x: slots[i].side == .left ? edgeX - halfWidth : edgeX + halfWidth,
                y: topY + slots[i].slotHeight / 2.0
            )
        }

        func placeSideGroup(_ branches: [Int], isLeft: Bool) {
            var totalHeight: Double = 0
            for (n, i) in branches.enumerated() {
                totalHeight += slots[i].slotHeight
                if n > 0 { totalHeight += verticalGap }
            }
            var cursorY = rootPos.y - totalHeight / 2.0
            let edgeX = isLeft
                ? (rootPos.x - root.size.width / 2.0 - horizontalGap)
                : (rootPos.x + root.size.width / 2.0 + horizontalGap)
            for i in branches {
                place(i, edgeX: edgeX, topY: cursorY)
                cursorY += slots[i].slotHeight + verticalGap
            }
        }
        placeSideGroup(rightBranches, isLeft: false)
        placeSideGroup(leftBranches, isLeft: true)

        for i in slots.indices {
            if slots[i].hiddenBy >= 0 {
                // Keep hidden automatic nodes next to the collapsed one, manual positions stay
                if !slots[i].isManual { slots[i].position = slots[slots[i].hiddenBy].position }
                continue
            }
            guard slots[i].childCount > 0 else { continue }
            let children = slots[i].firstChild..<(slots[i].firstChild + slots[i].childCount)
            var childrenTotal: Double = 0
            for child in children {
                childrenTotal += slots[child].slotHeight
                if child > children.lowerBound { childrenTotal += verticalGap }
            }
            var cursorY = slots[i].position.y - childrenTotal / 2.0
            let halfWidth = slots[i].width / 2.0
            let edgeX = slots[i].side == .left
                ? (slots[i].position.x - halfWidth - subHorizontalGap)
                : (slots[i].position.x + halfWidth + subHorizontalGap)
            for child in children {
                place(child, edgeX: edgeX, topY: cursorY)
                cursorY += slots[child].slotHeight + verticalGap
            }
        }

        // 4. Write back what changed. Without a change the document keeps its shared storage.
        for slot in slots where slot.position != slot.oldPosition || slot.side != slot.oldSide {
            doc.nodes.values[slot.index].position = slot.position
            doc.nodes.values[slot.index].side = slot.side
        }
    }

    private static func estimateMissingSizes(in doc: inout MindmapDocument) {
        let metrics = MindmapOperations.computeTreeMetrics(for: doc)
        for (id, node) in doc.nodes where node.size.width < 40 || node.size.height < 28 {
            doc.nodes[id]?.size = estimateNodeSize(
                text: node.text,
                depth: metrics[id]?.depth ?? 0,
                hasTask: node.task != nil,
                hasProgressPill: (metrics[id]?.progress.total ?? 0) > 0,
                attachmentCount: node.attachments.count,
                paperlessLinkCount: node.paperlessLinks.count
            )
        }
    }
}
