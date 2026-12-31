import AppKit
import Darwin
import ImageIO
import MindmapCore
import ObjectiveC

/// Measures memory, CPU time and wakeups of the real app with its real window. One scenario per process, because
/// caches and what the allocator keeps would change the next one. `scripts/efficiency.py` starts the processes
/// and answers as a server. Does nothing in normal use:
/// `MindmapMac --efficiency-probe <scenario> --probe-server <address> --probe-output <file>`
final class EfficiencyProbe {
    /// The app asks the server every 60 s, up to 10 s later. A window of this length contains exactly one of these
    /// checks, because it begins shortly after the start.
    private static let idleSeconds: TimeInterval = 75

    private struct Sample: Encodable {
        let label: String
        let memory: ProcessMemory
        let usage: ProcessUsage
        let contents: Contents
        var notes: [String: Double]
    }

    private struct Contents: Encodable {
        let mapId: String
        let isMapOpen: Bool
        let nodes: Int
        let visibleNodes: Int
        let undoSteps: Int
        let nodesInUndoSteps: Int
        /// Whole maps in the RAM copy of `MapCache`, by number of nodes.
        let cachedMaps: [Int]
        let images: Int
        let imageBytes: Int
        let canvas: CanvasCaches.Contents
        let glassPictures: Int
        let glassBytes: Int
        let windows: Int
        let views: Int
        let layers: Int
        /// Pixels behind the layers. For those AppKit draws into, calculated from their size.
        let layerBytes: Int
        let viewCalls: [String: Int]
    }

    private struct Idle: Encodable {
        let seconds: Double
        let from: Double
        let to: Double
        let isActiveAtStart: Bool
        let isActiveAtEnd: Bool
        let usage: ProcessUsage
        let viewCalls: [String: Int]
    }

    private struct Report: Encodable {
        let schemaVersion: Int
        let scenario: String
        let environment: BenchmarkEnvironment
        let server: String
        var window: [String: Double] = [:]
        var samples: [Sample] = []
        var idle: Idle?
        /// Anything that did not go as planned. The values then do not show what they should.
        var problems: [String] = []
    }

    private let scenario: String
    private let output: URL
    private var report: Report
    private var controller: MainWindowController!
    private var state: AppState { controller.state }
    private var canvas: MindmapCanvasView { controller.benchmarkCanvasView }

    /// Before the app reads its settings. They only apply to this process and are never stored.
    init(scenario: String, server: String?, outputPath: String?) {
        guard let server = server, let outputPath = outputPath else {
            fputs("ERROR: --probe-server and --probe-output are missing\n", stderr)
            exit(1)
        }
        self.scenario = scenario
        output = URL(fileURLWithPath: outputPath)
        report = Report(schemaVersion: 1, scenario: scenario, environment: BenchmarkEnvironment(), server: server)

        let defaults = UserDefaults.standard
        var settings = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        settings["de.cvl.mindmap-mac.serverURL"] = server
        settings["de.cvl.mindmap-mac.demoMode"] = false
        settings["de.cvl.mindmap-mac.appearanceMode"] = AppearanceMode.light.rawValue
        settings["de.cvl.mindmap-mac.sidebarVisible"] = true
        settings["de.cvl.mindmap-mac.displayMode"] = MainWindowController.DisplayMode.mindmap.rawValue
        settings["de.cvl.mindmap-mac.inspectorVisible"] = false
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
        ViewCalls.install()
    }

    func start(_ controller: MainWindowController) {
        self.controller = controller
        // Not from a block of the main queue: the steps wait for other blocks of it.
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { _ in self.run() }
    }

    private func run() {
        if state.serverURLString != report.server || state.isDemoMode { problem("the settings of the measurement do not apply") }
        switch scenario {
        case "empty": expectNoMap(); sample("start")
        case "map-100": openFirstMap("bench-map-100"); sample("open")
        case "map-1000": openFirstMap("bench-map-1000"); sample("open")
        case "map-5000": measureLargeMap()
        case "photos", "photos-again": measurePhotos()
        case "switch": measureSwitching()
        case "leave": measureLeaving()
        case "edits": measureEdits()
        case "outline": measureOutline()
        case "dialogs": measureDialogs()
        case "idle-empty": expectNoMap(); return idle()
        case "idle-map": openFirstMap("bench-map-1000"); return idle()
        case "idle-background": openFirstMap("bench-map-1000"); goToBackground(); return idle()
        case "idle-outline": openFirstMap("bench-map-1000"); controller.setDisplayMode(.outline); return idle()
        case "idle-editor": openFirstMap("bench-map-1000"); startEditing(); return idle()
        default: problem("unknown scenario")
        }
        finish()
    }

