// Stand vor den Optimierungen aus Etappe 2 (Commit 9d20e27), nur als Vergleich für die Tests.
// Nicht anpassen: Die Paritätstests prüfen, dass die schnelle Fassung dasselbe liefert.
import Foundation
@testable import MindmapCore

/// Pure functional tree operations for `MindmapDocument`.
enum LegacyMindmapOperations {

    static func createMindmap(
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
        let rootSize = LegacyLayoutEngine.estimateNodeSize(text: displayRoot, depth: 0)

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
        return LegacyLayoutEngine.computeLayout(doc)
    }

    // MARK: - Queries

    static func nodeDepth(in doc: MindmapDocument, nodeId: String) -> Int {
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

    static func isDescendant(in doc: MindmapDocument, candidateId: String, of ancestorId: String) -> Bool {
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
    static func effectiveColor(in doc: MindmapDocument, for nodeId: String) -> NodeColorId? {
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
    static func taskProgress(in doc: MindmapDocument, for nodeId: String) -> TaskProgress {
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
    static func hiddenDescendantCount(in doc: MindmapDocument, for nodeId: String) -> Int {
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
    static func visibleNodeIds(in doc: MindmapDocument) -> Set<String> {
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
    static func descendantIds(in doc: MindmapDocument, of nodeId: String) -> Set<String> {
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
    static func isSubtreeCompleted(in doc: MindmapDocument, nodeId: String) -> Bool {
        guard let node = doc.nodes[nodeId] else { return false }
        let progress = taskProgress(in: doc, for: nodeId)
        if progress.total > 0 {
            let ownDone = node.task?.checked ?? true
            return ownDone && progress.isAllDone
        }
        return node.task?.checked == true
    }

    // MARK: - Mutations

    static func addChild(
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
            size: LegacyLayoutEngine.estimateNodeSize(text: text, depth: childDepth),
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
        return (LegacyLayoutEngine.computeLayout(updated), newId)
    }

    static func addSibling(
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
            size: LegacyLayoutEngine.estimateNodeSize(text: text, depth: depth),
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
        return (LegacyLayoutEngine.computeLayout(updated), newId)
    }

    static func renameNode(
        in doc: MindmapDocument,
        nodeId: String,
        text: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard var node = doc.nodes[nodeId] else { return doc }
        let oldTitle = TextLines.trimmed(node.text)
        let oldSingle = node.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = doc
        node.text = text
        node.updatedAt = now
        let depth = nodeDepth(in: doc, nodeId: nodeId)
        let progress = taskProgress(in: doc, for: nodeId)
        node.size = LegacyLayoutEngine.estimateNodeSize(
            text: text,
            depth: depth,
            hasTask: node.task != nil,
            hasProgressPill: progress.total > 0,
            attachmentCount: node.attachments.count,
            paperlessLinkCount: node.paperlessLinks.count
        )
        updated.nodes[nodeId] = node
        if nodeId == doc.rootId && (doc.title == oldTitle || doc.title == oldSingle || doc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            let single = TextLines.trimmed(text)
            if !single.isEmpty {
                updated.title = single
            }
        }
        updated.updatedAt = now
        return LegacyLayoutEngine.computeLayout(updated)
    }

    static func renameMap(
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

    static func deleteNode(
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
        return (LegacyLayoutEngine.computeLayout(updated), toRemove.count, nextSelection)
    }

    static func moveNode(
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
        updated = refreshAncestorSizes(in: updated, startingFrom: oldParentId)
        updated = refreshAncestorSizes(in: updated, startingFrom: newParentId)
        updated = refreshEstimatedSizes(in: updated, affectedIds: [nodeId])
        var laidOut = LegacyLayoutEngine.computeLayout(updated)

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
                    laidOut = LegacyLayoutEngine.computeLayout(laidOut)
                }
            }
        }

        return laidOut
    }

    /// Places a node freely on the canvas and marks `manualPosition = true`.
    /// When `moveSubtree` is true, manually positioned descendants shift by the same delta while
    /// auto-positioned descendants follow via `LegacyLayoutEngine.computeLayout`.
    /// When `moveSubtree` is false, direct visible children are pinned at their current positions.
    static func setNodePosition(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    static func resetNodePosition(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    static func resetLayout(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    static func hasManualPositions(in doc: MindmapDocument) -> Bool {
        return doc.nodes.values.contains { $0.manualPosition == true }
    }

    static func reorderSibling(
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

    static func toggleCollapse(
        in doc: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard let node = doc.nodes[nodeId], !node.childIds.isEmpty else {
            return doc
        }
        return setCollapsed(in: doc, nodeId: nodeId, collapsed: !node.collapsed, now: now)
    }

    static func setCollapsed(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    static func setNodeColor(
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

    static func setNodeNote(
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
    static func toggleNodeTask(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    /// Toggles the checked state of a node's checkbox (enabling a checked task if none existed yet).
    static func toggleTaskChecked(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    // MARK: - Cross Links

    static func addCrossLink(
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

    static func updateCrossLink(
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

    static func removeCrossLink(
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

    static func addAttachment(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    /// Puts `attachment` in the place of an older one, or at the end if that is gone.
    static func replaceAttachment(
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

    static func removeAttachment(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    static func addPaperlessLink(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    static func removePaperlessLink(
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
        return LegacyLayoutEngine.computeLayout(updated)
    }

    // MARK: - Keyboard Navigation

    static func findNextNode(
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

    // MARK: - Internal size recalculation

    private static func refreshEstimatedSizes(in doc: MindmapDocument, affectedIds: [String]) -> MindmapDocument {
        var updated = doc
        for id in affectedIds {
            guard var node = updated.nodes[id] else { continue }
            let depth = nodeDepth(in: updated, nodeId: id)
            let progress = taskProgress(in: updated, for: id)
            node.size = LegacyLayoutEngine.estimateNodeSize(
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
    static func searchNodes(in doc: MindmapDocument, query: String) -> [String] {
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
    static func expandAncestors(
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
        return (LegacyLayoutEngine.computeLayout(updated), true)
    }

    // MARK: - Outline Navigation, Indent & Outdent (S5-10)

    /// Flat pre-order list of visible node IDs matching the Outline view rows.
    static func visibleOutlineOrder(in doc: MindmapDocument) -> [String] {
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
    static func indentNode(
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
    static func outdentNode(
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

    /// Serializes a node and its subtree as tab-indented plain text for clipboard interoperability.
    static func serializeSubtreeAsText(in doc: MindmapDocument, nodeId: String) -> String {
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

    static func copySubtree(in doc: MindmapDocument, nodeId: String) -> MindmapOperations.SubtreeClipboard? {
        guard doc.nodes[nodeId] != nil else { return nil }
        var included: Set<String> = []

        func capture(_ id: String) -> MindmapOperations.SubtreeClipboard.Entry? {
            guard !included.contains(id), let node = doc.nodes[id] else { return nil }
            included.insert(id)
            let children = node.childIds.compactMap { capture($0) }
            return MindmapOperations.SubtreeClipboard.Entry(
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
        let internalLinks = doc.crossLinks.compactMap { link -> MindmapOperations.SubtreeClipboard.Link? in
            guard included.contains(link.fromId) && included.contains(link.toId) else { return nil }
            return MindmapOperations.SubtreeClipboard.Link(
                fromOriginalId: link.fromId,
                toOriginalId: link.toId,
                label: link.label,
                color: link.color
            )
        }
        return MindmapOperations.SubtreeClipboard(root: rootEntry, crossLinks: internalLinks)
    }

    /// Pastes a copied subtree as a child of `parentId` (or right after `afterSiblingId` if specified).
    static func pasteSubtree(
        into doc: MindmapDocument,
        parentId: String,
        afterSiblingId: String? = nil,
        clipboard: MindmapOperations.SubtreeClipboard,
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

        func insert(_ entry: MindmapOperations.SubtreeClipboard.Entry, under pid: String, isTop: Bool) -> String {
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
        return (LegacyLayoutEngine.computeLayout(updated), newRootId)
    }

    /// Duplicates `nodeId` (and its whole subtree) as a sibling directly below `nodeId`.
    /// On the root node, returns `nil` (cannot duplicate root).
    static func duplicateNode(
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
    static func pasteTextLines(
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
        return (LegacyLayoutEngine.computeLayout(updated), insertedIds.count, insertedIds.first)
    }
}
