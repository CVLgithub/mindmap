import Foundation

public struct DocumentDiff: Equatable {
    public let addedIds: Set<String>
    public let changedIds: Set<String>
    public let removedIds: Set<String>
    public let previewTitles: [String]

    public init(addedIds: Set<String>, changedIds: Set<String>, removedIds: Set<String>, previewTitles: [String]) {
        self.addedIds = addedIds
        self.changedIds = changedIds
        self.removedIds = removedIds
        self.previewTitles = previewTitles
    }

    /// Title or cross links differ too.
    public var otherDifferences: [String] = []

    /// Neither version counts as the older one, so nothing is called new or removed (DESIGN.md §8.2).
    public var summaryText: String {
        var different = changedIds.isEmpty ? [] : ["\(changedIds.count) Knoten"]
        different += otherDifferences
        var parts: [String] = []
        if !addedIds.isEmpty { parts.append("nur hier: \(addedIds.count) Knoten") }
        if !removedIds.isEmpty { parts.append("nur dort: \(removedIds.count) Knoten") }
        if !different.isEmpty { parts.append("verschieden: \(different.joined(separator: ", "))") }
        return parts.isEmpty ? "Beide haben denselben Inhalt." : parts.joined(separator: " · ")
    }
}

/// Pure functional tree operations for `MindmapDocument`.
public enum MindmapOperations {

