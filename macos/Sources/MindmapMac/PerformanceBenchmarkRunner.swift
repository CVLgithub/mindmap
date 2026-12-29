import AppKit
import Darwin
import Foundation
import MindmapCore

/// Headless macOS Release-binary benchmark suite (`MindmapMac --run-benchmarks <output.json>`).
/// Runs deterministic synthetic benchmarks across MindmapCore and AppKit/UI (Catalina 10.15 compatible).
enum PerformanceBenchmarkRunner {

    private static let viewportWidth: CGFloat = 1440
    private static let viewportHeight: CGFloat = 900
    private static let defaultInsets = NSEdgeInsets(top: 64, left: 276, bottom: 76, right: 32)

    static func runAndWrite(to outputURL: URL) -> Bool {
        let bundles = [100, 1000, 5000].map { SyntheticMindmapGenerator.generate(nodeCount: $0) }
        var results: [BenchmarkMeasurement] = []

        fputs("[benchmarks] Generating synthetic maps: 100, 1000, 5000 nodes...\n", stderr)
        fflush(stderr)
        fputs("[benchmarks] Running MindmapCore benchmarks...\n", stderr)
        fflush(stderr)
        results.append(contentsOf: PerformanceBenchmarks.runCoreBenchmarks(bundles: bundles))

        fputs("[benchmarks] Running AppKit / UI benchmarks...\n", stderr)
        fflush(stderr)
        results.append(contentsOf: runAppKitBenchmarks(bundles: bundles))

        let report = BenchmarkReport(
            schemaVersion: 1,
            environment: BenchmarkEnvironment(),
            maps: bundles.map { $0.summary },
            results: results
        )

        let table = PerformanceBenchmarks.formatSummaryTable(report)
        print(table)
        fflush(stdout)

        do {
            let dir = outputURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: outputURL, options: .atomic)
            fputs("[benchmarks] Wrote JSON report to \(outputURL.path)\n", stderr)
            return true
        } catch {
            fputs("[benchmarks] ERROR writing report: \(error)\n", stderr)
            return false
        }
    }

    static func runProbe(named name: String, to outputURL: URL) -> Bool {
        let prevAppAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .aqua)
        defer { NSApp.appearance = prevAppAppearance }

        let measurements: [BenchmarkMeasurement]
        switch name {
        case "outline-5000":
            let bundle = SyntheticMindmapGenerator.generate(nodeCount: 5000)
            measurements = measureOutlineDirect(bundle: bundle)
        default:
            fputs("[benchmarks] Unknown probe: \(name)\n", stderr)
            return false
        }

        do {
            let data = try JSONEncoder().encode(measurements)
            try data.write(to: outputURL, options: .atomic)
            return true
        } catch {
            fputs("[benchmarks] Probe write failed: \(error)\n", stderr)
            return false
        }
    }

    // MARK: - AppKit / UI Benchmarks

    private static func runAppKitBenchmarks(bundles: [SyntheticMapBundle]) -> [BenchmarkMeasurement] {
        var results: [BenchmarkMeasurement] = []
        let prevAppAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .aqua)
        defer { NSApp.appearance = prevAppAppearance }

        // 1. Window / MainWindowController initialization + initial Demo-Map
        logProgress("ui.windowInitDemoMap")
        let winInit = measureWindowInit()
        logDone(winInit)
        results.append(winInit)

        // 2. MindmapCanvasView offscreen render (1x, 2x, 10x pan, 10x zoom, 200 hit-tests)
        for bundle in bundles {
            logProgress("canvas (\(bundle.nodeCount) nodes)")
            results.append(contentsOf: measureCanvas(bundle: bundle))
        }

        // 3. OutlineView initial reload & single-node update
        for bundle in bundles {
            logProgress("outline (\(bundle.nodeCount) nodes)")
            results.append(contentsOf: measureOutline(bundle: bundle))
        }

        // 4. AppState main-thread node edit cost (incl. DraftCache save, Layout, Notifications, Canvas update)
        for bundle in bundles where bundle.nodeCount >= 1000 {
            logProgress("appState.nodeEdit (\(bundle.nodeCount) nodes)")
            results.append(contentsOf: measureAppStateNodeEdit(bundle: bundle))
        }

        // 5. In-Map Search (⌘F path) for 1,000 and 5,000 nodes
        for bundle in bundles where bundle.nodeCount >= 1000 {
            logProgress("search.inMap (\(bundle.nodeCount) nodes)")
            results.append(contentsOf: measureInMapSearch(bundle: bundle))
        }

        // 6. GlassSurface redraw (Glass ON vs. Glass OFF)
        logProgress("glass")
        results.append(contentsOf: measureGlassSurfaces())

        return results
    }

    private static func logProgress(_ label: String) {
        fputs("[benchmarks] -> \(label)...\n", stderr)
        fflush(stderr)
    }

    private static func logDone(_ m: BenchmarkMeasurement) {
        let nStr = m.nodeCount > 0 ? " (\(m.nodeCount))" : ""
        fputs(String(format: "[benchmarks]    done %@%@: median=%.2f ms, p95=%.2f ms (n=%d)\n",
                     m.name, nStr, m.medianMs, m.p95Ms, m.iterations), stderr)
        fflush(stderr)
    }

    // MARK: - 1. Window / Controller Initialization

    private static func measureWindowInit() -> BenchmarkMeasurement {
        var activeController: MainWindowController?
        let measurement = PerformanceBenchmarks.measure(
            category: "appkit",
            name: "ui.windowInitDemoMap",
            nodeCount: 0,
            detail: "AppState + MainWindowController + 1440x900 layout & first display",
            warmup: 1,
            iterations: 5,
            afterEach: {
                activeController?.benchmarkTeardown()
                activeController = nil
                drainMainQueue()
            }
        ) {
            autoreleasepool {
                let state = AppState()
                state.activateDemoModeForScreenshots()
                let controller = MainWindowController(state: state)
                if let win = controller.window, let content = win.contentView {
                    win.appearance = NSAppearance(named: .aqua)
                    win.setContentSize(NSSize(width: viewportWidth, height: viewportHeight))
                    content.layoutSubtreeIfNeeded()
                    content.displayIfNeeded()
                }
                activeController = controller
            }
        }
        return measurement
    }

    private static func record(_ measurement: BenchmarkMeasurement, into out: inout [BenchmarkMeasurement]) {
        logDone(measurement)
        out.append(measurement)
    }

    // MARK: - 2. MindmapCanvasView Offscreen Render & Hit-Test

    private static func measureCanvas(bundle: SyntheticMapBundle) -> [BenchmarkMeasurement] {
        var out: [BenchmarkMeasurement] = []
        let n = bundle.nodeCount
        let isHeavy = n >= 3000
        let drawWarmup = isHeavy ? 0 : (n >= 1000 ? 1 : 2)
        let drawIters = isHeavy ? 3 : (n >= 1000 ? 3 : 9)
        let animWarmup = (n >= 1000) ? 0 : 1
        let animIters = isHeavy ? 3 : (n >= 1000 ? 3 : 7)
        let heavyBudget: Double? = isHeavy ? 30.0 : (n >= 1000 ? 35.0 : nil)

        let canvas = MindmapCanvasView(frame: NSRect(x: 0, y: 0, width: viewportWidth, height: viewportHeight))
        canvas.appearance = NSAppearance(named: .aqua)
        canvas.update(document: bundle.document, selectedNodeId: bundle.document.rootId)
        canvas.applyInitialView(insets: defaultInsets)

        guard let ctx1x = makeBitmapContext(width: Int(viewportWidth), height: Int(viewportHeight), scale: 1.0),
              let ctx2x = makeBitmapContext(width: Int(viewportWidth), height: Int(viewportHeight), scale: 2.0) else {
            return out
        }

        // Full Draw @1x (1440x900)
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "canvas.fullDraw1x",
            nodeCount: n,
            detail: "1440x900 @1x",
            warmup: drawWarmup,
            iterations: drawIters,
            maxTotalSeconds: heavyBudget,
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                drawCanvas(canvas, into: ctx1x, scale: 1.0)
            }
        }, into: &out)

        // Full Draw @2x (2880x1800 px / 1440x900 pt)
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "canvas.fullDraw2x",
            nodeCount: n,
            detail: "1440x900 @2x",
            warmup: drawWarmup,
            iterations: drawIters,
            maxTotalSeconds: heavyBudget,
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                drawCanvas(canvas, into: ctx2x, scale: 2.0)
            }
        }, into: &out)

        // Hit-Test (200 deterministic viewport points right after fullDraw2x at initial view)
        var testPoints: [CGPoint] = []
        testPoints.reserveCapacity(200)
        for row in 0..<10 {
            let y = 45.0 + CGFloat(row) * ((viewportHeight - 90.0) / 9.0)
            for col in 0..<20 {
                let x = 40.0 + CGFloat(col) * ((viewportWidth - 80.0) / 19.0)
                testPoints.append(CGPoint(x: x, y: y))
            }
        }
        var hitSink = 0
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "canvas.hitTest200Points",
            nodeCount: n,
            detail: "200 points (20x10 grid)",
            warmup: 2,
            iterations: 9
        ) {
            for pt in testPoints {
                if let hit = canvas.benchmarkHitTest(at: pt) {
                    hitSink &+= hit.count
                }
            }
        }, into: &out)
        if hitSink == Int.min { fputs("hit=\(hitSink)\n", stderr) }

        // 10x Pan Frames @2x
        let panDeltas: [(CGFloat, CGFloat)] = [
            (36, 18), (36, 14), (36, -10), (36, -18), (36, 8),
            (-36, -12), (-36, -18), (-36, 14), (-36, 18), (-36, -8)
        ]
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "canvas.pan10Frames2x",
            nodeCount: n,
            detail: "1440x900 @2x, 10 pan frames",
            warmup: animWarmup,
            iterations: animIters,
            maxTotalSeconds: heavyBudget,
            beforeEach: {
                canvas.applyInitialView(insets: defaultInsets)
            },
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                for (dx, dy) in panDeltas {
                    canvas.benchmarkPan(dx: dx, dy: dy)
                    drawCanvas(canvas, into: ctx2x, scale: 2.0)
                }
            }
        }, into: &out)

        // 10x Zoom Frames @2x
        let zoomSteps: [CGFloat] = [0.30, 0.45, 0.60, 0.75, 0.90, 1.00, 1.25, 1.50, 1.00, 0.60]
        let anchor = CGPoint(x: viewportWidth * 0.55, y: viewportHeight * 0.50)
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "canvas.zoom10Frames2x",
            nodeCount: n,
            detail: "1440x900 @2x, 10 zoom frames",
            warmup: animWarmup,
            iterations: animIters,
            maxTotalSeconds: heavyBudget,
            beforeEach: {
                canvas.applyInitialView(insets: defaultInsets)
            },
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                for z in zoomSteps {
                    canvas.setZoom(z, anchorViewPoint: anchor, allowFitMin: true)
                    drawCanvas(canvas, into: ctx2x, scale: 2.0)
                }
            }
        }, into: &out)

        return out
    }

    // MARK: - 3. OutlineView Initial Reload & Single-Node Update

    private static func measureOutline(bundle: SyntheticMapBundle) -> [BenchmarkMeasurement] {
        if bundle.nodeCount >= 3000 {
            return measureOutlineWithWatchdog(bundle: bundle, timeoutSeconds: 90.0)
        }
        return measureOutlineDirect(bundle: bundle)
    }

    private static func measureOutlineWithWatchdog(bundle: SyntheticMapBundle, timeoutSeconds: TimeInterval) -> [BenchmarkMeasurement] {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mindmap-outline-probe-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let execURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let proc = Process()
        proc.executableURL = execURL
        proc.arguments = ["--benchmark-probe", "outline-5000", "--probe-output", tmpURL.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.standardError

        do {
            try proc.run()
        } catch {
            fputs("[benchmarks] Failed to launch outline-5000 probe: \(error)\n", stderr)
            return measureOutlineDirect(bundle: bundle)
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
        }

        if proc.isRunning {
            let pid = proc.processIdentifier
            proc.terminate()
            let killDeadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < killDeadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
            if proc.isRunning {
                kill(pid, SIGKILL)
            }
            proc.waitUntilExit()

            let timeoutMs = (timeoutSeconds * 1000.0).rounded()
            var out: [BenchmarkMeasurement] = []
            record(BenchmarkMeasurement(
                category: "appkit",
                name: "outline.initialReload",
                nodeCount: bundle.nodeCount,
                unit: "ms",
                detail: "TIMEOUT (>\(Int(timeoutSeconds))s watchdog; \(bundle.visibleCount) visible NSViews)",
                warmup: 0,
                iterations: 1,
                minMs: timeoutMs,
                medianMs: timeoutMs,
                p95Ms: timeoutMs,
                maxMs: timeoutMs,
                meanMs: timeoutMs,
                samplesMs: [timeoutMs]
            ), into: &out)
            record(BenchmarkMeasurement(
                category: "appkit",
                name: "outline.singleNodeUpdate",
                nodeCount: bundle.nodeCount,
                unit: "ms",
                detail: "TIMEOUT (>\(Int(timeoutSeconds))s watchdog; skipped after initialReload freeze)",
                warmup: 0,
                iterations: 1,
                minMs: timeoutMs,
                medianMs: timeoutMs,
                p95Ms: timeoutMs,
                maxMs: timeoutMs,
                meanMs: timeoutMs,
                samplesMs: [timeoutMs]
            ), into: &out)
            return out
        }

        proc.waitUntilExit()
        if proc.terminationStatus == 0,
           let data = try? Data(contentsOf: tmpURL),
           let decoded = try? JSONDecoder().decode([BenchmarkMeasurement].self, from: data),
           !decoded.isEmpty {
            return decoded
        }

        fputs("[benchmarks] outline-5000 probe exited with status \(proc.terminationStatus)\n", stderr)
        return []
    }

    private static func measureOutlineDirect(bundle: SyntheticMapBundle) -> [BenchmarkMeasurement] {
        var out: [BenchmarkMeasurement] = []
        let n = bundle.nodeCount
        let isHeavy = n >= 3000
        let warm = isHeavy ? 0 : (n >= 1000 ? 1 : 2)
        let iters = isHeavy ? 3 : (n >= 1000 ? 5 : 7)
        let budget: Double? = isHeavy ? 30.0 : (n >= 1000 ? 35.0 : nil)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: viewportWidth, height: viewportHeight),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        let outline = OutlineView(frame: NSRect(x: 0, y: 0, width: viewportWidth, height: viewportHeight))
        outline.appearance = NSAppearance(named: .aqua)
        window.contentView?.addSubview(outline)
        defer {
            outline.removeFromSuperview()
            window.close()
            drainMainQueue()
        }

        let emptyDoc = MindmapOperations.createMindmap(id: "bench-empty", title: "Leer")

        // Initial reload (from minimal 1-node doc to full synthetic map)
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "outline.initialReload",
            nodeCount: n,
            detail: "\(bundle.visibleCount) visible rows",
            warmup: warm,
            iterations: iters,
            maxTotalSeconds: budget,
            beforeEach: {
                autoreleasepool {
                    outline.update(document: emptyDoc, selectedNodeId: emptyDoc.rootId, insets: defaultInsets)
                }
                drainMainQueue()
            },
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                outline.update(document: bundle.document, selectedNodeId: bundle.document.rootId, insets: defaultInsets)
                outline.layoutSubtreeIfNeeded()
            }
        }, into: &out)

        // Single-node update (pre-built modified doc to isolate OutlineView update cost)
        let docA = bundle.document
        var docB = bundle.document
        if var leaf = docB.nodes[bundle.visibleLeafId] {
            leaf.text = "Geänderter Gliederungsknoten"
            docB.nodes[bundle.visibleLeafId] = leaf
        }
        outline.update(document: docA, selectedNodeId: bundle.visibleLeafId, insets: defaultInsets)
        outline.layoutSubtreeIfNeeded()
        drainMainQueue()

        var toggle = false
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "outline.singleNodeUpdate",
            nodeCount: n,
            detail: "1 node text changed",
            warmup: warm,
            iterations: iters,
            maxTotalSeconds: budget,
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                toggle.toggle()
                let nextDoc = toggle ? docB : docA
                outline.update(document: nextDoc, selectedNodeId: bundle.visibleLeafId, insets: defaultInsets)
                outline.layoutSubtreeIfNeeded()
            }
        }, into: &out)

        return out
    }

    // MARK: - 4. AppState Main-Thread Node Edit Cost (DraftCache + Layout + Notifications + Canvas)

    private static func measureAppStateNodeEdit(bundle: SyntheticMapBundle) -> [BenchmarkMeasurement] {
        var out: [BenchmarkMeasurement] = []
        let n = bundle.nodeCount
        let isHeavy = n >= 3000
        let iters = isHeavy ? 5 : 7
        let budget: Double? = isHeavy ? 30.0 : 35.0

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mindmap-bench-appstate-\(n)-\(UUID().uuidString)", isDirectory: true)
        let draftDir = tempRoot.appendingPathComponent("drafts", isDirectory: true)
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        guard let client = MindmapAPIClient(baseURLString: "https://bench.invalid"),
              let ctx2x = makeBitmapContext(width: Int(viewportWidth), height: Int(viewportHeight), scale: 2.0) else {
            return out
        }

        let drafts = DraftCache(directoryURL: draftDir, server: "https://bench.invalid")
        let cache = MapCache(directoryURL: cacheDir, server: "https://bench.invalid")
        let saver = MapSaver(
            transport: BenchmarkNoopTransport(),
            store: drafts,
            clock: BenchmarkNoopClock()
        )
        let session = ServerSession(address: "https://bench.invalid", client: client, saver: saver, cache: cache)
        let state = AppState(benchmarkDocument: bundle.document, session: session)
        let controller = MainWindowController(state: state)
        if let win = controller.window, let content = win.contentView {
            win.appearance = NSAppearance(named: .aqua)
            win.setContentSize(NSSize(width: viewportWidth, height: viewportHeight))
            content.layoutSubtreeIfNeeded()
        }
        controller.benchmarkCanvasView.applyInitialView(insets: defaultInsets)
        drainMainQueue()

        defer {
            controller.benchmarkTeardown()
            state.teardownForBenchmark()
            drainMainQueue()
        }

        // 4a. Synchronous AppState edit (Layout + UndoHistory + DraftCache fsync + Notifications + syncAllViews)
        var editCounter = 0
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "appState.nodeEditMainThread",
            nodeCount: n,
            detail: "rename + Layout + DraftCache fsync + syncAllViews",
            warmup: 1,
            iterations: iters,
            maxTotalSeconds: budget,
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                editCounter += 1
                state.renameNode(bundle.visibleLeafId, text: "Bearbeiteter Knoten \(editCounter)")
            }
        }, into: &out)

        // 4b. Full main-thread edit + resulting 2x Canvas redraw
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "appState.nodeEditWithCanvasDraw",
            nodeCount: n,
            detail: "nodeEditMainThread + 1440x900 @2x draw",
            warmup: isHeavy ? 0 : 1,
            iterations: isHeavy ? 3 : 5,
            maxTotalSeconds: budget,
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                editCounter += 1
                state.renameNode(bundle.visibleLeafId, text: "Bearbeiteter Knoten mit Zeichnen \(editCounter)")
                drawCanvas(controller.benchmarkCanvasView, into: ctx2x, scale: 2.0)
            }
        }, into: &out)

        return out
    }

    // MARK: - 5. In-Map Search (⌘F Search Path)

    private static func measureInMapSearch(bundle: SyntheticMapBundle) -> [BenchmarkMeasurement] {
        var out: [BenchmarkMeasurement] = []
        let n = bundle.nodeCount
        let isHeavy = n >= 3000
        let iters = isHeavy ? 5 : 7

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mindmap-bench-search-\(n)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        guard let client = MindmapAPIClient(baseURLString: "https://bench.invalid") else { return out }
        let drafts = DraftCache(directoryURL: tempRoot.appendingPathComponent("drafts", isDirectory: true), server: "https://bench.invalid")
        let cache = MapCache(directoryURL: tempRoot.appendingPathComponent("cache", isDirectory: true), server: "https://bench.invalid")
        let saver = MapSaver(transport: BenchmarkNoopTransport(), store: drafts, clock: BenchmarkNoopClock())
        let session = ServerSession(address: "https://bench.invalid", client: client, saver: saver, cache: cache)

        let state = AppState(benchmarkDocument: bundle.document, session: session)
        let controller = MainWindowController(state: state)
        if let win = controller.window, let content = win.contentView {
            win.appearance = NSAppearance(named: .aqua)
            win.setContentSize(NSSize(width: viewportWidth, height: viewportHeight))
            content.layoutSubtreeIfNeeded()
        }
        controller.benchmarkCanvasView.applyInitialView(insets: defaultInsets)
        drainMainQueue()

        defer {
            controller.benchmarkTeardown()
            state.teardownForBenchmark()
            drainMainQueue()
        }

        // 5a. Visible hits search + jump
        var matchSink = 0
        record(PerformanceBenchmarks.measure(
            category: "appkit",
            name: "search.inMapSearchVisible",
            nodeCount: n,
            detail: "⌘F query=\(bundle.visibleSearchQuery) + jumpToNode",
            warmup: 1,
            iterations: iters,
            afterEach: { drainMainQueue() }
        ) {
            autoreleasepool {
                matchSink &+= controller.benchmarkInMapSearch(query: bundle.visibleSearchQuery, jump: true)
            }
        }, into: &out)

        // 5b. Collapsed hit search + expandAncestors + jump
        if let hiddenId = bundle.collapsedDescendantId,
           let collapsedParentId = bundle.document.nodes[hiddenId]?.parentId {
            record(PerformanceBenchmarks.measure(
                category: "appkit",
                name: "search.inMapSearchCollapsed",
                nodeCount: n,
                detail: "⌘F hidden hit + expandAncestors + jump",
                warmup: 1,
                iterations: isHeavy ? 3 : 5,
                beforeEach: {
                    state.setCollapsed(collapsedParentId, collapsed: true)
                    drainMainQueue()
                },
                afterEach: { drainMainQueue() }
            ) {
                autoreleasepool {
                    matchSink &+= controller.benchmarkInMapSearch(query: bundle.collapsedSearchQuery, jump: true)
                }
            }, into: &out)
        }

        if matchSink == Int.min { fputs("matches=\(matchSink)\n", stderr) }
        return out
    }

    // MARK: - 6. GlassSurface Redraw (Glass ON vs. Glass OFF)

    private static func measureGlassSurfaces() -> [BenchmarkMeasurement] {
        var out: [BenchmarkMeasurement] = []
        let prevForced = GlassEnvironment.shared.forcedMode
        defer { GlassEnvironment.shared.forcedMode = prevForced }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: viewportWidth, height: viewportHeight),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        guard let root = window.contentView else { return out }
        root.wantsLayer = true
        root.layer?.backgroundColor = MindmapPalette.light.canvas.cgColor

        let sidebarGlass = GlassSurfaceView(kind: .panel, shadow: .panel, cornerRadius: 16)
        let inspectorGlass = GlassSurfaceView(kind: .panel, shadow: .panel, cornerRadius: 16)
        let toolbarGlass = GlassSurfaceView(kind: .bar, shadow: .bar, cornerRadius: 20)
        let topbarBackdrop = GlassBackdropView()
        let leadingCapsule = TopbarCapsuleView()
        let trailingCapsule = TopbarCapsuleView()

        for v in [topbarBackdrop, sidebarGlass, inspectorGlass, toolbarGlass, leadingCapsule, trailingCapsule] as [NSView] {
            root.addSubview(v)
        }

        func layoutChrome(width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: viewportHeight))
            let gap = DesignMetrics.shellGap
            topbarBackdrop.frame = NSRect(x: 0, y: viewportHeight - 64, width: width, height: 64)
            sidebarGlass.frame = NSRect(x: gap, y: gap, width: DesignMetrics.sidebarWidth, height: viewportHeight - gap * 2)
            inspectorGlass.frame = NSRect(x: width - DesignMetrics.inspectorWidth - gap, y: 64, width: DesignMetrics.inspectorWidth, height: viewportHeight - 64 - gap - 48)
            toolbarGlass.frame = NSRect(x: (width - 460) / 2, y: 16, width: 460, height: 40)
            leadingCapsule.frame = NSRect(x: gap + DesignMetrics.sidebarWidth + gap, y: viewportHeight - gap - 38, width: 280, height: 38)
            trailingCapsule.frame = NSRect(x: width - gap - 340, y: viewportHeight - gap - 38, width: 340, height: 38)
            root.layoutSubtreeIfNeeded()
            let r1 = topbarBackdrop.convert(leadingCapsule.bounds, from: leadingCapsule)
            let r2 = topbarBackdrop.convert(trailingCapsule.bounds, from: trailingCapsule)
            topbarBackdrop.setCapsules([r1, r2])
        }

        defer {
            window.orderOut(nil)
            window.close()
            drainMainQueue()
        }

        for (mode, suffix, label) in [(GlassMode.glass, "GlassOn", "Glass ON"), (GlassMode.solid, "GlassOff", "Glass OFF")] {
            GlassEnvironment.shared.forcedMode = mode
            layoutChrome(width: viewportWidth)
            drainMainQueue()

            // 6a. Static redraw (5x cacheDisplay of all floating glass panels)
            record(PerformanceBenchmarks.measure(
                category: "appkit",
                name: "glass.staticRedraw\(suffix)",
                nodeCount: 0,
                detail: "\(label), 5x 1440x900 cacheDisplay",
                warmup: 2,
                iterations: 9,
                afterEach: { drainMainQueue() }
            ) {
                autoreleasepool {
                    let bounds = root.bounds
                    if let rep = root.bitmapImageRepForCachingDisplay(in: bounds) {
                        for _ in 0..<5 {
                            root.cacheDisplay(in: bounds, to: rep)
                        }
                    }
                }
            }, into: &out)

            // 6b. Resize + relayout + redraw (exercises GlassEdge update + GlassBackdropView mask regeneration)
            var toggleWidth = false
            record(PerformanceBenchmarks.measure(
                category: "appkit",
                name: "glass.resizeRedraw\(suffix)",
                nodeCount: 0,
                detail: "\(label), relayout + mask + cacheDisplay",
                warmup: 2,
                iterations: 9,
                afterEach: { drainMainQueue() }
            ) {
                autoreleasepool {
                    toggleWidth.toggle()
                    layoutChrome(width: toggleWidth ? (viewportWidth - 24) : viewportWidth)
                    let bounds = root.bounds
                    if let rep = root.bitmapImageRepForCachingDisplay(in: bounds) {
                        root.cacheDisplay(in: bounds, to: rep)
                    }
                }
            }, into: &out)
        }

        return out
    }

    // MARK: - Helpers

    private static func makeBitmapContext(width: Int, height: Int, scale: CGFloat) -> CGContext? {
        let pixelW = max(1, Int((CGFloat(width) * scale).rounded()))
        let pixelH = max(1, Int((CGFloat(height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func drawCanvas(_ canvas: MindmapCanvasView, into ctx: CGContext, scale: CGFloat) {
        let bounds = canvas.bounds
        let prevAppearance = NSAppearance.current
        NSAppearance.current = canvas.appearance ?? NSAppearance(named: .aqua)
        NSGraphicsContext.saveGraphicsState()
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        canvas.draw(bounds)
        ctx.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        NSAppearance.current = prevAppearance
    }

    private static func drainMainQueue() {
        autoreleasepool {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
        }
    }
}

private final class BenchmarkNoopTransport: MapTransport {
    func save(_ document: MindmapDocument, expectedRevision: Int, completion: @escaping Completion) {}
    func create(_ document: MindmapDocument, completion: @escaping Completion) {}
    func load(mapId: String, completion: @escaping Completion) {}
}

private final class BenchmarkNoopClock: SaverClock {
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        return {}
    }
}