    // MARK: - Memory

    private func measureLargeMap() {
        openFirstMap("bench-map-5000")
        sample("open")
        let steps = canvas.tour(zoom: 1) { self.showFrame() }
        sample("scrolledThrough", ["frames": Double(steps)])
        if canvas.cacheContents.texts < canvas.visibleNodeCount { problem("not every node was drawn") }
        for zoom in [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 2, 1, 0.5] as [CGFloat] {
            canvas.setZoom(zoom)
            showFrame()
        }
        sample("zoomed")
    }

    private func measurePhotos() {
        openFirstMap(EfficiencyMaps.photoMapId)
        let photos = EfficiencyMaps.photoCount
        controller.fitCanvasToVisibleArea()
        sample("open")
        if canvas.cacheContents.thumbnails < photos { problem("only \(canvas.cacheContents.thumbnails) photos are on the map") }
        _ = canvas.tour(zoom: 3) { self.showFrame() }
        sample("zoomedIn")

        func openPhoto(_ index: Int) {
            let nodeId = EfficiencyMaps.photoNodeId(index)
            guard let photo = state.currentDocument.nodes[nodeId]?.attachments.first else { return problem("photo \(index) is missing") }
            controller.canvasDidClickAttachment(nodeId: nodeId, attachment: photo)
            wait(20) { self.state.images.image(mapId: self.state.currentDocument.id, attachment: photo) != nil }
            wait(0.4)
            if !isPhotoShown(in: controller.window?.attachedSheet?.contentView) { problem("photo \(index) is not shown") }
        }
        openPhoto(0)
        sample("lightbox")
        closeSheet()
        for index in 1..<photos {
            openPhoto(index)
            if index == photos - 1 { sample("lightboxOfEach") }
            closeSheet()
        }
        sample("lightboxClosed")
    }

    private func isPhotoShown(in view: NSView?) -> Bool {
        guard let view = view, !view.isHidden else { return false }
        if let image = (view as? NSImageView)?.image, image.size.width > 1000 { return true }
        return view.subviews.contains { isPhotoShown(in: $0) }
    }

    private func measureSwitching() {
        openFirstMap("bench-map-5000")
        sample("map5000")
        open("bench-map-100")
        sample("map100")
        for round in 1...6 {
            for index in 0..<EfficiencyMaps.smallMapCount { open(EfficiencyMaps.smallMapId(index)) }
            sample("round\(round)")
        }
    }

    /// There is no "close map" in the app, and closing its window quits it. What is left: the window goes to the
    /// dock, the app is hidden, and the map disappears because another device deleted it.
    private func measureLeaving() {
        openFirstMap("bench-map-5000")
        sample("open")
        controller.window?.miniaturize(nil)
        wait(2)
        sample("inDock", ["isInDock": controller.window?.isMiniaturized == true ? 1 : 0])
        controller.window?.deminiaturize(nil)
        wait(2)
        NSApp.hide(nil)
        wait(2)
        sample("hidden", ["isHidden": NSApp.isHidden ? 1 : 0])
        NSApp.unhide(nil)
        wait(1)
        // The sign for the server of `efficiency.py`
        FileManager.default.createFile(atPath: output.path + ".deleted", contents: Data())
        state.checkServer()
        wait(15) { !self.state.isMapOpen }
        if state.isMapOpen { problem("the deleted map is still open") }
        sample("deletedElsewhere")
    }

    private func measureEdits() {
        openFirstMap("bench-map-5000")
        sample("open")
        let ids = MindmapOperations.visibleNodeIds(in: state.currentDocument).subtracting([state.currentDocument.rootId]).sorted()
        for step in 0..<200 {
            let id = ids[step * 7 % ids.count]
            switch step % 5 {
            case 0, 1, 2: state.renameNode(id, text: "Bearbeiteter Knoten \(step)")
            case 3: state.setNodeColor(id, color: NodeColorId.allCases[step / 5 % NodeColorId.allCases.count])
            default: _ = state.addChild(to: id, text: "Neuer Knoten \(step)", markFresh: false)
            }
            showFrame()
        }
        let steps = state.history.undoCount
        // Some nodes may already have the color
        if steps < 190 { problem("only \(steps) undo steps") }
        sample("after200Edits")
        while state.history.canUndo {
            state.undo()
            showFrame()
        }
        sample("allUndone")
        open("bench-map-100")
        sample("otherMap")
    }

