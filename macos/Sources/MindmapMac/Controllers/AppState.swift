import AppKit
import Foundation
import MindmapCore

enum SaveStatus: Equatable {
    case saved(Date?)
    case saving
    case offlineSaved
    case conflict(ConflictDetails)
}

/// Class box for the toast closure: a class instance survives `userInfo` (NSDictionary) and `as?`
/// on Catalina's Swift 5.1 runtime, a bare closure in `Any` might not.
final class ToastAction {
    let run: () -> Void

    init(_ run: @escaping () -> Void) {
        self.run = run
    }
}

/// Central application state coordinating DemoStore, MindmapAPIClient, DraftCache and UndoHistory.
/// Strictly main-thread callbacks via `DispatchQueue.main` (no Swift Concurrency).
final class AppState {
    static let didChangeNotification = Notification.Name("MindmapAppStateDidChange")
    static let appearanceDidChangeNotification = Notification.Name("MindmapAppearanceDidChange")
    static let toastNotification = Notification.Name("MindmapToastNotification")
    static let conflictDetectedNotification = Notification.Name("MindmapConflictDetectedNotification")

    private enum Keys {
        static let serverURL = "de.cvl.mindmap-mac.serverURL"
        static let demoMode = "de.cvl.mindmap-mac.demoMode"
        static let appearance = "de.cvl.mindmap-mac.appearanceMode"
        static let sidebarVisible = "de.cvl.mindmap-mac.sidebarVisible"
    }

    private let demoStore = DemoStore()
    private let draftCache = DraftCache()

    private(set) var serverURLString: String
    private(set) var isDemoMode: Bool
    private(set) var appearanceMode: AppearanceMode
    var isSidebarVisible: Bool {
        didSet {
            UserDefaults.standard.set(isSidebarVisible, forKey: Keys.sidebarVisible)
        }
    }

    private var apiClient: MindmapAPIClient?

    private(set) var mapSummaries: [MapSummary] = []
    private(set) var trashItems: [TrashItem] = []
    private(set) var currentDocument: MindmapDocument
    private(set) var history: UndoHistory<MindmapDocument>
    private(set) var selectedNodeId: String?
    private(set) var saveStatus: SaveStatus = .saved(Date())
    private(set) var lastErrorMessage: String?

    private var autosaveWorkItem: DispatchWorkItem?
    private var savingIndicatorWorkItem: DispatchWorkItem?
    private var expectedRevision: Int = 1

    init() {
        let defaults = UserDefaults.standard
        self.serverURLString = defaults.string(forKey: Keys.serverURL) ?? MindmapAPIClient.defaultBaseURLString
        if defaults.object(forKey: Keys.demoMode) != nil {
            self.isDemoMode = defaults.bool(forKey: Keys.demoMode)
        } else {
            // Start in Demo mode by default until the user configures/connects their server,
            // so the app is immediately usable offline or on first launch.
            self.isDemoMode = true
        }
        if let rawApp = defaults.string(forKey: Keys.appearance),
           let mode = AppearanceMode(rawValue: rawApp) {
            self.appearanceMode = mode
        } else {
            self.appearanceMode = .system
        }
        if defaults.object(forKey: Keys.sidebarVisible) != nil {
            self.isSidebarVisible = defaults.bool(forKey: Keys.sidebarVisible)
        } else {
            self.isSidebarVisible = true
        }

        // Local copy: a closure must not capture `self` before all properties are initialized.
        let store = demoStore
        let firstDoc = store.listMaps().first.flatMap { store.getMap(id: $0.id) }
            ?? MindmapOperations.createMindmap(title: "Neue Mindmap")
        self.currentDocument = firstDoc
        self.history = UndoHistory(initial: firstDoc, capacity: 200)
        self.selectedNodeId = firstDoc.rootId
        self.expectedRevision = firstDoc.revision

        rebuildAPIClient()
        loadInitialData()
    }

    var modeDisplayLabel: String {
        if isDemoMode {
            return "Demo-Modus"
        }
        if let host = URL(string: serverURLString)?.host, !host.isEmpty {
            return host
        }
        return serverURLString
    }

