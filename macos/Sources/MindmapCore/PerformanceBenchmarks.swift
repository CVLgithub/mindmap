import Foundation

// MARK: - Deterministic PRNG (SplitMix64)

private struct BenchmarkPRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(nextUInt64() % UInt64(upperBound))
    }

    mutating func nextDouble() -> Double {
        return Double(nextUInt64() >> 11) / Double(1 << 53)
    }
}

// MARK: - Synthetic Map Generator (100% invented test data)

public struct SyntheticMapBundle {
    public let document: MindmapDocument
    public let nodeCount: Int
    public let visibleCount: Int
    public let collapsedNodeCount: Int
    public let mathNodeCount: Int
    public let taskNodeCount: Int
    public let noteNodeCount: Int
    public let crossLinkCount: Int
    public let maxDepth: Int
    public let visibleLeafId: String
    public let visibleBranchId: String
    public let duplicateTargetId: String
    public let collapsedDescendantId: String?
    public let navigationStartId: String
    public let visibleSearchQuery: String
    public let collapsedSearchQuery: String

    public var summary: BenchmarkMapSummary {
        BenchmarkMapSummary(
            nodeCount: nodeCount,
            visibleCount: visibleCount,
            collapsedNodeCount: collapsedNodeCount,
            mathNodeCount: mathNodeCount,
            taskNodeCount: taskNodeCount,
            noteNodeCount: noteNodeCount,
            crossLinkCount: crossLinkCount,
            maxDepth: maxDepth
        )
    }
}

public enum SyntheticMindmapGenerator {
    public static let defaultSeed: UInt64 = 0x4D49_4E44_4D41_5032

    private static let topics: [String] = [
        "Mechanik", "Thermodynamik", "Elektrodynamik", "Optik", "Quantenphysik",
        "Analysis", "Lineare Algebra", "Statistik", "Messtechnik", "Schwingungen",
        "Wellenlehre", "Festkörper", "Akustik", "Strömungslehre", "Numerik"
    ]

    private static let shortPhrases: [String] = [
        "Grundbegriffe", "Herleitung", "Beispielaufgabe", "Zusammenfassung",
        "Messreihe", "Grenzfall", "Beweisskizze", "Übungsblock",
        "Fehlerabschätzung", "Auswertung", "Definition", "Anwendung",
        "Modellannahmen", "Diagramm", "Kontrollfrage", "Wiederholung"
    ]

    private static let mediumPhrases: [String] = [
        "Herleitung der Bewegungsgleichung am Beispiel einer schiefen Ebene",
        "Vergleich zwischen idealisiertem Modell und realer Messkurve",
        "Diskussion der Randbedingungen und Erhaltungssätze im System",
        "Schrittweise Lösung der Differentialgleichung zweiter Ordnung",
        "Zusammenhang zwischen Frequenzspektrum und Dämpfungskonstante",
        "Strukturierte Vorbereitung auf die mündliche Modulprüfung",
        "Auswertung der Kalibrierungsdaten mit linearer Regression",
        "Überblick über typische Fehlerquellen bei Versuchsaufbauten"
    ]

    private static let longPhrases: [String] = [
        "Ausführliche Betrachtung der Energiebilanz im abgeschlossenen System\ninklusive Reibungsverlusten und numerischer Plausibilitätsprüfung",
        "Vergleichende Darstellung der verschiedenen Näherungsverfahren\nmit Bewertung der Konvergenzgeschwindigkeit und Genauigkeit",
        "Dokumentation des Versuchsablaufs mit systematischer Messunsicherheit\nund tabellarischer Gegenüberstellung aller Teilmessungen"
    ]

    private static let inlineMathTemplates: [String] = [
        "Kraftgesetz $F = m \\cdot a$ im Inertialsystem",
        "Impuls $\\vec{p} = m \\cdot \\vec{v}$ und Ableitung $\\frac{d\\vec{p}}{dt}$",
        "Unschärferelation $\\Delta x \\cdot \\Delta p \\geq \\frac{\\hbar}{2}$",
        "Wellengleichung $\\omega = 2\\pi f$ mit Phase $\\varphi_0$",
        "Energieerhaltung $E_{\\text{ges}} = \\frac{1}{2} m v^2 + m g h$",
        "Kreisfrequenz $\\omega_0 = \\sqrt{\\frac{k}{m}}$ beim Oszillator",
        "Reihensumme $\\sum_{i=1}^{n} \\alpha_i \\cdot x_i = \\lambda$"
    ]

    private static let displayMathTemplates: [String] = [
        "Kinetische Energie $$E_{\\text{kin}} = \\frac{1}{2} m v^2$$",
        "Integralform $$\\int_{0}^{T} \\omega \\cos(\\omega t) \\, dt = 0$$",
        "Wärmeleitung $$\\frac{\\partial u}{\\partial t} = \\alpha \\nabla^2 u$$"
    ]