    private func measureOutline() {
        openFirstMap("bench-map-5000")
        sample("canvas")
        controller.setDisplayMode(.outline)
        sample("outline")
        let ids = MindmapOperations.visibleNodeIds(in: state.currentDocument).sorted()
        for index in stride(from: 0, to: ids.count, by: 20) {
            state.selectNode(ids[index])
            controller.benchmarkOutlineView.scrollToSelectedRow()
            showFrame()
        }
        sample("scrolledThrough")
        for _ in 0..<10 {
            controller.setDisplayMode(.mindmap)
            showFrame()
            controller.setDisplayMode(.outline)
            showFrame()
        }
        sample("switched10Times")
    }

    private func measureDialogs() {
        openFirstMap("bench-map-5000")
        controller.setDisplayMode(.outline)
        state.selectNode(state.currentDocument.rootId)
        sample("before")
        let sheets = NSHashTable<NSWindow>.weakObjects()
        let dialogs: [(String, () -> Void)] = [
            ("settings", controller.openServerSettings), ("search", controller.openGlobalSearch),
            ("history", controller.openHistorySheet), ("shortcuts", controller.showShortcutsHelp),
            ("sketch", controller.drawSketchForSelected)
        ]
        for round in 1...10 {
            for (name, open) in dialogs {
                autoreleasepool { open() }
                wait(5) { self.controller.window?.attachedSheet != nil }
                autoreleasepool {
                    if let sheet = controller.window?.attachedSheet { sheets.add(sheet) } else { problem("\(name) does not open") }
                }
                wait(0.25)
                closeSheet()
            }
            for _ in 0..<2 {
                controller.toggleInspector()
                showFrame()
                wait(0.1)
            }
            guard [1, 5, 10].contains(round) else { continue }
            settle()
            var alive = 0
            autoreleasepool { alive = sheets.allObjects.count }
            sample("round\(round)", ["dialogsOpened": Double(round * dialogs.count), "dialogsStillInMemory": Double(alive)])
        }
    }

    // MARK: - Steps

    private func problem(_ text: String) {
        report.problems.append(text)
        fputs("[efficiency] \(scenario): \(text)\n", stderr)
    }

