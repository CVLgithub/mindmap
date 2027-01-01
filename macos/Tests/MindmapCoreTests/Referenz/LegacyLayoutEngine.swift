// Stand vor den Optimierungen aus Etappe 2 (Commit 9d20e27), nur als Vergleich für die Tests.
// Nicht anpassen: Die Paritätstests prüfen, dass die schnelle Fassung dasselbe liefert.
import Foundation
@testable import MindmapCore

/// Automatic, overlap-free tree layout engine supporting `balanced` and `right` directions.
enum LegacyLayoutEngine {

    /// Estimates node bounding box dimensions from text, math formulas, attachments, and paperless chips.
    static func estimateNodeSize(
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

        let segments = LegacyMathSupport.parseMathSegments(text)
        let hasDisplayMath = segments.contains {
            if case .displayMath = $0 { return true }
            return false
        }
        let hasTallMath = hasDisplayMath || text.contains("\\frac") || text.contains("\\int") || text.contains("\\sum")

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

        let rendered = MathSupport.displayText(for: text)
        // Generous reserve for checkbox (28 pt) and "3/5" progress pill (62 pt) so text never crowds them.
        let extraWidth: Double = (hasTask ? 28 : 0) + (hasProgressPill ? 62 : 0)
        let normalized = rendered.replacingOccurrences(of: "\r\n", with: "\n")
        let rawLines = normalized.isEmpty ? [""] : normalized.components(separatedBy: "\n")

        var maxLinePixelWidth: Double = 0
        var wrappedLineCount = 0

        for line in rawLines {
            let lineWidth = Double(line.count) * charWidth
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

    static func nodeRect(for node: MindmapNode) -> CanvasRect {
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
    static func boundingBox(of doc: MindmapDocument) -> CanvasRect {
        let visible = LegacyMindmapOperations.visibleNodeIds(in: doc)
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude

        for id in visible {
            guard let node = doc.nodes[id] else { continue }
            let r = nodeRect(for: node)
            minX = min(minX, r.left)
            minY = min(minY, r.top)
            maxX = max(maxX, r.right)
            maxY = max(maxY, r.bottom)
        }

        if minX == Double.greatestFiniteMagnitude {
            return CanvasRect(left: -100, top: -50, right: 100, bottom: 50)
        }
        return CanvasRect(left: minX, top: minY, right: maxX, bottom: maxY)
    }

    /// Recomputes `position` (center) and `side` for every node in `doc` without overlap.
    /// Existing `node.size` values are preserved (only clamped to positive minimums).
    static func computeLayout(_ doc: MindmapDocument) -> MindmapDocument {
        guard var root = doc.nodes[doc.rootId] else { return doc }

        var nodes = doc.nodes
        let verticalGap = max(8.0, doc.layout.verticalGap)
        let horizontalGap = max(24.0, doc.layout.horizontalGap)
        let subHorizontalGap = max(24.0, min(horizontalGap, 56.0))

        // Ensure positive sizes for all nodes.
        for (id, var node) in nodes {
            if node.size.width < 40 || node.size.height < 28 {
                let depth = LegacyMindmapOperations.nodeDepth(in: doc, nodeId: id)
                let progress = LegacyMindmapOperations.taskProgress(in: doc, for: id)
                node.size = estimateNodeSize(
                    text: node.text,
                    depth: depth,
                    hasTask: node.task != nil,
                    hasProgressPill: progress.total > 0,
                    attachmentCount: node.attachments.count,
                    paperlessLinkCount: node.paperlessLinks.count
                )
                nodes[id] = node
            }
        }

        root = nodes[doc.rootId] ?? root
        let rootPos: CanvasPoint = (root.manualPosition == true) ? root.position : .zero
        root.position = rootPos
        root.side = .center
        nodes[doc.rootId] = root

        // Compute subtree heights bottom-up (cycle-safe via visited set).
        var subtreeHeights: [String: Double] = [:]

        func computeSubtreeHeight(_ nodeId: String, visited: inout Set<String>) -> Double {
            if let cached = subtreeHeights[nodeId] { return cached }
            guard let node = nodes[nodeId], !visited.contains(nodeId) else { return 0 }
            visited.insert(nodeId)

            let ownHeight = node.size.height
            if node.collapsed || node.childIds.isEmpty {
                subtreeHeights[nodeId] = ownHeight
                return ownHeight
            }

            var childrenTotal: Double = 0
            var validCount = 0
            for childId in node.childIds {
                guard nodes[childId] != nil else { continue }
                let h = computeSubtreeHeight(childId, visited: &visited)
                childrenTotal += h
                validCount += 1
            }

            if validCount > 1 {
                childrenTotal += Double(validCount - 1) * verticalGap
            }

            let height = max(ownHeight, childrenTotal)
            subtreeHeights[nodeId] = height
            return height
        }

        // Split top-level branches into right and left groups.
        var rightBranches: [String] = []
        var leftBranches: [String] = []

        if !root.collapsed {
            var visited: Set<String> = [root.id]
            for childId in root.childIds {
                guard nodes[childId] != nil else { continue }
                _ = computeSubtreeHeight(childId, visited: &visited)
            }

            switch doc.layout.direction {
            case .right:
                rightBranches = root.childIds.filter { nodes[$0] != nil }
            case .balanced:
                var rightCount = 0
                var leftCount = 0
                for childId in root.childIds {
                    guard let child = nodes[childId] else { continue }
                    if child.side == .right {
                        rightBranches.append(childId)
                        rightCount += 1
                    } else if child.side == .left {
                        leftBranches.append(childId)
                        leftCount += 1
                    } else if rightCount <= leftCount {
                        rightBranches.append(childId)
                        rightCount += 1
                    } else {
                        leftBranches.append(childId)
                        leftCount += 1
                    }
                }
            }
        }

        // Place a subtree recursively given its horizontal anchor edge and vertical slot [topY, topY + height].
        func placeSubtree(
            nodeId: String,
            side: NodeSide,
            edgeX: Double,
            topY: Double,
            visited: inout Set<String>
        ) {
            guard var node = nodes[nodeId], !visited.contains(nodeId) else { return }
            visited.insert(nodeId)

            let slotHeight = subtreeHeights[nodeId] ?? node.size.height
            let autoCenterY = topY + slotHeight / 2.0
            let autoCenterX: Double = (side == .left)
                ? (edgeX - node.size.width / 2.0)
                : (edgeX + node.size.width / 2.0)

            let centerX = (node.manualPosition == true) ? node.position.x : autoCenterX
            let centerY = (node.manualPosition == true) ? node.position.y : autoCenterY

            node.position = CanvasPoint(x: centerX, y: centerY)
            node.side = side
            nodes[nodeId] = node

            let validChildren = node.childIds.filter { nodes[$0] != nil && !visited.contains($0) }
            guard !validChildren.isEmpty else { return }

            // Even if collapsed, keep auto-positioned children cleanly next to parent while preserving manual positions.
            if node.collapsed {
                func collapsePositions(_ parentId: String, anchor: CanvasPoint, side: NodeSide, seen: inout Set<String>) {
                    guard let p = nodes[parentId] else { return }
                    for cid in p.childIds where !seen.contains(cid) {
                        seen.insert(cid)
                        if var child = nodes[cid] {
                            if child.manualPosition != true {
                                child.position = anchor
                            }
                            child.side = side
                            nodes[cid] = child
                            collapsePositions(cid, anchor: anchor, side: side, seen: &seen)
                        }
                    }
                }
                var collapsedSeen = visited
                collapsePositions(nodeId, anchor: node.position, side: side, seen: &collapsedSeen)
                return
            }

            var childrenTotalHeight: Double = 0
            for (idx, cid) in validChildren.enumerated() {
                childrenTotalHeight += subtreeHeights[cid] ?? (nodes[cid]?.size.height ?? 36)
                if idx > 0 { childrenTotalHeight += verticalGap }
            }

            var cursorY = centerY - childrenTotalHeight / 2.0
            let nextEdgeX: Double = (side == .left)
                ? (centerX - node.size.width / 2.0 - subHorizontalGap)
                : (centerX + node.size.width / 2.0 + subHorizontalGap)

            for cid in validChildren {
                let childSlot = subtreeHeights[cid] ?? (nodes[cid]?.size.height ?? 36)
                placeSubtree(nodeId: cid, side: side, edgeX: nextEdgeX, topY: cursorY, visited: &visited)
                cursorY += childSlot + verticalGap
            }
        }

        func placeSideGroup(_ branchIds: [String], side: NodeSide) {
            guard !branchIds.isEmpty else { return }
            var totalHeight: Double = 0
            for (idx, id) in branchIds.enumerated() {
                totalHeight += subtreeHeights[id] ?? (nodes[id]?.size.height ?? 44)
                if idx > 0 { totalHeight += verticalGap }
            }

            var cursorY = rootPos.y - totalHeight / 2.0
            let startEdgeX: Double = (side == .left)
                ? (rootPos.x - root.size.width / 2.0 - horizontalGap)
                : (rootPos.x + root.size.width / 2.0 + horizontalGap)

            var visited: Set<String> = [root.id]
            for id in branchIds {
                let slot = subtreeHeights[id] ?? (nodes[id]?.size.height ?? 44)
                placeSubtree(nodeId: id, side: side, edgeX: startEdgeX, topY: cursorY, visited: &visited)
                cursorY += slot + verticalGap
            }
        }

        placeSideGroup(rightBranches, side: .right)
        placeSideGroup(leftBranches, side: .left)

        var updated = doc
        updated.nodes = nodes
        return updated
    }
}
