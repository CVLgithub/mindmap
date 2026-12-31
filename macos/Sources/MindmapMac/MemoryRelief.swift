import AppKit
import Darwin

/// After something large is gone, the allocator keeps its empty pages for later, and they go on counting as memory of
/// the app. This hands them back in the background. Use it from the main queue.
final class MemoryRelief {
    static let shared = MemoryRelief()

    /// The memory of what just ended is only free after the current event.
    private static let delay: TimeInterval = 1
    private static let pause: TimeInterval = 10

    /// True from `plan` until the pages are back.
    private(set) var isPending = false
    /// For `EfficiencyProbe`, which wants to look at the memory before and after: `plan` then waits for `runNow`.
    var isManual = false
    private var last = -Double.infinity

    /// Several calls lead to one run, and there are at least ten seconds between two of them.
    func plan() {
        guard !isPending else { return }
        isPending = true
        if !isManual { run(after: max(Self.delay, last + Self.pause - ProcessInfo.processInfo.systemUptime)) }
    }

    private func run(after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            // Never while the user is typing, scrolling or dragging: whoever needs memory meanwhile has to wait.
            if let event = NSApp.currentEvent, ProcessInfo.processInfo.systemUptime - event.timestamp < Self.delay {
                return self.run(after: Self.delay)
            }
            self.runNow()
        }
    }

    func runNow() {
        DispatchQueue.global(qos: .utility).async {
            malloc_zone_pressure_relief(nil, 0)
            DispatchQueue.main.async {
                self.last = ProcessInfo.processInfo.systemUptime
                self.isPending = false
            }
        }
    }
}