    /// Like the event loop of the app, so that everything goes on as usual in the meantime.
    private func wait(_ seconds: TimeInterval, until isDone: () -> Bool = { false }) {
        let end = Date(timeIntervalSinceNow: seconds)
        while end.timeIntervalSinceNow > 0, !isDone() {
            autoreleasepool {
                let next = min(end, Date(timeIntervalSinceNow: 0.05))
                if let event = NSApp.nextEvent(matching: .any, until: next, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            }
        }
    }

    private func showFrame() {
        autoreleasepool {
            controller.window?.displayIfNeeded()
            CATransaction.flush()
        }
        wait(0.004)
    }

    /// Until everything is loaded and saved and the memory no longer changes.
    private func settle() {
        wait(30) { self.state.isQuiet && !self.canvas.isWaitingForImages }
        if !state.isQuiet { problem("the app does not come to rest") }
        if canvas.isWaitingForImages, !canvas.isHidden { problem("images are missing") }
        var last = ProcessMemory().footprint
        var calm = 0
        let end = Date(timeIntervalSinceNow: 12)
        while calm < 3, end.timeIntervalSinceNow > 0 {
            wait(0.4)
            let now = ProcessMemory().footprint
            calm = abs(now - last) < 256 * 1024 ? calm + 1 : 0
            last = now
        }
    }

    private func sample(_ label: String, _ notes: [String: Double] = [:]) {
        showFrame()
        settle()
        report.samples.append(Sample(label: label, memory: ProcessMemory(), usage: ProcessUsage(), contents: contents(), notes: notes))
    }

    private func expectNoMap() {
        wait(5) { self.state.listProblem != nil }
        if state.isMapOpen || state.listProblem == nil { problem("a map is open") }
    }

    /// The app opens the first map of the list by itself.
    private func openFirstMap(_ id: String) {
        wait(20) { self.state.isMapOpen }
        guard state.isMapOpen, state.currentDocument.id == id else {
            return problem("\(state.currentDocument.id.isEmpty ? "no map" : state.currentDocument.id) is open instead of \(id)")
        }
        controller.window?.displayIfNeeded()
        settle()
        if ViewCalls.counts["MindmapMac.MindmapCanvasView draw", default: 0] == 0 { problem("the map was not drawn") }
        if canvas.cacheContents.texts == 0 { problem("no node was drawn") }
    }

    private func open(_ id: String) {
        state.openMap(id: id)
        wait(20) { self.state.isMapOpen && self.state.currentDocument.id == id && self.state.isQuiet }
        if state.currentDocument.id != id { problem("\(id) does not open") }
        showFrame()
        if canvas.cacheContents.texts == 0 { problem("\(id) was not drawn") }
    }

    private func closeSheet() {
        autoreleasepool { (controller.window?.attachedSheet as? CustomDialogPanel)?.onCancel?() }
        wait(5) { self.controller.window?.attachedSheet == nil }
        if controller.window?.attachedSheet != nil { problem("a dialog does not close") }
    }

    private func goToBackground() {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate(options: [])
        wait(3) { !NSApp.isActive }
        if NSApp.isActive { NSApp.deactivate() }
        wait(3) { !NSApp.isActive }
        if NSApp.isActive { problem("the app is still in front") }
    }

    private func startEditing() {
        state.selectNode(state.currentDocument.rootId)
        controller.editSelectedNode()
        wait(1)
        if canvas.editingNodeId == nil { problem("no text is being edited") }
    }

    // MARK: - Rest

    /// Outside of the steps, so that the app waits in its own event loop and the measurement only adds one timer.
    private func idle() {
        settle()
        wait(2)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in
            self.report.samples.append(
                Sample(label: "beforeRest", memory: ProcessMemory(), usage: ProcessUsage(), contents: self.contents(), notes: [:])
            )
            let isActive = NSApp.isActive
            let calls = ViewCalls.counts
            let from = Date().timeIntervalSince1970
            let before = ProcessUsage()
            Timer.scheduledTimer(withTimeInterval: Self.idleSeconds, repeats: false) { _ in
                let usage = ProcessUsage().since(before)
                let to = Date().timeIntervalSince1970
                self.report.idle = Idle(
                    seconds: to - from, from: from, to: to, isActiveAtStart: isActive, isActiveAtEnd: NSApp.isActive, usage: usage,
                    viewCalls: ViewCalls.counts.merging(calls) { $0 - $1 }.filter { $0.value > 0 }
                )
                if self.scenario == "idle-editor", self.canvas.editingNodeId == nil { self.problem("the editor has closed") }
                self.report.samples.append(
                    Sample(label: "afterRest", memory: ProcessMemory(), usage: ProcessUsage(), contents: self.contents(), notes: [:])
                )
                self.finish()
            }
        }
    }

    // MARK: - Report

    private func contents() -> Contents {
        let doc = state.currentDocument
        let images = state.images.cached(of: doc)
        let glass = GlassEdge.cachedPictures
        var views = 0, layers = 0, layerBytes = 0
        var seen: Set<ObjectIdentifier> = []
        func look(at layer: CALayer, scale: CGFloat) {
            layers += 1
            if let contents = layer.contents, seen.insert(ObjectIdentifier(contents as AnyObject)).inserted {
                if CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
                    let image = contents as! CGImage
                    layerBytes += image.bytesPerRow * image.height
                } else {
                    layerBytes += Int(layer.bounds.width * scale) * Int(layer.bounds.height * scale) * 4
                }
            }
            layer.sublayers?.forEach { look(at: $0, scale: scale) }
        }
        func count(_ view: NSView) {
            views += 1
            view.subviews.forEach(count)
        }
        for window in NSApp.windows {
            guard let root = window.contentView?.superview ?? window.contentView else { continue }
            count(root)
            root.layer.map { look(at: $0, scale: window.backingScaleFactor) }
        }
        return Contents(
            mapId: doc.id,
            isMapOpen: state.isMapOpen,
            nodes: doc.nodes.count,
            visibleNodes: canvas.visibleNodeCount,
            undoSteps: state.history.undoCount + state.history.redoCount,
            nodesInUndoSteps: state.history.storedNodeCount,
            cachedMaps: state.cachedMapNodeCounts,
            images: images.count,
            imageBytes: images.bytes,
            canvas: canvas.cacheContents,
            glassPictures: glass.count,
            glassBytes: glass.bytes,
            windows: NSApp.windows.count,
            views: views,
            layers: layers,
            layerBytes: layerBytes,
            viewCalls: ViewCalls.counts
        )
    }

    private func finish() {
        if let window = controller.window {
            report.window = [
                "width": Double(window.frame.width), "height": Double(window.frame.height),
                "scale": Double(window.backingScaleFactor),
                "isOnScreen": window.occlusionState.contains(.visible) ? 1 : 0,
                "isKey": window.isKeyWindow ? 1 : 0
            ]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(report).write(to: output, options: .atomic)
        } catch {
            fputs("ERROR: [efficiency] \(error)\n", stderr)
            exit(1)
        }
        // Time for `leaks` and the like to look at this process. The script ends it.
        if CommandLine.arguments.contains("--probe-stays") { return }
        exit(0)
    }
}

