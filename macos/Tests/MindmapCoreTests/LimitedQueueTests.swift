import XCTest
@testable import MindmapCore

final class LimitedQueueTests: XCTestCase {
    private var started: [String] = []
    private var ends: [String: () -> Void] = [:]

    private func add(_ name: String, priority: Int = 0, to queue: LimitedQueue) {
        queue.add(name, priority: priority) { done in
            self.started.append(name)
            self.ends[name] = done
        }
    }

    func testRunsOnlyAFewAtATimeAndInOrder() {
        let queue = LimitedQueue(limit: 2)
        for name in ["a", "b", "c", "d"] { add(name, to: queue) }
        XCTAssertEqual(started, ["a", "b"])
        ends["b"]?()
        XCTAssertEqual(started, ["a", "b", "c"])
        ends["a"]?()
        ends["c"]?()
        XCTAssertEqual(started, ["a", "b", "c", "d"])
        ends["d"]?()
        add("e", to: queue)
        XCTAssertEqual(started.last, "e")
    }

    func testWhatIsVisibleNowGoesFirst() {
        let queue = LimitedQueue(limit: 1)
        add("a", priority: 1, to: queue)
        for name in ["b", "c", "d"] { add(name, priority: 1, to: queue) }
        add("e", priority: 2, to: queue)
        queue.raise("d", to: 2)
        queue.raise("a", to: 3)
        queue.raise("d", to: 1)
        queue.raise("missing", to: 9)
        for name in ["a", "d", "e", "b", "c"] { ends[name]?() }
        XCTAssertEqual(started, ["a", "d", "e", "b", "c"])
    }

    func testJobsThatEndAtOnce() {
        let queue = LimitedQueue(limit: 1)
        var count = 0
        for _ in 0..<1000 {
            queue.add { done in
                count += 1
                done()
            }
        }
        XCTAssertEqual(count, 1000)
    }
}
