import Foundation

/// Full local in-memory store with realistic German Physics freshman study maps.
/// Makes the app immediately usable and testable without a server connection.
public final class DemoStore {
    private var maps: [String: MindmapDocument] = [:]
    private var trash: [String: (item: TrashItem, document: MindmapDocument)] = [:]
    private var historyByMap: [String: [(info: HistoryVersionInfo, document: MindmapDocument)]] = [:]
    private var assetsByKey: [String: Data] = [:]
    private var changedIds: Set<String> = []
    private var pinnedIds: Set<String> = []

    /// Maps the user made or changed. They exist only as long as the app runs.
    public var changedMaps: [MindmapDocument] {
        return changedIds.compactMap { maps[$0] }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The user has exported the changed maps or does not want them.
    public func forgetChanges() {
        changedIds.removeAll()
    }

    public init() {
        seedDemoMaps()
    }

    public func listMaps() -> [MapSummary] {
        maps.values
            .sorted { $0.updatedAt > $1.updatedAt }
            .map(summary)
    }

    public func summary(of document: MindmapDocument) -> MapSummary {
        MapSummary(document, pinned: pinnedIds.contains(document.id))
    }

    public func setPinned(id: String, pinned: Bool) {
        guard maps[id] != nil else { return }
        if pinned { pinnedIds.insert(id) } else { pinnedIds.remove(id) }
    }

    public func renameMap(id: String, title: String) -> MindmapDocument? {
        guard let existing = maps[id] else { return nil }
        let updated = MindmapOperations.renameMap(in: existing, title: title)
        return saveMap(updated)
    }

    public func duplicateMap(id: String) -> MindmapDocument? {
        guard let existing = maps[id] else { return nil }
        let now = MindmapIdentifiers.isoTimestamp()
        var copy = existing
        copy.id = MindmapIdentifiers.generateId(prefix: "map")
        copy.title = "\(existing.title) (Kopie)"
        copy.createdAt = now
        copy.updatedAt = now
        copy.revision = 1
        let prefix = "\(existing.id)/"
        for (key, data) in assetsByKey where key.hasPrefix(prefix) {
            let filename = String(key.dropFirst(prefix.count))
            assetsByKey["\(copy.id)/\(filename)"] = data
        }
        maps[copy.id] = copy
        changedIds.insert(copy.id)
        return copy
    }

    public func getTrashedMap(id: String) -> MindmapDocument? {
        trash[id]?.document
    }

    public func getMap(id: String) -> MindmapDocument? {
        maps[id]
    }

    public func createMap(title: String, id: String? = nil) -> MindmapDocument {
        let mapId = id ?? MindmapIdentifiers.generateId(prefix: "map")
        let doc = MindmapOperations.createMindmap(id: mapId, title: title)
        maps[doc.id] = doc
        changedIds.insert(doc.id)
        return doc
    }

    public func saveMap(_ doc: MindmapDocument) -> MindmapDocument {
        if let existing = maps[doc.id], existing != doc {
            recordHistorySnapshot(existing)
        }
        var next = doc
        next.revision = (maps[doc.id]?.revision ?? 0) + 1
        next.updatedAt = MindmapIdentifiers.isoTimestamp()
        maps[next.id] = next
        changedIds.insert(next.id)
        return next
    }

    public func importMap(_ doc: MindmapDocument) -> MindmapDocument {
        var next = doc
        var targetId = next.id
        var suffix = 2
        while maps[targetId] != nil {
            targetId = "\(doc.id)-\(suffix)"
            suffix += 1
        }
        next.id = targetId
        next.updatedAt = MindmapIdentifiers.isoTimestamp()
        maps[targetId] = next
        changedIds.insert(targetId)
        return next
    }

    // MARK: - Demo Assets (Etappe 3)

    public func saveAssetData(mapId: String, filename: String, data: Data) {
        assetsByKey["\(mapId)/\(filename)"] = data
    }

    public func loadAssetData(mapId: String, filename: String) -> Data? {
        assetsByKey["\(mapId)/\(filename)"]
    }

    // MARK: - Demo Paperless Search (Etappe 4)

    public func searchDemoPaperless(query: String) -> PaperlessSearchResponse {
        let baseUrl = "https://paperless.pi"
        let all: [PaperlessSearchItem] = [
            PaperlessSearchItem(
                documentId: 101,
                title: "Skript Experimentalphysik I – Kap. 3: Newtonsche Mechanik",
                correspondent: "Experimentalphysik I",
                documentType: "Vorlesungsskript",
                created: "2026-11-12",
                detailsUrl: "\(baseUrl)/documents/101/details"
            ),
            PaperlessSearchItem(
                documentId: 108,
                title: "Übungsblatt 4 – Schiefe Ebene & Raketengleichung",
                correspondent: "Experimentalphysik I",
                documentType: "Übungsblatt",
                created: "2026-12-18",
                detailsUrl: "\(baseUrl)/documents/108/details"
            ),
            PaperlessSearchItem(
                documentId: 114,
                title: "Analysis I – Zusammenfassung Folgen & Reihen",
                correspondent: "Analysis I",
                documentType: "Skript",
                created: "2026-12-03",
                detailsUrl: "\(baseUrl)/documents/114/details"
            ),
            PaperlessSearchItem(
                documentId: 121,
                title: "Formelsammlung Mechanik & Schwingungen",
                correspondent: "Prüfungen",
                documentType: "Formelsammlung",
                created: "2026-12-20",
                detailsUrl: "\(baseUrl)/documents/121/details"
            )
        ]
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty ? all : all.filter {
            $0.title.lowercased().contains(q)
                || ($0.correspondent?.lowercased().contains(q) == true)
                || ($0.documentType?.lowercased().contains(q) == true)
        }
        return PaperlessSearchResponse(configured: true, reachable: true, baseUrl: baseUrl, results: filtered, error: nil)
    }

    // MARK: - Demo Global Search & History (Etappe 5)

    public func searchAllMaps(query: String) -> [SearchResultItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        var results: [SearchResultItem] = []

        for doc in maps.values.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            for (nodeId, node) in doc.nodes {
                if results.count == 50 { return results }
                var matchType: String? = nil
                var snippet = node.text
                if node.text.lowercased().contains(q) {
                    matchType = (nodeId == doc.rootId) ? "title" : "node"
                    snippet = MathSupport.displayText(for: node.text)
                } else if let note = node.note, note.lowercased().contains(q) {
                    matchType = "note"
                    snippet = note
                } else if node.paperlessLinks.map({ $0.title }).joined(separator: " ").lowercased().contains(q) {
                    matchType = "paperless"
                    snippet = node.paperlessLinks.first(where: { $0.title.lowercased().contains(q) })?.title ?? node.text
                }

                if let mt = matchType {
                    results.append(
                        SearchResultItem(
                            mapId: doc.id,
                            mapTitle: doc.title,
                            nodeId: nodeId,
                            nodeText: MathSupport.displayText(for: node.text),
                            matchType: mt,
                            breadcrumb: buildBreadcrumb(doc: doc, nodeId: nodeId),
                            snippet: snippet
                        )
                    )
                }
            }
        }
        return results
    }

