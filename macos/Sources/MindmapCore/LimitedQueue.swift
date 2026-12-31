import Foundation

/// Jobs that go on in the background, but only a few of them at a time: each one holds a whole file in memory.
/// Not for several threads, everything including `done` happens on the main queue.
public final class LimitedQueue {
    /// `done` has to be called exactly once.
    public typealias Job = (_ done: @escaping () -> Void) -> Void

    private let limit: Int
    private var running = 0
    private var waiting: [(name: String, priority: Int, job: Job)] = []

    public init(limit: Int) {
        self.limit = limit
    }

    /// The highest priority goes first, and the oldest job within the same priority. May start before this returns.
    public func add(_ name: String = "", priority: Int = 0, _ job: @escaping Job) {
        waiting.append((name, priority, job))
        startNext()
    }

    /// Changes nothing if the job already runs.
    public func raise(_ name: String, to priority: Int) {
        guard let index = waiting.firstIndex(where: { $0.name == name }), waiting[index].priority < priority else { return }
        waiting[index].priority = priority
    }

    private func startNext() {
        while running < limit, !waiting.isEmpty {
            var next = 0
            for index in waiting.indices where waiting[index].priority > waiting[next].priority { next = index }
            let job = waiting.remove(at: next).job
            running += 1
            job {
                self.running -= 1
                self.startNext()
            }
        }
    }
}
