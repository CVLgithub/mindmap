import Foundation

/// What turns one version of a mindmap into another: the changed nodes, not the whole map.
struct MindmapDocumentPatch {
    /// Everything except the nodes. Arrays share their storage with the version they come from.
    private var header: MindmapDocument
    private var changed: [(id: String, node: MindmapNode)] = []
    /// Nodes that only moved, which happens to many nodes with every new line
    private var moved: [(id: String, position: CanvasPoint, side: NodeSide?)] = []
    private var removedIds: [String] = []

    /// The patch that turns `source` into `target`.
    init(from source: MindmapDocument, to target: MindmapDocument) {
        header = target
        header.nodes = [:]

        // Two versions of a map usually store their nodes in the same order, so walking both side by side
        // saves most lookups. Working with indices avoids copying nodes that did not change.
        let old = source.nodes
        let new = target.nodes
        var candidate = old.startIndex
        var shared = 0
        var index = new.startIndex
        while index != new.endIndex {
            defer { index = new.index(after: index) }
            let match: Dictionary<String, MindmapNode>.Index
            if candidate != old.endIndex, old.keys[candidate] == new.keys[index] {
                match = candidate
            } else if let found = old.index(forKey: new.keys[index]) {
                match = found
            } else {
                changed.append((new.keys[index], new.values[index]))
                continue
            }
            candidate = old.index(after: match)
            shared += 1
            if old.values[match] == new.values[index] { continue }

            let node = new.values[index]
            var previous = old.values[match]
            previous.position = node.position
            previous.side = node.side
            if previous == node {
                moved.append((new.keys[index], node.position, node.side))
            } else {
                changed.append((new.keys[index], node))
            }
        }
        if shared < source.nodes.count {
            removedIds = source.nodes.keys.filter { target.nodes[$0] == nil }
        }
        changed = Self.fitted(changed)
        moved = Self.fitted(moved)
        removedIds = Self.fitted(removedIds)
    }

    /// A growing array reserves up to twice of what it needs, and a patch stays for up to 200 steps.
    private static func fitted<Element>(_ array: [Element]) -> [Element] {
        guard array.capacity - array.count > array.count / 8 else { return array }
        var result: [Element] = []
        result.reserveCapacity(array.count)
        result.append(contentsOf: array)
        return result
    }

    func apply(to source: MindmapDocument) -> MindmapDocument {
        var result = header
        result.nodes = source.nodes
        for id in removedIds { result.nodes.removeValue(forKey: id) }
        for node in moved {
            guard let index = result.nodes.index(forKey: node.id) else { continue }
            result.nodes.values[index].position = node.position
            result.nodes.values[index].side = node.side
        }
        for entry in changed { result.nodes[entry.id] = entry.node }
        return result
    }

    /// Number of nodes the patch stores, for tests and measurements.
    var storedNodeCount: Int { changed.count + moved.count + removedIds.count }
    /// Number of nodes there is room for, for tests.
    var reservedNodeCount: Int { changed.capacity + moved.capacity + removedIds.capacity }
}

/// Undo and redo for mindmaps with the same behavior as `UndoHistory<MindmapDocument>`.
///
/// Only the versions right before and after the current one are kept whole. All others are stored as the
/// difference to their neighbour, because 200 whole copies of a large map take several hundred megabytes.
public struct DocumentUndoHistory {
    private struct Labels {
        var actionName: String?
        var selectionBefore: String?
        var selectionAfter: String?
    }

    /// Versions on one side of the current one, the nearest whole and the others as differences.
    private struct Versions {
        private(set) var nearest: (document: MindmapDocument, labels: Labels)?
        /// The last patch leads from `nearest` one version further away.
        private var patches: [(patch: MindmapDocumentPatch, labels: Labels)] = []

        var count: Int { nearest == nil ? 0 : patches.count + 1 }

        mutating func push(_ document: MindmapDocument, _ labels: Labels, capacity: Int = .max) {
            if let previous = nearest {
                patches.append((MindmapDocumentPatch(from: document, to: previous.document), previous.labels))
            }
            nearest = (document, labels)
            if count > capacity { patches.removeFirst(count - capacity) }
        }

        mutating func pop() -> (document: MindmapDocument, labels: Labels)? {
            guard let result = nearest else { return nil }
            nearest = patches.popLast().map { ($0.patch.apply(to: result.document), $0.labels) }
            return result
        }