    public static func createMindmap(
        id: String = MindmapIdentifiers.generateId(prefix: "map"),
        title: String,
        rootText: String? = nil,
        layout: LayoutSettings = .default,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = trimmedTitle.isEmpty ? "Neue Mindmap" : trimmedTitle
        let rootId = "root"
        let displayRoot = rootText ?? effectiveTitle
        let rootSize = LayoutEngine.estimateNodeSize(text: displayRoot, depth: 0)

        let rootNode = MindmapNode(
            id: rootId,
            parentId: nil,
            childIds: [],
            text: displayRoot,
            color: nil,
            collapsed: false,
            side: .center,
            task: nil,
            position: .zero,
            size: rootSize,
            attachments: [],
            paperlessLinks: [],
            note: nil,
            createdAt: now,
            updatedAt: now
        )

        let doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: id,
            title: effectiveTitle,
            createdAt: now,
            updatedAt: now,
            revision: 1,
            rootId: rootId,
            layout: layout,
            nodes: [rootId: rootNode],
            crossLinks: []
        )
        return LayoutEngine.computeLayout(doc)
    }

    // MARK: - Queries

    public static func nodeDepth(in doc: MindmapDocument, nodeId: String) -> Int {
        var depth = 0
        var current = nodeId
        var seen: Set<String> = [current]
        while let node = doc.nodes[current], let parentId = node.parentId {
            guard !seen.contains(parentId) else { break }
            seen.insert(parentId)
            depth += 1
            current = parentId
        }
        return depth
    }

    public static func isDescendant(in doc: MindmapDocument, candidateId: String, of ancestorId: String) -> Bool {
        if candidateId == ancestorId { return true }
        var current = candidateId
        var seen: Set<String> = [current]
        while let node = doc.nodes[current], let parentId = node.parentId {
            if parentId == ancestorId { return true }
            if seen.contains(parentId) { return false }
            seen.insert(parentId)
            current = parentId
        }
        return false
    }

    /// Resolves the effective branch color of a node by walking up to its nearest colored ancestor.
    public static func effectiveColor(in doc: MindmapDocument, for nodeId: String) -> NodeColorId? {
        var current: String? = nodeId
        var seen: Set<String> = []
        while let id = current, !seen.contains(id), let node = doc.nodes[id] {
            seen.insert(id)
            if let color = node.color {
                return color
            }
            current = node.parentId
        }
        return nil
    }

    /// Counts all task-enabled descendants of `nodeId` (not including `nodeId` itself, matching DESIGN.md §4.5).
    public static func taskProgress(in doc: MindmapDocument, for nodeId: String) -> TaskProgress {
        guard let startNode = doc.nodes[nodeId] else {
            return TaskProgress(done: 0, total: 0)
        }
        var done = 0
        var total = 0
        var stack = startNode.childIds
        var visited: Set<String> = [nodeId]

        while let cid = stack.popLast() {
            guard !visited.contains(cid), let child = doc.nodes[cid] else { continue }
            visited.insert(cid)
            if let task = child.task {
                total += 1
                if task.checked { done += 1 }
            }
            stack.append(contentsOf: child.childIds)
        }
        return TaskProgress(done: done, total: total)
    }

    /// Depth and task progress of one node.
    public struct NodeMetrics: Equatable {
        public var depth: Int
        public var progress: TaskProgress
    }

    /// Depth and task progress of every node in one walk over the tree. Same values as `nodeDepth` and
    /// `taskProgress` for each node, but without walking every branch again for each of its ancestors.
    public static func computeTreeMetrics(for doc: MindmapDocument) -> [String: NodeMetrics] {
        var result: [String: NodeMetrics] = [:]
        result.reserveCapacity(doc.nodes.count)

        // Parents come before their children in this list
        var order: [(id: String, parent: Int, task: NodeTask?, depth: Int, done: Int, total: Int)] = []
        order.reserveCapacity(doc.nodes.count)
        var visited: Set<String> = []
        visited.reserveCapacity(doc.nodes.count)
        if let root = doc.nodes[doc.rootId] {
            visited.insert(doc.rootId)
            order.append((doc.rootId, -1, root.task, 0, 0, 0))
        }
        var current = 0
        while current < order.count {
            let depth = order[current].depth + 1
            for childId in doc.nodes[order[current].id]?.childIds ?? [] {
                guard let child = doc.nodes[childId], visited.insert(childId).inserted else { continue }
                order.append((childId, current, child.task, depth, 0, 0))
            }
            current += 1
        }
        for i in order.indices.reversed() {
            let entry = order[i]
            result[entry.id] = NodeMetrics(depth: entry.depth, progress: TaskProgress(done: entry.done, total: entry.total))
            guard entry.parent >= 0 else { continue }
            order[entry.parent].done += entry.done + (entry.task?.checked == true ? 1 : 0)
            order[entry.parent].total += entry.total + (entry.task != nil ? 1 : 0)
        }

        // Nodes that are not connected to the root
        if result.count < doc.nodes.count {
            for id in doc.nodes.keys where result[id] == nil {
                result[id] = NodeMetrics(depth: nodeDepth(in: doc, nodeId: id), progress: taskProgress(in: doc, for: id))
            }
        }
        return result
    }

    /// Same as `taskProgress(in:for:).total > 0`, but stops at the first task.
    public static func hasTaskDescendant(in doc: MindmapDocument, for nodeId: String) -> Bool {
        guard let start = doc.nodes[nodeId], !start.childIds.isEmpty else { return false }
        var stack = start.childIds
        var visited: Set<String> = [nodeId]
        while let id = stack.popLast() {
            guard let node = doc.nodes[id], visited.insert(id).inserted else { continue }
            if node.task != nil { return true }
            stack.append(contentsOf: node.childIds)
        }
        return false
    }

    /// Estimates the size of every node again, for example after an import.
    static func recalculateAllSizes(in doc: inout MindmapDocument) {
        let metrics = computeTreeMetrics(for: doc)
        for id in metrics.keys {
            guard let node = doc.nodes[id], let m = metrics[id] else { continue }
            doc.nodes[id]?.size = estimatedSize(of: node, depth: m.depth, hasProgressPill: m.progress.total > 0)
        }
    }

    /// Makes every node at least as large as `LayoutEngine.estimateNodeSize` wants it on macOS, so maps saved by
    /// the Web app (with smaller estimates) show their text in full size. Larger sizes, manual positions, revision
    /// and timestamps stay; the automatic layout only runs when a node really grew.
    ///
    /// The layout makes no room around nodes that were placed by hand. Where growing would cover a neighbour that
    /// was free before, the nodes involved keep their saved size; the canvas then uses a slightly smaller font.
    public static func ensureMinimumNodeSizes(in doc: MindmapDocument) -> MindmapDocument {
        let metrics = computeTreeMetrics(for: doc)
        let nodes = doc.nodes.compactMap { id, node in metrics[id].map { (id: id, node: node, metrics: $0) } }
        // Formulas take most of the time, so large maps use several cores
        var needed = [CanvasSize](repeating: CanvasSize(width: 0, height: 0), count: nodes.count)
        let chunk = 250
        needed.withUnsafeMutableBufferPointer { buffer in
            let sizes = buffer
            DispatchQueue.concurrentPerform(iterations: (nodes.count + chunk - 1) / chunk) { part in
                for i in (part * chunk)..<min((part + 1) * chunk, nodes.count) {
                    let (_, node, metrics) = nodes[i]
                    sizes[i] = estimatedSize(
                        of: node, depth: metrics.depth, hasProgressPill: metrics.progress.total > 0
                    )
                }
            }
        }
        var grown: [String: CanvasSize] = [:]
        for (i, entry) in nodes.enumerated() {
            let size = entry.node.size
            if needed[i].width > size.width + 0.5 || needed[i].height > size.height + 0.5 {
                grown[entry.id] = CanvasSize(
                    width: max(size.width, needed[i].width), height: max(size.height, needed[i].height)
                )
            }
        }
        guard !grown.isEmpty else { return doc }

        func applying(_ sizes: [String: CanvasSize]) -> MindmapDocument {
            var updated = doc
            for (id, size) in sizes { updated.nodes[id]?.size = size }
            LayoutEngine.computeLayout(in: &updated)
            return updated
        }

        var result = applying(grown)
        // Without manual positions the layout is free of overlaps
        guard doc.nodes.values.contains(where: { $0.manualPosition == true }) else { return result }

        let before = overlappingPairs(in: doc)
        for _ in 0..<4 {
            let covered = overlappingPairs(in: result).subtracting(before)
            if covered.isEmpty { return result }
            // A node can also be pushed by a parent that grew
            var tooLarge: Set<String> = []
            var visited: Set<String> = []
            for pair in covered {
                for end in [pair.first, pair.second] {
                    var next: String? = end
                    while let id = next, visited.insert(id).inserted {
                        if grown[id] != nil { tooLarge.insert(id) }
                        next = doc.nodes[id]?.parentId
                    }
                }
            }
            guard !tooLarge.isEmpty else { break }
            for id in tooLarge { grown[id] = nil }
            if grown.isEmpty { return doc }
            result = applying(grown)
        }
        return overlappingPairs(in: result).isSubset(of: before) ? result : doc
    }

    private struct NodePair: Hashable {
        let first: String
        let second: String

        init(_ a: String, _ b: String) {
            (first, second) = a < b ? (a, b) : (b, a)
        }
    }

    /// Visible nodes that cover each other, found in one pass from top to bottom.
    private static func overlappingPairs(in doc: MindmapDocument) -> Set<NodePair> {
        let ids = Array(visibleNodeIds(in: doc))
        let rects = ids.map { id in doc.nodes[id].map { LayoutEngine.nodeRect(for: $0) } }
        // Only numbers in the sorted list, moving the ids around would take longer than the search itself
        var boxes: [(index: Int, rect: CanvasRect)] = []
        boxes.reserveCapacity(ids.count)
        for (index, rect) in rects.enumerated() {
            if let rect = rect { boxes.append((index, rect)) }
        }
        boxes.sort { $0.rect.top < $1.rect.top }
        var pairs: Set<NodePair> = []
        var open: [(index: Int, rect: CanvasRect)] = []
        for box in boxes {
            var kept = 0
            for k in open.indices where open[k].rect.bottom > box.rect.top {
                if box.rect.intersects(open[k].rect, tolerance: 0.5) {
                    pairs.insert(NodePair(ids[box.index], ids[open[k].index]))
                }
                open[kept] = open[k]
                kept += 1
            }
            open.removeSubrange(kept...)
            open.append(box)
        }
        return pairs
    }

    private static func estimatedSize(of node: MindmapNode, depth: Int, hasProgressPill: Bool) -> CanvasSize {
        LayoutEngine.estimateNodeSize(
            text: node.text,
            depth: depth,
            hasTask: node.task != nil,
            hasProgressPill: hasProgressPill,
            attachmentCount: node.attachments.count,
            paperlessLinkCount: node.paperlessLinks.count
        )
    }

    /// Total number of hidden descendants if `nodeId` is collapsed (0 if expanded or leaf).
    public static func hiddenDescendantCount(in doc: MindmapDocument, for nodeId: String) -> Int {
        guard let node = doc.nodes[nodeId], node.collapsed, !node.childIds.isEmpty else {
            return 0
        }
        var count = 0
        var stack = node.childIds
        var visited: Set<String> = [nodeId]
        while let cid = stack.popLast() {
            guard !visited.contains(cid), let child = doc.nodes[cid] else { continue }
            visited.insert(cid)
            count += 1
            stack.append(contentsOf: child.childIds)
        }
        return count
    }

    /// Set of all nodes currently visible (not hidden under a collapsed ancestor).
    public static func visibleNodeIds(in doc: MindmapDocument) -> Set<String> {
        guard doc.nodes[doc.rootId] != nil else { return [] }
        var result: Set<String> = []
        result.reserveCapacity(doc.nodes.count)
        var stack: [String] = [doc.rootId]
        while let id = stack.popLast() {
            guard !result.contains(id), let node = doc.nodes[id] else { continue }
            result.insert(id)
            if !node.collapsed {
                stack.append(contentsOf: node.childIds)
            }
        }
        return result
    }

    /// Collects all descendant IDs of a node (excluding `nodeId` itself).
    public static func descendantIds(in doc: MindmapDocument, of nodeId: String) -> Set<String> {
        guard let node = doc.nodes[nodeId] else { return [] }
        var result: Set<String> = []
        var stack = node.childIds
        while let cid = stack.popLast() {
            guard !result.contains(cid), cid != nodeId, let child = doc.nodes[cid] else { continue }
            result.insert(cid)
            stack.append(contentsOf: child.childIds)
        }
        return result
    }

    /// True if the node and all its descendants are checked tasks (or the node itself is a checked leaf task).
    public static func isSubtreeCompleted(in doc: MindmapDocument, nodeId: String) -> Bool {
        guard let node = doc.nodes[nodeId] else { return false }
        let progress = taskProgress(in: doc, for: nodeId)
        if progress.total > 0 {
            let ownDone = node.task?.checked ?? true
            return ownDone && progress.isAllDone
        }
        return node.task?.checked == true
    }

    // MARK: - Mutations

    /// Where the next main branch goes: to the side with fewer of them, then to the one with fewer nodes. Same as `chooseBalancedRootSide`.
    private struct BranchSides {
        private let isRightOnly: Bool
        private var left = (count: 0, size: 0), right = (count: 0, size: 0)

        init(of doc: MindmapDocument) {
            isRightOnly = doc.layout.direction == .right
            guard !isRightOnly else { return }
            for branch in doc.nodes[doc.rootId]?.childIds ?? [] {
                let toTheLeft = doc.nodes[branch]?.side == .left
                add(toTheLeft: toTheLeft, isMainBranch: true)
                var open = doc.nodes[branch]?.childIds ?? []
                while let next = open.popLast() {
                    add(toTheLeft: toTheLeft, isMainBranch: false)
                    open.append(contentsOf: doc.nodes[next]?.childIds ?? [])
                }
            }
        }

        mutating func add(toTheLeft: Bool, isMainBranch: Bool) {
            let count = isMainBranch ? 1 : 0
            if toTheLeft { left = (left.count + count, left.size + 1) } else { right = (right.count + count, right.size + 1) }
        }

        var next: NodeSide { isRightOnly ? .right : ImportExport.lighterSide(left: left, right: right) }
    }

    public static func addChild(
        in doc: MindmapDocument,
        parentId: String,
        text: String = "Neuer Knoten",
        now: String = MindmapIdentifiers.isoTimestamp(),
        idGenerator: () -> String = { MindmapIdentifiers.generateId(prefix: "n") }
    ) -> (document: MindmapDocument, newNodeId: String)? {
        guard var parent = doc.nodes[parentId] else { return nil }

        let newId = idGenerator()
        let parentDepth = nodeDepth(in: doc, nodeId: parentId)
        let childDepth = parentDepth + 1

        var branchColor: NodeColorId? = nil
        var childSide: NodeSide? = parent.side == .center ? nil : parent.side

        if parentId == doc.rootId {
            let usedColors = parent.childIds.compactMap { doc.nodes[$0]?.color }
            branchColor = NodeColorId.nextBranchColor(usedColors: usedColors)
            childSide = BranchSides(of: doc).next
        }

        let newNode = MindmapNode(
            id: newId,
            parentId: parentId,
            childIds: [],
            text: text,
            color: branchColor,
            collapsed: false,
            side: childSide,
            task: nil,
            position: parent.position,
            size: LayoutEngine.estimateNodeSize(text: text, depth: childDepth),
            attachments: [],
            paperlessLinks: [],
            note: nil,
            createdAt: now,
            updatedAt: now
        )

        var updated = doc
        parent.childIds.append(newId)
        parent.collapsed = false
        parent.updatedAt = now
        updated.nodes[parentId] = parent
        updated.nodes[newId] = newNode
        updated.updatedAt = now
        // The new node has no task, so no other node changes its size
        LayoutEngine.computeLayout(in: &updated)
        return (updated, newId)
    }

    public static func addSibling(
        in doc: MindmapDocument,
        siblingId: String,
        before: Bool = false,
        text: String = "Neuer Knoten",
        now: String = MindmapIdentifiers.isoTimestamp(),
        idGenerator: () -> String = { MindmapIdentifiers.generateId(prefix: "n") }
    ) -> (document: MindmapDocument, newNodeId: String)? {
        guard let sibling = doc.nodes[siblingId] else { return nil }
        // Root has no parent, so adding a sibling on root adds a child instead.
        guard let parentId = sibling.parentId, var parent = doc.nodes[parentId] else {
            return addChild(in: doc, parentId: siblingId, text: text, now: now, idGenerator: idGenerator)
        }

        let newId = idGenerator()
        let depth = nodeDepth(in: doc, nodeId: siblingId)
        var branchColor: NodeColorId? = nil
        if parentId == doc.rootId {
            let usedColors = parent.childIds.compactMap { doc.nodes[$0]?.color }
            branchColor = NodeColorId.nextBranchColor(usedColors: usedColors)
        }

        let newNode = MindmapNode(
            id: newId,
            parentId: parentId,
            childIds: [],
            text: text,
            color: branchColor,
            collapsed: false,
            side: sibling.side,
            task: nil,
            position: sibling.position,
            size: LayoutEngine.estimateNodeSize(text: text, depth: depth),
            attachments: [],
            paperlessLinks: [],
            note: nil,
            createdAt: now,
            updatedAt: now
        )

        var updated = doc
        if let idx = parent.childIds.firstIndex(of: siblingId) {
            let insertIndex = before ? idx : idx + 1
            parent.childIds.insert(newId, at: insertIndex)
        } else {
            parent.childIds.append(newId)
        }
        parent.updatedAt = now
        updated.nodes[parentId] = parent
        updated.nodes[newId] = newNode
        updated.updatedAt = now
        // The new node has no task, so no other node changes its size
        LayoutEngine.computeLayout(in: &updated)
        return (updated, newId)
    }

    public static func renameNode(
        in doc: MindmapDocument,
        nodeId: String,
        text: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        // Earlier versions of this app wrote a text with several lines as one into the title
        let oldTitle = TextLines.trimmed(node.text)
        let titleFollows = nodeId == doc.rootId
            && [oldTitle, oldTitle.replacingOccurrences(of: "\n", with: " "), ""].contains(TextLines.trimmed(doc.title))
        var updated = doc
        node.text = text
        node.updatedAt = now
        let depth = nodeDepth(in: doc, nodeId: nodeId)
        let oldSize = node.size
        node.size = estimatedSize(of: node, depth: depth, hasProgressPill: hasTaskDescendant(in: doc, for: nodeId))
        updated.nodes[nodeId] = node
        let title = TextLines.trimmed(text)
        if titleFollows && !title.isEmpty { updated.title = title }
        updated.updatedAt = now
        if node.size != oldSize { LayoutEngine.computeLayout(in: &updated) }
        return updated
    }

    /// Renames a map, and the central node with it as long as both are the same. Same as `renameMap` of the web core.
    public static func renameMap(
        in doc: MindmapDocument,
        title: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        let trimmed = TextLines.trimmed(title)
        guard !trimmed.isEmpty, trimmed != doc.title else { return doc }
        if doc.nodes[doc.rootId]?.text == doc.title {
            return renameNode(in: doc, nodeId: doc.rootId, text: trimmed, now: now)
        }
        var updated = doc
        updated.title = trimmed
        updated.updatedAt = now
        return updated
    }

    public static func deleteNode(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> (document: MindmapDocument, deletedCount: Int, nextSelectionId: String) {
        // Root node is protected and cannot be deleted.
        guard nodeId != doc.rootId,
              let target = doc.nodes[nodeId],
              let parentId = target.parentId,
              var parent = doc.nodes[parentId] else {
            return (doc, 0, nodeId)
        }

        var toRemove = descendantIds(in: doc, of: nodeId)
        toRemove.insert(nodeId)

        let siblingIndex = parent.childIds.firstIndex(of: nodeId) ?? 0
        parent.childIds.removeAll { $0 == nodeId }
        parent.updatedAt = now

        let nextSelection: String
        if !parent.childIds.isEmpty {
            let clamped = min(siblingIndex, parent.childIds.count - 1)
            nextSelection = parent.childIds[clamped]
        } else {
            nextSelection = parentId
        }

        var updated = doc
        updated.nodes[parentId] = parent
        var removedTask = false
        for id in toRemove where updated.nodes.removeValue(forKey: id)?.task != nil {
            removedTask = true
        }
        updated.crossLinks.removeAll { toRemove.contains($0.fromId) || toRemove.contains($0.toId) }
        updated.updatedAt = now
        if removedTask { refreshAncestorSizes(in: &updated, startingFrom: parentId) }
        LayoutEngine.computeLayout(in: &updated)
        return (updated, toRemove.count, nextSelection)
    }

    public static func moveNode(
        in doc: MindmapDocument,
        nodeId: String,
        toParentId newParentId: String,
        index: Int? = nil,
        side: NodeSide? = nil,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument? {
        guard nodeId != doc.rootId,
              var node = doc.nodes[nodeId],
              let oldParentId = node.parentId,
              var oldParent = doc.nodes[oldParentId],
              doc.nodes[newParentId] != nil else {
            return nil
        }

        // Cycle guard: cannot move a node under itself or any of its descendants.
        if isDescendant(in: doc, candidateId: newParentId, of: nodeId) {
            return nil
        }

        let reparented = (oldParentId != newParentId)
        let targetSide: NodeSide?
        if let explicitSide = side {
            targetSide = explicitSide
        } else if newParentId == doc.rootId {
            targetSide = node.side ?? .right
        } else {
            targetSide = doc.nodes[newParentId]?.side
        }

        let originalChildIds = oldParent.childIds
        var updated = doc
        oldParent.childIds.removeAll { $0 == nodeId }
        oldParent.updatedAt = now
        updated.nodes[oldParentId] = oldParent

        guard var newParent = updated.nodes[newParentId] else { return nil }
        let insertIndex = max(0, min(index ?? newParent.childIds.count, newParent.childIds.count))
        newParent.childIds.insert(nodeId, at: insertIndex)
        // Moving to the exact same place without clearing a manual position, expanding, or changing side is a no-op (F1-06 / A-2 #11).
        if !reparented,
           !newParent.collapsed,
           newParent.childIds == originalChildIds,
           node.manualPosition != true,
           node.side == targetSide {
            return nil
        }
        newParent.collapsed = false
        newParent.updatedAt = now
        updated.nodes[newParentId] = newParent

        let oldPosition = node.position

        node.parentId = newParentId
        node.manualPosition = nil
        node.side = targetSide
        node.updatedAt = now
        updated.nodes[nodeId] = node

        let subtreeDescendants = descendantIds(in: updated, of: nodeId)
        if reparented {
            for descId in subtreeDescendants {
                if var desc = updated.nodes[descId], desc.manualPosition == true {
                    desc.manualPosition = nil
                    desc.updatedAt = now
                    updated.nodes[descId] = desc
                }
            }
        }

        // Propagate new side down the moved subtree.
        if let targetSide = node.side, targetSide != .center {
            for descId in subtreeDescendants {
                if var desc = updated.nodes[descId] {
                    desc.side = targetSide
                    updated.nodes[descId] = desc
                }
            }
        }

        updated.updatedAt = now
        // Only a task that moves to another branch changes the progress pills above it
        if reparented && (node.task != nil || subtreeDescendants.contains { updated.nodes[$0]?.task != nil }) {
            refreshAncestorSizes(in: &updated, startingFrom: oldParentId)
            refreshAncestorSizes(in: &updated, startingFrom: newParentId)
        }
        refreshEstimatedSize(in: &updated, nodeId: nodeId)
        LayoutEngine.computeLayout(in: &updated)

        if !reparented, let movedNode = updated.nodes[nodeId] {
            let dx = movedNode.position.x - oldPosition.x
            let dy = movedNode.position.y - oldPosition.y
            if abs(dx) > 0.01 || abs(dy) > 0.01 {
                var shiftedAny = false
                for descId in subtreeDescendants {
                    if var desc = updated.nodes[descId], desc.manualPosition == true {
                        desc.position = CanvasPoint(x: desc.position.x + dx, y: desc.position.y + dy)
                        desc.updatedAt = now
                        updated.nodes[descId] = desc
                        shiftedAny = true
                    }
                }
                if shiftedAny {
                    LayoutEngine.computeLayout(in: &updated)
                }
            }
        }

        return updated
    }

    /// Places a node freely on the canvas and marks `manualPosition = true`.
    /// When `moveSubtree` is true, manually positioned descendants shift by the same delta while
    /// auto-positioned descendants follow via `LayoutEngine.computeLayout`.
    /// When `moveSubtree` is false, direct visible children are pinned at their current positions.
    public static func setNodePosition(
        in doc: MindmapDocument,
        nodeId: String,
        position: CanvasPoint,
        moveSubtree: Bool = true,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId],
              position.x.isFinite,
              position.y.isFinite else {
            return doc
        }

        let dx = position.x - node.position.x
        let dy = position.y - node.position.y
        var updated = doc

        var nextSide = node.side
        if node.parentId == doc.rootId,
           doc.layout.direction == .balanced,
           let rootNode = doc.nodes[doc.rootId] {
            if abs(position.x - rootNode.position.x) > 1.0 {
                nextSide = (position.x < rootNode.position.x) ? .left : .right
            }
        }

        let descendants = descendantIds(in: doc, of: nodeId)
        if moveSubtree {
            for descId in descendants {
                if var desc = updated.nodes[descId], desc.manualPosition == true {
                    desc.position = CanvasPoint(x: desc.position.x + dx, y: desc.position.y + dy)
                    desc.updatedAt = now
                    updated.nodes[descId] = desc
                }
            }
        } else if !node.collapsed {
            for childId in node.childIds {
                if var child = updated.nodes[childId], child.manualPosition != true {
                    child.manualPosition = true
                    child.updatedAt = now
                    updated.nodes[childId] = child
                }
            }
        }

        let sideChanged = (node.parentId == doc.rootId && nextSide != node.side)
        node.position = position
        node.manualPosition = true
        node.side = nextSide
        node.updatedAt = now
        updated.nodes[nodeId] = node

        if sideChanged, let targetSide = nextSide, targetSide != .center {
            for descId in descendants {
                if var desc = updated.nodes[descId] {
                    desc.side = targetSide
                    updated.nodes[descId] = desc
                }
            }
        }

        updated.updatedAt = now
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    public static func resetNodePosition(
        in doc: MindmapDocument,
        nodeId: String,
        includeSubtree: Bool = false,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard doc.nodes[nodeId] != nil else { return doc }
        var targetIds: Set<String> = [nodeId]
        if includeSubtree {
            targetIds.formUnion(descendantIds(in: doc, of: nodeId))
        }
        var updated = doc
        var changed = false
        for id in targetIds {
            if var existing = updated.nodes[id], existing.manualPosition == true {
                existing.manualPosition = nil
                existing.updatedAt = now
                updated.nodes[id] = existing
                changed = true
            }
        }
        guard changed else { return doc }
        updated.updatedAt = now
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    public static func resetLayout(
        in doc: MindmapDocument,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        var updated = doc
        var changed = false
        for (id, var existing) in updated.nodes {
            if existing.manualPosition == true {
                existing.manualPosition = nil
                existing.updatedAt = now
                updated.nodes[id] = existing
                changed = true
            }
        }
        if changed {
            updated.updatedAt = now
        }
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    public static func hasManualPositions(in doc: MindmapDocument) -> Bool {
        return doc.nodes.values.contains { $0.manualPosition == true }
    }

    public static func reorderSibling(
        in doc: MindmapDocument,
        nodeId: String,
        moveUp: Bool,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard nodeId != doc.rootId,
              let node = doc.nodes[nodeId],
              let parentId = node.parentId,
              let parent = doc.nodes[parentId] else {
            return doc
        }
        let sameSideIds = parent.childIds.filter { cid in
            guard let sib = doc.nodes[cid] else { return false }
            if parentId == doc.rootId && doc.layout.direction == .balanced {
                return sib.side == node.side
            }
            return true
        }
        guard let sidePos = sameSideIds.firstIndex(of: nodeId) else { return doc }
        let targetSidePos = moveUp ? (sidePos - 1) : (sidePos + 1)
        guard targetSidePos >= 0 && targetSidePos < sameSideIds.count else { return doc }
        let swapId = sameSideIds[targetSidePos]
        guard let rawIdx = parent.childIds.firstIndex(of: swapId) else { return doc }
        return moveNode(
            in: doc,
            nodeId: nodeId,
            toParentId: parentId,
            index: rawIdx,
            side: node.side,
            now: now
        ) ?? doc
    }

    public static func toggleCollapse(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard let node = doc.nodes[nodeId], !node.childIds.isEmpty else {
            return doc
        }
        return setCollapsed(in: doc, nodeId: nodeId, collapsed: !node.collapsed, now: now)
    }

    public static func setCollapsed(
        in doc: MindmapDocument,
        nodeId: String,
        collapsed: Bool,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId], !node.childIds.isEmpty else {
            return doc
        }
        guard node.collapsed != collapsed else { return doc }
        var updated = doc
        node.collapsed = collapsed
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    public static func setNodeColor(
        in doc: MindmapDocument,
        nodeId: String,
        color: NodeColorId?,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        var updated = doc
        node.color = color
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        return updated
    }

    public static func setNodeNote(
        in doc: MindmapDocument,
        nodeId: String,
        note: String?,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        let normalized = note?.isEmpty == false ? note : nil
        guard node.note != normalized else { return doc }
        var updated = doc
        node.note = normalized
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        return updated
    }

    /// Toggles whether a node has a task checkbox at all.
    public static func toggleNodeTask(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        var updated = doc
        node.task = (node.task == nil) ? NodeTask(checked: false) : nil
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        refreshAncestorSizes(in: &updated, startingFrom: nodeId)
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    /// Toggles the checked state of a node's checkbox (enabling a checked task if none existed yet).
    public static func toggleTaskChecked(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        var updated = doc
        let hadTask = node.task != nil
        if var task = node.task {
            task.checked.toggle()
            node.task = task
        } else {
            node.task = NodeTask(checked: true)
        }
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        // Checking an existing box changes neither a size nor a position
        guard !hadTask else { return updated }
        refreshAncestorSizes(in: &updated, startingFrom: nodeId)
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    // MARK: - Cross Links

    public static func addCrossLink(
        in doc: MindmapDocument,
        fromId: String,
        toId: String,
        label: String = "",
        color: NodeColorId? = nil,
        now: String = MindmapIdentifiers.isoTimestamp(),
        idGenerator: () -> String = { MindmapIdentifiers.generateId(prefix: "link") }
    ) -> (document: MindmapDocument, linkId: String)? {
        guard fromId != toId, doc.nodes[fromId] != nil, doc.nodes[toId] != nil else {
            return nil
        }
        // Prevent duplicate cross-links in either direction, matching the web app (S7-10).
        let alreadyExists = doc.crossLinks.contains {
            ($0.fromId == fromId && $0.toId == toId) || ($0.fromId == toId && $0.toId == fromId)
        }
        if alreadyExists { return nil }
        let linkId = idGenerator()
        let link = CrossLink(id: linkId, fromId: fromId, toId: toId, label: label, color: color)
        var updated = doc
        updated.crossLinks.append(link)
        updated.updatedAt = now
        return (updated, linkId)
    }

    public static let maxCrossLinkLabel = 40

    /// The label to store when somebody has been in the field for it. Only what is typed has a limit: older and imported
    /// labels can be longer, and looking at one must not cut it.
    public static func crossLinkLabel(typed: String, before: String) -> String {
        let label = TextLines.trimmed(typed)
        if typed == before || label == TextLines.trimmed(before) { return before }
        return TextLines.trimmed(String(label.prefix(max(maxCrossLinkLabel, before.count))))
    }

    public static func updateCrossLink(
        in doc: MindmapDocument,
        linkId: String,
        label: String,
        color: NodeColorId? = nil,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard let idx = doc.crossLinks.firstIndex(where: { $0.id == linkId }) else { return doc }
        var updated = doc
        updated.crossLinks[idx].label = label
        updated.crossLinks[idx].color = color
        updated.updatedAt = now
        return updated
    }

    public enum CrossLinkReconnectReason: String, Equatable {
        case sameNode = "same-node"
        case duplicate = "duplicate"
        case missing = "missing"
    }

    public struct CrossLinkReconnectValidation: Equatable {
        public let ok: Bool
        public let unchanged: Bool
        public let reason: CrossLinkReconnectReason?
        public let message: String?

        public init(ok: Bool, unchanged: Bool = false, reason: CrossLinkReconnectReason? = nil, message: String? = nil) {
            self.ok = ok
            self.unchanged = unchanged
            self.reason = reason
            self.message = message
        }
    }

    public static func validateCrossLinkReconnect(
        in doc: MindmapDocument,
        linkId: String,
        end: CrossLinkEnd,
        targetNodeId: String
    ) -> CrossLinkReconnectValidation {
        guard let link = doc.crossLinks.first(where: { $0.id == linkId }), doc.nodes[targetNodeId] != nil else {
            return CrossLinkReconnectValidation(ok: false, reason: .missing, message: "Verbindung oder Zielknoten nicht gefunden.")
        }
        let nextFromId = end == .from ? targetNodeId : link.fromId
        let nextToId = end == .to ? targetNodeId : link.toId
        if nextFromId == link.fromId && nextToId == link.toId {
            return CrossLinkReconnectValidation(ok: true, unchanged: true)
        }
        if nextFromId == nextToId {
            return CrossLinkReconnectValidation(
                ok: false,
                reason: .sameNode,
                message: "Ein Knoten kann nicht mit sich selbst verbunden werden."
            )
        }
        let duplicate = doc.crossLinks.contains { other in
            other.id != linkId && (
                (other.fromId == nextFromId && other.toId == nextToId) ||
                (other.fromId == nextToId && other.toId == nextFromId)
            )
        }
        if duplicate {
            return CrossLinkReconnectValidation(
                ok: false,
                reason: .duplicate,
                message: "Zwischen diesen Knoten besteht schon eine Querverbindung."
            )
        }
        return CrossLinkReconnectValidation(ok: true)
    }

    public static func reconnectCrossLink(
        in doc: MindmapDocument,
        linkId: String,
        end: CrossLinkEnd,
        toNodeId targetNodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument? {
        let check = validateCrossLinkReconnect(in: doc, linkId: linkId, end: end, targetNodeId: targetNodeId)
        guard check.ok else { return nil }
        if check.unchanged { return doc }
        guard let idx = doc.crossLinks.firstIndex(where: { $0.id == linkId }) else { return nil }
        var updated = doc
        if end == .from {
            updated.crossLinks[idx].fromId = targetNodeId
        } else {
            updated.crossLinks[idx].toId = targetNodeId
        }
        updated.updatedAt = now
        return updated
    }

    public static func removeCrossLink(
        in doc: MindmapDocument,
        linkId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        var updated = doc
        let before = updated.crossLinks.count
        updated.crossLinks.removeAll { $0.id == linkId }
        if updated.crossLinks.count != before {
            updated.updatedAt = now
        }
        return updated
    }

    // MARK: - Attachments & Paperless Links (Etappen 3 & 4)

    public static func addAttachment(
        in doc: MindmapDocument,
        nodeId: String,
        attachment: NodeAttachment,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        var updated = doc
        node.attachments.append(attachment)
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        refreshEstimatedSize(in: &updated, nodeId: nodeId)
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    /// Puts `attachment` in the place of an older one, or at the end if that is gone.
    public static func replaceAttachment(
        in doc: MindmapDocument,
        nodeId: String,
        attachmentId: String,
        with attachment: NodeAttachment,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard let index = doc.nodes[nodeId]?.attachments.firstIndex(where: { $0.id == attachmentId }) else {
            return addAttachment(in: doc, nodeId: nodeId, attachment: attachment, now: now)
        }
        var updated = doc
        updated.nodes[nodeId]?.attachments[index] = attachment
        updated.nodes[nodeId]?.updatedAt = now
        updated.updatedAt = now
        return updated
    }

    public static func removeAttachment(
        in doc: MindmapDocument,
        nodeId: String,
        attachmentId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        let before = node.attachments.count
        node.attachments.removeAll { $0.id == attachmentId }
        guard node.attachments.count != before else { return doc }
        var updated = doc
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        refreshEstimatedSize(in: &updated, nodeId: nodeId)
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    public static func addPaperlessLink(
        in doc: MindmapDocument,
        nodeId: String,
        link: PaperlessLink,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        if node.paperlessLinks.contains(where: { $0.documentId == link.documentId }) {
            return doc
        }
        var updated = doc
        node.paperlessLinks.append(link)
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        refreshEstimatedSize(in: &updated, nodeId: nodeId)
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    public static func removePaperlessLink(
        in doc: MindmapDocument,
        nodeId: String,
        documentId: Int,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        let before = node.paperlessLinks.count
        node.paperlessLinks.removeAll { $0.documentId == documentId }
        guard node.paperlessLinks.count != before else { return doc }
        var updated = doc
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        refreshEstimatedSize(in: &updated, nodeId: nodeId)
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    // MARK: - Keyboard Navigation

    public static func findNextNode(
        in doc: MindmapDocument,
        from nodeId: String,
        direction: NavigationDirection
    ) -> String? {
        guard let current = doc.nodes[nodeId] else { return nil }
        // Children are visible if their parent is visible and not collapsed, so only the way up to the
        // root counts, not the whole map.
        func shownChildren(of parent: MindmapNode) -> [String] {
            guard !parent.collapsed, isVisible(parent.id, in: doc) else { return [] }
            return parent.childIds.filter { $0 != doc.rootId && doc.nodes[$0] != nil }
        }

        if nodeId == doc.rootId {
            let visibleChildren = shownChildren(of: current)
            switch direction {
            case .right:
                let rightChildren = visibleChildren.filter { doc.nodes[$0]?.side != .left }
                return middleElement(of: rightChildren) ?? visibleChildren.first
            case .left:
                let leftChildren = visibleChildren.filter { doc.nodes[$0]?.side == .left }
                return middleElement(of: leftChildren)
            case .up:
                return visibleChildren.first
            case .down:
                return visibleChildren.last
            }
        }

        let isLeft = current.side == .left
        switch direction {
        case .up, .down:
            guard let parentId = current.parentId, let parent = doc.nodes[parentId] else { return nil }
            let siblings = shownChildren(of: parent).filter { id in
                if parentId == doc.rootId {
                    return (doc.nodes[id]?.side == .left) == isLeft
                }
                return true
            }
            guard let idx = siblings.firstIndex(of: nodeId) else { return nil }
            let targetIdx = (direction == .up) ? idx - 1 : idx + 1
            if targetIdx >= 0 && targetIdx < siblings.count {
                return siblings[targetIdx]
            }
            return nil

        case .right:
            if isLeft {
                return current.parentId
            } else {
                guard !current.collapsed else { return nil }
                return middleElement(of: shownChildren(of: current))
            }

        case .left:
            if isLeft {
                guard !current.collapsed else { return nil }
                return middleElement(of: shownChildren(of: current))
            } else {
                return current.parentId
            }
        }
    }

    /// True if no ancestor hides the node and it is connected to the root.
    static func isVisible(_ nodeId: String, in doc: MindmapDocument) -> Bool {
        var current = nodeId
        var seen: Set<String> = []
        while current != doc.rootId {
            guard seen.insert(current).inserted,
                  let parentId = doc.nodes[current]?.parentId,
                  let parent = doc.nodes[parentId],
                  !parent.collapsed else { return false }
            current = parentId
        }
        return doc.nodes[doc.rootId] != nil
    }

    private static func middleElement(of array: [String]) -> String? {
        guard !array.isEmpty else { return nil }
        return array[array.count / 2]
    }

    // MARK: - Markdown Export (matches packages/core/src/markdown.ts)

    public static func generateMarkdown(_ doc: MindmapDocument) -> String {
        func singleLine(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let root = doc.nodes[doc.rootId]
        let headingSource = (root?.text.isEmpty == false ? root?.text : nil)
            ?? (doc.title.isEmpty ? "Mindmap" : doc.title)
        var lines: [String] = ["# \(singleLine(headingSource))"]

        if let rootNote = root?.note, !rootNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("")
            for noteLine in rootNote.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
                lines.append("> \(noteLine)")
            }
        }

        func renderNode(_ node: MindmapNode, depth: Int, visited: inout Set<String>) {
            guard !visited.contains(node.id) else { return }
            visited.insert(node.id)

            let indent = String(repeating: "  ", count: depth)
            let bullet: String
            if let task = node.task {
                bullet = task.checked ? "- [x] " : "- [ ] "
            } else {
                bullet = "- "
            }

            let textLines = node.text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            let firstLine = textLines.first ?? ""
            lines.append("\(indent)\(bullet)\(ImportExport.maskCheckbox(firstLine))")

            let continuationIndent = String(repeating: "  ", count: depth + 1)
            if textLines.count > 1 {
                for extra in textLines.dropFirst() {
                    lines.append("\(continuationIndent)\(extra)")
                }
            }

            if let note = node.note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for noteLine in note.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
                    lines.append("\(continuationIndent)> \(noteLine)")
                }
            }

            for cid in node.childIds {
                if let child = doc.nodes[cid] {
                    renderNode(child, depth: depth + 1, visited: &visited)
                }
            }
        }

        if let rootNode = root, !rootNode.childIds.isEmpty {
            lines.append("")
            var visited: Set<String> = [rootNode.id]
            for cid in rootNode.childIds {
                if let child = doc.nodes[cid] {
                    renderNode(child, depth: 0, visited: &visited)
                }
            }
        }

        if !doc.crossLinks.isEmpty {
            lines.append("")
            lines.append("## Querverbindungen")
            lines.append("")
            for link in doc.crossLinks {
                let fromText = singleLine(doc.nodes[link.fromId]?.text ?? link.fromId)
                let toText = singleLine(doc.nodes[link.toId]?.text ?? link.toId)
                let trimmedLabel = singleLine(link.label)
                if !trimmedLabel.isEmpty {
                    lines.append("- \(fromText) → \(toText) (\(trimmedLabel))")
                } else {
                    lines.append("- \(fromText) → \(toText)")
                }
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Conflict Diff

    public static func diffDocuments(local: MindmapDocument, server: MindmapDocument) -> DocumentDiff {
        let localKeys = Set(local.nodes.keys)
        let serverKeys = Set(server.nodes.keys)

        let added = localKeys.subtracting(serverKeys)
        let removed = serverKeys.subtracting(localKeys)
        var changed: Set<String> = []

        for key in localKeys.intersection(serverKeys) {
            if let l = local.nodes[key], let s = server.nodes[key] {
                let sharedOrderChanged: Bool
                if l.childIds == s.childIds {
                    sharedOrderChanged = false
                } else {
                    let inS = Set(s.childIds)
                    let inL = Set(l.childIds)
                    sharedOrderChanged = l.childIds.filter { inS.contains($0) } != s.childIds.filter { inL.contains($0) }
                }
                if l.text != s.text || l.task != s.task || l.color != s.color
                    || l.parentId != s.parentId || (l.note ?? "") != (s.note ?? "")
                    || sharedOrderChanged
                    || l.attachments.map({ $0.filename }) != s.attachments.map({ $0.filename })
                    || l.paperlessLinks.map({ $0.documentId }) != s.paperlessLinks.map({ $0.documentId }) {
                    changed.insert(key)
                }
            }
        }

        var previews: [String] = []
        for id in added.sorted().prefix(3) {
            if let t = local.nodes[id]?.text { previews.append(t) }
        }
        for id in changed.sorted().prefix(3) {
            if let t = local.nodes[id]?.text { previews.append(t) }
        }
        for id in removed.sorted().prefix(2) {
            if let t = server.nodes[id]?.text { previews.append(t) }
        }

        var diff = DocumentDiff(
            addedIds: added,
            changedIds: changed,
            removedIds: removed,
            previewTitles: Array(previews.prefix(5))
        )
        if local.title != server.title { diff.otherDifferences.append("Titel") }
        if local.crossLinks != server.crossLinks { diff.otherDifferences.append("Querverbindungen") }
        return diff
    }

    // MARK: - Internal size recalculation

    private static func refreshEstimatedSize(in doc: inout MindmapDocument, nodeId: String) {
        guard let node = doc.nodes[nodeId] else { return }
        let size = estimatedSize(
            of: node,
            depth: nodeDepth(in: doc, nodeId: nodeId),
            hasProgressPill: hasTaskDescendant(in: doc, for: nodeId)
        )
        if size != node.size { doc.nodes[nodeId]?.size = size }
    }

    /// Estimates the sizes of `nodeId` and of all nodes above it.
    private static func refreshAncestorSizes(in doc: inout MindmapDocument, startingFrom nodeId: String) {
        var depth = nodeDepth(in: doc, nodeId: nodeId)
        var current: String? = nodeId
        var seen: Set<String> = []
        // Once a branch contains a task, so does every branch around it
        var hasTaskBelow = false
        while let id = current, seen.insert(id).inserted, let node = doc.nodes[id] {
            hasTaskBelow = hasTaskBelow || hasTaskDescendant(in: doc, for: id)
            let size = estimatedSize(of: node, depth: depth, hasProgressPill: hasTaskBelow)
            if size != node.size { doc.nodes[id]?.size = size }
            hasTaskBelow = hasTaskBelow || node.task != nil
            depth -= 1
            current = node.parentId
        }
    }

    // MARK: - In-Map Search & Expand Ancestors (S5-09)

    /// Searches all nodes in pre-order tree traversal (including collapsed branches), matching text or note.
    public static func searchNodes(in doc: MindmapDocument, query: String) -> [String] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return [] }
        let search = CaseInsensitiveSearch(lowercased: wanted)
        var matches: [String] = []
        var visited: Set<String> = []
        visited.reserveCapacity(doc.nodes.count)
        var stack: [String] = [doc.rootId]
        while let id = stack.popLast() {
            guard let node = doc.nodes[id], visited.insert(id).inserted else { continue }
            if search.matches(node.text) || (node.note.map { search.matches($0) } ?? false) {
                matches.append(id)
            }
            stack.append(contentsOf: node.childIds.reversed())
        }
        return matches
    }

    /// Expands all collapsed ancestors of `nodeId` so it becomes visible. Does not alter `updatedAt`
    /// unless an ancestor was actually expanded.
    public static func expandAncestors(
        of nodeId: String,
        in doc: MindmapDocument,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> (document: MindmapDocument, didExpand: Bool) {
        guard doc.nodes[nodeId] != nil else { return (doc, false) }
        var updated = doc
        var didExpand = false
        var current = doc.nodes[nodeId]?.parentId
        var seen: Set<String> = [nodeId]
        while let id = current, !seen.contains(id), var ancestor = updated.nodes[id] {
            seen.insert(id)
            if ancestor.collapsed {
                ancestor.collapsed = false
                ancestor.updatedAt = now
                updated.nodes[id] = ancestor
                didExpand = true
            }
            current = ancestor.parentId
        }
        guard didExpand else { return (doc, false) }
        updated.updatedAt = now
        LayoutEngine.computeLayout(in: &updated)
        return (updated, true)
    }

    // MARK: - Outline Navigation, Indent & Outdent (S5-10)

    /// Flat pre-order list of visible node IDs matching the Outline view rows.
    public static func visibleOutlineOrder(in doc: MindmapDocument) -> [String] {
        var order: [String] = []
        var visited: Set<String> = []
        func visit(_ id: String) {
            guard !visited.contains(id), let node = doc.nodes[id] else { return }
            visited.insert(id)
            order.append(id)
            if !node.collapsed {
                for cid in node.childIds { visit(cid) }
            }
        }
        visit(doc.rootId)
        return order
    }

    /// Moves `nodeId` to become the last child of its immediately preceding sibling.
    /// Returns `nil` for root or when `nodeId` is already the first child of its parent.
    public static func indentNode(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument? {
        guard nodeId != doc.rootId,
              let node = doc.nodes[nodeId],
              let parentId = node.parentId,
              let parent = doc.nodes[parentId],
              let idx = parent.childIds.firstIndex(of: nodeId),
              idx > 0 else {
            return nil
        }
        let prevSiblingId = parent.childIds[idx - 1]
        guard let prevSibling = doc.nodes[prevSiblingId] else { return nil }
        return moveNode(
            in: doc,
            nodeId: nodeId,
            toParentId: prevSiblingId,
            index: prevSibling.childIds.count,
            side: prevSibling.side,
            now: now
        )
    }

    /// Moves `nodeId` up one level to sit directly after its parent under its grandparent.
    /// Returns `nil` for root or direct children of root.
    public static func outdentNode(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument? {
        guard nodeId != doc.rootId,
              let node = doc.nodes[nodeId],
              let parentId = node.parentId,
              parentId != doc.rootId,
              let parent = doc.nodes[parentId],
              let grandParentId = parent.parentId,
              let grandParent = doc.nodes[grandParentId],
              let parentIdx = grandParent.childIds.firstIndex(of: parentId) else {
            return nil
        }
        return moveNode(
            in: doc,
            nodeId: nodeId,
            toParentId: grandParentId,
            index: parentIdx + 1,
            side: parent.side,
            now: now
        )
    }

    // MARK: - Subtree Copy, Paste & Duplicate (S5-11)

    public struct SubtreeClipboard: Codable, Equatable {
        public struct Entry: Codable, Equatable {
            public let originalId: String
            public let text: String
            public let color: NodeColorId?
            public let collapsed: Bool
            public let task: NodeTask?
            public let note: String?
            public let attachments: [NodeAttachment]
            public let paperlessLinks: [PaperlessLink]
            public let children: [Entry]
        }

        public struct Link: Codable, Equatable {
            public let fromOriginalId: String
            public let toOriginalId: String
            public let label: String
            public let color: NodeColorId?
        }

        public let sourceMapId: String?
        public let root: Entry
        public let crossLinks: [Link]

        public init(sourceMapId: String? = nil, root: Entry, crossLinks: [Link]) {
            self.sourceMapId = sourceMapId
            self.root = root
            self.crossLinks = crossLinks
        }
    }

    /// Serializes a node and its subtree as tab-indented plain text for clipboard interoperability.
    public static func serializeSubtreeAsText(in doc: MindmapDocument, nodeId: String) -> String {
        var lines: [String] = []
        var visited: Set<String> = []
        func visit(_ id: String, depth: Int) {
            guard !visited.contains(id), let node = doc.nodes[id] else { return }
            visited.insert(id)
            let prefix = String(repeating: "\t", count: depth)
            let firstLine = node.text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\n", with: " ")
            lines.append("\(prefix)\(firstLine)")
            for cid in node.childIds { visit(cid, depth: depth + 1) }
        }
        visit(nodeId, depth: 0)
        return lines.joined(separator: "\n")
    }

    public static func copySubtree(in doc: MindmapDocument, nodeId: String) -> SubtreeClipboard? {
        guard doc.nodes[nodeId] != nil else { return nil }
        var included: Set<String> = []

        func capture(_ id: String) -> SubtreeClipboard.Entry? {
            guard !included.contains(id), let node = doc.nodes[id] else { return nil }
            included.insert(id)
            let children = node.childIds.compactMap { capture($0) }
            return SubtreeClipboard.Entry(
                originalId: node.id,
                text: node.text,
                color: node.color,
                collapsed: node.collapsed,
                task: node.task,
                note: node.note,
                attachments: node.attachments,
                paperlessLinks: node.paperlessLinks,
                children: children
            )
        }

        guard let rootEntry = capture(nodeId) else { return nil }
        let internalLinks = doc.crossLinks.compactMap { link -> SubtreeClipboard.Link? in
            guard included.contains(link.fromId) && included.contains(link.toId) else { return nil }
            return SubtreeClipboard.Link(
                fromOriginalId: link.fromId,
                toOriginalId: link.toId,
                label: link.label,
                color: link.color
            )
        }
        return SubtreeClipboard(sourceMapId: doc.id, root: rootEntry, crossLinks: internalLinks)
    }

    /// Pastes a copied subtree as a child of `parentId`, or right after `afterSiblingId` if specified. Then it is a
    /// duplicate, with the side and the color of the original, whether that has one or not.
    public static func pasteSubtree(
        into doc: MindmapDocument,
        parentId: String,
        afterSiblingId: String? = nil,
        clipboard: SubtreeClipboard,
        now: String = MindmapIdentifiers.isoTimestamp(),
        idGenerator: () -> String = { MindmapIdentifiers.generateId(prefix: "n") }
    ) -> (document: MindmapDocument, newRootId: String)? {
        guard var parent = doc.nodes[parentId] else { return nil }
        var updated = doc
        var idMap: [String: String] = [:]

        let targetSide: NodeSide?
        let topBranchColor: NodeColorId?
        if let original = afterSiblingId.flatMap({ doc.nodes[$0] }) {
            targetSide = original.side
            topBranchColor = clipboard.root.color
        } else if parentId == doc.rootId {
            targetSide = BranchSides(of: doc).next
            let usedColors = parent.childIds.compactMap { doc.nodes[$0]?.color }
            topBranchColor = clipboard.root.color ?? NodeColorId.nextBranchColor(usedColors: usedColors)
        } else {
            targetSide = parent.side
            topBranchColor = clipboard.root.color
        }

        let parentDepth = nodeDepth(in: doc, nodeId: parentId)

        func insert(_ entry: SubtreeClipboard.Entry, under pid: String, depth: Int) -> (id: String, hasTask: Bool) {
            let isTop = depth == parentDepth + 1
            let newId = idGenerator()
            idMap[entry.originalId] = newId
            var childIds: [String] = []
            childIds.reserveCapacity(entry.children.count)
            var hasTaskBelow = false
            for child in entry.children {
                let inserted = insert(child, under: newId, depth: depth + 1)
                childIds.append(inserted.id)
                hasTaskBelow = hasTaskBelow || inserted.hasTask
            }
            var node = MindmapNode(
                id: newId,
                parentId: pid,
                childIds: childIds,
                text: entry.text,
                color: isTop ? topBranchColor : entry.color,
                collapsed: entry.collapsed,
                side: targetSide,
                task: entry.task,
                position: parent.position,
                size: CanvasSize(width: 140, height: 42),
                attachments: entry.attachments,
                paperlessLinks: entry.paperlessLinks,
                note: entry.note,
                createdAt: now,
                updatedAt: now
            )
            node.size = estimatedSize(of: node, depth: depth, hasProgressPill: hasTaskBelow)
            updated.nodes[newId] = node
            return (newId, hasTaskBelow || node.task != nil)
        }

        let (newRootId, insertedTask) = insert(clipboard.root, under: parentId, depth: parentDepth + 1)
        if let siblingId = afterSiblingId, let idx = parent.childIds.firstIndex(of: siblingId) {
            parent.childIds.insert(newRootId, at: idx + 1)
        } else {
            parent.childIds.append(newRootId)
        }
        parent.collapsed = false
        parent.updatedAt = now
        updated.nodes[parentId] = parent

        for link in clipboard.crossLinks {
            if let fromId = idMap[link.fromOriginalId], let toId = idMap[link.toOriginalId], fromId != toId {
                updated.crossLinks.append(CrossLink(
                    id: MindmapIdentifiers.generateId(prefix: "link"),
                    fromId: fromId,
                    toId: toId,
                    label: link.label,
                    color: link.color
                ))
            }
        }

        updated.updatedAt = now
        if insertedTask { refreshAncestorSizes(in: &updated, startingFrom: parentId) }
        LayoutEngine.computeLayout(in: &updated)
        return (updated, newRootId)
    }

    /// Duplicates `nodeId` (and its whole subtree) as a sibling directly below `nodeId`.
    /// On the root node, returns `nil` (cannot duplicate root).
    public static func duplicateNode(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> (document: MindmapDocument, newNodeId: String)? {
        guard nodeId != doc.rootId,
              let parentId = doc.nodes[nodeId]?.parentId,
              let clip = copySubtree(in: doc, nodeId: nodeId) else {
            return nil
        }
        guard let pasted = pasteSubtree(into: doc, parentId: parentId, afterSiblingId: nodeId, clipboard: clip, now: now) else {
            return nil
        }
        return (pasted.document, pasted.newRootId)
    }

    /// Pastes multi-line plain text as children of `parentId`, preserving indentation hierarchy,
    /// stripping list marks, turning `[ ]`/`[x]` into tasks, and capping at `maxLines` (default 500).
    public static func pasteTextLines(
        into doc: MindmapDocument,
        parentId: String,
        text: String,
        maxLines: Int = 500,
        now: String = MindmapIdentifiers.isoTimestamp(),
        idGenerator: () -> String = { MindmapIdentifiers.generateId(prefix: "n") }
    ) -> (document: MindmapDocument, insertedCount: Int, firstInsertedId: String?) {
        guard doc.nodes[parentId] != nil else { return (doc, 0, nil) }
        let parsed = Array(TextLines.parseTextLines(text).prefix(maxLines))
        guard !parsed.isEmpty else { return (doc, 0, nil) }

        var updated = doc
        var path: [String] = [parentId]
        var insertedIds: [String] = []
        insertedIds.reserveCapacity(parsed.count)
        var depths = [parentId: nodeDepth(in: doc, nodeId: parentId)]

        // Colors and sides on the root, counted once and then kept up to date
        var usedColors: [NodeColorId] = []
        var sides = BranchSides(of: doc)
        if parentId == doc.rootId, let root = doc.nodes[doc.rootId] {
            usedColors = root.childIds.compactMap { doc.nodes[$0]?.color }
        }

        for entry in parsed {
            let pid = path[min(entry.depth, path.count - 1)]
            guard let parent = updated.nodes[pid] else { continue }
            let newId = idGenerator()

            var branchColor: NodeColorId? = nil
            var side: NodeSide? = (parent.side == .center) ? nil : parent.side
            if pid == updated.rootId {
                let color = NodeColorId.nextBranchColor(usedColors: usedColors)
                branchColor = color
                usedColors.append(color)
                side = sides.next
            }
            sides.add(toTheLeft: side == .left, isMainBranch: pid == updated.rootId)

            let node = MindmapNode(
                id: newId,
                parentId: pid,
                childIds: [],
                text: entry.text,
                color: branchColor,
                collapsed: false,
                side: side,
                task: entry.task,
                position: parent.position,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: nil,
                createdAt: now,
                updatedAt: now
            )
            depths[newId] = (depths[pid] ?? 0) + 1
            // In place: a copy of the parent would copy its whole list of children for every line
            updated.nodes[pid]?.childIds.append(newId)
            updated.nodes[pid]?.collapsed = false
            updated.nodes[pid]?.updatedAt = now
            updated.nodes[newId] = node
            insertedIds.append(newId)

            if path.count > entry.depth + 1 {
                path.removeSubrange((entry.depth + 1)...)
            }
            path.append(newId)
        }

        updated.updatedAt = now
        // From the last line up, so that every node knows whether there is a task below it
        var withTaskBelow: Set<String> = []
        for id in insertedIds.reversed() {
            guard let node = updated.nodes[id] else { continue }
            let hasTaskBelow = withTaskBelow.contains(id)
            if hasTaskBelow || node.task != nil, let pid = node.parentId { withTaskBelow.insert(pid) }
            updated.nodes[id]?.size = estimatedSize(of: node, depth: depths[id] ?? 0, hasProgressPill: hasTaskBelow)
        }
        if withTaskBelow.contains(parentId) { refreshAncestorSizes(in: &updated, startingFrom: parentId) }
        LayoutEngine.computeLayout(in: &updated)
        return (updated, insertedIds.count, insertedIds.first)
    }

    // MARK: - Accessibility Labels & Tooltips (S7-03 / S7-04)

    /// Strips LaTeX `$` / `$$` delimiters so formulas read cleanly via their LaTeX text.
    public static func readableNodeText(_ text: String) -> String {
        var result = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\" && i + 1 < chars.count && chars[i + 1] == "$" {
                result.append("$")
                i += 2
            } else if chars[i] == "$" {
                if i + 1 < chars.count && chars[i + 1] == "$" {
                    result.append(" ")
                    i += 2
                } else {
                    i += 1
                }
            } else {
                result.append(chars[i])
                i += 1
            }
        }
        let collapsed = result
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? "Leerer Knoten" : collapsed
    }

    /// Spoken label for VoiceOver, identical to `formatNodeAccessibleLabel` in `@mindmap/core` (S7-03 / S7-04):
    /// "Kraft 1, Aufgabe offen, 1 von 2 erledigt, Notiz, eingeklappt, 3 verborgen".
    public static func accessibleNodeLabel(in doc: MindmapDocument, nodeId: String) -> String {
        guard let node = doc.nodes[nodeId] else { return "" }
        return accessibleNodeLabel(
            of: node,
            progress: taskProgress(in: doc, for: nodeId),
            hiddenCount: node.collapsed ? hiddenDescendantCount(in: doc, for: nodeId) : 0
        )
    }

    /// The same label if progress and the number of hidden nodes are already known.
    public static func accessibleNodeLabel(of node: MindmapNode, progress: TaskProgress, hiddenCount: Int) -> String {
        var parts: [String] = [readableNodeText(node.text)]

        if let task = node.task {
            parts.append(task.checked ? "Aufgabe erledigt" : "Aufgabe offen")
        }

        if progress.total > 0 {
            parts.append("\(progress.done) von \(progress.total) erledigt")
        }

        if let note = node.note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Notiz")
        }

        if node.collapsed && !node.childIds.isEmpty {
            parts.append("eingeklappt")
            if hiddenCount > 0 {
                parts.append("\(hiddenCount) verborgen")
            }
        }

        return parts.joined(separator: ", ")
    }

    /// Spoken label for a cross-link in VoiceOver, identical to `formatCrossLinkAccessibleLabel` in `@mindmap/core`.
    public static func accessibleCrossLinkLabel(in doc: MindmapDocument, link: CrossLink) -> String {
        let fromText = readableNodeText(doc.nodes[link.fromId]?.text ?? "")
        let toText = readableNodeText(doc.nodes[link.toId]?.text ?? "")
        let trimmed = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return "Querverbindung von \(fromText) zu \(toText), Beschriftung: \(trimmed)"
        }
        return "Querverbindung von \(fromText) zu \(toText)"
    }

    /// Splits a tooltip like "Rückgängig (⌘Z)" into clean VoiceOver label "Rückgängig" and help "⌘Z" (S7-04).
    public static func splitTooltip(_ tooltip: String) -> (label: String, shortcut: String?) {
        let trimmed = tooltip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"),
              let openIdx = trimmed.lastIndex(of: "("),
              openIdx > trimmed.startIndex else {
            return (trimmed, nil)
        }
        let before = trimmed[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        let innerStart = trimmed.index(after: openIdx)
        let innerEnd = trimmed.index(before: trimmed.endIndex)
        let inside = String(trimmed[innerStart..<innerEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !before.isEmpty, !inside.isEmpty else {
            return (trimmed, nil)
        }
        return (before, inside)
    }
}