    private static let noteTemplates: [String] = [
        "Klausurhinweis: Einheitenprobe vor dem Einsetzen der Zahlenwerte durchführen.",
        "Siehe Vorlesungsabschnitt zur Herleitung.\nBesonders auf Vorzeichen und Randbedingungen achten.",
        "Synthese-Notiz: Zusammenhang mit den vorherigen Kapiteln und Übungsaufgaben prüfen.\nGrenzfälle für kleine Auslenkungen diskutieren.",
        "Messunsicherheit nach Gaußscher Fehlerfortpflanzung bestimmen und grafisch darstellen."
    ]

    private static let linkLabels: [String] = [
        "Analogie", "Voraussetzung", "Spezialfall", "Herleitung",
        "Gegenbeispiel", "Anwendung", "Erhaltungssatz", ""
    ]

    /// Generates a deterministic synthetic mindmap with exact `nodeCount` nodes.
    public static func generate(
        nodeCount: Int,
        seed: UInt64 = defaultSeed
    ) -> SyntheticMapBundle {
        let targetCount = max(1, nodeCount)
        var rng = BenchmarkPRNG(seed: seed ^ UInt64(targetCount &* 2_654_435_761))
        let timestamp = "2026-12-28T12:00:00.000Z"
        let rootId = "root"

        var nodes: [String: MindmapNode] = [:]
        nodes.reserveCapacity(targetCount)
        var depths: [String: Int] = [rootId: 0]
        var orderIds: [String] = [rootId]
        orderIds.reserveCapacity(targetCount)

        nodes[rootId] = MindmapNode(
            id: rootId,
            parentId: nil,
            childIds: [],
            text: "Synthetische Studienmap (\(targetCount) Knoten)",
            color: nil,
            collapsed: false,
            side: .center,
            task: nil,
            position: .zero,
            size: CanvasSize(width: 240, height: 60),
            attachments: [],
            paperlessLinks: [],
            note: "Deterministische Benchmark-Mindmap mit \(targetCount) erfundenen Knoten.",
            createdAt: timestamp,
            updatedAt: timestamp
        )

        var created = 1
        var mathNodeCount = 0
        var taskNodeCount = 0
        var noteNodeCount = 0
        var maxDepth = 0

        let mainBranchCount: Int
        if targetCount <= 1 {
            mainBranchCount = 0
        } else if targetCount <= 30 {
            mainBranchCount = min(4, targetCount - 1)
        } else if targetCount <= 150 {
            mainBranchCount = 6
        } else if targetCount <= 1500 {
            mainBranchCount = 8
        } else {
            mainBranchCount = 10
        }

        // Queue of parent IDs waiting to receive children (breadth-first for realistic balanced depth)
        var expansionQueue: [String] = []
        var queueHead = 0

        let visibleSearchTerm = "Spektralanalyse"
        let collapsedSearchTerm = "VerborgenerMarker"

        func makeNodeText(index: Int, depth: Int) -> (text: String, hasMath: Bool) {
            if depth == 1 {
                let topic = topics[index % topics.count]
                return ("\(topic) \(index)", false)
            }
            let roll = rng.nextDouble()
            let suffix = (index % 29 == 0) ? " (\(visibleSearchTerm))" : ""
            if roll < 0.12 {
                let tpl = inlineMathTemplates[rng.nextInt(upperBound: inlineMathTemplates.count)]
                return ("\(tpl) #\(index)\(suffix)", true)
            } else if roll < 0.15 {
                let tpl = displayMathTemplates[rng.nextInt(upperBound: displayMathTemplates.count)]
                return ("\(tpl)\(suffix)", true)
            } else if roll < 0.55 {
                let phrase = shortPhrases[rng.nextInt(upperBound: shortPhrases.count)]
                return ("\(phrase) \(index)\(suffix)", false)
            } else if roll < 0.90 {
                let phrase = mediumPhrases[rng.nextInt(upperBound: mediumPhrases.count)]
                return ("\(phrase) (\(index))\(suffix)", false)
            } else {
                let phrase = longPhrases[rng.nextInt(upperBound: longPhrases.count)]
                return ("\(phrase) [\(index)]\(suffix)", false)
            }
        }

        func createChild(parentId: String, branchSide: NodeSide, explicitColor: NodeColorId?) -> String {
            let idx = created
            created += 1
            let id = "n_\(idx)"
            let depth = (depths[parentId] ?? 0) + 1
            depths[id] = depth
            if depth > maxDepth { maxDepth = depth }

            let (text, hasMath) = makeNodeText(index: idx, depth: depth)
            if hasMath { mathNodeCount += 1 }

            let task: NodeTask?
            if depth >= 2 && rng.nextDouble() < 0.30 {
                task = NodeTask(checked: rng.nextDouble() < 0.55)
                taskNodeCount += 1
            } else {
                task = nil
            }

            let note: String?
            if rng.nextDouble() < 0.22 {
                note = noteTemplates[rng.nextInt(upperBound: noteTemplates.count)]
                noteNodeCount += 1
            } else {
                note = nil
            }

            let color: NodeColorId?
            if let explicitColor = explicitColor {
                color = explicitColor
            } else if depth >= 2 && rng.nextDouble() < 0.08 {
                color = NodeColorId.allCases[rng.nextInt(upperBound: NodeColorId.allCases.count)]
            } else {
                color = nil
            }

            let node = MindmapNode(
                id: id,
                parentId: parentId,
                childIds: [],
                text: text,
                color: color,
                collapsed: false,
                side: branchSide,
                task: task,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: note,
                createdAt: timestamp,
                updatedAt: timestamp
            )
            nodes[id] = node
            nodes[parentId]?.childIds.append(id)
            orderIds.append(id)
            return id
        }

        // Depth 1: main branches balanced right/left
        var mainBranchIds: [String] = []
        for b in 0..<mainBranchCount where created < targetCount {
            let side: NodeSide = (b % 2 == 0) ? .right : .left
            let color = NodeColorId.allCases[b % NodeColorId.allCases.count]
            let bid = createChild(parentId: rootId, branchSide: side, explicitColor: color)
            mainBranchIds.append(bid)
            expansionQueue.append(bid)
        }

        // Depth 2..5+: controlled branching to build realistic tree shape
        while created < targetCount && queueHead < expansionQueue.count {
            let parentId = expansionQueue[queueHead]
            queueHead += 1
            let parentDepth = depths[parentId] ?? 1
            let parentSide = nodes[parentId]?.side ?? .right

            let desiredChildren: Int
            switch parentDepth {
            case 1:
                desiredChildren = (targetCount <= 150) ? (3 + rng.nextInt(upperBound: 3)) : (4 + rng.nextInt(upperBound: 4))
            case 2:
                desiredChildren = 3 + rng.nextInt(upperBound: 4)
            case 3:
                desiredChildren = 2 + rng.nextInt(upperBound: 4)
            case 4:
                desiredChildren = 2 + rng.nextInt(upperBound: 3)
            default:
                desiredChildren = 2 + rng.nextInt(upperBound: 2)
            }

            for _ in 0..<desiredChildren where created < targetCount {
                let cid = createChild(parentId: parentId, branchSide: parentSide, explicitColor: nil)
                expansionQueue.append(cid)
            }
        }

        // Collapse ~10% of depth-2/3 internal nodes outside the first main branch so ~80-85% remain visible
        let firstMainBranchId = mainBranchIds.first
        func isUnderFirstMainBranch(_ nodeId: String) -> Bool {
            guard let first = firstMainBranchId else { return false }
            var curr: String? = nodeId
            while let id = curr {
                if id == first { return true }
                curr = nodes[id]?.parentId
            }
            return false
        }

        var collapsedNodeCount = 0
        var firstCollapsedDescendantId: String? = nil
        let collapseCandidates = orderIds.filter { id in
            guard let node = nodes[id], !node.childIds.isEmpty else { return false }
            let d = depths[id] ?? 0
            return (d == 2 || d == 3) && !isUnderFirstMainBranch(id)
        }
        for (idx, cid) in collapseCandidates.enumerated() {
            // Ensure at least one collapsed branch when candidates exist, and roughly 10% overall
            let shouldCollapse = (idx == 0) || (rng.nextDouble() < 0.10)
            guard shouldCollapse else { continue }
            // Avoid collapsing a node whose parent is already collapsed
            if let pid = nodes[cid]?.parentId, nodes[pid]?.collapsed == true { continue }
            nodes[cid]?.collapsed = true
            collapsedNodeCount += 1
            if firstCollapsedDescendantId == nil, let childId = nodes[cid]?.childIds.first {
                firstCollapsedDescendantId = childId
                if var hidden = nodes[childId] {
                    let existingNote = hidden.note.map { $0 + "\n" } ?? ""
                    hidden.note = existingNote + "Referenz: \(collapsedSearchTerm)"
                    nodes[childId] = hidden
                }
            }
        }

        // Build provisional document to query visible nodes and branch topology
        var doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: "bench-map-\(targetCount)",
            title: "Synthetische Studienmap (\(targetCount) Knoten)",
            createdAt: timestamp,
            updatedAt: timestamp,
            revision: 1,
            rootId: rootId,
            layout: .default,
            nodes: nodes,
            crossLinks: []
        )

