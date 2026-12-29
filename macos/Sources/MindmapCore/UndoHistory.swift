import Foundation

/// Bounded undo/redo stack for immutable value snapshots.
/// Supports at least 150 steps by default (200 steps default capacity),
/// optional German action names (S5-11) and selection tracking before/after each step (S5-09).
public struct UndoHistory<Value: Equatable> {
    public struct Step {
        public var value: Value
        public var actionName: String?
        public var selectionBefore: String?
        public var selectionAfter: String?

        public init(
            value: Value,
            actionName: String? = nil,
            selectionBefore: String? = nil,
            selectionAfter: String? = nil
        ) {
            self.value = value
            self.actionName = actionName
            self.selectionBefore = selectionBefore
            self.selectionAfter = selectionAfter
        }
    }

    public let capacity: Int
    private var past: [Step] = []
    private var future: [Step] = []
    public private(set) var current: Value
    private var currentActionName: String?
    private var currentSelectionBefore: String?
    private var currentSelectionAfter: String?

    public init(initial: Value, capacity: Int = 200) {
        precondition(capacity >= 1, "UndoHistory capacity must be at least 1.")
        self.capacity = capacity
        self.current = initial
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public var undoCount: Int { past.count }
    public var redoCount: Int { future.count }

    /// Name of the step that `undo()` would revert (e.g., "Löschen", "Umbenennen").
    public var undoActionName: String? { canUndo ? currentActionName : nil }
    /// Name of the step that `redo()` would re-apply.
    public var redoActionName: String? { future.last?.actionName }

    /// Records a new state if it differs from `current`, clearing redo history.
    @discardableResult
    public mutating func push(
        _ next: Value,
        actionName: String? = nil,
        selectionBefore: String? = nil,
        selectionAfter: String? = nil
    ) -> Bool {
        guard next != current else { return false }
        past.append(Step(
            value: current,
            actionName: currentActionName,
            selectionBefore: currentSelectionBefore,
            selectionAfter: currentSelectionAfter
        ))
        if past.count > capacity {
            past.removeFirst(past.count - capacity)
        }
        current = next
        currentActionName = actionName
        currentSelectionBefore = selectionBefore
        currentSelectionAfter = selectionAfter
        future.removeAll(keepingCapacity: true)
        return true
    }

    /// Makes `next` part of the last step instead of a new one, for text that is still being typed
    /// or naming a freshly created node.
    @discardableResult
    public mutating func extendLastStep(
        to next: Value,
        actionName: String? = nil,
        selectionAfter: String? = nil
    ) -> Bool {
        guard canUndo else {
            return push(next, actionName: actionName, selectionAfter: selectionAfter)
        }
        guard next != current else { return false }
        current = next
        if let name = actionName { currentActionName = name }
        if let sel = selectionAfter { currentSelectionAfter = sel }
        future.removeAll(keepingCapacity: true)
        return true
    }

    /// Replaces `current` without adding a history step (e.g., server revision update after save,
    /// or removing an empty freshly created node without creating an undo entry).
    public mutating func replaceCurrent(_ updated: Value) {
        current = updated
    }

    /// Drops the last step completely and returns to the previous value without recording redo
    /// (used when cancelling a freshly created empty node per DESIGN.md §6.4).
    @discardableResult
    public mutating func discardLastStep() -> (value: Value, selection: String?)? {
        guard let previous = past.popLast() else { return nil }
        let restoreSelection = currentSelectionBefore
        current = previous.value
        currentActionName = previous.actionName
        currentSelectionBefore = previous.selectionBefore
        currentSelectionAfter = previous.selectionAfter
        future.removeAll(keepingCapacity: true)
        return (current, restoreSelection)
    }

    @discardableResult
    public mutating func undo() -> Value? {
        return undoWithSelection()?.value
    }

    @discardableResult
    public mutating func undoWithSelection() -> (value: Value, selection: String?)? {
        guard let previous = past.popLast() else { return nil }
        let targetSelection = currentSelectionBefore
        future.append(Step(
            value: current,
            actionName: currentActionName,
            selectionBefore: currentSelectionBefore,
            selectionAfter: currentSelectionAfter
        ))
        current = previous.value
        currentActionName = previous.actionName
        currentSelectionBefore = previous.selectionBefore
        currentSelectionAfter = previous.selectionAfter
        return (current, targetSelection)
    }

    @discardableResult
    public mutating func redo() -> Value? {
        return redoWithSelection()?.value
    }

    @discardableResult
    public mutating func redoWithSelection() -> (value: Value, selection: String?)? {
        guard let next = future.popLast() else { return nil }
        past.append(Step(
            value: current,
            actionName: currentActionName,
            selectionBefore: currentSelectionBefore,
            selectionAfter: currentSelectionAfter
        ))
        current = next.value
        currentActionName = next.actionName
        currentSelectionBefore = next.selectionBefore
        currentSelectionAfter = next.selectionAfter
        return (current, next.selectionAfter)
    }

    public mutating func reset(to value: Value) {
        past.removeAll(keepingCapacity: false)
        future.removeAll(keepingCapacity: false)
        current = value
        currentActionName = nil
        currentSelectionBefore = nil
        currentSelectionAfter = nil
    }
}
