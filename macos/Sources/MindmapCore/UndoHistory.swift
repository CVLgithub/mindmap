import Foundation

/// Bounded undo/redo stack for immutable value snapshots.
/// Supports at least 150 steps by default (200 steps default capacity).
public struct UndoHistory<Value: Equatable> {
    public let capacity: Int
    private var past: [Value] = []
    private var future: [Value] = []
    public private(set) var current: Value

    public init(initial: Value, capacity: Int = 200) {
        precondition(capacity >= 1, "UndoHistory capacity must be at least 1.")
        self.capacity = capacity
        self.current = initial
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public var undoCount: Int { past.count }
    public var redoCount: Int { future.count }

    /// Records a new state if it differs from `current`, clearing redo history.
    @discardableResult
    public mutating func push(_ next: Value) -> Bool {
        guard next != current else { return false }
        past.append(current)
        if past.count > capacity {
            past.removeFirst(past.count - capacity)
        }
        current = next
        future.removeAll(keepingCapacity: true)
        return true
    }

    /// Makes `next` part of the last step instead of a new one, for text that is still being typed.
    @discardableResult
    public mutating func extendLastStep(to next: Value) -> Bool {
        guard canUndo else { return push(next) }
        guard next != current else { return false }
        current = next
        future.removeAll(keepingCapacity: true)
        return true
    }

    /// Replaces `current` without adding a history step (e.g., server revision update after save).
    public mutating func replaceCurrent(_ updated: Value) {
        current = updated
    }

    @discardableResult
    public mutating func undo() -> Value? {
        guard let previous = past.popLast() else { return nil }
        future.append(current)
        current = previous
        return current
    }

    @discardableResult
    public mutating func redo() -> Value? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        current = next
        return current
    }

    public mutating func reset(to value: Value) {
        past.removeAll(keepingCapacity: false)
        future.removeAll(keepingCapacity: false)
        current = value
    }
}