        let visibleSet = MindmapOperations.visibleNodeIds(in: doc)
        let visibleOrdered = orderIds.filter { visibleSet.contains($0) && $0 != rootId }

        // Add deterministic cross-links between distinct visible nodes
        let desiredLinks = targetCount <= 10 ? min(2, max(0, visibleOrdered.count / 2)) : min(150, max(6, targetCount / 15))
        var crossLinks: [CrossLink] = []
        crossLinks.reserveCapacity(desiredLinks)
        var usedPairs: Set<String> = []
        var attempts = 0
        while crossLinks.count < desiredLinks && visibleOrdered.count >= 2 && attempts < desiredLinks * 8 {
            attempts += 1
            let fromId = visibleOrdered[rng.nextInt(upperBound: visibleOrdered.count)]
            let toId = visibleOrdered[rng.nextInt(upperBound: visibleOrdered.count)]
            guard fromId != toId else { continue }
            let pairKey = fromId < toId ? "\(fromId)|\(toId)" : "\(toId)|\(fromId)"
            guard !usedPairs.contains(pairKey) else { continue }
            usedPairs.insert(pairKey)
            let label = linkLabels[rng.nextInt(upperBound: linkLabels.count)]
            let color: NodeColorId? = rng.nextDouble() < 0.5
                ? NodeColorId.allCases[rng.nextInt(upperBound: NodeColorId.allCases.count)]
                : nil
            crossLinks.append(CrossLink(
                id: "link_\(crossLinks.count + 1)",
                fromId: fromId,
                toId: toId,
                label: label,
                color: color
            ))
        }
        doc.crossLinks = crossLinks