    func activateDemoModeForScreenshots() {
        isDemoMode = true
        mapSummaries = demoStore.listMaps()
        trashItems = demoStore.listTrash()
        if let mechanik = demoStore.getMap(id: "demo-mechanik-1") {
            setCurrentDocument(mechanik, resetHistory: true)
            selectedNodeId = "b_dyn"
        }
        saveStatus = .saved(Date())
        notifyChange()
    }

    // MARK: - Settings & Connection

    func setAppearanceMode(_ mode: AppearanceMode) {
        guard mode != appearanceMode else { return }
        appearanceMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Keys.appearance)
        NotificationCenter.default.post(name: Self.appearanceDidChangeNotification, object: self)
        notifyChange()
    }

    func updateConnectionSettings(serverURL: String, demoMode: Bool) {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        serverURLString = trimmed.isEmpty ? MindmapAPIClient.defaultBaseURLString : trimmed
        isDemoMode = demoMode
        UserDefaults.standard.set(serverURLString, forKey: Keys.serverURL)
        UserDefaults.standard.set(isDemoMode, forKey: Keys.demoMode)
        rebuildAPIClient()
        loadInitialData()
    }

    func testConnection(urlString: String, completion: @escaping (Result<HealthResponse, MindmapAPIError>) -> Void) {
        guard let client = MindmapAPIClient(baseURLString: urlString) else {
            completion(.failure(.invalidURL(urlString)))
            return
        }
        client.checkHealth { result in
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    private func rebuildAPIClient() {
        apiClient = MindmapAPIClient(baseURLString: serverURLString)
    }

    // MARK: - Loading & Sync

    func loadInitialData() {
        if isDemoMode {
            mapSummaries = demoStore.listMaps()
            trashItems = demoStore.listTrash()
            if let existing = demoStore.getMap(id: currentDocument.id) {
                setCurrentDocument(existing, resetHistory: true)
            } else if let first = mapSummaries.first, let doc = demoStore.getMap(id: first.id) {
                setCurrentDocument(doc, resetHistory: true)
            }
            saveStatus = .saved(Date())
            notifyChange()
            return
        }

        guard let client = apiClient else {
            lastErrorMessage = "Ungültige Server-Adresse."
            saveStatus = .offlineSaved
            notifyChange()
            return
        }

        // Attempt to flush any locally cached offline drafts first.
        syncPendingDrafts(client: client)

        client.listMaps { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let maps):
                    self.mapSummaries = maps
                    self.lastErrorMessage = nil
                    if let first = maps.first {
                        self.openMap(id: first.id)
                    } else {
                        self.createNewMap(title: "Meine erste Mindmap")
                    }
                case .failure(let err):
                    self.lastErrorMessage = err.localizedDescriptionGerman
                    self.saveStatus = .offlineSaved
                    self.postToast(message: err.localizedDescriptionGerman, actionTitle: nil, action: nil)
                    self.notifyChange()
                }
            }
        }

        refreshTrash()
    }

    func refreshTrash() {
        if isDemoMode {
            trashItems = demoStore.listTrash()
            notifyChange()
            return
        }
        apiClient?.listTrash { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if case .success(let items) = result {
                    self.trashItems = items
                    self.notifyChange()
                }
            }
        }
    }

    private func syncPendingDrafts(client: MindmapAPIClient) {
        let drafts = draftCache.allDrafts()
        for draft in drafts {
            if draft.isNewMap {
                client.createMap(title: draft.map.title, id: draft.map.id, map: draft.map) { [weak self] result in
                    DispatchQueue.main.async {
                        if case .success = result {
                            self?.draftCache.removeDraft(for: draft.map.id)
                        }
                    }
                }
            } else {
                client.saveMap(draft.map, expectedRevision: draft.expectedRevision) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        switch result {
                        case .success(let saved):
                            self.draftCache.removeDraft(for: draft.map.id)
                            if saved.id == self.currentDocument.id {
                                self.expectedRevision = saved.revision
                                self.currentDocument.revision = saved.revision
                                self.history.replaceCurrent(self.currentDocument)
                                self.saveStatus = .saved(Date())
                                self.notifyChange()
                            }
                        case .failure(.conflict(let details)):
                            if draft.map.id == self.currentDocument.id {
                                self.saveStatus = .conflict(details)
                                self.notifyConflict(details)
                                self.notifyChange()
                            }
                        case .failure:
                            break
                        }
                    }
                }
            }
        }
    }

    // MARK: - Map Lifecycle

    func openMap(id: String) {
        if isDemoMode {
            guard let doc = demoStore.getMap(id: id) else { return }
            setCurrentDocument(doc, resetHistory: true)
            saveStatus = .saved(Date())
            notifyChange()
            return
        }

        if let draft = draftCache.loadDraft(for: id) {
            setCurrentDocument(draft.map, resetHistory: true)
            expectedRevision = draft.expectedRevision
            saveStatus = .offlineSaved
            notifyChange()
        }

        apiClient?.getMap(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let serverDoc):
                    if let draft = self.draftCache.loadDraft(for: id) {
                        if serverDoc.revision != draft.expectedRevision {
                            let details = ConflictDetails(
                                serverMap: serverDoc,
                                serverRevision: serverDoc.revision,
                                expectedRevision: draft.expectedRevision
                            )
                            self.saveStatus = .conflict(details)
                            self.notifyConflict(details)
                            self.notifyChange()
                        } else {
                            self.scheduleAutosave(immediate: true)
                        }
                    } else {
                        self.setCurrentDocument(serverDoc, resetHistory: true)
                        self.saveStatus = .saved(Date())
                        self.notifyChange()
                    }
                case .failure(let err):
                    self.lastErrorMessage = err.localizedDescriptionGerman
                    self.saveStatus = .offlineSaved
                    self.notifyChange()
                }
            }
        }
    }

    func createNewMap(title: String = "Neue Mindmap", completion: ((MindmapDocument) -> Void)? = nil) {
        if isDemoMode {
            let doc = demoStore.createMap(title: title)
            mapSummaries = demoStore.listMaps()
            setCurrentDocument(doc, resetHistory: true)
            saveStatus = .saved(Date())
            notifyChange()
            completion?(doc)
            return
        }

        let localDoc = MindmapOperations.createMindmap(title: title)
        setCurrentDocument(localDoc, resetHistory: true)
        notifyChange()

        apiClient?.createMap(title: localDoc.title, id: localDoc.id, map: localDoc) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let created):
                    self.setCurrentDocument(created, resetHistory: true)
                    self.draftCache.removeDraft(for: created.id)
                    self.saveStatus = .saved(Date())
                    self.refreshMapListOnly()
                    self.notifyChange()
                    completion?(created)
                case .failure(let err):
                    try? self.draftCache.saveDraft(PendingDraft(map: localDoc, expectedRevision: 1, isNewMap: true))
                    self.saveStatus = .offlineSaved
                    self.lastErrorMessage = err.localizedDescriptionGerman
                    self.postToast(message: "Offline erstellt – wird später synchronisiert.", actionTitle: nil, action: nil)
                    self.notifyChange()
                    completion?(localDoc)
                }
            }
        }
    }

    func createQuickNote(completion: ((String) -> Void)? = nil) {
        let quickTitle = "Schnellnotizen"
        if let existing = mapSummaries.first(where: { $0.title == quickTitle }) {
            if currentDocument.id == existing.id {
                if let added = addChild(to: currentDocument.rootId, text: "Neue Notiz") {
                    completion?(added)
                }
                return
            }
            openMap(id: existing.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self = self else { return }
                if let added = self.addChild(to: self.currentDocument.rootId, text: "Neue Notiz") {
                    completion?(added)
                }
            }
        } else {
            createNewMap(title: quickTitle) { [weak self] doc in
                guard let self = self else { return }
                if let added = self.addChild(to: doc.rootId, text: "Neue Notiz") {
                    completion?(added)
                }
            }
        }
    }

    func moveMapToTrash(id: String) {
        if isDemoMode {
            guard let trashed = demoStore.deleteMap(id: id) else { return }
            mapSummaries = demoStore.listMaps()
            trashItems = demoStore.listTrash()
            if currentDocument.id == id {
                if let next = mapSummaries.first, let doc = demoStore.getMap(id: next.id) {
                    setCurrentDocument(doc, resetHistory: true)
                } else {
                    let fresh = demoStore.createMap(title: "Neue Mindmap")
                    mapSummaries = demoStore.listMaps()
                    setCurrentDocument(fresh, resetHistory: true)
                }
            }
            postToast(message: "In den Papierkorb gelegt", actionTitle: "Rückgängig") { [weak self] in
                self?.restoreTrashItem(id: trashed.id)
            }
            notifyChange()
            return
        }

        apiClient?.deleteMap(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let trashed):
                    self.draftCache.removeDraft(for: id)
                    self.refreshMapListOnly()
                    self.refreshTrash()
                    if self.currentDocument.id == id {
                        self.loadInitialData()
                    }
                    self.postToast(message: "In den Papierkorb gelegt", actionTitle: "Rückgängig") { [weak self] in
                        self?.restoreTrashItem(id: trashed.id)
                    }
                case .failure(let err):
                    self.postToast(message: err.localizedDescriptionGerman, actionTitle: nil, action: nil)
                }
            }
        }
    }

    func restoreTrashItem(id: String) {
        if isDemoMode {
            guard let restored = demoStore.restoreTrash(id: id) else { return }
            mapSummaries = demoStore.listMaps()
            trashItems = demoStore.listTrash()
            setCurrentDocument(restored.map, resetHistory: true)
            postToast(message: "Mindmap wiederhergestellt", actionTitle: nil, action: nil)
            notifyChange()
            return
        }

        apiClient?.restoreTrash(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let restored):
                    self.setCurrentDocument(restored.map, resetHistory: true)
                    self.refreshMapListOnly()
                    self.refreshTrash()
                    self.postToast(message: "Mindmap wiederhergestellt", actionTitle: nil, action: nil)
                    self.notifyChange()
                case .failure(let err):
                    self.postToast(message: err.localizedDescriptionGerman, actionTitle: nil, action: nil)
                }
            }
        }
    }

    func deleteTrashPermanently(id: String) {
        if isDemoMode {
            _ = demoStore.deleteTrashPermanently(id: id)
            trashItems = demoStore.listTrash()
            notifyChange()
            return
        }
        apiClient?.deleteTrash(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    self.refreshTrash()
                case .failure(let err):
                    self.postToast(message: err.localizedDescriptionGerman, actionTitle: nil, action: nil)
                }
            }
        }
    }

    private func refreshMapListOnly() {
        apiClient?.listMaps { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if case .success(let maps) = result {
                    self.mapSummaries = maps
                    self.notifyChange()
                }
            }
        }
    }

    // MARK: - Editing & Undo/Redo

    func selectNode(_ nodeId: String?) {
        selectedNodeId = nodeId
        notifyChange()
    }

    private func setCurrentDocument(_ doc: MindmapDocument, resetHistory: Bool) {
        currentDocument = doc
        expectedRevision = doc.revision
        if resetHistory {
            history.reset(to: doc)
            selectedNodeId = doc.rootId
        }
    }

    func applyDocumentEdit(_ next: MindmapDocument, select newSelection: String? = nil) {
        guard next != currentDocument else { return }
        history.push(next)
        currentDocument = next
        if let sel = newSelection {
            selectedNodeId = sel
        } else if let sel = selectedNodeId, next.nodes[sel] == nil {
            selectedNodeId = next.rootId
        }
        scheduleAutosave(immediate: false)
        notifyChange()
    }

    @discardableResult
    func addChild(to parentId: String, text: String = "Neuer Knoten") -> String? {
        guard let result = MindmapOperations.addChild(in: currentDocument, parentId: parentId, text: text) else {
            return nil
        }
        applyDocumentEdit(result.document, select: result.newNodeId)
        return result.newNodeId
    }

    @discardableResult
    func addSibling(of nodeId: String, before: Bool = false, text: String = "Neuer Knoten") -> String? {
        guard let result = MindmapOperations.addSibling(in: currentDocument, siblingId: nodeId, before: before, text: text) else {
            return nil
        }
        applyDocumentEdit(result.document, select: result.newNodeId)
        return result.newNodeId
    }

    func renameNode(_ nodeId: String, text: String) {
        let next = MindmapOperations.renameNode(in: currentDocument, nodeId: nodeId, text: text)
        applyDocumentEdit(next)
    }

    func renameCurrentMap(title: String) {
        let next = MindmapOperations.renameMap(in: currentDocument, title: title)
        applyDocumentEdit(next)
    }

    func deleteNode(_ nodeId: String) {
        let result = MindmapOperations.deleteNode(in: currentDocument, nodeId: nodeId)
        guard result.deletedCount > 0 else { return }
        applyDocumentEdit(result.document, select: result.nextSelectionId)
        if result.deletedCount > 1 {
            let childrenCount = result.deletedCount - 1
            let plural = childrenCount == 1 ? "Unterknoten" : "Unterknoten"
            postToast(message: "Knoten und \(childrenCount) \(plural) gelöscht", actionTitle: "Rückgängig") { [weak self] in
                self?.undo()
            }
        }
    }

    func moveNode(_ nodeId: String, toParentId newParentId: String) -> Bool {
        guard let next = MindmapOperations.moveNode(in: currentDocument, nodeId: nodeId, toParentId: newParentId) else {
            return false
        }
        applyDocumentEdit(next, select: nodeId)
        return true
    }

    func toggleCollapse(_ nodeId: String) {
        let next = MindmapOperations.toggleCollapse(in: currentDocument, nodeId: nodeId)
        applyDocumentEdit(next)
    }

    func setCollapsed(_ nodeId: String, collapsed: Bool) {
        let next = MindmapOperations.setCollapsed(in: currentDocument, nodeId: nodeId, collapsed: collapsed)
        applyDocumentEdit(next)
    }

    func setNodeColor(_ nodeId: String, color: NodeColorId?) {
        let next = MindmapOperations.setNodeColor(in: currentDocument, nodeId: nodeId, color: color)
        applyDocumentEdit(next)
    }

    func setNodeNote(_ nodeId: String, note: String?) {
        let next = MindmapOperations.setNodeNote(in: currentDocument, nodeId: nodeId, note: note)
        applyDocumentEdit(next)
    }

    func toggleNodeTask(_ nodeId: String) {
        let next = MindmapOperations.toggleNodeTask(in: currentDocument, nodeId: nodeId)
        applyDocumentEdit(next)
    }

    func toggleTaskChecked(_ nodeId: String) {
        let next = MindmapOperations.toggleTaskChecked(in: currentDocument, nodeId: nodeId)
        applyDocumentEdit(next)
    }

    func addCrossLink(from fromId: String, to toId: String, label: String = "") {
        guard let res = MindmapOperations.addCrossLink(in: currentDocument, fromId: fromId, toId: toId, label: label) else {
            return
        }
        applyDocumentEdit(res.document)
    }

    func updateCrossLink(id linkId: String, label: String, color: NodeColorId? = nil) {
        let next = MindmapOperations.updateCrossLink(in: currentDocument, linkId: linkId, label: label, color: color)
        applyDocumentEdit(next)
    }

    func removeCrossLink(id linkId: String) {
        let next = MindmapOperations.removeCrossLink(in: currentDocument, linkId: linkId)
        applyDocumentEdit(next)
    }

    func undo() {
        guard let previous = history.undo() else { return }
        currentDocument = previous
        if let sel = selectedNodeId, previous.nodes[sel] == nil {
            selectedNodeId = previous.rootId
        }
        scheduleAutosave(immediate: false)
        notifyChange()
    }

    func redo() {
        guard let next = history.redo() else { return }
        currentDocument = next
        if let sel = selectedNodeId, next.nodes[sel] == nil {
            selectedNodeId = next.rootId
        }
        scheduleAutosave(immediate: false)
        notifyChange()
    }

    // MARK: - Autosave & Conflict Resolution

    private func scheduleAutosave(immediate: Bool) {
        autosaveWorkItem?.cancel()
        savingIndicatorWorkItem?.cancel()

        let docSnapshot = currentDocument
        if isDemoMode {
            let saved = demoStore.saveMap(docSnapshot)
            expectedRevision = saved.revision
            currentDocument.revision = saved.revision
            history.replaceCurrent(currentDocument)
            mapSummaries = demoStore.listMaps()
            saveStatus = .saved(Date())
            return
        }

        // Always persist local draft immediately so nothing can be lost on crash/disconnect.
        try? draftCache.saveDraft(PendingDraft(map: docSnapshot, expectedRevision: expectedRevision))

        let work = DispatchWorkItem { [weak self] in
            self?.performServerSave()
        }
        autosaveWorkItem = work
        let delay: TimeInterval = immediate ? 0.0 : 0.65
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func performServerSave() {
        guard !isDemoMode, let client = apiClient else { return }
        let docToSave = currentDocument
        let rev = expectedRevision

        // Delay "Speichert…" indicator by 400ms (DESIGN.md §8.1) to prevent flicker on fast LAN saves.
        let indicator = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if case .conflict = self.saveStatus { return }
            self.saveStatus = .saving
            self.notifyChange()
        }
        savingIndicatorWorkItem = indicator
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: indicator)

        client.saveMap(docToSave, expectedRevision: rev) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.savingIndicatorWorkItem?.cancel()
                switch result {
                case .success(let saved):
                    self.draftCache.removeDraft(for: saved.id)
                    self.expectedRevision = saved.revision
                    if self.currentDocument.id == saved.id {
                        self.currentDocument.revision = saved.revision
                        self.history.replaceCurrent(self.currentDocument)
                    }
                    self.saveStatus = .saved(Date())
                    self.refreshMapListOnly()
                    self.notifyChange()

                case .failure(.conflict(let details)):
                    self.saveStatus = .conflict(details)
                    self.notifyConflict(details)
                    self.notifyChange()

                case .failure(let err):
                    self.lastErrorMessage = err.localizedDescriptionGerman
                    self.saveStatus = .offlineSaved
                    self.notifyChange()
                }
            }
        }
    }

    enum ConflictResolution {
        case keepBoth
        case keepMine
        case useServer
    }

    func resolveConflict(_ resolution: ConflictResolution, details: ConflictDetails) {
        switch resolution {
        case .keepBoth:
            // Save server version as a copy ("Titel (andere Fassung, 29.12.)"), then overwrite primary with local.
            let dateTag = MindmapIdentifiers.formatGermanShortDate()
            var copy = details.serverMap
            copy.id = MindmapIdentifiers.generateId(prefix: "map")
            copy.title = "\(details.serverMap.title) (andere Fassung, \(dateTag))"
            copy.revision = 1
            if isDemoMode {
                _ = demoStore.saveMap(copy)
                mapSummaries = demoStore.listMaps()
                saveStatus = .saved(Date())
                notifyChange()
                return
            }
            apiClient?.createMap(title: copy.title, id: copy.id, map: copy) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.expectedRevision = details.serverRevision
                    self.saveStatus = .saving
                    self.scheduleAutosave(immediate: true)
                }
            }

        case .keepMine:
            expectedRevision = details.serverRevision
            saveStatus = .saving
            scheduleAutosave(immediate: true)
            notifyChange()

        case .useServer:
            draftCache.removeDraft(for: currentDocument.id)
            setCurrentDocument(details.serverMap, resetHistory: true)
            saveStatus = .saved(Date())
            notifyChange()
        }
    }

    // MARK: - Notifications

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private func notifyConflict(_ details: ConflictDetails) {
        NotificationCenter.default.post(
            name: Self.conflictDetectedNotification,
            object: self,
            userInfo: ["details": details]
        )
    }

    func postToast(message: String, actionTitle: String?, action: (() -> Void)?) {
        var info: [String: Any] = ["message": message]
        if let title = actionTitle { info["actionTitle"] = title }
        if let action = action { info["action"] = ToastAction(action) }
        NotificationCenter.default.post(name: Self.toastNotification, object: self, userInfo: info)
    }
}