// MARK: - Process

/// Bytes.
private struct ProcessMemory: Encodable {
    /// What the activity monitor shows.
    var footprint = 0
    var footprintPeak = 0
    var resident = 0
    /// Memory of the app itself, without files and libraries.
    var anonymous = 0
    var compressed = 0
    /// What is allocated right now, and what the allocator holds for it.
    var heapInUse = 0
    var heapReserved = 0

    init() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let size = Int(count)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: size) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            footprint = Int(info.phys_footprint)
            footprintPeak = Int(info.ledger_phys_footprint_peak)
            resident = Int(info.resident_size)
            anonymous = Int(info.internal)
            compressed = Int(info.compressed)
        }
        var heap = malloc_statistics_t()
        malloc_zone_statistics(nil, &heap)
        heapInUse = heap.size_in_use
        heapReserved = heap.size_allocated
    }
}

/// Since the start of the process.
private struct ProcessUsage: Encodable {
    var userMs = 0.0
    var systemMs = 0.0
    /// Times a processor left its rest because of this app, and those of them that also woke the whole package.
    var wakeups = 0
    var packageWakeups = 0
    /// 0 if the system does not count them.
    var instructions = 0
    var cycles = 0
    var contextSwitches = 0
    var bytesWritten = 0

    init() {
        var times = rusage()
        if getrusage(RUSAGE_SELF, &times) == 0 {
            userMs = Double(times.ru_utime.tv_sec) * 1000 + Double(times.ru_utime.tv_usec) / 1000
            systemMs = Double(times.ru_stime.tv_sec) * 1000 + Double(times.ru_stime.tv_usec) / 1000
            contextSwitches = times.ru_nvcsw + times.ru_nivcsw
        }
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        if result == 0 {
            wakeups = Int(info.ri_interrupt_wkups)
            packageWakeups = Int(info.ri_pkg_idle_wkups)
            instructions = Int(info.ri_instructions)
            cycles = Int(info.ri_cycles)
            bytesWritten = Int(info.ri_diskio_byteswritten)
        }
    }

    func since(_ before: ProcessUsage) -> ProcessUsage {
        var result = self
        result.userMs -= before.userMs
        result.systemMs -= before.systemMs
        result.wakeups -= before.wakeups
        result.packageWakeups -= before.packageWakeups
        result.instructions -= before.instructions
        result.cycles -= before.cycles
        result.contextSwitches -= before.contextSwitches
        result.bytesWritten -= before.bytesWritten
        return result
    }
}

/// Counts how often the views of this app draw and lay themselves out. The methods are only replaced in a
/// measurement, so counting costs nothing in normal use. What AppKit draws itself, such as labels, is not counted.
private enum ViewCalls {
    private(set) static var counts: [String: Int] = [:]