        // Estimate realistic sizes for all nodes (matching DemoStore & ImportExport)
        for (id, var node) in doc.nodes {
            let depth = depths[id] ?? 0
            let progress = MindmapOperations.taskProgress(in: doc, for: id)
            node.size = LayoutEngine.estimateNodeSize(
                text: node.text,
                depth: depth,
                hasTask: node.task != nil,
                hasProgressPill: progress.total > 0,
                attachmentCount: node.attachments.count,
                paperlessLinkCount: node.paperlessLinks.count
            )
            doc.nodes[id] = node
        }
        doc = LayoutEngine.computeLayout(doc)

        // Pick deterministic target node IDs for repeatable benchmarks
        let visibleLeafId = visibleOrdered.first(where: { (doc.nodes[$0]?.childIds.isEmpty == true) && (depths[$0] ?? 0) >= 2 })
            ?? visibleOrdered.last
            ?? rootId

        let visibleBranchId = visibleOrdered.first(where: { id in
            guard let n = doc.nodes[id], !n.collapsed, !n.childIds.isEmpty else { return false }
            let d = depths[id] ?? 0
            return d == 2
        }) ?? mainBranchIds.first ?? rootId

        // Pick a compact subtree (~5..30 descendants) for duplicateSubtree benchmark
        let duplicateTargetId = visibleOrdered.first(where: { id in
            guard let n = doc.nodes[id], !n.childIds.isEmpty, id != rootId else { return false }
            let descCount = MindmapOperations.descendantIds(in: doc, of: id).count
            return descCount >= 4 && descCount <= 35
        }) ?? visibleBranchId

        let navigationStartId = visibleOrdered.first(where: { id in
            guard let n = doc.nodes[id], !n.collapsed, !n.childIds.isEmpty else { return false }
            return (depths[id] ?? 0) == 2
        }) ?? mainBranchIds.first ?? rootId

        return SyntheticMapBundle(
            document: doc,
            nodeCount: doc.nodes.count,
            visibleCount: visibleSet.count,
            collapsedNodeCount: collapsedNodeCount,
            mathNodeCount: mathNodeCount,
            taskNodeCount: taskNodeCount,
            noteNodeCount: noteNodeCount,
            crossLinkCount: doc.crossLinks.count,
            maxDepth: maxDepth,
            visibleLeafId: visibleLeafId,
            visibleBranchId: visibleBranchId,
            duplicateTargetId: duplicateTargetId,
            collapsedDescendantId: firstCollapsedDescendantId,
            navigationStartId: navigationStartId,
            visibleSearchQuery: visibleSearchTerm,
            collapsedSearchQuery: collapsedSearchTerm
        )
    }
}

// MARK: - Benchmark Report Data Models

public struct BenchmarkMapSummary: Codable, Equatable {
    public let nodeCount: Int
    public let visibleCount: Int
    public let collapsedNodeCount: Int
    public let mathNodeCount: Int
    public let taskNodeCount: Int
    public let noteNodeCount: Int
    public let crossLinkCount: Int
    public let maxDepth: Int
}

public struct BenchmarkEnvironment: Codable, Equatable {
    public let timestamp: String
    public let processArch: String
    public let osVersion: String
    public let logicalCores: Int
    public let physicalMemoryBytes: UInt64
    public let buildConfiguration: String
    public let gitSha: String?

    public init(
        timestamp: String = MindmapIdentifiers.isoTimestamp(),
        processArch: String = BenchmarkEnvironment.currentProcessArch,
        osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
        logicalCores: Int = ProcessInfo.processInfo.processorCount,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        buildConfiguration: String = BenchmarkEnvironment.currentBuildConfiguration,
        gitSha: String? = ProcessInfo.processInfo.environment["GITHUB_SHA"]
    ) {
        self.timestamp = timestamp
        self.processArch = processArch
        self.osVersion = osVersion
        self.logicalCores = logicalCores
        self.physicalMemoryBytes = physicalMemoryBytes
        self.buildConfiguration = buildConfiguration
        self.gitSha = gitSha
    }

    public static var currentProcessArch: String {
        #if arch(x86_64)
        return "x86_64"
        #elseif arch(arm64)
        return "arm64"
        #else
        return "unknown"
        #endif
    }

    public static var currentBuildConfiguration: String {
        #if DEBUG
        return "debug"
        #else
        return "release"
        #endif
    }
}

public struct BenchmarkMeasurement: Codable, Equatable {
    public let category: String
    public let name: String
    public let nodeCount: Int
    public let unit: String
    public let detail: String?
    public let warmup: Int
    public let iterations: Int
    public let minMs: Double
    public let medianMs: Double
    public let p95Ms: Double
    public let maxMs: Double
    public let meanMs: Double
    public let samplesMs: [Double]

