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
            if doc.layout.direction == .right {
                childSide = .right
            } else {
                let rightCount = parent.childIds.filter { doc.nodes[$0]?.side != .left }.count
                let leftCount = parent.childIds.count - rightCount
                childSide = rightCount <= leftCount ? .right : .left
            }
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
        updated = refreshEstimatedSizes(in: updated, affectedIds: [parentId, newId])
        return (LayoutEngine.computeLayout(updated), newId)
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
        updated = refreshEstimatedSizes(in: updated, affectedIds: [parentId, newId])
        return (LayoutEngine.computeLayout(updated), newId)
    }

    public static func renameNode(
        in doc: MindmapDocument,
        nodeId: String,
        text: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        let oldSingle = node.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = doc
        node.text = text
        node.updatedAt = now
        let depth = nodeDepth(in: doc, nodeId: nodeId)
        let progress = taskProgress(in: doc, for: nodeId)
        node.size = LayoutEngine.estimateNodeSize(
            text: text,
            depth: depth,
            hasTask: node.task != nil,
            hasProgressPill: progress.total > 0,
            attachmentCount: node.attachments.count,
            paperlessLinkCount: node.paperlessLinks.count
        )
        updated.nodes[nodeId] = node
        if nodeId == doc.rootId && (doc.title == oldSingle || doc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            let single = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !single.isEmpty {
                updated.title = single
            }
        }
        updated.updatedAt = now
        return LayoutEngine.computeLayout(updated)
    }

    public static func renameMap(
        in doc: MindmapDocument,
        title: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return doc }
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
        for id in toRemove {
            updated.nodes.removeValue(forKey: id)
        }
        updated.crossLinks.removeAll { toRemove.contains($0.fromId) || toRemove.contains($0.toId) }
        updated.updatedAt = now
        updated = refreshAncestorSizes(in: updated, startingFrom: parentId)
        return (LayoutEngine.computeLayout(updated), toRemove.count, nextSelection)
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

        var updated = doc
        oldParent.childIds.removeAll { $0 == nodeId }
        oldParent.updatedAt = now
        updated.nodes[oldParentId] = oldParent

        guard var newParent = updated.nodes[newParentId] else { return nil }
        let insertIndex = max(0, min(index ?? newParent.childIds.count, newParent.childIds.count))
        newParent.childIds.insert(nodeId, at: insertIndex)
        newParent.collapsed = false
        newParent.updatedAt = now
        updated.nodes[newParentId] = newParent

        let reparented = (oldParentId != newParentId)
        let oldPosition = node.position

        node.parentId = newParentId
        node.manualPosition = nil
        if let explicitSide = side {
            node.side = explicitSide
        } else if newParentId == doc.rootId {
            node.side = node.side ?? .right
        } else {
            node.side = newParent.side
        }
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
        updated = refreshAncestorSizes(in: updated, startingFrom: oldParentId)
        updated = refreshAncestorSizes(in: updated, startingFrom: newParentId)
        updated = refreshEstimatedSizes(in: updated, affectedIds: [nodeId])
        var laidOut = LayoutEngine.computeLayout(updated)

        if !reparented, let movedNode = laidOut.nodes[nodeId] {
            let dx = movedNode.position.x - oldPosition.x
            let dy = movedNode.position.y - oldPosition.y
            if abs(dx) > 0.01 || abs(dy) > 0.01 {
                var shiftedAny = false
                for descId in subtreeDescendants {
                    if var desc = laidOut.nodes[descId], desc.manualPosition == true {
                        desc.position = CanvasPoint(x: desc.position.x + dx, y: desc.position.y + dy)
                        desc.updatedAt = now
                        laidOut.nodes[descId] = desc
                        shiftedAny = true
                    }
                }
                if shiftedAny {
                    laidOut = LayoutEngine.computeLayout(laidOut)
                }
            }
        }

        return laidOut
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
        return LayoutEngine.computeLayout(updated)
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
        return LayoutEngine.computeLayout(updated)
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
        return LayoutEngine.computeLayout(updated)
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
        return LayoutEngine.computeLayout(updated)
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
        let cleaned = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = doc
        node.note = (cleaned?.isEmpty == false) ? note : nil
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
        updated = refreshAncestorSizes(in: updated, startingFrom: nodeId)
        return LayoutEngine.computeLayout(updated)
    }

    /// Toggles the checked state of a node's checkbox (enabling a checked task if none existed yet).
    public static func toggleTaskChecked(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        var updated = doc
        if var task = node.task {
            task.checked.toggle()
            node.task = task
        } else {
            node.task = NodeTask(checked: true)
        }
        node.updatedAt = now
        updated.nodes[nodeId] = node
        updated.updatedAt = now
        updated = refreshAncestorSizes(in: updated, startingFrom: nodeId)
        return LayoutEngine.computeLayout(updated)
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
        updated = refreshEstimatedSizes(in: updated, affectedIds: [nodeId])
        return LayoutEngine.computeLayout(updated)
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
        updated = refreshEstimatedSizes(in: updated, affectedIds: [nodeId])
        return LayoutEngine.computeLayout(updated)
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
        updated = refreshEstimatedSizes(in: updated, affectedIds: [nodeId])
        return LayoutEngine.computeLayout(updated)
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
        updated = refreshEstimatedSizes(in: updated, affectedIds: [nodeId])
        return LayoutEngine.computeLayout(updated)
    }

    // MARK: - Keyboard Navigation

    public static func findNextNode(
        in doc: MindmapDocument,
        from nodeId: String,
        direction: NavigationDirection
    ) -> String? {
        guard let current = doc.nodes[nodeId] else { return nil }
        let visible = visibleNodeIds(in: doc)

        if nodeId == doc.rootId {
            let visibleChildren = current.childIds.filter { visible.contains($0) }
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
            let siblings = parent.childIds.filter { id in
                guard visible.contains(id) else { return false }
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
                let visibleChildren = current.childIds.filter { visible.contains($0) }
                return middleElement(of: visibleChildren)
            }

        case .left:
            if isLeft {
                guard !current.collapsed else { return nil }
                let visibleChildren = current.childIds.filter { visible.contains($0) }
                return middleElement(of: visibleChildren)
            } else {
                return current.parentId
            }
        }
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
            lines.append("\(indent)\(bullet)\(firstLine)")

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
                if l.text != s.text || l.task != s.task || l.color != s.color
                    || l.parentId != s.parentId || (l.note ?? "") != (s.note ?? "")
                    || l.childIds != s.childIds && Set(l.childIds) == Set(s.childIds)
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

    private static func refreshEstimatedSizes(in doc: MindmapDocument, affectedIds: [String]) -> MindmapDocument {
        var updated = doc
        for id in affectedIds {
            guard var node = updated.nodes[id] else { continue }
            let depth = nodeDepth(in: updated, nodeId: id)
            let progress = taskProgress(in: updated, for: id)
            node.size = LayoutEngine.estimateNodeSize(
                text: node.text,
                depth: depth,
                hasTask: node.task != nil,
                hasProgressPill: progress.total > 0,
                attachmentCount: node.attachments.count,
                paperlessLinkCount: node.paperlessLinks.count
            )
            updated.nodes[id] = node
        }
        return updated
    }

    private static func refreshAncestorSizes(in doc: MindmapDocument, startingFrom nodeId: String) -> MindmapDocument {
        var ids: [String] = []
        var current: String? = nodeId
        var seen: Set<String> = []
        while let id = current, !seen.contains(id) {
            seen.insert(id)
            ids.append(id)
            current = doc.nodes[id]?.parentId
        }
        return refreshEstimatedSizes(in: doc, affectedIds: ids)
    }

    // MARK: - In-Map Search & Expand Ancestors (S5-09)

    /// Searches all nodes in pre-order tree traversal (including collapsed branches), matching text or note.
    public static func searchNodes(in doc: MindmapDocument, query: String) -> [String] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return [] }
        var matches: [String] = []
        var visited: Set<String> = []

        func visit(_ id: String) {
            guard !visited.contains(id), let node = doc.nodes[id] else { return }
            visited.insert(id)
            if node.text.lowercased().contains(wanted)
                || (node.note?.lowercased().contains(wanted) == true) {
                matches.append(id)
            }
            for cid in node.childIds {
                visit(cid)
            }
        }
        visit(doc.rootId)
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
        return (LayoutEngine.computeLayout(updated), true)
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

        public let root: Entry
        public let crossLinks: [Link]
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
        return SubtreeClipboard(root: rootEntry, crossLinks: internalLinks)
    }

    /// Pastes a copied subtree as a child of `parentId` (or right after `afterSiblingId` if specified).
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
        if parentId == doc.rootId {
            let rightCount = parent.childIds.filter { doc.nodes[$0]?.side != .left }.count
            let leftCount = parent.childIds.count - rightCount
            targetSide = (doc.layout.direction == .right || rightCount <= leftCount) ? .right : .left
            let usedColors = parent.childIds.compactMap { doc.nodes[$0]?.color }
            topBranchColor = clipboard.root.color ?? NodeColorId.nextBranchColor(usedColors: usedColors)
        } else {
            targetSide = parent.side
            topBranchColor = clipboard.root.color
        }

        func insert(_ entry: SubtreeClipboard.Entry, under pid: String, isTop: Bool) -> String {
            let newId = idGenerator()
            idMap[entry.originalId] = newId
            let childIds = entry.children.map { insert($0, under: newId, isTop: false) }
            let node = MindmapNode(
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
            updated.nodes[newId] = node
            return newId
        }

        let newRootId = insert(clipboard.root, under: parentId, isTop: true)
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
        let allNewIds = Array(idMap.values)
        updated = refreshEstimatedSizes(in: updated, affectedIds: allNewIds)
        updated = refreshAncestorSizes(in: updated, startingFrom: parentId)
        return (LayoutEngine.computeLayout(updated), newRootId)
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

        for entry in parsed {
            let pid = path[min(entry.depth, path.count - 1)]
            guard var parent = updated.nodes[pid] else { continue }
            let newId = idGenerator()

            var branchColor: NodeColorId? = nil
            var side: NodeSide? = (parent.side == .center) ? nil : parent.side
            if pid == updated.rootId {
                let used = parent.childIds.compactMap { updated.nodes[$0]?.color }
                branchColor = NodeColorId.nextBranchColor(usedColors: used)
                let rightCount = parent.childIds.filter { updated.nodes[$0]?.side != .left }.count
                let leftCount = parent.childIds.count - rightCount
                side = (updated.layout.direction == .right || rightCount <= leftCount) ? .right : .left
            }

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
            parent.childIds.append(newId)
            parent.collapsed = false
            parent.updatedAt = now
            updated.nodes[pid] = parent
            updated.nodes[newId] = node
            insertedIds.append(newId)

            if path.count > entry.depth + 1 {
                path.removeSubrange((entry.depth + 1)...)
            }
            path.append(newId)
        }

        updated.updatedAt = now
        updated = refreshEstimatedSizes(in: updated, affectedIds: insertedIds)
        updated = refreshAncestorSizes(in: updated, startingFrom: parentId)
        return (LayoutEngine.computeLayout(updated), insertedIds.count, insertedIds.first)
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
        var parts: [String] = [readableNodeText(node.text)]

        if let task = node.task {
            parts.append(task.checked ? "Aufgabe erledigt" : "Aufgabe offen")
        }

        let progress = taskProgress(in: doc, for: nodeId)
        if progress.total > 0 {
            parts.append("\(progress.done) von \(progress.total) erledigt")
        }

        if let note = node.note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Notiz")
        }

        if node.collapsed && !node.childIds.isEmpty {
            parts.append("eingeklappt")
            let hidden = hiddenDescendantCount(in: doc, for: nodeId)
            if hidden > 0 {
                parts.append("\(hidden) verborgen")
            }
        }

        return parts.joined(separator: ", ")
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