    public func listHistory(mapId: String) -> [HistoryVersionInfo] {
        (historyByMap[mapId] ?? []).map { $0.info }
    }

    public func getHistoryVersion(mapId: String, versionId: String) -> MindmapDocument? {
        historyByMap[mapId]?.first(where: { $0.info.versionId == versionId })?.document
    }

    private func recordHistorySnapshot(_ doc: MindmapDocument) {
        let versionId = "rev-\(String(format: "%06d", doc.revision))-\(Int(Date().timeIntervalSince1970))"
        let info = HistoryVersionInfo(
            versionId: versionId,
            revision: doc.revision,
            savedAt: doc.updatedAt,
            title: doc.title,
            nodeCount: doc.nodes.count
        )
        var list = historyByMap[doc.id] ?? []
        list.insert((info: info, document: doc), at: 0)
        if list.count > 20 { list = Array(list.prefix(20)) }
        historyByMap[doc.id] = list
    }

    private func buildBreadcrumb(doc: MindmapDocument, nodeId: String) -> [String] {
        var path: [String] = []
        var current: String? = nodeId
        var seen: Set<String> = []
        while let id = current, !seen.contains(id), let node = doc.nodes[id] {
            seen.insert(id)
            path.append(MathSupport.displayText(for: node.text))
            current = node.parentId
        }
        return path.reversed()
    }