    public init(
        category: String,
        name: String,
        nodeCount: Int,
        unit: String,
        detail: String?,
        warmup: Int,
        iterations: Int,
        minMs: Double,
        medianMs: Double,
        p95Ms: Double,
        maxMs: Double,
        meanMs: Double,
        samplesMs: [Double]
    ) {
        self.category = category
        self.name = name
        self.nodeCount = nodeCount
        self.unit = unit
        self.detail = detail
        self.warmup = warmup
        self.iterations = iterations
        self.minMs = minMs
        self.medianMs = medianMs
        self.p95Ms = p95Ms
        self.maxMs = maxMs
        self.meanMs = meanMs
        self.samplesMs = samplesMs
    }
}

public struct BenchmarkReport: Codable, Equatable {
    public let schemaVersion: Int
    public let environment: BenchmarkEnvironment
    public let maps: [BenchmarkMapSummary]
    public let results: [BenchmarkMeasurement]

    public init(
        schemaVersion: Int = 1,
        environment: BenchmarkEnvironment = BenchmarkEnvironment(),
        maps: [BenchmarkMapSummary],
        results: [BenchmarkMeasurement]
    ) {
        self.schemaVersion = schemaVersion
        self.environment = environment
        self.maps = maps
        self.results = results
    }
}

// MARK: - Measurement Utilities & Core Benchmarks

public enum PerformanceBenchmarks {

