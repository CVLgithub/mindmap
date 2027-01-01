import Foundation

/// Jobs that go on in the background, but only a few of them at a time: each one holds a whole file in memory.
/// Not for several threads, everything including `done` happens on the main queue.
public final class LimitedQueue {
    public enum End {
        /// It worked, or there was at least an answer.
        case answered
        /// No connection, or no answer in time.
        case unreachable

        public init<Value>(_ result: Result<Value, MindmapAPIError>) {
            if case .failure(.network) = result { self = .unreachable } else { self = .answered }
        }
    }

    /// `done` has to be called exactly once.
    public typealias Job = (_ done: @escaping (End) -> Void) -> Void

    private let limit: Int
    private var running = 0
    private var waiting: [(name: String, priority: Int, job: Job, giveUp: (() -> Void)?)] = []
    /// Jobs that were `unreachable`, one after the other without any answer in between.
    private var failures = 0
    /// Jobs are about to be given up. Whoever still prepares more of them can stop.
    public var onGiveUp: (() -> Void)?

    public init(limit: Int) {
        self.limit = limit
    }

    /// The highest priority goes first, and the oldest job within the same priority. May start before this returns.
    /// `giveUp` is called instead of the job if the server seems to be away, see `giveUpWaiting`.
    public func add(_ name: String = "", priority: Int = 0, giveUp: (() -> Void)? = nil, _ job: @escaping Job) {
        waiting.append((name, priority, job, giveUp))
        startNext()
    }

    /// Changes nothing if the job already runs.
    public func raise(_ name: String, to priority: Int) {
        guard let index = waiting.firstIndex(where: { $0.name == name }), waiting[index].priority < priority else { return }
        waiting[index].priority = priority
    }

    /// Ends every job that has not started yet and that can be given up. Happens by itself after two jobs without an
    /// answer: each one waits for its own time limit, and all of them together would take minutes.
    public func giveUpWaiting() {
        onGiveUp?()
        let ended = waiting.filter { $0.giveUp != nil }
        waiting.removeAll { $0.giveUp != nil }
        for item in ended { item.giveUp?() }
    }

    private func startNext() {
        // After one failure, the next answer decides: whatever started now would only wait as well.
        while running < (failures > 0 ? 1 : limit), !waiting.isEmpty {
            var next = 0
            for index in waiting.indices where waiting[index].priority > waiting[next].priority { next = index }
            let job = waiting.remove(at: next).job
            running += 1
            job { self.finish($0) }
        }
    }

    private func finish(_ end: End) {
        running -= 1
        switch end {
        case .answered:
            failures = 0
        case .unreachable:
            failures += 1
            if failures == 2 {
                // Whoever tries again gets a fresh start.
                failures = 0
                giveUpWaiting()
            }
        }
        startNext()
    }
}