    static func install() {
        var classCount: UInt32 = 0
        guard let image = class_getImageName(MindmapCanvasView.self),
              let names = objc_copyClassNamesForImage(image, &classCount) else { return }
        defer { free(names) }
        for index in 0..<Int(classCount) {
            guard let view = objc_getClass(names[index]) as? NSView.Type else { continue }
            var methodCount: UInt32 = 0
            guard let methods = class_copyMethodList(view, &methodCount) else { continue }
            defer { free(methods) }
            let name = NSStringFromClass(view)
            for method in UnsafeBufferPointer(start: methods, count: Int(methodCount)) {
                let selector = method_getName(method)
                let original = method_getImplementation(method)
                if selector == #selector(NSView.draw(_:)) {
                    let draw = unsafeBitCast(original, to: (@convention(c) (NSView, Selector, NSRect) -> Void).self)
                    let counted: @convention(block) (NSView, NSRect) -> Void = { view, rect in
                        counts["\(name) draw", default: 0] += 1
                        draw(view, selector, rect)
                    }
                    method_setImplementation(method, imp_implementationWithBlock(counted))
                } else if selector == #selector(NSView.layout) {
                    let layout = unsafeBitCast(original, to: (@convention(c) (NSView, Selector) -> Void).self)
                    let counted: @convention(block) (NSView) -> Void = { view in
                        counts["\(name) layout", default: 0] += 1
                        layout(view, selector)
                    }
                    method_setImplementation(method, imp_implementationWithBlock(counted))
                }
            }
        }
    }
}

// MARK: - Invented Maps and Photos

/// Written once before the measurements, in a process of its own.
enum EfficiencyMaps {
    static let photoMapId = "bench-photos"
    static let photoCount = 12
    static let smallMapCount = 10

    static func photoNodeId(_ index: Int) -> String { "photo-node-\(index)" }
    static func smallMapId(_ index: Int) -> String { "bench-small-\(index)" }

    static func write(to directory: URL) -> Bool {
        var maps = [100, 1000, 5000].map { SyntheticMindmapGenerator.generate(nodeCount: $0).document }
        maps += (0..<smallMapCount).map { index in
            var map = SyntheticMindmapGenerator.generate(nodeCount: 300, seed: UInt64(index + 1)).document
            map.id = smallMapId(index)
            map.title = "Kleine Mindmap \(index + 1)"
            return map
        }
        maps.append(photoMap())
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            for map in maps { try encoder.encode(map).write(to: directory.appendingPathComponent("\(map.id).json")) }
            try encoder.encode(maps.map { MapSummary($0) }).write(to: directory.appendingPathComponent("list.json"))
            for index in 0..<photoCount {
                guard let photo = photo(index) else { return false }
                try photo.write(to: directory.appendingPathComponent(photoName(index)))
            }
            return true
        } catch {
            fputs("ERROR: \(error)\n", stderr)
            return false
        }
    }

    private static func photoName(_ index: Int) -> String { "foto-\(index).jpg" }

    private static func photoMap() -> MindmapDocument {
        let now = "2026-12-28T12:00:00.000Z"
        var map = MindmapOperations.createMindmap(id: photoMapId, title: "Fotos", now: now)
        for index in 0..<photoCount {
            let id = photoNodeId(index)
            map = MindmapOperations.addChild(in: map, parentId: map.rootId, text: "Foto \(index + 1)", now: now, idGenerator: { id })?
                .document ?? map
            map.nodes[id]?.attachments = [NodeAttachment(
                id: "photo-\(index)", type: .image, filename: photoName(index), mimeType: "image/jpeg", width: 4032, height: 3024,
                alt: "Foto \(index + 1)", createdAt: now
            )]
        }
        for (id, node) in map.nodes where !node.attachments.isEmpty {
            map.nodes[id]?.size = LayoutEngine.estimateNodeSize(
                text: node.text, depth: 1, hasTask: false, hasProgressPill: false, attachmentCount: 1, paperlessLinkCount: 0
            )
        }
        return LayoutEngine.computeLayout(map)
    }

    /// A color gradient with coarse and fine noise, as large as the picture of a phone camera.
    private static func photo(_ index: Int) -> Data? {
        let width = 4032, height = 3024
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ), let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt32.self, capacity: width * height)
        var random = UInt32(index + 1) &* 2_654_435_761
        for y in 0..<height {
            for x in 0..<width {
                random = random &* 1_664_525 &+ 1_013_904_223
                let coarse = UInt32((x / 96 &* 31 &+ y / 96 &* 17 &+ index &* 7) & 63)
                let noise = coarse &+ (random >> 28)
                let red = UInt32(x * 160 / width) &+ noise
                let green = UInt32(y * 160 / height) &+ noise
                let blue = UInt32((index * 13) % 160) &+ noise
                pixels[y * width + x] = red << 16 | green << 8 | blue
            }
        }
        let result = NSMutableData()
        guard let image = context.makeImage(),
              let target = CGImageDestinationCreateWithData(result, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(target) ? result as Data : nil
    }
}