    @discardableResult
    public func deleteMap(id: String) -> TrashItem? {
        guard let doc = maps.removeValue(forKey: id) else { return nil }
        let trashId = "\(id)-\(Int(Date().timeIntervalSince1970))"
        let item = TrashItem(
            id: trashId,
            originalId: doc.id,
            title: doc.title,
            deletedAt: MindmapIdentifiers.isoTimestamp(),
            revision: doc.revision,
            nodeCount: doc.nodes.count
        )
        trash[trashId] = (item: item, document: doc)
        return item
    }

    public func listTrash() -> [TrashItem] {
        trash.values.map { $0.item }.sorted { $0.deletedAt > $1.deletedAt }
    }

    public func restoreTrash(id: String) -> RestoreTrashResult? {
        guard let entry = trash.removeValue(forKey: id) else { return nil }
        var restored = entry.document
        var renamed = false
        var targetId = entry.item.originalId
        var suffix = 2
        while maps[targetId] != nil {
            targetId = "\(entry.item.originalId)-\(suffix)"
            suffix += 1
            renamed = true
        }
        restored.id = targetId
        restored.updatedAt = MindmapIdentifiers.isoTimestamp()
        maps[targetId] = restored
        return RestoreTrashResult(map: restored, restoredFrom: id, renamed: renamed)
    }

    public func deleteTrashPermanently(id: String) -> Bool {
        trash.removeValue(forKey: id) != nil
    }

    public func emptyTrash() {
        trash.removeAll()
    }

    // MARK: - Seed Data (German Physics Freshman Maps)

    private func seedDemoMaps() {
        let mechanik = buildMechanikMap()
        let analysis = buildAnalysisMap()
        let uebungsblatt = buildUebungsblattMap()

        maps[mechanik.id] = mechanik
        maps[analysis.id] = analysis
        maps[uebungsblatt.id] = uebungsblatt

        // Seed initial history snapshots oldest-first so `recordHistorySnapshot` leaves newest at index 0 (A-2 #7).
        var initialMechanik = mechanik
        initialMechanik.revision = 2
        initialMechanik.updatedAt = "2026-12-22T14:10:00.000Z"
        recordHistorySnapshot(initialMechanik)
        var earlierMechanik = mechanik
        earlierMechanik.revision = 3
        earlierMechanik.updatedAt = "2026-12-27T17:45:00.000Z"
        recordHistorySnapshot(earlierMechanik)

        // One sample trashed map so the Trash UI can be demonstrated directly.
        let oldDraft = MindmapOperations.createMindmap(
            id: "tutorium-alt",
            title: "Tutorium Woche 1 (Entwurf)",
            now: "2026-11-04T15:20:00.000Z"
        )
        let trashItem = TrashItem(
            id: "tutorium-alt-trash",
            originalId: oldDraft.id,
            title: oldDraft.title,
            deletedAt: "2026-12-27T11:30:00.000Z",
            revision: 2,
            nodeCount: oldDraft.nodes.count
        )
        trash[trashItem.id] = (item: trashItem, document: oldDraft)
    }