        mutating func removeAll() {
            nearest = nil
            patches.removeAll()
        }

        var storedNodeCount: Int { patches.reduce(0) { $0 + $1.patch.storedNodeCount } }
    }

    public let capacity: Int
    public private(set) var current: MindmapDocument
    private var currentLabels = Labels()
    private var past = Versions()
    private var future = Versions()

    public init(initial: MindmapDocument, capacity: Int = 200) {
        precondition(capacity >= 1, "DocumentUndoHistory capacity must be at least 1.")
        self.capacity = capacity
        self.current = initial
    }

    public var canUndo: Bool { past.count > 0 }
    public var canRedo: Bool { future.count > 0 }
    public var undoCount: Int { past.count }
    public var redoCount: Int { future.count }

    /// Name of the step that `undo()` would revert (e.g., "Löschen", "Umbenennen").
    public var undoActionName: String? { canUndo ? currentLabels.actionName : nil }
    /// Name of the step that `redo()` would re-apply.
    public var redoActionName: String? { future.nearest?.labels.actionName }

    /// Nodes stored in differences, for tests and measurements.
    public var storedNodeCount: Int { past.storedNodeCount + future.storedNodeCount }

    /// Records a new state if it differs from `current`, clearing redo history.
    /// `assumeChanged` skips the comparison if the caller already made it.
    @discardableResult
    public mutating func push(
        _ next: MindmapDocument,
        actionName: String? = nil,
        selectionBefore: String? = nil,
        selectionAfter: String? = nil,
        assumeChanged: Bool = false
    ) -> Bool {
        guard assumeChanged || next != current else { return false }
        past.push(current, currentLabels, capacity: capacity)
        current = next
        currentLabels = Labels(actionName: actionName, selectionBefore: selectionBefore, selectionAfter: selectionAfter)
        future.removeAll()
        return true
    }

    /// Makes `next` part of the last step instead of a new one, for text that is still being typed
    /// or naming a freshly created node.
    @discardableResult
    public mutating func extendLastStep(
        to next: MindmapDocument,
        actionName: String? = nil,
        selectionAfter: String? = nil,
        assumeChanged: Bool = false
    ) -> Bool {
        guard canUndo else {
            return push(next, actionName: actionName, selectionAfter: selectionAfter, assumeChanged: assumeChanged)
        }
        guard assumeChanged || next != current else { return false }
        current = next
        if let name = actionName { currentLabels.actionName = name }
        if let selection = selectionAfter { currentLabels.selectionAfter = selection }
        future.removeAll()
        return true
    }

    /// Replaces `current` without adding a history step (e.g., server revision update after save,
    /// or removing an empty freshly created node without creating an undo entry).
    public mutating func replaceCurrent(_ updated: MindmapDocument) {
        current = updated
    }

    /// Drops the last step completely and returns to the previous value without recording redo
    /// (used when cancelling a freshly created empty node per DESIGN.md §6.4).
    @discardableResult
    public mutating func discardLastStep() -> (value: MindmapDocument, selection: String?)? {
        guard let previous = past.pop() else { return nil }
        let selection = currentLabels.selectionBefore
        current = previous.document
        currentLabels = previous.labels
        future.removeAll()
        return (current, selection)
    }

    @discardableResult
    public mutating func undoWithSelection() -> (value: MindmapDocument, selection: String?)? {
        guard let previous = past.pop() else { return nil }
        let selection = currentLabels.selectionBefore
        future.push(current, currentLabels)
        current = previous.document
        currentLabels = previous.labels
        return (current, selection)
    }

    @discardableResult
    public mutating func redoWithSelection() -> (value: MindmapDocument, selection: String?)? {
        guard let next = future.pop() else { return nil }
        past.push(current, currentLabels)
        current = next.document
        currentLabels = next.labels
        return (current, next.labels.selectionAfter)
    }

    @discardableResult
    public mutating func undo() -> MindmapDocument? { undoWithSelection()?.value }

    @discardableResult
    public mutating func redo() -> MindmapDocument? { redoWithSelection()?.value }

    public mutating func reset(to value: MindmapDocument) {
        past.removeAll()
        future.removeAll()
        current = value
        currentLabels = Labels()
    }
}
