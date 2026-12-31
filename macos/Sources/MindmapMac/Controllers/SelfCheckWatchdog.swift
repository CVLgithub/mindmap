#if DEBUG
import AppKit

/// A check that hangs would only end with the time limit of the CI step, and nobody would know where. This ends
/// the app before that and writes down what the main thread was doing. Only part of debug builds.
enum SelfCheckWatchdog {
    static func watch(_ name: String, seconds: Double, _ check: () -> Bool) -> Bool {
        let alarm = DispatchWorkItem {
            fputs("ERROR: [\(name)] hangs for \(Int(seconds)) s, this is where:\n", stderr)
            let sample = Process()
            sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sample.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "1", "-file", "/dev/stdout"]
            sample.standardOutput = FileHandle.standardError
            sample.standardError = FileHandle.standardError
            if (try? sample.run()) != nil { sample.waitUntilExit() }
            _exit(1)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds, execute: alarm)
        defer { alarm.cancel() }
        return check()
    }
}

/// AppKit catches exceptions in its event loop and goes on. A check would simply stop there without a word, so in
/// the CI screenshot run such an exception ends the app instead.
final class SelfCheckApplication: NSApplication {
    static var isWanted: Bool { CommandLine.arguments.contains("--render-demo-screenshots") }

    override func reportException(_ exception: NSException) {
        fputs("ERROR: \(exception.name.rawValue): \(exception.reason ?? "")\n", stderr)
        fputs(exception.callStackSymbols.joined(separator: "\n") + "\n", stderr)
        _exit(1)
    }
}
#endif
