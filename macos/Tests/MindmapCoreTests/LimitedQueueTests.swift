import XCTest
@testable import MindmapCore

final class LimitedQueueTests: XCTestCase {
    private var started: [String] = []
    private var ends: [String: (LimitedQueue.End) -> Void] = [:]
    private var givenUp: [String] = []

    private func add(_ name: String, priority: Int = 0, to queue: LimitedQueue) {
        queue.add(name, priority: priority) { done in
            self.started.append(name)
            self.ends[name] = done
        }
    }

    /// Like an upload or a download.
    private func addTransfers(_ names: [String], to queue: LimitedQueue) {
        for name in names {
            queue.add(name, giveUp: { self.givenUp.append(name) }, { done in
                self.started.append(name)
                self.ends[name] = done
            })
        }
    }

    func testRunsOnlyAFewAtATimeAndInOrder() {
        let queue = LimitedQueue(limit: 2)
        for name in ["a", "b", "c", "d"] { add(name, to: queue) }
        XCTAssertEqual(started, ["a", "b"])
        ends["b"]?(.answered)
        XCTAssertEqual(started, ["a", "b", "c"])
        ends["a"]?(.answered)
        ends["c"]?(.answered)
        XCTAssertEqual(started, ["a", "b", "c", "d"])
        ends["d"]?(.answered)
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
        for name in ["a", "d", "e", "b", "c"] { ends[name]?(.answered) }
        XCTAssertEqual(started, ["a", "d", "e", "b", "c"])
    }

    func testJobsThatEndAtOnce() {
        let queue = LimitedQueue(limit: 1)
        var count = 0
        for _ in 0..<1000 {
            queue.add { done in
                count += 1
                done(.answered)
            }
        }
        XCTAssertEqual(count, 1000)
    }

    func testGivesUpWhatWaitsAfterTwoFailuresInARow() {
        let queue = LimitedQueue(limit: 2)
        addTransfers(["a", "b", "c", "d", "e"], to: queue)
        add("other", to: queue)
        ends["a"]?(.unreachable)
        // "b" decides. Another one would only wait for its time limit as well.
        XCTAssertEqual(started, ["a", "b"])
        XCTAssertEqual(givenUp, [])
        ends["b"]?(.unreachable)
        XCTAssertEqual(givenUp, ["c", "d", "e"])
        XCTAssertEqual(started, ["a", "b", "other"])
        ends["other"]?(.answered)

        // The next attempt runs as usual, with both places
        addTransfers(["f", "g", "h"], to: queue)
        XCTAssertEqual(started.suffix(2), ["f", "g"])
        ends["f"]?(.answered)
        ends["g"]?(.answered)
        XCTAssertEqual(started.last, "h")
        XCTAssertEqual(givenUp, ["c", "d", "e"])
    }

    func testAnAnswerInBetweenKeepsTheRest() {
        let queue = LimitedQueue(limit: 2)
        let names = (0..<12).map { "\($0)" }
        addTransfers(names, to: queue)
        // Every second one is too large for the slow connection
        for (index, name) in names.enumerated() { ends[name]?(index % 2 == 0 ? .unreachable : .answered) }
        XCTAssertEqual(started, names)
        XCTAssertEqual(givenUp, [])
        addTransfers(["a", "b", "c"], to: queue)
        XCTAssertEqual(started.suffix(2), ["a", "b"])
    }

    /// With every order of answers and failures: each job ends exactly once, and no place is lost.
    func testEveryJobEndsOnceWhateverHappens() {
        for limit in 1...3 {
            for pattern in 0..<256 {
                let queue = LimitedQueue(limit: limit)
                var open: [(name: Int, done: (LimitedQueue.End) -> Void)] = []
                var ended: [Int] = []
                for name in 0..<8 {
                    queue.add(giveUp: { ended.append(name) }, { open.append((name, $0)) })
                }
                var step = 0
                while !open.isEmpty {
                    XCTAssertLessThanOrEqual(open.count, limit)
                    let job = open.remove(at: step % open.count)
                    ended.append(job.name)
                    job.done(pattern >> step & 1 == 1 ? .unreachable : .answered)
                    step += 1
                }
                XCTAssertEqual(ended.sorted(), Array(0..<8), "limit \(limit), pattern \(pattern)")
                // After an answer, all places are free again
                queue.add { $0(.answered) }
                var running = 0
                for _ in 0..<5 { queue.add { _ in running += 1 } }
                XCTAssertEqual(running, limit, "limit \(limit), pattern \(pattern)")
            }
        }
    }

    func testTryingAgainWhileGivingUp() {
        let queue = LimitedQueue(limit: 1)
        var isTriedAgain = false
        addTransfers(["a", "b"], to: queue)
        queue.add(giveUp: { queue.add { done in
            isTriedAgain = true
            done(.answered)
        } }, { _ in XCTFail("runs without connection") })
        ends["a"]?(.unreachable)
        XCTAssertEqual(started, ["a", "b"])
        XCTAssertFalse(isTriedAgain)
        ends["b"]?(.unreachable)
        XCTAssertTrue(isTriedAgain)
        addTransfers(["c", "d"], to: queue)
        XCTAssertEqual(started, ["a", "b", "c"])
    }

    func testAnotherServerGivesUpWhatWaits() {
        let queue = LimitedQueue(limit: 2)
        addTransfers(["a", "b", "c", "d"], to: queue)
        queue.giveUpWaiting()
        XCTAssertEqual(givenUp, ["c", "d"])
        ends["a"]?(.answered)
        ends["b"]?(.unreachable)
        addTransfers(["e"], to: queue)
        XCTAssertEqual(started, ["a", "b", "e"])
    }
}