    private func buildMechanikMap() -> MindmapDocument {
        let ts = "2026-12-28T18:30:00.000Z"
        var nodes: [String: MindmapNode] = [:]

        func node(
            _ id: String,
            parent: String?,
            children: [String] = [],
            text: String,
            color: NodeColorId? = nil,
            collapsed: Bool = false,
            side: NodeSide? = nil,
            task: NodeTask? = nil,
            note: String? = nil
        ) {
            nodes[id] = MindmapNode(
                id: id,
                parentId: parent,
                childIds: children,
                text: text,
                color: color,
                collapsed: collapsed,
                side: side,
                task: task,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: note,
                createdAt: ts,
                updatedAt: ts
            )
        }

        node("root", parent: nil, children: ["b_kin", "b_dyn", "b_erg", "b_rot", "b_schw", "b_pruef"],
             text: "Experimentalphysik I – Mechanik", side: .center,
             note: "Vorlesung WiSe 2026/27 · Schwerpunkt Klausurvorbereitung")

        // Right side
        node("b_kin", parent: "root", children: ["k_ort", "k_geschw", "k_beschl"],
             text: "Kinematik", color: .blue, side: .right)
        node("k_ort", parent: "b_kin", text: "Bahnkurve r(t)", side: .right, task: NodeTask(checked: true))
        node("k_geschw", parent: "b_kin", text: "Geschwindigkeit v = dr/dt", side: .right, task: NodeTask(checked: true))
        node("k_beschl", parent: "b_kin", text: "Kreisbewegung & Zentripetal", side: .right, task: NodeTask(checked: false))

        node("b_dyn", parent: "root", children: ["d_n1", "d_n2", "d_n3", "d_reib"],
             text: "Newtonsche Axiome", color: .teal, side: .right)
        node("d_n1", parent: "b_dyn", text: "1. Trägheitsprinzip", side: .right, task: NodeTask(checked: true))
        node("d_n2", parent: "b_dyn", text: "2. $F = m \\cdot a$ bzw. $\\vec{p} = m\\vec{v}$", side: .right, task: NodeTask(checked: true),
             note: "Gilt im Inertialsystem; bei variabler Masse immer $F = \\frac{dp}{dt}$ verwenden.")
        nodes["d_n2"]?.paperlessLinks = [
            PaperlessLink(
                documentId: 101,
                title: "Skript Experimentalphysik I – Kap. 3",
                correspondent: "Experimentalphysik I",
                documentType: "Vorlesungsskript"
            )
        ]
        node("d_n3", parent: "b_dyn", text: "3. Actio = Reactio", side: .right, task: NodeTask(checked: true))
        node("d_reib", parent: "b_dyn", text: "Haft- & Gleitreibung", side: .right, task: NodeTask(checked: false))

        node("b_erg", parent: "root", children: ["e_arb", "e_pot", "e_imp"],
             text: "Erhaltungssätze", color: .green, side: .right)
        node("e_arb", parent: "b_erg", text: "Kinetische Energie $$E_{\\text{kin}} = \\frac{1}{2} m v^2$$", side: .right, task: NodeTask(checked: true))
        node("e_pot", parent: "b_erg", text: "Konservative Felder (F = −∇U)", side: .right, task: NodeTask(checked: false))
        node("e_imp", parent: "b_erg", text: "Elastischer & inelastischer Stoß", side: .right, task: NodeTask(checked: false))

        // Left side
        node("b_rot", parent: "root", children: ["r_mom", "r_traeg", "r_stein"],
             text: "Starre Körper", color: .amber, collapsed: true, side: .left,
             note: "Eingeklappt – kommt erst in Vorlesungswoche 9 dran.")
        node("r_mom", parent: "b_rot", text: "Drehmoment M = r × F", side: .left)
        node("r_traeg", parent: "b_rot", text: "Trägheitsmoment I", side: .left)
        node("r_stein", parent: "b_rot", text: "Satz von Steiner", side: .left)

        node("b_schw", parent: "root", children: ["s_harm", "s_ged", "s_res"],
             text: "Schwingungen", color: .orange, side: .left)
        node("s_harm", parent: "b_schw", text: "Harmonischer Oszillator", side: .left, task: NodeTask(checked: true))
        node("s_ged", parent: "b_schw", text: "Dämpfung (Kriech-, Aperiod., Schwingfall)", side: .left, task: NodeTask(checked: false))
        node("s_res", parent: "b_schw", text: "Erzwungene Schwingung & Resonanz", side: .left, task: NodeTask(checked: false))

        node("b_pruef", parent: "root", children: ["p_alt", "p_formel"],
             text: "Klausur-Check", color: .red, side: .left)
        node("p_alt", parent: "b_pruef", text: "Altklausuren 2023–2025 rechnen", side: .left, task: NodeTask(checked: false))
        node("p_formel", parent: "b_pruef", text: "Formelsammlung 1 Blatt DIN A4", side: .left, task: NodeTask(checked: true))

        var doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: "demo-mechanik-1",
            title: "Experimentalphysik I – Mechanik",
            createdAt: "2026-10-18T09:00:00.000Z",
            updatedAt: ts,
            revision: 4,
            rootId: "root",
            layout: .default,
            nodes: nodes,
            crossLinks: [
                CrossLink(id: "link_1", fromId: "d_n2", toId: "e_imp", label: "Impulserhaltung", color: .green),
                CrossLink(id: "link_2", fromId: "k_beschl", toId: "s_harm", label: "Projektion", color: .orange)
            ]
        )
        doc = recomputeAllSizes(doc)
        return LayoutEngine.computeLayout(doc)
    }

    private func buildAnalysisMap() -> MindmapDocument {
        let ts = "2026-12-27T20:15:00.000Z"
        var nodes: [String: MindmapNode] = [:]

        func node(
            _ id: String,
            parent: String?,
            children: [String] = [],
            text: String,
            color: NodeColorId? = nil,
            collapsed: Bool = false,
            side: NodeSide? = nil,
            task: NodeTask? = nil,
            note: String? = nil
        ) {
            nodes[id] = MindmapNode(
                id: id,
                parentId: parent,
                childIds: children,
                text: text,
                color: color,
                collapsed: collapsed,
                side: side,
                task: task,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: note,
                createdAt: ts,
                updatedAt: ts
            )
        }

        node("root", parent: nil, children: ["a_folgen", "a_reihen", "a_stet", "a_diff"],
             text: "Analysis I – Überblick", side: .center)

        node("a_folgen", parent: "root", children: ["f_konv", "f_cauchy", "f_bw"],
             text: "Folgen", color: .purple, side: .right)
        node("f_konv", parent: "a_folgen", text: "ε-N-Definition Konvergenz", side: .right, task: NodeTask(checked: true))
        node("f_cauchy", parent: "a_folgen", text: "Cauchy-Folgen & Vollständigkeit", side: .right, task: NodeTask(checked: true))
        node("f_bw", parent: "a_folgen", text: "Bolzano-Weierstraß", side: .right, task: NodeTask(checked: false))

        node("a_reihen", parent: "root", children: ["r_quot", "r_leib", "r_pot"],
             text: "Reihen", color: .blue, side: .right)
        node("r_quot", parent: "a_reihen", text: "Quotienten- & Wurzelkriterium", side: .right, task: NodeTask(checked: true))
        node("r_leib", parent: "a_reihen", text: "Leibniz-Kriterium", side: .right, task: NodeTask(checked: false))
        node("r_pot", parent: "a_reihen", text: "Potenzreihen & Konvergenzradius", side: .right, task: NodeTask(checked: false))

        node("a_stet", parent: "root", children: ["st_zw", "st_komp"],
             text: "Stetigkeit", color: .teal, side: .left)
        node("st_zw", parent: "a_stet", text: "Zwischenwertsatz", side: .left, task: NodeTask(checked: true))
        node("st_komp", parent: "a_stet", text: "Min/Max auf [a, b]", side: .left, task: NodeTask(checked: true))

        node("a_diff", parent: "root", children: ["df_mws", "df_taylor"],
             text: "Differentialrechnung", color: .green, side: .left)
        node("df_mws", parent: "a_diff", text: "Mittelwertsatz", side: .left, task: NodeTask(checked: false))
        node("df_taylor", parent: "a_diff", text: "Taylor-Entwicklung & Restglied", side: .left, task: NodeTask(checked: false))

        var doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: "demo-analysis-1",
            title: "Analysis I – Überblick",
            createdAt: "2026-11-02T10:00:00.000Z",
            updatedAt: ts,
            revision: 2,
            rootId: "root",
            layout: .default,
            nodes: nodes,
            crossLinks: [
                CrossLink(id: "link_a1", fromId: "r_pot", toId: "df_taylor", label: "Taylorreihe", color: .purple)
            ]
        )
        doc = recomputeAllSizes(doc)
        return LayoutEngine.computeLayout(doc)
    }

    private func buildUebungsblattMap() -> MindmapDocument {
        let ts = "2026-12-28T21:10:00.000Z"
        var nodes: [String: MindmapNode] = [:]

        func node(
            _ id: String,
            parent: String?,
            children: [String] = [],
            text: String,
            color: NodeColorId? = nil,
            collapsed: Bool = false,
            side: NodeSide? = nil,
            task: NodeTask? = nil,
            note: String? = nil
        ) {
            nodes[id] = MindmapNode(
                id: id,
                parentId: parent,
                childIds: children,
                text: text,
                color: color,
                collapsed: collapsed,
                side: side,
                task: task,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: note,
                createdAt: ts,
                updatedAt: ts
            )
        }

        node("root", parent: nil, children: ["u_a1", "u_a2", "u_org"],
             text: "Übungsblatt 4 – Planung", side: .center,
             note: "Abgabe Donnerstag 12:00 Uhr im Kasten vor Hörsaal 2")

        // 3/5 tasks done here so the progress pill renders "3/5" right out of the box!
        node("u_a1", parent: "root", children: ["u_1a", "u_1b", "u_1c", "u_1d", "u_1e"],
             text: "Aufgabe 1: Schiefe Ebene", color: .blue, side: .right)
        node("u_1a", parent: "u_a1", text: "Kräftediagramm zeichnen", side: .right, task: NodeTask(checked: true))
        node("u_1b", parent: "u_a1", text: "Bewegungsgleichung aufstellen", side: .right, task: NodeTask(checked: true))
        node("u_1c", parent: "u_a1", text: "Haftreibungsgrenze α_max", side: .right, task: NodeTask(checked: true))
        node("u_1d", parent: "u_a1", text: "Gleitzeit t(s) berechnen", side: .right, task: NodeTask(checked: false))
        node("u_1e", parent: "u_a1", text: "Einheitenprobe & Grenzfälle", side: .right, task: NodeTask(checked: false))

        node("u_a2", parent: "root", children: ["u_2a", "u_2b"],
             text: "Aufgabe 2: Raketengleichung", color: .copperFallback, side: .right)
        node("u_2a", parent: "u_a2", text: "Impulsbilanz dm·v_rel", side: .right, task: NodeTask(checked: true))
        node("u_2b", parent: "u_a2", text: "Ziolkowski-Formel integrieren", side: .right, task: NodeTask(checked: false))

        node("u_org", parent: "root", children: ["u_o1", "u_o2"],
             text: "Lerngruppe & Abgabe", color: .slate, side: .left)
        node("u_o1", parent: "u_org", text: "Mittwoch 16 Uhr Bib-Raum 3", side: .left, task: NodeTask(checked: true))
        node("u_o2", parent: "u_org", text: "Reinschrift scannen & abgeben", side: .left, task: NodeTask(checked: false))

        var doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: "demo-uebungsblatt-4",
            title: "Übungsblatt 4 – Planung",
            createdAt: "2026-12-26T14:00:00.000Z",
            updatedAt: ts,
            revision: 3,
            rootId: "root",
            layout: .default,
            nodes: nodes,
            crossLinks: [
                CrossLink(id: "link_u1", fromId: "u_1b", toId: "u_2a", label: "Newton II", color: .teal)
            ]
        )
        doc = recomputeAllSizes(doc)
        return LayoutEngine.computeLayout(doc)
    }

    private func recomputeAllSizes(_ doc: MindmapDocument) -> MindmapDocument {
        var updated = doc
        MindmapOperations.recalculateAllSizes(in: &updated)
        return updated
    }

    /// Showcase map with stacked, side-by-side, diagonal, and obstacle-routed cross-links for visual verification.
    public static func buildCrossLinksShowcaseMap() -> MindmapDocument {
        let ts = "2026-12-29T12:00:00.000Z"
        var nodes: [String: MindmapNode] = [:]

        func place(
            _ id: String,
            parent: String?,
            children: [String] = [],
            text: String,
            color: NodeColorId? = nil,
            side: NodeSide? = nil,
            x: Double,
            y: Double,
            w: Double = 160,
            h: Double = 44
        ) {
            nodes[id] = MindmapNode(
                id: id,
                parentId: parent,
                childIds: children,
                text: text,
                color: color,
                collapsed: false,
                side: side,
                task: nil,
                position: CanvasPoint(x: x, y: y),
                manualPosition: parent != nil ? true : nil,
                size: CanvasSize(width: w, height: h),
                attachments: [],
                paperlessLinks: [],
                note: nil,
                createdAt: ts,
                updatedAt: ts
            )
        }

        place("root", parent: nil, children: [
            "stack_top", "stack_bot", "side_left", "side_right",
            "diag_a", "diag_b", "obs_top", "obs_mid", "obs_bot"
        ], text: "Querverbindungen", side: .center, x: 0, y: 0, w: 240, h: 58)

        // 1. Directly stacked vertically (upper -> lower)
        place("stack_top", parent: "root", text: "Oben (Kraft)", color: .blue, side: .right, x: 300, y: -150)
        place("stack_bot", parent: "root", text: "Unten (Impuls)", side: .right, x: 300, y: -10)

        // 2. Side-by-side horizontally (left -> right)
        place("side_left", parent: "root", text: "Links (Ursache)", color: .teal, side: .left, x: -420, y: -140)
        place("side_right", parent: "root", text: "Rechts (Wirkung)", side: .left, x: -80, y: -140)

        // 3. Diagonal pair (bottom-left -> bottom-right)
        place("diag_a", parent: "root", text: "Schräg oben", color: .purple, side: .left, x: -330, y: 70)
        place("diag_b", parent: "root", text: "Schräg unten", side: .left, x: -80, y: 200)

        // 4. Stacked with obstacle between them (routes cleanly around)
        place("obs_top", parent: "root", text: "Start oben", color: .green, side: .right, x: 300, y: 80)
        place("obs_mid", parent: "root", text: "Dazwischen", side: .right, x: 300, y: 160)
        place("obs_bot", parent: "root", text: "Ziel unten", side: .right, x: 300, y: 240)

        var doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: "demo-querverbindungen",
            title: "Querverbindungen",
            createdAt: ts,
            updatedAt: ts,
            revision: 1,
            rootId: "root",
            layout: .default,
            nodes: nodes,
            crossLinks: [
                CrossLink(id: "link_stack", fromId: "stack_top", toId: "stack_bot", label: "direkt übereinander", color: .blue),
                CrossLink(id: "link_side", fromId: "side_left", toId: "side_right", label: "nebeneinander", color: .teal),
                CrossLink(id: "link_diag", fromId: "diag_a", toId: "diag_b", label: "schräg verbunden", color: .purple),
                CrossLink(id: "link_obs", fromId: "obs_top", toId: "obs_bot", label: "umgeht Knoten", color: .green)
            ]
        )
        MindmapOperations.recalculateAllSizes(in: &doc)
        return doc
    }
}

private extension NodeColorId {
    static var copperFallback: NodeColorId { .orange }
}