    /// Measures `block` over `warmup` + `iterations` runs using monotonic nanosecond timing.
    /// When `maxTotalSeconds` is set, stops after at least 1 measured iteration once the wall-clock budget is reached.
    public static func measure(
        category: String,
        name: String,
        nodeCount: Int,
        detail: String? = nil,
        warmup: Int,
        iterations: Int,
        maxTotalSeconds: Double? = nil,
        beforeEach: (() -> Void)? = nil,
        afterEach: (() -> Void)? = nil,
        block: () -> Void
    ) -> BenchmarkMeasurement {
        let safeWarmup = max(0, warmup)
        let safeIterations = max(1, iterations)

        for _ in 0..<safeWarmup {
            beforeEach?()
            block()
            afterEach?()
        }

        var samples: [Double] = []
        samples.reserveCapacity(safeIterations)
        let measureStart = DispatchTime.now().uptimeNanoseconds
        for idx in 0..<safeIterations {
            beforeEach?()
            let t0 = DispatchTime.now().uptimeNanoseconds
            block()
            let t1 = DispatchTime.now().uptimeNanoseconds
            let ms = Double(t1 &- t0) / 1_000_000.0
            samples.append(round4(ms))
            afterEach?()
            if let budget = maxTotalSeconds, idx + 1 < safeIterations {
                let elapsedSec = Double(DispatchTime.now().uptimeNanoseconds &- measureStart) / 1_000_000_000.0
                if elapsedSec >= budget { break }
            }
        }

        let sorted = samples.sorted()
        let n = sorted.count
        let minVal = sorted.first ?? 0
        let maxVal = sorted.last ?? 0
        let medianVal: Double
        if n % 2 == 1 {
            medianVal = sorted[n / 2]
        } else {
            medianVal = (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
        }
        let p95Index = min(n - 1, max(0, Int(ceil(0.95 * Double(n))) - 1))
        let p95Val = sorted[p95Index]
        let meanVal = sorted.reduce(0, +) / Double(n)

        return BenchmarkMeasurement(
            category: category,
            name: name,
            nodeCount: nodeCount,
            unit: "ms",
            detail: detail,
            warmup: safeWarmup,
            iterations: n,
            minMs: round4(minVal),
            medianMs: round4(medianVal),
            p95Ms: round4(p95Val),
            maxMs: round4(maxVal),
            meanMs: round4(meanVal),
            samplesMs: samples
        )
    }

    private static func round4(_ value: Double) -> Double {
        return (value * 10_000.0).rounded() / 10_000.0
    }

    /// The same map with the tighter sizes the Web app saves.
    static func webSized(_ doc: MindmapDocument) -> MindmapDocument {
        var result = doc
        for (id, node) in doc.nodes {
            result.nodes[id]?.size = CanvasSize(
                width: max(56, (node.size.width * 0.82).rounded()), height: max(34, (node.size.height * 0.88).rounded())
            )
        }
        return LayoutEngine.computeLayout(result)
    }

    /// Runs the complete Core benchmark suite across the provided synthetic map bundles.
    public static func runCoreBenchmarks(
        bundles: [SyntheticMapBundle],
        fastIterations: Int = 9,
        heavyIterations: Int = 5
    ) -> [BenchmarkMeasurement] {
        var results: [BenchmarkMeasurement] = []
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mindmap-bench-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        var sinkCount = 0

        for bundle in bundles.sorted(by: { $0.nodeCount < $1.nodeCount }) {
            let doc = bundle.document
            let n = bundle.nodeCount
            let isHeavy = n >= 3000
            let warm = isHeavy ? 1 : 2
            let iters = isHeavy ? heavyIterations : fastIterations

            // 1. LayoutEngine.computeLayout
            results.append(measure(
                category: "core",
                name: "layout.computeLayout",
                nodeCount: n,
                warmup: warm,
                iterations: iters
            ) {
                let laidOut = LayoutEngine.computeLayout(doc)
                sinkCount &+= laidOut.nodes.count
            })

            // 1b. Opening a map from the Web app, without and with nodes placed by hand
            let webDoc = webSized(doc)
            var manualDoc = webDoc
            for (i, id) in webDoc.nodes.keys.sorted().enumerated() where i % 20 == 0 && id != doc.rootId {
                manualDoc.nodes[id]?.manualPosition = true
            }
            for (name, source) in [("ops.ensureSizes.web", webDoc), ("ops.ensureSizes.manual", manualDoc)] {
                results.append(measure(
                    category: "core",
                    name: name,
                    nodeCount: n,
                    warmup: warm,
                    iterations: iters
                ) {
                    sinkCount &+= MindmapOperations.ensureMinimumNodeSizes(in: source).nodes.count
                })
            }

            // 2. MindmapOperations: addChild
            var addCounter = 0
            results.append(measure(
                category: "core",
                name: "ops.addChild",
                nodeCount: n,
                warmup: warm,
                iterations: iters
            ) {
                addCounter += 1
                if let res = MindmapOperations.addChild(
                    in: doc,
                    parentId: bundle.visibleBranchId,
                    text: "Neuer Unterpunkt \(addCounter)",
                    now: "2026-12-28T12:01:00.000Z",
                    idGenerator: { "bench_add_\(addCounter)" }
                ) {
                    sinkCount &+= res.document.nodes.count
                }
            })

            // 3. MindmapOperations: renameNode
            var renameCounter = 0
            results.append(measure(
                category: "core",
                name: "ops.renameNode",
                nodeCount: n,
                warmup: warm,
                iterations: iters
            ) {
                renameCounter += 1
                let renamed = MindmapOperations.renameNode(
                    in: doc,
                    nodeId: bundle.visibleLeafId,
                    text: "Aktualisierter Knotentext \(renameCounter) mit $E = m c^2$",
                    now: "2026-12-28T12:02:00.000Z"
                )
                sinkCount &+= renamed.nodes.count
            })

            // 4. MindmapOperations: setNodeColor
            results.append(measure(
                category: "core",
                name: "ops.setNodeColor",
                nodeCount: n,
                warmup: warm,
                iterations: iters
            ) {
                let colored = MindmapOperations.setNodeColor(
                    in: doc,
                    nodeId: bundle.visibleBranchId,
                    color: .purple,
                    now: "2026-12-28T12:02:30.000Z"
                )
                sinkCount &+= colored.nodes.count
            })

            // 5. MindmapOperations: toggleCollapse
            results.append(measure(
                category: "core",
                name: "ops.toggleCollapse",
                nodeCount: n,
                warmup: warm,
                iterations: iters
            ) {
                let toggled = MindmapOperations.toggleCollapse(
                    in: doc,
                    nodeId: bundle.visibleBranchId,
                    now: "2026-12-28T12:03:00.000Z"
                )
                sinkCount &+= toggled.nodes.count
            })

            // 6. MindmapOperations: duplicateSubtree
            let subSize = MindmapOperations.descendantIds(in: doc, of: bundle.duplicateTargetId).count + 1
            results.append(measure(
                category: "core",
                name: "ops.duplicateSubtree",
                nodeCount: n,
                detail: "subtree=\(subSize) nodes",
                warmup: warm,
                iterations: iters
            ) {
                if let dup = MindmapOperations.duplicateNode(
                    in: doc,
                    nodeId: bundle.duplicateTargetId,
                    now: "2026-12-28T12:03:30.000Z"
                ) {
                    sinkCount &+= dup.document.nodes.count
                }
            })

            // 7. MindmapOperations: navigation (50 steps)
            let navDirections: [NavigationDirection] = [.down, .right, .down, .left, .up, .right, .up, .left]
            results.append(measure(
                category: "core",
                name: "ops.navigate50Steps",
                nodeCount: n,
                detail: "50 findNextNode calls",
                warmup: warm,
                iterations: iters
            ) {
                var current = bundle.navigationStartId
                for step in 0..<50 {
                    let dir = navDirections[step % navDirections.count]
                    if let next = MindmapOperations.findNextNode(in: doc, from: current, direction: dir) {
                        current = next
                    } else {
                        current = doc.rootId
                    }
                }
                sinkCount &+= current.count
            })

            // 8. MindmapOperations: searchNodes
            results.append(measure(
                category: "core",
                name: "ops.searchNodes",
                nodeCount: n,
                detail: "query=\(bundle.visibleSearchQuery)",
                warmup: warm,
                iterations: iters
            ) {
                let hits = MindmapOperations.searchNodes(in: doc, query: bundle.visibleSearchQuery)
                sinkCount &+= hits.count
            })

            // 9. JSONEncoder / JSONDecoder
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            let encodedData = (try? encoder.encode(doc)) ?? Data()

            results.append(measure(
                category: "core",
                name: "codec.jsonEncode",
                nodeCount: n,
                detail: "\(encodedData.count / 1024) KB",
                warmup: warm,
                iterations: iters
            ) {
                // As the app does it. A new one each time, because a map is only encoded once.
                if let data = try? EncodedMap(doc).json() {
                    sinkCount &+= data.count
                }
            })

            results.append(measure(
                category: "core",
                name: "codec.jsonDecode",
                nodeCount: n,
                detail: "\(encodedData.count / 1024) KB",
                warmup: warm,
                iterations: iters
            ) {
                if let decoded = try? decoder.decode(MindmapDocument.self, from: encodedData) {
                    sinkCount &+= decoded.nodes.count
                }
            })

            // 10. DraftCache save & load (temp directory)
            let draftDir = tempRoot.appendingPathComponent("drafts-\(n)", isDirectory: true)
            let draftCache = DraftCache(directoryURL: draftDir, server: "https://bench.invalid")
            // A new one each time, because a map is only encoded once
            func makeDraft() -> PendingDraft {
                PendingDraft(map: EncodedMap(doc), expectedRevision: doc.revision, isNewMap: false, stamp: "bench-stamp")
            }

            results.append(measure(
                category: "core",
                name: "cache.draftSave",
                nodeCount: n,
                detail: "atomic write + fsync",
                warmup: warm,
                iterations: isHeavy ? max(3, heavyIterations) : iters
            ) {
                try? draftCache.saveDraft(makeDraft())
            })

            try? draftCache.saveDraft(makeDraft())
            results.append(measure(
                category: "core",
                name: "cache.draftLoad",
                nodeCount: n,
                warmup: warm,
                iterations: iters
            ) {
                if let loaded = draftCache.loadDraft(for: doc.id) {
                    sinkCount &+= loaded.map.nodes.count
                }
            })

            // 11. MapCache save (incl. disk flush) & load (temp directory)
            let mapCacheDir = tempRoot.appendingPathComponent("mapcache-\(n)", isDirectory: true)
            let mapCache = MapCache(directoryURL: mapCacheDir, server: "https://bench.invalid")

            results.append(measure(
                category: "core",
                name: "cache.mapCacheSave",
                nodeCount: n,
                detail: "encode + atomic write",
                warmup: warm,
                iterations: isHeavy ? max(3, heavyIterations) : iters
            ) {
                mapCache.save(EncodedMap(doc))
                mapCache.waitUntilWritten()
            })

            mapCache.save(EncodedMap(doc))
            mapCache.waitUntilWritten()
            results.append(measure(
                category: "core",
                name: "cache.mapCacheLoad",
                nodeCount: n,
                warmup: warm,
                iterations: iters
            ) {
                if let loaded = mapCache.load(mapId: doc.id) {
                    sinkCount &+= loaded.nodes.count
                }
            })

            // Opening from the disk: a new cache each time, so that nothing is left in memory
            var coldCache = mapCache
            results.append(measure(
                category: "core",
                name: "cache.mapCacheLoadFromDisk",
                nodeCount: n,
                detail: "new MapCache per run, read + decode",
                warmup: warm,
                iterations: iters,
                beforeEach: { coldCache = MapCache(directoryURL: mapCacheDir, server: "https://bench.invalid") }
            ) {
                if let loaded = coldCache.load(mapId: doc.id) {
                    sinkCount &+= loaded.nodes.count
                }
            })

            // 12. UndoHistory (20x push + 20x undo + 20x redo)
            var variants: [MindmapDocument] = []
            variants.reserveCapacity(20)
            var working = doc
            for step in 1...20 {
                if var leaf = working.nodes[bundle.visibleLeafId] {
                    leaf.text = "Undo-Schritt \(step)"
                    working.nodes[bundle.visibleLeafId] = leaf
                    working.updatedAt = "2026-12-28T12:10:\(String(format: "%02d", step)).000Z"
                }
                variants.append(working)
            }

            results.append(measure(
                category: "core",
                name: "undo.push20Undo20Redo20",
                nodeCount: n,
                detail: "20 push + 20 undo + 20 redo",
                warmup: warm,
                iterations: iters
            ) {
                var history = UndoHistory(initial: doc, capacity: 200)
                for (i, nextDoc) in variants.enumerated() {
                    history.push(nextDoc, actionName: "Schritt \(i + 1)", selectionBefore: bundle.visibleLeafId, selectionAfter: bundle.visibleLeafId)
                }
                for _ in 0..<20 {
                    if let step = history.undoWithSelection() {
                        sinkCount &+= step.value.nodes.count
                    }
                }
                for _ in 0..<20 {
                    if let step = history.redoWithSelection() {
                        sinkCount &+= step.value.nodes.count
                    }
                }
            })

            results.append(measure(
                category: "core",
                name: "undo.document.push20Undo20Redo20",
                nodeCount: n,
                detail: "20 push + 20 undo + 20 redo, wie in der App (Unterschiede statt Kopien)",
                warmup: warm,
                iterations: iters
            ) {
                var history = DocumentUndoHistory(initial: doc, capacity: 200)
                for (i, nextDoc) in variants.enumerated() {
                    history.push(nextDoc, actionName: "Schritt \(i + 1)", selectionBefore: bundle.visibleLeafId, selectionAfter: bundle.visibleLeafId, assumeChanged: true)
                }
                for _ in 0..<20 {
                    if let step = history.undoWithSelection() {
                        sinkCount &+= step.value.nodes.count
                    }
                }
                for _ in 0..<20 {
                    if let step = history.redoWithSelection() {
                        sinkCount &+= step.value.nodes.count
                    }
                }
            })
        }

        // 13. ImportExport & MathSupport on 1,000-node map (or nearest available bundle in smoke tests)
        if let targetBundle = bundles.first(where: { $0.nodeCount == 1000 }) ?? bundles.max(by: { $0.nodeCount < $1.nodeCount }) {
            let doc = targetBundle.document
            let n = targetBundle.nodeCount
            let iters = n >= 1000 ? heavyIterations : fastIterations

            let exportedMd = MindmapOperations.generateMarkdown(doc)
            results.append(measure(
                category: "core",
                name: "importExport.markdownExport",
                nodeCount: n,
                detail: "\(exportedMd.utf8.count / 1024) KB",
                warmup: 1,
                iterations: iters
            ) {
                let md = MindmapOperations.generateMarkdown(doc)
                sinkCount &+= md.utf8.count
            })

            results.append(measure(
                category: "core",
                name: "importExport.markdownImport",
                nodeCount: n,
                detail: "\(exportedMd.utf8.count / 1024) KB",
                warmup: 1,
                iterations: iters
            ) {
                let imported = ImportExport.parseMarkdownToMindmap(exportedMd, id: "bench-md-imp")
                sinkCount &+= imported.nodes.count
            })

            let exportedXml = ImportExport.exportToFreeplaneXml(doc)
            results.append(measure(
                category: "core",
                name: "importExport.freeplaneExport",
                nodeCount: n,
                detail: "\(exportedXml.utf8.count / 1024) KB",
                warmup: 1,
                iterations: iters
            ) {
                let xml = ImportExport.exportToFreeplaneXml(doc)
                sinkCount &+= xml.utf8.count
            })

            results.append(measure(
                category: "core",
                name: "importExport.freeplaneImport",
                nodeCount: n,
                detail: "\(exportedXml.utf8.count / 1024) KB",
                warmup: 1,
                iterations: iters
            ) {
                if let imported = try? ImportExport.importFromFreeplaneXml(exportedXml, id: "bench-fp-imp") {
                    sinkCount &+= imported.nodes.count
                }
            })

            let allTexts = doc.nodes.values.map { $0.text }
            results.append(measure(
                category: "core",
                name: "math.processAllNodes",
                nodeCount: n,
                detail: "parse + validate + displayText (\(targetBundle.mathNodeCount) math nodes)",
                warmup: 2,
                iterations: fastIterations
            ) {
                for text in allTexts {
                    let segments = MathSupport.parseMathSegments(text)
                    for seg in segments where seg.isMath {
                        _ = MathSupport.validateLatex(seg.content)
                    }
                    let displayed = MathSupport.displayText(for: text)
                    sinkCount &+= displayed.utf8.count
                }
            })
        }

        // Prevent dead-code elimination of benchmark work
        if sinkCount == Int.min {
            fputs("sink=\(sinkCount)\n", stderr)
        }
        return results
    }

    /// Formats a compact Markdown/ASCII table for CI job logs.
    public static func formatSummaryTable(_ report: BenchmarkReport) -> String {
        var lines: [String] = []
        let env = report.environment
        let ramGB = Double(env.physicalMemoryBytes) / (1024 * 1024 * 1024)
        lines.append("=== MindmapMac Performance Benchmarks ===")
        lines.append(String(format: "Arch: %@ | Config: %@ | Cores: %d | RAM: %.1f GB | OS: %@",
                            env.processArch, env.buildConfiguration, env.logicalCores, ramGB, env.osVersion))
        if !report.maps.isEmpty {
            let mapDesc = report.maps.map {
                "\($0.nodeCount) nodes (\($0.visibleCount) vis, \($0.mathNodeCount) math, \($0.taskNodeCount) tasks, \($0.crossLinkCount) links, depth \($0.maxDepth))"
            }.joined(separator: " | ")
            lines.append("Maps: \(mapDesc)")
        }
        lines.append("")
        lines.append("| Category | Benchmark | Nodes | Iters | Min (ms) | Median (ms) | P95 (ms) | Max (ms) | Detail |")
        lines.append("|---|---|---:|---:|---:|---:|---:|---:|---|")
        for r in report.results {
            let nodesStr = r.nodeCount > 0 ? "\(r.nodeCount)" : "-"
            let detailStr = r.detail ?? ""
            lines.append(String(
                format: "| %@ | %@ | %@ | %d | %.3f | %.3f | %.3f | %.3f | %@ |",
                r.category, r.name, nodesStr, r.iterations,
                r.minMs, r.medianMs, r.p95Ms, r.maxMs, detailStr
            ))
        }
        return lines.joined(separator: "\n")
    }
}
