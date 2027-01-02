import AppKit
import Foundation
import MindmapCore

enum SaveStatus: Equatable {
    /// Demo maps live in memory only.
    case demo
    case server(MapSaveStatus, savedAt: Date?, error: MindmapAPIError?)
}

/// What stands in the place of the map while none is open. Nothing can be edited then.
enum MapPlaceholder: Equatable {
    case loading
    case problem(String)
    /// The map was deleted elsewhere. Only the user decides what to open next.
    case gone
}

/// Class box for the toast closure: a class instance survives `userInfo` (NSDictionary) and `as?`
/// on Catalina's Swift 5.1 runtime, a bare closure in `Any` might not.
final class ToastAction {
    let run: () -> Void
    /// False once the action would no longer do what the toast says.
    let isValid: () -> Bool

    init(_ run: @escaping () -> Void, isValid: @escaping () -> Bool = { true }) {
        self.run = run
        self.isValid = isValid
    }
}

/// Central application state coordinating DemoStore, ServerSession and UndoHistory.
/// Strictly main-thread callbacks via `DispatchQueue.main` (no Swift Concurrency).
final class AppState {
    static let didChangeNotification = Notification.Name("MindmapAppStateDidChange")
    static let appearanceDidChangeNotification = Notification.Name("MindmapAppearanceDidChange")
    static let toastNotification = Notification.Name("MindmapToastNotification")
    static let saveStatusNotification = Notification.Name("MindmapSaveStatusNotification")

    private enum Keys {
        static let serverURL = "de.cvl.mindmap-mac.serverURL"
        static let demoMode = "de.cvl.mindmap-mac.demoMode"
        static let appearance = "de.cvl.mindmap-mac.appearanceMode"
        static let sidebarVisible = "de.cvl.mindmap-mac.sidebarVisible"
        static let lastMaps = "de.cvl.mindmap-mac.lastMaps"
        static let openedMaps = "de.cvl.mindmap-mac.openedMaps"
    }

    /// The example maps take a moment to build, and with a server nobody needs them.
    private var loadedDemoStore: DemoStore?
    private var demoStore: DemoStore {
        if let store = loadedDemoStore { return store }
        let store = DemoStore()
        loadedDemoStore = store
        return store
    }

    /// Of the current session, see `startSession`.
    private(set) lazy var images = makeImages()
    /// Node IDs currently uploading an image, for "Lädt hoch…" in the inspector (runde-6 kleine Punkte).
    private(set) var uploadingNodeCounts: [String: Int] = [:]
    /// Every upload holds its image twice while it runs.
    private lazy var uploads = makeUploads()
    /// Images without connection, reported together once nothing is on its way any more.
    private var unsentImages = 0
    /// Counts how often waiting uploads were given up, also by changing the server. Whoever still reads images for them
    /// can stop, see `attachImages`.
    private(set) var uploadRound = 0
    /// Of all images that wait for their upload or are on their way.
    private var uploadBytes = 0
    /// Called once when there is room for another image.
    private var onUploadRoom: [() -> Void] = []
    /// Paperless web address from the server; nil until known so we never open a wrong host (A-2).
    private(set) var paperlessBaseURLString: String?
    private var hasReportedDamagedDraft = false

    private(set) var serverURLString: String
    private(set) var isDemoMode: Bool
    private(set) var appearanceMode: AppearanceMode
    var isSidebarVisible: Bool {
        didSet {
            UserDefaults.standard.set(isSidebarVisible, forKey: Keys.sidebarVisible)
        }
    }

    /// Nil in demo mode and while the address is not valid.
    private var session: ServerSession?
    private var apiClient: MindmapAPIClient? { session?.client }

    /// What the sidebar shows, including maps that are only on this Mac so far.
    private(set) var mapSummaries: [MapSummary] = []
    /// The last answer of the server, or the copy of an earlier one.
    private var serverMaps: [MapSummary] = []
    /// Why the lists could not be loaded. An error must never look like an empty list.
    private(set) var listProblem: MindmapAPIError?
    private(set) var trashProblem: MindmapAPIError?
    /// False until there is a list at all, from the server or from an earlier session.
    private(set) var hasMapList = false
    private(set) var trashItems: [TrashItem] = []
    private(set) var currentDocument: MindmapDocument {
        didSet { knownManualPositions = nil }
    }
    private var knownManualPositions: Bool?
    private(set) var history: DocumentUndoHistory
    private(set) var selectedNodeId: String?
    private(set) var selectedLinkId: String?
    /// Last non-nil selection so pressing a key without selection restores it (DESIGN.md §6.4).
    private(set) var lastSelectedNodeId: String?
    /// Newly created empty node whose first text merges into its creation undo step (S5-08).
    private(set) var freshlyCreatedNodeId: String?
    private(set) var saveStatus: SaveStatus = .demo
    /// Nil while a map is open.
    private(set) var placeholder: MapPlaceholder?
    var isMapOpen: Bool { placeholder == nil }
    /// Chosen, but not there yet.
    private(set) var openingMapId: String?
    /// The next attempt opens this one.
    private var failedMapId: String?

    /// Late answers must not open or list anything any more: only the last request counts.
    private var openRequest = 0
    private var listRequest = 0
    private var savedAt: Date?
    private var lastCheck = Date.distantPast
    private var isCheckPlanned = false
    /// Somebody who asked for the planned check also wants to send what is waiting.
    private var isPlannedCheckResending = false
    private var hasReportedCertificate = false

    /// True while text is being typed or a dialog works on the open map: then it must not be replaced.
    var isBusyWithMap: (() -> Bool)?
    var openSettings: (() -> Void)?
    /// Counts what happens to the document on screen.
    private(set) var changeCount = 0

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

        // `loadInitialData` opens the first map.
        self.placeholder = .loading
        self.currentDocument = Self.noDocument
        self.history = DocumentUndoHistory(initial: Self.noDocument, capacity: 200)

        startSession()
        loadInitialData()
    }

    /// Isolated benchmark initializer that exercises real MapSaver + DraftCache without touching UserDefaults or network.
    init(benchmarkDocument: MindmapDocument, session: ServerSession) {
        self.serverURLString = session.address
        self.isDemoMode = false
        self.appearanceMode = .light
        self.isSidebarVisible = true
        self.session = session
        self.placeholder = nil
        self.currentDocument = benchmarkDocument
        self.history = DocumentUndoHistory(initial: benchmarkDocument, capacity: 200)
        self.selectedNodeId = benchmarkDocument.rootId
        self.lastSelectedNodeId = benchmarkDocument.rootId
        self.hasMapList = true
        let summary = MapSummary(benchmarkDocument)
        self.serverMaps = [summary]
        self.mapSummaries = [summary]
        session.saver.track(benchmarkDocument)
        session.saver.onChange = { [weak self] state, saved in
            self?.handleSaveState(state, saved: saved)
        }
        self.saveStatus = currentSaveStatus()
    }

    func teardownForBenchmark() {
        session?.saver.close()
    }

    /// Stands for "no map" (see `placeholder`), so that views always have a document to show.
    private static let noDocument = MindmapOperations.createMindmap(id: "", title: "")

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
        startSession()
        mapSummaries = demoStore.listMaps()
        trashItems = demoStore.listTrash()
        if let mechanik = demoStore.getMap(id: "demo-mechanik-1") {
            setCurrentDocument(mechanik, resetHistory: true)
            selectedNodeId = "b_dyn"
            selectedLinkId = nil
        }
        notifyChange()
    }

    func activateCrossLinksShowcaseForScreenshots() {
        isDemoMode = true
        let showcase = DemoStore.buildCrossLinksShowcaseMap()
        setCurrentDocument(showcase, resetHistory: true)
        selectedNodeId = nil
        selectedLinkId = "link_stack"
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
        let address = trimmed.isEmpty ? MindmapAPIClient.defaultBaseURLString : trimmed
        guard address != serverURLString || demoMode != isDemoMode else {
            hasReportedCertificate = false
            checkServer()
            return
        }
        sendOpenChanges()
        reportWaiting(of: session)
        serverURLString = address
        isDemoMode = demoMode
        UserDefaults.standard.set(serverURLString, forKey: Keys.serverURL)
        UserDefaults.standard.set(isDemoMode, forKey: Keys.demoMode)
        startSession()
        loadInitialData()
    }

    /// Changes only ever go to the server they were made for. Says so if some have to stay behind.
    private func reportWaiting(of session: ServerSession?) {
        guard let session = session else { return }
        session.saver.flushAll { [weak self] _ in
            let count = session.saver.waiting().count
            guard count > 0, let host = URL(string: session.address)?.host else { return }
            let what = count == 1 ? "Eine Mindmap wartet" : "\(count) Mindmaps warten"
            self?.postToast(
                message: "\(what) noch auf \(host). Die Änderungen bleiben auf diesem Mac, bis du zurückwechselst.",
                actionTitle: nil,
                action: nil
            )
        }
    }

    func testConnection(urlString: String, completion: @escaping (Result<HealthCheckResult, MindmapAPIError>) -> Void) {
        guard let client = MindmapAPIClient(baseURLString: urlString) else {
            completion(.failure(.invalidURL(urlString)))
            return
        }
        client.checkHealthWithRedirect { result in
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    /// The previous session sends once more and then only keeps its changes on this Mac.
    private func startSession() {
        session?.saver.close()
        session = isDemoMode ? nil : ServerSession(address: serverURLString)
        images.onChange = nil
        images = makeImages()
        // The new server does not wait for the old one. What is on its way there goes on, the rest ends as soon as the
        // change is complete. Counted right now: what fails there later says nothing about images for the new server.
        let oldUploads = uploads
        oldUploads.onGiveUp = nil
        uploadRound += 1
        uploads = makeUploads()
        DispatchQueue.main.async { oldUploads.giveUpWaiting() }
        serverMaps = []
        trashItems = []
        hasMapList = false
        listProblem = nil
        trashProblem = nil
        hasReportedCertificate = false
        hasReportedDamagedDraft = false
        paperlessBaseURLString = isDemoMode ? "https://paperless.pi" : nil
        openRequest += 1
        listRequest += 1
        openingMapId = nil
        session?.saver.onChange = { [weak self] state, saved in
            self?.handleSaveState(state, saved: saved)
        }
        session?.drafts?.onDamagedDraft = { [weak self] _ in
            guard let self = self, !self.hasReportedDamagedDraft else { return }
            self.hasReportedDamagedDraft = true
            self.postToast(
                message: "Eine beschädigte Entwurfsdatei wurde gesichert und beiseitegelegt.",
                actionTitle: nil,
                action: nil
            )
        }
    }

    /// Loads the Paperless base URL in the background without delaying startup (A-2).
    func refreshPaperlessAddress(completion: ((String?) -> Void)? = nil) {
        if isDemoMode {
            paperlessBaseURLString = "https://paperless.pi"
            completion?(paperlessBaseURLString)
            return
        }
        guard let session = session else {
            completion?(nil)
            return
        }
        session.client.fetchPaperlessStatus { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.session === session else {
                    completion?(nil)
                    return
                }
                if case .success(let resp) = result {
                    self.setPaperlessBaseURL(resp.baseUrl)
                }
                completion?(self.paperlessBaseURLString)
            }
        }
    }

    private func setPaperlessBaseURL(_ raw: String?) {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return
        }
        var cleaned = raw
        while cleaned.hasSuffix("/") { cleaned.removeLast() }
        paperlessBaseURLString = cleaned
    }

    // MARK: - Loading & Sync

    func loadInitialData() {
        if isDemoMode {
            mapSummaries = demoStore.listMaps()
            trashItems = demoStore.listTrash()
            hasMapList = true
            if let existing = demoStore.getMap(id: currentDocument.id) {
                setCurrentDocument(existing, resetHistory: true)
            } else if let first = mapSummaries.first, let doc = demoStore.getMap(id: first.id) {
                setCurrentDocument(doc, resetHistory: true)
            }
            notifyChange()
            return
        }

        closeMap(showing: .loading)
        mapSummaries = []
        guard let session = session else {
            placeholder = .problem(MindmapAPIError.invalidURL(serverURLString).userText(""))
            notifyChange()
            return
        }

        if let known = session.cache.loadList() {
            serverMaps = known
            hasMapList = true
        }
        session.saver.resume()
        updateMapList()
        if let id = startMapId, session.saver.unsent(mapId: id) != nil || session.cache.mapIds.contains(id) {
            openMap(id: id)
        }
        notifyChange()
        loadLists()
        refreshPaperlessAddress()
    }

    /// The map that was open last, if it still exists, otherwise the newest one.
    private var startMapId: String? {
        let last = session.flatMap { (UserDefaults.standard.dictionary(forKey: Keys.lastMaps) as? [String: String])?[$0.key] }
        return mapSummaries.first { $0.id == failedMapId ?? last }?.id ?? mapSummaries.first?.id
    }

    private var openedMapsStoreKey: String {
        session?.key ?? "demo"
    }

    private var knownOpenedMaps: (key: String, ids: [String])?

    var openedMapIds: [String] {
        let key = openedMapsStoreKey
        if let known = knownOpenedMaps, known.key == key { return known.ids }
        let ids = (UserDefaults.standard.dictionary(forKey: Keys.openedMaps) as? [String: [String]])?[key] ?? []
        knownOpenedMaps = (key, ids)
        return ids
    }

    private func rememberOpenMap() {
        let mapId = currentDocument.id
        guard !mapId.isEmpty else { return }

        if openedMapIds.first != mapId {
            let key = openedMapsStoreKey
            let list = Array(([mapId] + openedMapIds.filter { $0 != mapId }).prefix(20))
            var openedDict = UserDefaults.standard.dictionary(forKey: Keys.openedMaps) as? [String: [String]] ?? [:]
            openedDict[key] = list
            UserDefaults.standard.set(openedDict, forKey: Keys.openedMaps)
            knownOpenedMaps = (key, list)
        }

        guard let session = session else { return }
        var maps = UserDefaults.standard.dictionary(forKey: Keys.lastMaps) as? [String: String] ?? [:]
        guard maps[session.key] != mapId else { return }
        maps[session.key] = mapId
        UserDefaults.standard.set(maps, forKey: Keys.lastMaps)
    }

    private func openStartMap() {
        if let id = startMapId {
            openMap(id: id)
        } else {
            createNewMap(title: "Meine erste Mindmap")
        }
    }

    /// When the user comes back, when the Mac wakes up and now and then: sends what is still waiting and
    /// asks for changes from other devices, at most every five seconds. The check now and then (`resending` is
    /// false) leaves out the trash, which nobody waits for.
    func checkServer(resending: Bool = true) {
        guard session != nil else { return }
        let pause = 5 - Date().timeIntervalSince(lastCheck)
        guard pause <= 0 else {
            if resending { isPlannedCheckResending = true }
            guard !isCheckPlanned else { return }
            isCheckPlanned = true
            DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [weak self] in
                guard let self = self else { return }
                let isResending = self.isPlannedCheckResending
                self.isCheckPlanned = false
                self.isPlannedCheckResending = false
                self.checkServer(resending: isResending)
            }
            return
        }
        if resending { session?.saver.resume() }
        loadLists(includingTrash: resending)
    }

    /// For "Erneut versuchen".
    func retryLoading() {
        guard session != nil else {
            openSettings?()
            return
        }
        if case .problem? = placeholder {
            placeholder = .loading
            notifyChange()
        }
        loadLists()
    }

    private func loadLists(includingTrash: Bool = true) {
        lastCheck = Date()
        refreshMapList(isTrashAsked: includingTrash)
        if includingTrash { refreshTrash() }
    }

    private func refreshMapList(isTrashAsked: Bool) {
        guard let session = session else { return }
        listRequest += 1
        let request = listRequest
        session.client.listMaps { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.listRequest == request else { return }
                switch result {
                case .success(let maps):
                    session.cache.saveList(maps)
                    // Mostly nothing is new, and this runs whenever the user comes back to the app.
                    if self.listProblem != nil { self.images.forgetUnreadable() }
                    if !self.hasMapList || self.listProblem != nil || self.serverMaps != maps {
                        self.listProblem = nil
                        self.serverMaps = maps
                        self.hasMapList = true
                        self.updateMapList()
                        self.notifyChange()
                    }
                    if !self.isMapOpen {
                        if self.openingMapId == nil, self.placeholder != .gone { self.openStartMap() }
                    } else {
                        self.compareOpenMap(with: maps)
                    }
                    // The server answers again, so the trash need not go on showing an error.
                    if !isTrashAsked, self.trashProblem != nil { self.refreshTrash() }
                case .failure(let error):
                    // Without connection, the same answer comes again and again.
                    let before = (self.listProblem, self.placeholder)
                    self.listProblem = error
                    if self.placeholder == .loading, self.openingMapId == nil {
                        self.placeholder = .problem(error.userText("Die Mindmaps konnten nicht geladen werden."))
                    }
                    self.reportConnectionProblem(error)
                    if before != (self.listProblem, self.placeholder) { self.notifyChange() }
                }
            }
        }
    }

    func refreshTrash() {
        if isDemoMode {
            trashItems = demoStore.listTrash()
            notifyChange()
            return
        }
        guard let session = session else { return }
        session.client.listTrash { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.session === session else { return }
                switch result {
                case .success(let items):
                    guard items != self.trashItems || self.trashProblem != nil else { return }
                    self.trashItems = items
                    self.trashProblem = nil
                case .failure(let error):
                    guard error != self.trashProblem else { return }
                    self.trashProblem = error
                }
                self.notifyChange()
            }
        }
    }

    // MARK: - Changes From Other Devices

    /// Only a map without unsent changes is ever replaced. Otherwise saving reports the conflict.
    private func untouchedVersion(of mapId: String) -> SavedVersion? {
        guard isMapOpen, currentDocument.id == mapId, let saver = session?.saver,
              saver.isOnServer(mapId: mapId), saver.unsent(mapId: mapId) == nil else { return nil }
        return saver.version(mapId: mapId)
    }

    private func compareOpenMap(with maps: [MapSummary]) {
        guard let known = untouchedVersion(of: currentDocument.id) else { return }
        if MapList.isCurrent(mapId: currentDocument.id, version: known, in: maps) {
            trackOpenMap(problem: nil)
        } else {
            loadNewerVersion()
        }
    }

    private func loadNewerVersion() {
        let mapId = currentDocument.id
        guard let session = session, let known = untouchedVersion(of: mapId) else { return }
        let request = openRequest
        session.client.getMap(id: mapId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.openRequest == request, self.untouchedVersion(of: mapId) == known else { return }
                switch result {
                case .success(let map):
                    self.trackOpenMap(problem: nil)
                    // Next time, if the user is in the middle of something.
                    guard SavedVersion(map.document) != known, self.isBusyWithMap?() != true else { return }
                    let selected = self.selectedNodeId
                    self.showFromServer(map)
                    self.selectIfPresent(selected)
                    self.postToast(message: "Vom anderen Gerät aktualisiert", actionTitle: nil, action: nil)
                    self.notifyChange()
                case .failure(.notFound):
                    guard self.isBusyWithMap?() != true else { return }
                    self.forgetMap(id: mapId)
                    self.closeMap(showing: .gone)
                    self.notifyChange()
                case .failure(let error):
                    self.reportConnectionProblem(error)
                }
            }
        }
    }

    /// The status must not say "Gespeichert" while the server cannot be asked for anything newer.
    private func trackOpenMap(problem error: MindmapAPIError?) {
        let mapId = currentDocument.id
        guard let session = session, let known = untouchedVersion(of: mapId) else { return }
        let state = session.saver.state(mapId: mapId)
        guard state.error != error || (error == nil && state.status != .saved) else { return }
        session.saver.track(mapId: mapId, version: known, problem: error.map(MapSaver.problem(of:)), error: error)
        refreshSaveStatus()
    }

    var hasValidAddress: Bool { return isDemoMode || session != nil }

    private func reportConnectionProblem(_ error: MindmapAPIError) {
        trackOpenMap(problem: error)
        // Waiting does not help here, the user has to do something. Once is enough.
        guard case .tlsCertificate = error, !hasReportedCertificate else { return }
        hasReportedCertificate = true
        postToast(message: MindmapAPIError.untrustedCertificate, actionTitle: "Einstellungen") { [weak self] in
            self?.openSettings?()
        }
    }

    /// The long explanation, for the settings.
    var certificateProblem: String? {
        guard case .tlsCertificate(let text)? = listProblem else { return nil }
        return text
    }

    // MARK: - Map Lifecycle

    /// `completion` runs once after the map has really been opened (server answers take their time).
    func openMap(id: String, selecting nodeId: String? = nil, completion: (() -> Void)? = nil) {
        openRequest += 1
        openingMapId = nil
        // The map on screen keeps its undo steps.
        if isMapOpen, currentDocument.id == id {
            selectIfPresent(nodeId)
            notifyChange()
            completion?()
            return
        }
        sendOpenChanges()

        guard let session = session else {
            guard isDemoMode, let doc = demoStore.getMap(id: id) else { return }
            setCurrentDocument(doc, resetHistory: true)
            selectIfPresent(nodeId)
            notifyChange()
            completion?()
            return
        }

        func shown() {
            selectIfPresent(nodeId)
            notifyChange()
            completion?()
        }
        // Unsent changes come first, also while they are being sent right now. If the map was changed
        // elsewhere in the meantime, sending them reports the conflict.
        func openUnsent() -> Bool {
            guard let unsent = session.saver.unsent(mapId: id) else { return false }
            setCurrentDocument(unsent, resetHistory: true)
            shown()
            session.saver.flush(mapId: id)
            return true
        }
        if openUnsent() { return }

        let request = openRequest
        func waitForMap() {
            guard openingMapId != id else { return }
            openingMapId = id
            if !isMapOpen { placeholder = .loading }
            notifyChange()
        }

        func askServer(orShow copy: MindmapDocument?) {
            waitForMap()
            session.client.getMap(id: id) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self, self.openRequest == request else { return }
                    self.openingMapId = nil
                    if openUnsent() { return }
                    switch result {
                    case .success(let map):
                        self.showFromServer(map)
                        shown()
                    case .failure(let error):
                        if MapSaver.problem(of: error) != .deleted, let copy = copy {
                            self.showCopy(copy, problem: error)
                            shown()
                        } else {
                            self.reportNotOpened(id: id, error: error, retry: { [weak self] in
                                self?.openMap(id: id, selecting: nodeId, completion: completion)
                            })
                        }
                    }
                }
            }
        }

        // The version the server had last can be shown at once. Whether there is a newer one shows soon.
        var isRead = false
        session.cache.load(mapId: id) { [weak self] copy in
            isRead = true
            guard let self = self, self.openRequest == request else { return }
            if let copy = copy, MapList.isCurrent(mapId: id, version: SavedVersion(copy), in: self.serverMaps) {
                self.openingMapId = nil
                if openUnsent() { return }
                self.showCopy(copy, problem: self.listProblem)
                shown()
                // The list is enough to find out. The map itself only comes if it has changed.
                self.refreshMapList(isTrashAsked: false)
                return
            }
            askServer(orShow: copy)
        }
        // Only if the copy has to come from the disk.
        if !isRead { waitForMap() }
    }

    private func reportNotOpened(id: String, error: MindmapAPIError, retry: @escaping () -> Void) {
        let title = mapSummaries.first { $0.id == id }.map { "„\($0.title)“" } ?? "Die Mindmap"
        if case .notFound = error {
            forgetMap(id: id)
            if isMapOpen {
                postToast(message: "\(title) gibt es nicht mehr. Vielleicht liegt sie im Papierkorb.", actionTitle: nil, action: nil)
            } else {
                placeholder = .gone
            }
        } else if isMapOpen {
            postToast(message: "\(title) konnte nicht geladen werden", actionTitle: "Erneut versuchen", action: retry)
        } else {
            failedMapId = id
            placeholder = .problem(error.userText("\(title) konnte nicht geladen werden."))
        }
        notifyChange()
    }

    /// Maps that cannot be opened right now: no connection and no copy on this Mac.
    var unavailableMapIds: Set<String> {
        guard listProblem != nil, let session = session else { return [] }
        return Set(serverMaps.map { $0.id })
            .subtracting(session.cache.mapIds)
            .subtracting(session.saver.waiting().map { $0.document.id })
    }

    private func forgetMap(id: String) {
        session?.saver.discard(mapId: id)
        session?.cache.remove(mapId: id)
        serverMaps.removeAll { $0.id == id }
        updateMapList()
    }

    /// Nothing is lost by this, unsent changes stay with the saver.
    private func closeMap(showing next: MapPlaceholder) {
        setCurrentDocument(Self.noDocument, resetHistory: true)
        placeholder = next
        selectedNodeId = nil
    }

    private func showCopy(_ copy: MindmapDocument, problem: MindmapAPIError?) {
        session?.saver.track(copy, problem: problem.map(MapSaver.problem(of:)), error: problem)
        savedAt = MindmapIdentifiers.parseISOTimestamp(copy.updatedAt)
        setCurrentDocument(copy, resetHistory: true)
    }

    /// Shows a version the server has right now, as a map without unsent changes.
    private func showFromServer(_ map: EncodedMap) {
        session?.cache.save(map)
        showCopy(map.document, problem: nil)
    }

    /// A new map is on screen at once and goes to the server in the background.
    func createNewMap(title: String = "Neue Mindmap", completion: ((MindmapDocument) -> Void)? = nil) {
        sendOpenChanges()
        openRequest += 1
        openingMapId = nil
        guard isDemoMode || session != nil else {
            postToast(message: MindmapAPIError.invalidURL("").userText(""), actionTitle: "Einstellungen") { [weak self] in
                self?.openSettings?()
            }
            return
        }
        let doc: MindmapDocument
        if isDemoMode {
            doc = demoStore.createMap(title: title)
            mapSummaries = demoStore.listMaps()
        } else {
            doc = MindmapOperations.createMindmap(title: title)
            session?.saver.create(doc)
            savedAt = nil
        }
        setCurrentDocument(doc, resetHistory: true)
        notifyChange()
        completion?(doc)
    }

    func createQuickNote(completion: ((String) -> Void)? = nil) {
        let quickTitle = MapList.quickNotesTitle
        if let existing = mapSummaries.first(where: { MapList.isQuickNotes($0) }) {
            openMap(id: existing.id) { [weak self] in
                guard let self = self else { return }
                if let added = self.addChild(to: self.currentDocument.rootId, text: "", markFresh: true) {
                    completion?(added)
                }
            }
        } else {
            createNewMap(title: quickTitle) { [weak self] doc in
                guard let self = self else { return }
                if let added = self.addChild(to: doc.rootId, text: "", markFresh: true) {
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

        guard let session = session else { return }
        // What is still unsent belongs into the trash with the rest of the map.
        session.saver.flush(mapId: id) { [weak self] isComplete in
            guard let self = self else { return }
            guard isComplete else {
                let state = session.saver.state(mapId: id)
                let text = state.status.needsDecision ? nil : state.error?.userText("Das Löschen hat nicht geklappt.")
                self.postToast(
                    message: text ?? "Diese Mindmap braucht erst eine Entscheidung von dir. Bitte öffne sie.",
                    actionTitle: nil,
                    action: nil
                )
                return
            }
            self.deleteOnServer(id: id, session: session)
        }
    }

    private func deleteOnServer(id: String, session: ServerSession) {
        session.client.deleteMap(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.session === session else { return }
                switch result {
                case .success(let trashed):
                    // Commit any open text field first so late typing during delete is never dropped (F6-05).
                    if self.isMapOpen, self.currentDocument.id == id {
                        self.willReplaceDocument?()
                    }
                    if session.saver.unsent(mapId: id) != nil {
                        session.saver.markDeleted(mapId: id)
                        session.cache.remove(mapId: id)
                        self.serverMaps.removeAll { $0.id == id }
                        self.updateMapList()
                        self.loadLists()
                        self.refreshSaveStatus()
                        self.notifyChange()
                        return
                    }
                    self.forgetMap(id: id)
                    if self.currentDocument.id == id {
                        self.closeMap(showing: .loading)
                        self.openStartMap()
                    }
                    self.loadLists()
                    self.notifyChange()
                    self.postToast(message: "In den Papierkorb gelegt", actionTitle: "Rückgängig") { [weak self] in
                        self?.restoreTrashItem(id: trashed.id)
                    }
                case .failure(let err):
                    self.postToast(message: err.userText("Das Löschen hat nicht geklappt."), actionTitle: nil, action: nil)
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

        sendOpenChanges()
        openRequest += 1
        openingMapId = nil
        let request = openRequest
        let session = self.session
        session?.client.restoreTrash(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.session === session else { return }
                switch result {
                case .success(let restored):
                    let restoredMap = EncodedMap(restored.map)
                    if let unsent = session?.saver.unsent(mapId: restored.map.id) {
                        session?.cache.save(restoredMap)
                        if self.openRequest == request {
                            if !self.isMapOpen || self.currentDocument.id != restored.map.id {
                                self.setCurrentDocument(unsent, resetHistory: true)
                            }
                            self.refreshSaveStatus()
                        }
                        session?.saver.flush(mapId: restored.map.id)
                    } else if self.openRequest == request {
                        self.showFromServer(restoredMap)
                    }
                    self.loadLists()
                    self.postToast(message: "Mindmap wiederhergestellt", actionTitle: nil, action: nil)
                    self.notifyChange()
                case .failure(let err):
                    self.postToast(message: err.userText("Das Wiederherstellen hat nicht geklappt."), actionTitle: nil, action: nil)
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
                    self.postToast(message: err.userText("Das Löschen hat nicht geklappt."), actionTitle: nil, action: nil)
                }
            }
        }
    }

    func emptyTrash() {
        let ids = trashItems.map { $0.id }
        guard !ids.isEmpty else { return }
        if isDemoMode {
            for id in ids { _ = demoStore.deleteTrashPermanently(id: id) }
            trashItems = demoStore.listTrash()
            postToast(message: "Papierkorb geleert", actionTitle: nil, action: nil)
            notifyChange()
            return
        }
        guard let client = apiClient else { return }
        var remaining = ids.count
        var failures = 0
        for id in ids {
            client.deleteTrash(id: id) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if case .failure = result { failures += 1 }
                    remaining -= 1
                    if remaining == 0 {
                        self.refreshTrash()
                        if failures == 0 {
                            self.postToast(message: "Papierkorb geleert", actionTitle: nil, action: nil)
                        } else {
                            self.postToast(message: "Papierkorb konnte nicht vollständig geleert werden.", actionTitle: nil, action: nil)
                        }
                    }
                }
            }
        }
    }

    func loadTrashedMap(id: String, completion: @escaping (Result<MindmapDocument, MindmapAPIError>) -> Void) {
        if isDemoMode {
            if let doc = demoStore.getTrashedMap(id: id) {
                completion(.success(doc))
            } else {
                completion(.failure(.notFound("Nicht gefunden")))
            }
            return
        }
        guard let client = apiClient else {
            completion(.failure(.invalidURL(serverURLString)))
            return
        }
        client.getTrashedMap(id: id) { result in
            DispatchQueue.main.async { completion(result) }
        }
    }

    func setPinned(mapId: String, pinned: Bool) {
        if let summary = mapSummaries.first(where: { $0.id == mapId }), MapList.isQuickNotes(summary) {
            return
        }
        if isDemoMode {
            demoStore.setPinned(id: mapId, pinned: pinned)
            mapSummaries = demoStore.listMaps()
            notifyChange()
            return
        }
        guard let session = session else { return }
        serverMaps = serverMaps.map { item in
            guard item.id == mapId else { return item }
            var next = item
            next.pinned = pinned
            return next
        }
        updateMapList()
        notifyChange()

        session.client.setPinned(id: mapId, pinned: pinned) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.session === session else { return }
                switch result {
                case .success(let actual):
                    self.serverMaps = self.serverMaps.map { item in
                        guard item.id == mapId else { return item }
                        var next = item
                        next.pinned = actual
                        return next
                    }
                    session.cache.saveList(self.serverMaps)
                    self.updateMapList()
                    self.notifyChange()
                case .failure(let err):
                    self.serverMaps = self.serverMaps.map { item in
                        guard item.id == mapId else { return item }
                        var next = item
                        next.pinned = !pinned
                        return next
                    }
                    self.updateMapList()
                    self.notifyChange()
                    let message: String
                    if case .network = err {
                        message = "Anpinnen geht nur mit Verbindung."
                    } else {
                        message = err.userText("Anpinnen hat nicht geklappt.")
                    }
                    self.postToast(message: message, actionTitle: nil, action: nil)
                }
            }
        }
    }

    func renameMap(id: String, title: String) {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if isMapOpen, currentDocument.id == id {
            renameCurrentMap(title: cleaned)
            return
        }
        if isDemoMode {
            _ = demoStore.renameMap(id: id, title: cleaned)
            mapSummaries = demoStore.listMaps()
            notifyChange()
            return
        }
        guard let session = session else { return }
        func applyRename(to doc: MindmapDocument) {
            guard doc.title != cleaned else { return }
            let renamed = MindmapOperations.renameMap(in: doc, title: cleaned)
            if session.saver.version(mapId: id) == nil { session.saver.track(doc) }
            session.saver.change(renamed)
            session.saver.flush(mapId: id)
            updateMapList()
            notifyChange()
        }
        loadClosedMap(id: id, allowStaleCopy: false, session: session) { [weak self] result in
            guard let self = self, self.session === session else { return }
            switch result {
            case .success(let loaded):
                if self.isMapOpen, self.currentDocument.id == id {
                    self.renameCurrentMap(title: cleaned)
                } else {
                    applyRename(to: loaded.document)
                }
            case .failure(let err):
                let message: String
                if case .network = err {
                    message = "Umbenennen geht nur mit Verbindung."
                } else {
                    message = err.userText("Umbenennen hat nicht geklappt.")
                }
                self.postToast(message: message, actionTitle: nil, action: nil)
            }
        }
    }

    func duplicateMap(id: String) {
        if isDemoMode {
            guard let copy = demoStore.duplicateMap(id: id) else { return }
            mapSummaries = demoStore.listMaps()
            setCurrentDocument(copy, resetHistory: true)
            postToast(message: "Mindmap dupliziert", actionTitle: nil, action: nil)
            notifyChange()
            return
        }
        guard let session = session else { return }
        func createDuplicate(from source: MindmapDocument, isLastKnownCopy: Bool) {
            let now = MindmapIdentifiers.isoTimestamp()
            var copy = source
            copy.id = MindmapIdentifiers.generateId(prefix: "map")
            copy.title = "\(source.title) (Kopie)"
            copy.createdAt = now
            copy.updatedAt = now
            copy.revision = 1
            session.saver.create(copy, copiedFrom: source.id)
            savedAt = nil
            setCurrentDocument(copy, resetHistory: true)
            updateMapList()
            notifyChange()
            postToast(
                message: isLastKnownCopy ? "Mindmap dupliziert (letzter bekannter Stand)" : "Mindmap dupliziert",
                actionTitle: nil,
                action: nil
            )
        }
        if isMapOpen, currentDocument.id == id {
            createDuplicate(from: currentDocument, isLastKnownCopy: false)
            return
        }
        loadClosedMap(id: id, allowStaleCopy: true, session: session) { [weak self] result in
            guard let self = self, self.session === session else { return }
            switch result {
            case .success(let loaded):
                createDuplicate(from: loaded.document, isLastKnownCopy: loaded.isLastKnownCopy)
            case .failure(let err):
                self.postToast(message: err.userText("Duplizieren hat nicht geklappt."), actionTitle: nil, action: nil)
            }
        }
    }

    /// A map that is not on screen: with its unsent changes, otherwise the copy on this Mac only if the server list
    /// confirms it is current, otherwise from the server. `completion` runs on the main queue.
    private func loadClosedMap(
        id: String,
        allowStaleCopy: Bool,
        session: ServerSession,
        completion: @escaping (Result<ClosedMapResult, MindmapAPIError>) -> Void
    ) {
        MapList.loadClosedMap(
            id: id,
            allowStaleCopy: allowStaleCopy,
            isServerKnownDown: listProblem != nil,
            serverMaps: serverMaps,
            unsent: { session.saver.unsent(mapId: $0) },
            loadCopy: { session.cache.load(mapId: $0, completion: $1) },
            saveCopy: { session.cache.save($0) },
            loadFromServer: { mapId, done in
                session.client.getMap(id: mapId) { result in
                    DispatchQueue.main.async { done(result) }
                }
            },
            completion: completion
        )
    }

    func loadMapForExport(id: String, completion: @escaping (Result<ClosedMapResult, MindmapAPIError>) -> Void) {
        if isMapOpen, currentDocument.id == id {
            completion(.success(ClosedMapResult(document: currentDocument, isLastKnownCopy: false)))
            return
        }
        if isDemoMode {
            if let doc = demoStore.getMap(id: id) {
                completion(.success(ClosedMapResult(document: doc, isLastKnownCopy: false)))
            } else {
                completion(.failure(.notFound("Nicht gefunden")))
            }
            return
        }
        guard let session = session else {
            completion(.failure(.invalidURL(serverURLString)))
            return
        }
        loadClosedMap(id: id, allowStaleCopy: true, session: session, completion: completion)
    }

    private func updateMapList() {
        guard let session = session else { return }
        let waiting = session.saver.waiting()
        listedChanges = waiting.map(ListedChange.init)
        mapSummaries = MapList.merged(serverMaps, waiting: waiting)
    }

    /// Before something shows the maps in the order of their changes.
    func refreshMapSummaries() {
        if !isDemoMode { updateMapList() }
    }

    /// What the list shows of a map with unsent changes, without looking at all of its nodes. Tasks are not
    /// in it: only the server sends their numbers on, this app shows them nowhere.
    private struct ListedChange: Equatable {
        let id: String
        let title: String
        let nodeCount: Int
        let branchColors: [NodeColorId?]
        /// To the minute, as in the tooltip.
        let changedAt: Substring

        init(_ map: WaitingMap) {
            let document = map.document
            id = document.id
            title = document.title
            nodeCount = document.nodes.count
            let root = document.nodes[document.rootId]
            branchColors = root?.childIds.map { document.nodes[$0]?.color ?? root?.color } ?? []
            changedAt = document.updatedAt.prefix(16)
        }
    }

    /// For the maps that were waiting when the list was put together.
    private var listedChanges: [ListedChange] = []

    // MARK: - Demo Mode

    /// Maps that are lost when the app quits.
    var changedDemoMaps: [MindmapDocument] {
        return loadedDemoStore?.changedMaps ?? []
    }

    func forgetDemoChanges() {
        loadedDemoStore?.forgetChanges()
    }

    // MARK: - Editing & Undo/Redo

    func selectNode(_ nodeId: String?) {
        selectedNodeId = nodeId
        if let id = nodeId {
            lastSelectedNodeId = id
            selectedLinkId = nil
        }
        notifyChange()
    }

    func selectCrossLink(_ linkId: String?) {
        if let id = linkId, currentDocument.crossLinks.contains(where: { $0.id == id }) {
            selectedLinkId = id
            selectedNodeId = nil
        } else {
            selectedLinkId = nil
        }
        notifyChange()
    }

    /// Expands collapsed ancestors of `nodeId` so a search hit or link target becomes visible,
    /// without adding an undo step (DESIGN.md §6.4, S5-09).
    @discardableResult
    func revealAndSelectNode(_ nodeId: String) -> Bool {
        guard currentDocument.nodes[nodeId] != nil else { return false }
        let expanded = MindmapOperations.expandAncestors(of: nodeId, in: currentDocument)
        if expanded.didExpand {
            currentDocument = expanded.document
            history.replaceCurrent(expanded.document)
            saveCurrentDocument()
        }
        selectedNodeId = nodeId
        lastSelectedNodeId = nodeId
        notifyChange()
        return true
    }

    private func selectIfPresent(_ nodeId: String?) {
        if let nodeId = nodeId, currentDocument.nodes[nodeId] != nil {
            selectedNodeId = nodeId
            lastSelectedNodeId = nodeId
        }
    }

    /// Called while the previous document is still there: last chance to hand over text being typed.
    var willReplaceDocument: (() -> Void)?

    private func setCurrentDocument(_ doc: MindmapDocument, resetHistory: Bool) {
        willReplaceDocument?()
        if doc.id != currentDocument.id { sendOpenChanges() }
        let prepared = (resetHistory && doc.id != Self.noDocument.id)
            ? MindmapOperations.ensureMinimumNodeSizes(in: doc)
            : doc
        currentDocument = prepared
        changeCount += 1
        freshlyCreatedNodeId = nil
        if let linkId = selectedLinkId, !prepared.crossLinks.contains(where: { $0.id == linkId }) {
            selectedLinkId = nil
        }
        if prepared.id != Self.noDocument.id {
            placeholder = nil
            failedMapId = nil
            rememberOpenMap()
        }
        saveStatus = currentSaveStatus()
        if resetHistory {
            history.reset(to: prepared)
            selectedLinkId = nil
            selectedNodeId = prepared.rootId
            lastSelectedNodeId = prepared.rootId
        }
    }

    func applyDocumentEdit(
        _ next: MindmapDocument,
        select newSelection: String? = nil,
        actionName: String? = nil
    ) {
        applyDocumentEdit(next, select: newSelection, extendingLastStep: false, actionName: actionName)
    }

    private func applyDocumentEdit(
        _ next: MindmapDocument,
        select newSelection: String?,
        extendingLastStep: Bool,
        actionName: String? = nil
    ) {
        guard isMapOpen, next != currentDocument else { return }
        let beforeSel = selectedNodeId
        let afterSel: String?
        if let sel = newSelection {
            afterSel = sel
        } else if let sel = selectedNodeId, next.nodes[sel] == nil {
            afterSel = next.rootId
        } else {
            afterSel = selectedNodeId
        }

        if extendingLastStep {
            history.extendLastStep(to: next, actionName: actionName, selectionAfter: afterSel, assumeChanged: true)
        } else {
            history.push(
                next, actionName: actionName,
                selectionBefore: beforeSel, selectionAfter: afterSel, assumeChanged: true
            )
        }
        currentDocument = next
        changeCount += 1
        selectedNodeId = afterSel
        if let id = afterSel { lastSelectedNodeId = id }
        if let linkId = selectedLinkId, !next.crossLinks.contains(where: { $0.id == linkId }) {
            selectedLinkId = nil
        }
        saveCurrentDocument()
        notifyChange()
    }

    @discardableResult
    func addChild(to parentId: String, text: String = "", markFresh: Bool = true) -> String? {
        guard isMapOpen, let result = MindmapOperations.addChild(in: currentDocument, parentId: parentId, text: text) else {
            return nil
        }
        freshlyCreatedNodeId = nil
        applyDocumentEdit(result.document, select: result.newNodeId, actionName: "Knoten anlegen")
        if markFresh && text.isEmpty { freshlyCreatedNodeId = result.newNodeId }
        return result.newNodeId
    }

    @discardableResult
    func addSibling(of nodeId: String, before: Bool = false, text: String = "", markFresh: Bool = true) -> String? {
        guard isMapOpen, let result = MindmapOperations.addSibling(in: currentDocument, siblingId: nodeId, before: before, text: text) else {
            return nil
        }
        freshlyCreatedNodeId = nil
        applyDocumentEdit(result.document, select: result.newNodeId, actionName: "Knoten anlegen")
        if markFresh && text.isEmpty { freshlyCreatedNodeId = result.newNodeId }
        return result.newNodeId
    }

    func isFreshEmptyNode(_ nodeId: String) -> Bool {
        guard freshlyCreatedNodeId == nodeId, let node = currentDocument.nodes[nodeId] else { return false }
        let hasLinks = currentDocument.crossLinks.contains { $0.fromId == nodeId || $0.toId == nodeId }
        return node.childIds.isEmpty
            && (node.note?.isEmpty != false)
            && node.attachments.isEmpty
            && node.paperlessLinks.isEmpty
            && !hasLinks
    }

    /// Removes a freshly created empty node without leaving an undo step (DESIGN.md §6.4, S5-08).
    func discardFreshEmptyNode(_ nodeId: String) {
        guard isFreshEmptyNode(nodeId) else { return }
        freshlyCreatedNodeId = nil
        if let reverted = history.discardLastStep() {
            currentDocument = reverted.value
            changeCount += 1
            if let prev = reverted.selection, currentDocument.nodes[prev] != nil {
                selectedNodeId = prev
                lastSelectedNodeId = prev
            } else {
                selectedNodeId = currentDocument.rootId
                lastSelectedNodeId = currentDocument.rootId
            }
            saveCurrentDocument()
            notifyChange()
        } else {
            let res = MindmapOperations.deleteNode(in: currentDocument, nodeId: nodeId)
            currentDocument = res.document
            history.replaceCurrent(res.document)
            selectedNodeId = res.nextSelectionId
            saveCurrentDocument()
            notifyChange()
        }
    }

    func renameNode(_ nodeId: String, text: String) {
        let wasFresh = (freshlyCreatedNodeId == nodeId)
        freshlyCreatedNodeId = nil
        guard currentDocument.nodes[nodeId]?.text != text else { return }
        let next = MindmapOperations.renameNode(in: currentDocument, nodeId: nodeId, text: text)
        applyDocumentEdit(
            next,
            select: nil,
            extendingLastStep: wasFresh,
            actionName: wasFresh ? "Knoten anlegen" : "Umbenennen"
        )
    }

    func renameCurrentMap(title: String) {
        guard title != currentDocument.title else { return }
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.renameMap(in: currentDocument, title: title)
        applyDocumentEdit(next, actionName: "Mindmap umbenennen")
    }

    /// Saves text typed in an open node field to the local draft cache without uploading, pushing undo,
    /// or redrawing the canvas (F2-06).
    func stageOpenNodeText(nodeId: String, text: String) {
        guard !isDemoMode, isMapOpen, let session = session else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var node = currentDocument.nodes[nodeId], node.text != trimmed else {
            session.saver.clearOpenText(mapId: currentDocument.id)
            return
        }
        var snapshot = currentDocument
        node.text = trimmed
        snapshot.nodes[nodeId] = node
        session.saver.stageOpenText(snapshot)
    }

    /// Saves text typed in the open map title field to the local draft cache (F2-06).
    func stageOpenMapTitle(_ title: String) {
        guard !isDemoMode, isMapOpen, let session = session else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, currentDocument.title != trimmed else {
            session.saver.clearOpenText(mapId: currentDocument.id)
            return
        }
        var snapshot = currentDocument
        snapshot.title = trimmed
        if var root = snapshot.nodes[snapshot.rootId], root.text == currentDocument.title {
            root.text = trimmed
            snapshot.nodes[snapshot.rootId] = root
        }
        session.saver.stageOpenText(snapshot)
    }

    func clearOpenTextDraft() {
        guard !isDemoMode, isMapOpen else { return }
        session?.saver.clearOpenText(mapId: currentDocument.id)
    }

    func deleteNode(_ nodeId: String) {
        freshlyCreatedNodeId = nil
        let result = MindmapOperations.deleteNode(in: currentDocument, nodeId: nodeId)
        guard result.deletedCount > 0 else { return }
        applyDocumentEdit(result.document, select: result.nextSelectionId, actionName: "Löschen")
        if result.deletedCount > 1 {
            let childrenCount = result.deletedCount - 1
            postUndoToast(message: "Knoten und \(childrenCount) Unterknoten gelöscht")
        }
    }

    var hasManualPositions: Bool {
        if let known = knownManualPositions { return known }
        let hasSome = MindmapOperations.hasManualPositions(in: currentDocument)
        knownManualPositions = hasSome
        return hasSome
    }

    func moveNode(
        _ nodeId: String,
        toParentId newParentId: String,
        index: Int? = nil,
        side: NodeSide? = nil
    ) -> Bool {
        freshlyCreatedNodeId = nil
        guard let next = MindmapOperations.moveNode(
            in: currentDocument,
            nodeId: nodeId,
            toParentId: newParentId,
            index: index,
            side: side
        ) else {
            return false
        }
        applyDocumentEdit(next, select: nodeId, actionName: "Verschieben")
        return true
    }

    @discardableResult
    func indentNode(_ nodeId: String) -> Bool {
        freshlyCreatedNodeId = nil
        guard let next = MindmapOperations.indentNode(in: currentDocument, nodeId: nodeId) else { return false }
        applyDocumentEdit(next, select: nodeId, actionName: "Einrücken")
        return true
    }

    @discardableResult
    func outdentNode(_ nodeId: String) -> Bool {
        freshlyCreatedNodeId = nil
        guard let next = MindmapOperations.outdentNode(in: currentDocument, nodeId: nodeId) else { return false }
        applyDocumentEdit(next, select: nodeId, actionName: "Ausrücken")
        return true
    }

    func setNodePosition(_ nodeId: String, position: CanvasPoint, moveSubtree: Bool = true) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.setNodePosition(
            in: currentDocument,
            nodeId: nodeId,
            position: position,
            moveSubtree: moveSubtree
        )
        applyDocumentEdit(next, select: nodeId, actionName: "Verschieben")
    }

    func resetNodePosition(_ nodeId: String, includeSubtree: Bool = false) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.resetNodePosition(
            in: currentDocument,
            nodeId: nodeId,
            includeSubtree: includeSubtree
        )
        applyDocumentEdit(next, select: nodeId, actionName: "Position zurücksetzen")
    }

    func resetLayout() {
        guard hasManualPositions else { return }
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.resetLayout(in: currentDocument)
        applyDocumentEdit(next, actionName: "Automatisch anordnen")
        postUndoToast(message: "Automatisch angeordnet")
    }

    func reorderSibling(_ nodeId: String, moveUp: Bool) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.reorderSibling(
            in: currentDocument,
            nodeId: nodeId,
            moveUp: moveUp
        )
        applyDocumentEdit(next, select: nodeId, actionName: "Reihenfolge ändern")
    }

    func toggleCollapse(_ nodeId: String) {
        freshlyCreatedNodeId = nil
        let wasCollapsed = currentDocument.nodes[nodeId]?.collapsed == true
        let next = MindmapOperations.toggleCollapse(in: currentDocument, nodeId: nodeId)
        applyDocumentEdit(next, actionName: wasCollapsed ? "Ausklappen" : "Einklappen")
    }

    func setCollapsed(_ nodeId: String, collapsed: Bool) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.setCollapsed(in: currentDocument, nodeId: nodeId, collapsed: collapsed)
        applyDocumentEdit(next, actionName: collapsed ? "Einklappen" : "Ausklappen")
    }

    func expandAllNodes() {
        freshlyCreatedNodeId = nil
        var updated = currentDocument
        var changed = false
        let now = MindmapIdentifiers.isoTimestamp()
        for (id, var node) in updated.nodes where node.collapsed {
            node.collapsed = false
            node.updatedAt = now
            updated.nodes[id] = node
            changed = true
        }
        guard changed else { return }
        updated.updatedAt = now
        applyDocumentEdit(LayoutEngine.computeLayout(updated), actionName: "Alles ausklappen")
    }

    @discardableResult
    func duplicateNode(_ nodeId: String) -> String? {
        freshlyCreatedNodeId = nil
        guard let res = MindmapOperations.duplicateNode(in: currentDocument, nodeId: nodeId) else { return nil }
        applyDocumentEdit(res.document, select: res.newNodeId, actionName: "Duplizieren")
        return res.newNodeId
    }

    @discardableResult
    func pasteSubtree(into parentId: String, clipboard: MindmapOperations.SubtreeClipboard) -> String? {
        freshlyCreatedNodeId = nil
        guard let res = MindmapOperations.pasteSubtree(into: currentDocument, parentId: parentId, clipboard: clipboard) else {
            return nil
        }
        applyDocumentEdit(res.document, select: res.newRootId, actionName: "Einsetzen")
        if let sourceMapId = clipboard.sourceMapId, sourceMapId != currentDocument.id {
            copyPastedAttachments(from: sourceMapId, rootedAt: res.newRootId, in: res.document)
        }
        return res.newRootId
    }

    /// Copies attached images and sketches when a subtree is pasted into another map (F6-06).
    private func copyPastedAttachments(from sourceMapId: String, rootedAt rootId: String, in pastedDoc: MindmapDocument) {
        let nodeIds = [rootId] + MindmapOperations.descendantIds(in: pastedDoc, of: rootId)
        var items: [(nodeId: String, attachment: NodeAttachment)] = []
        for id in nodeIds {
            if let atts = pastedDoc.nodes[id]?.attachments {
                for att in atts { items.append((id, att)) }
            }
        }
        guard !items.isEmpty else { return }
        let targetMapId = pastedDoc.id
        let isStillOpen = openMapCheck()
        let imageStore = images

        if isDemoMode {
            var failed = 0
            for item in items {
                if let data = demoStore.loadAssetData(mapId: sourceMapId, filename: item.attachment.filename) {
                    demoStore.saveAssetData(mapId: targetMapId, filename: item.attachment.filename, data: data)
                    imageStore.remember(data, mapId: targetMapId, filename: item.attachment.filename)
                } else {
                    failed += 1
                }
            }
            if failed > 0 {
                postToast(
                    message: failed == 1
                        ? "1 Bild konnte nicht in die andere Mindmap übernommen werden."
                        : "\(failed) Bilder konnten nicht in die andere Mindmap übernommen werden.",
                    actionTitle: nil,
                    action: nil
                )
            }
            return
        }

        let pasteChange = changeCount
        whenOnServer(mapId: targetMapId, in: session) { [weak self] client, _ in
            guard let self = self, let client = client else {
                self?.postToast(
                    message: items.count == 1
                        ? "1 Bild konnte nicht in die andere Mindmap übernommen werden."
                        : "\(items.count) Bilder konnten nicht in die andere Mindmap übernommen werden.",
                    actionTitle: nil,
                    action: nil
                )
                return
            }
            var failed = 0
            var expectedChange = pasteChange
            func step(_ index: Int) {
                guard index < items.count else {
                    if failed > 0 {
                        self.postToast(
                            message: failed == 1
                                ? "1 Bild konnte nicht in die andere Mindmap übernommen werden."
                                : "\(failed) Bilder konnten nicht in die andere Mindmap übernommen werden.",
                            actionTitle: nil,
                            action: nil
                        )
                    }
                    return
                }
                let item = items[index]
                client.fetchAssetData(mapId: sourceMapId, filename: item.attachment.filename) { [weak self] fetchResult in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        guard case .success(let data) = fetchResult, !data.isEmpty else {
                            failed += 1
                            step(index + 1)
                            return
                        }
                        let finishUpload: (Result<AssetUploadResult, MindmapAPIError>) -> Void = { [weak self] uploadResult in
                            DispatchQueue.main.async {
                                guard let self = self else { return }
                                switch uploadResult {
                                case .success(let uploaded):
                                    imageStore.remember(data, mapId: targetMapId, filename: uploaded.attachment.filename)
                                    if isStillOpen() {
                                        let next = MindmapOperations.replaceAttachment(
                                            in: self.currentDocument,
                                            nodeId: item.nodeId,
                                            attachmentId: item.attachment.id,
                                            with: uploaded.attachment
                                        )
                                        if next != self.currentDocument {
                                            let extendsPaste = self.changeCount == expectedChange
                                            self.applyDocumentEdit(
                                                next,
                                                select: nil,
                                                extendingLastStep: extendsPaste,
                                                actionName: "Einsetzen"
                                            )
                                            if extendsPaste { expectedChange = self.changeCount }
                                        }
                                    }
                                case .failure:
                                    failed += 1
                                }
                                step(index + 1)
                            }
                        }
                        if item.attachment.type == .sketch, let svg = String(data: data, encoding: .utf8) {
                            client.createSketchAsset(mapId: targetMapId, svg: svg, alt: item.attachment.alt ?? "Skizze", completion: finishUpload)
                        } else {
                            client.uploadImageAsset(
                                mapId: targetMapId,
                                data: data,
                                filename: item.attachment.filename,
                                mimeType: item.attachment.mimeType,
                                width: item.attachment.width,
                                height: item.attachment.height,
                                alt: item.attachment.alt,
                                completion: finishUpload
                            )
                        }
                    }
                }
            }
            step(0)
        }
    }

    @discardableResult
    func pastePlainText(into parentId: String, text: String) -> Int {
        freshlyCreatedNodeId = nil
        let res = MindmapOperations.pasteTextLines(into: currentDocument, parentId: parentId, text: text)
        guard res.insertedCount > 0 else { return 0 }
        applyDocumentEdit(res.document, select: res.firstInsertedId, actionName: "Einsetzen")
        return res.insertedCount
    }

    func setNodeColor(_ nodeId: String, color: NodeColorId?) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.setNodeColor(in: currentDocument, nodeId: nodeId, color: color)
        applyDocumentEdit(next, actionName: "Farbe")
    }

    /// The step the note is being typed into. Every letter is saved, but only a pause of two seconds,
    /// leaving the field or any other change starts a new step for undo.
    private var noteStep: (nodeId: String, change: Int, at: Date)?

    func setNodeNote(_ nodeId: String, note: String?) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.setNodeNote(in: currentDocument, nodeId: nodeId, note: note)
        guard next.nodes[nodeId]?.note != currentDocument.nodes[nodeId]?.note else { return }
        let continues = noteStep.map {
            $0.nodeId == nodeId && $0.change == changeCount && Date().timeIntervalSince($0.at) < 2
        } ?? false
        applyDocumentEdit(next, select: nil, extendingLastStep: continues, actionName: "Notiz")
        noteStep = (nodeId, changeCount, Date())
    }

    func endNoteStep() {
        noteStep = nil
    }

    func toggleNodeTask(_ nodeId: String) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.toggleNodeTask(in: currentDocument, nodeId: nodeId)
        applyDocumentEdit(next, actionName: "Aufgabe")
    }

    func toggleTaskChecked(_ nodeId: String) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.toggleTaskChecked(in: currentDocument, nodeId: nodeId)
        applyDocumentEdit(next, actionName: "Erledigt")
    }

    @discardableResult
    func addCrossLink(from fromId: String, to toId: String, label: String = "") -> Bool {
        freshlyCreatedNodeId = nil
        guard let res = MindmapOperations.addCrossLink(in: currentDocument, fromId: fromId, toId: toId, label: label) else {
            return false
        }
        applyDocumentEdit(res.document, actionName: "Verbindung anlegen")
        return true
    }

    func updateCrossLink(id linkId: String, label: String, color: NodeColorId? = nil) {
        freshlyCreatedNodeId = nil
        guard let existing = currentDocument.crossLinks.first(where: { $0.id == linkId }) else { return }
        let targetColor = color ?? existing.color
        guard existing.label != label || existing.color != targetColor else { return }
        let next = MindmapOperations.updateCrossLink(in: currentDocument, linkId: linkId, label: label, color: targetColor)
        applyDocumentEdit(next, actionName: "Verbindung beschriften")
    }

    @discardableResult
    func reconnectCrossLink(id linkId: String, end: CrossLinkEnd, toNodeId targetNodeId: String) -> MindmapOperations.CrossLinkReconnectValidation {
        freshlyCreatedNodeId = nil
        let check = MindmapOperations.validateCrossLinkReconnect(
            in: currentDocument,
            linkId: linkId,
            end: end,
            targetNodeId: targetNodeId
        )
        guard check.ok else { return check }
        if check.unchanged { return check }
        guard let next = MindmapOperations.reconnectCrossLink(
            in: currentDocument,
            linkId: linkId,
            end: end,
            toNodeId: targetNodeId
        ) else {
            return check
        }
        selectedLinkId = linkId
        selectedNodeId = nil
        applyDocumentEdit(next, actionName: "Verbindung umhängen")
        return check
    }

    func removeCrossLink(id linkId: String) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.removeCrossLink(in: currentDocument, linkId: linkId)
        guard next != currentDocument else { return }
        if selectedLinkId == linkId { selectedLinkId = nil }
        applyDocumentEdit(next, actionName: "Verbindung löschen")
        postUndoToast(message: "Querverbindung entfernt")
    }

    // MARK: - Etappe 3: Attachments (Images & Editable SVG Sketches)

    private func makeImages() -> AttachmentImages {
        let images = session.map { AttachmentImages(client: $0.client, disk: $0.assets) }
            ?? AttachmentImages { [weak self] mapId, filename in
                self?.loadedDemoStore?.loadAssetData(mapId: mapId, filename: filename)
            }
        images.onChange = { [weak self] in self?.notifyChange() }
        return images
    }

    /// True as long as this map of this server stays open. For work that ends later.
    func openMapCheck() -> () -> Bool {
        let mapId = currentDocument.id
        let isSameSession = sessionCheck()
        return { [weak self] in
            guard let self = self else { return false }
            return isSameSession() && self.isMapOpen && self.currentDocument.id == mapId
        }
    }

    /// True until the user logs out or changes the server.
    func sessionCheck() -> () -> Bool {
        let source = images
        return { [weak self] in self?.images === source }
    }

    func saveNow() {
        if isDemoMode {
            postToast(message: "Im Demo-Modus wird nichts gespeichert.", actionTitle: nil, action: nil)
            return
        }
        guard let session = session, isMapOpen else { return }
        let mapId = currentDocument.id
        let before = session.saver.state(mapId: mapId)
        if before.status == .saved && session.saver.unsent(mapId: mapId) == nil {
            refreshSaveStatus()
            postToast(message: "Alle Änderungen sind gespeichert", actionTitle: nil, action: nil)
            return
        }
        session.saver.flush(mapId: mapId) { [weak self] ok in
            DispatchQueue.main.async {
                self?.refreshSaveStatus()
                if ok {
                    self?.postToast(message: "Gespeichert", actionTitle: nil, action: nil)
                }
            }
        }
    }

    func assetBrowserURL(mapId: String, attachment: NodeAttachment) -> URL? {
        if !isDemoMode, let base = URL(string: serverURLString),
           let encodedMap = mapId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let encodedFile = attachment.filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
            return base.appendingPathComponent("api/maps/\(encodedMap)/assets/\(encodedFile)")
        }
        if let data = loadedDemoStore?.loadAssetData(mapId: mapId, filename: attachment.filename) {
            let safeName = attachment.filename.replacingOccurrences(of: "/", with: "-")
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
            if (try? data.write(to: tempURL, options: .atomic)) != nil {
                return tempURL
            }
        }
        return nil
    }

    func attachImage(to nodeId: String, _ image: ImageImport.Prepared) {
        let mapId = currentDocument.id
        let (data, filename, mimeType, size) = (image.data, image.filename, image.mimeType, image.size)
        if isDemoMode {
            let safeExt = (filename as NSString).pathExtension.isEmpty ? "png" : (filename as NSString).pathExtension.lowercased()
            let storedName = "img-\(MindmapIdentifiers.generateId(prefix: "a")).\(safeExt)"
            let att = NodeAttachment(
                id: MindmapIdentifiers.generateId(prefix: "att"),
                type: .image,
                filename: storedName,
                mimeType: mimeType,
                width: size.map { Double($0.width) },
                height: size.map { Double($0.height) },
                alt: filename,
                createdAt: MindmapIdentifiers.isoTimestamp()
            )
            demoStore.saveAssetData(mapId: mapId, filename: storedName, data: data)
            let next = MindmapOperations.addAttachment(in: currentDocument, nodeId: nodeId, attachment: att)
            applyDocumentEdit(next)
            postToast(message: "Bild hinzugefügt", actionTitle: nil, action: nil)
            return
        }

        let isStillOpen = openMapCheck()
        let source = images
        // Of now: until it is the turn of this image, there may be another server, which it does not belong to.
        let session = self.session
        beginImageUpload(nodeId: nodeId)
        uploadBytes += data.count
        // After whatever there is to say, so that the report about missing images comes last.
        let end = { [weak self] in
            guard let self = self else { return }
            self.uploadBytes -= data.count
            self.finishImageUpload(nodeId: nodeId)
            self.continueWithUploadRoom()
        }
        let sayMapIsGone = { [weak self] in
            self?.postToast(message: "Nicht angehängt: Die Mindmap wurde gewechselt.", actionTitle: nil, action: nil)
        }
        uploads.add(giveUp: { [weak self] in
            if isStillOpen() { self?.giveUpImages(1) } else { sayMapIsGone() }
            end()
        }, { [weak self] done in
            guard let self = self else { return done(.answered) }
            self.whenOnServer(mapId: mapId, in: session) { [weak self] client, problem in
                guard let client = client else {
                    if case .network? = session?.saver.state(mapId: mapId).error {
                        self?.giveUpImages(1)
                        done(.unreachable)
                    } else {
                        self?.postToast(message: problem ?? "", actionTitle: nil, action: nil)
                        done(.answered)
                    }
                    return end()
                }
                // It may have waited for a while. The server need not get a file that belongs to nothing.
                guard isStillOpen() else {
                    sayMapIsGone()
                    done(.answered)
                    return end()
                }
                client.uploadImageAsset(
                    mapId: mapId,
                    data: data,
                    filename: filename,
                    mimeType: mimeType,
                    width: size.map { Double($0.width) },
                    height: size.map { Double($0.height) },
                    alt: filename
                ) { [weak self] result in
                    DispatchQueue.main.async {
                        if case .success(let uploaded) = result {
                            source.remember(data, mapId: mapId, filename: uploaded.attachment.filename)
                        }
                        self?.handleUploadedImage(result, nodeId: nodeId, isStillOpen: isStillOpen())
                        done(LimitedQueue.End(result))
                        end()
                    }
                }
            }
        })
    }

    private func makeUploads() -> LimitedQueue {
        let queue = LimitedQueue(limit: 2)
        queue.onGiveUp = { [weak self] in self?.uploadRound += 1 }
        return queue
    }

    /// Images that will not arrive because there is no connection. Several of them are reported in one message.
    func giveUpImages(_ count: Int) {
        unsentImages += count
    }

    private func reportUnsentImages() {
        guard unsentImages > 0, uploadingNodeCounts.isEmpty else { return }
        let count = unsentImages
        unsentImages = 0
        let reason = MindmapAPIError.network("").userText("")
        postToast(
            message: count == 1 ? reason : "\(count) Bilder wurden nicht hochgeladen. \(reason)", actionTitle: nil, action: nil
        )
    }

    /// Runs `next` as soon as another image fits into memory, usually at once.
    func whenUploadHasRoom(_ next: @escaping () -> Void) {
        onUploadRoom.append(next)
        continueWithUploadRoom()
    }

    private func continueWithUploadRoom() {
        while uploadBytes < 64 * 1024 * 1024, !onUploadRoom.isEmpty { onUploadRoom.removeFirst()() }
    }

    /// For "Lädt hoch…". Every call needs a `finishImageUpload`.
    var activeUploadCount: Int { uploadingNodeCounts.values.reduce(0, +) }

    func beginImageUpload(nodeId: String) {
        uploadingNodeCounts[nodeId, default: 0] += 1
        notifyChange()
    }

    func finishImageUpload(nodeId: String) {
        if let count = uploadingNodeCounts[nodeId] {
            if count <= 1 { uploadingNodeCounts.removeValue(forKey: nodeId) } else { uploadingNodeCounts[nodeId] = count - 1 }
        }
        reportUnsentImages()
        notifyChange()
    }

    private func handleUploadedImage(
        _ result: Result<AssetUploadResult, MindmapAPIError>,
        nodeId: String,
        isStillOpen: Bool
    ) {
        switch result {
        case .success(let uploaded):
            // Every map has a "root" node: never attach to a map opened during the upload.
            guard isStillOpen else {
                postToast(message: "Hochgeladen, aber nicht angehängt: Die Mindmap wurde gewechselt.", actionTitle: nil, action: nil)
                return
            }
            applyDocumentEdit(MindmapOperations.addAttachment(in: currentDocument, nodeId: nodeId, attachment: uploaded.attachment))
            postToast(message: "Bild hinzugefügt", actionTitle: nil, action: nil)
        case .failure(.network):
            giveUpImages(1)
        case .failure(let err):
            postToast(message: err.userText("Das Bild konnte nicht hochgeladen werden."), actionTitle: nil, action: nil)
        }
    }

    /// Every version of a sketch is a new file: undo, older versions and other devices keep the old one.
    /// `completion` gets nil after success, otherwise the reason. Only then the drawing may be closed.
    func saveSketch(
        to nodeId: String,
        svg: String,
        replacing existing: NodeAttachment?,
        expectedMapId: String? = nil,
        isStillOpen expectedCheck: (() -> Bool)? = nil,
        completion: @escaping (_ problem: String?) -> Void
    ) {
        let isStillOpen = expectedCheck ?? openMapCheck()
        guard isStillOpen() else {
            completion("Die Mindmap wurde inzwischen gewechselt.")
            return
        }
        let mapId = expectedMapId ?? currentDocument.id
        guard mapId == currentDocument.id else {
            completion("Die Mindmap wurde inzwischen gewechselt.")
            return
        }
        let data = Data(svg.utf8)
        let source = images
        let attach: (NodeAttachment) -> Void = { [weak self] attachment in
            source.remember(data, mapId: mapId, filename: attachment.filename)
            guard let self = self, isStillOpen() else { return }
            let doc = self.currentDocument
            self.applyDocumentEdit(existing.map {
                MindmapOperations.replaceAttachment(in: doc, nodeId: nodeId, attachmentId: $0.id, with: attachment)
            } ?? MindmapOperations.addAttachment(in: doc, nodeId: nodeId, attachment: attachment))
            self.postToast(message: "Skizze gespeichert", actionTitle: nil, action: nil)
        }

        if isDemoMode {
            let filename = "skizze-\(MindmapIdentifiers.generateId(prefix: "s")).svg"
            demoStore.saveAssetData(mapId: mapId, filename: filename, data: data)
            attach(NodeAttachment(
                id: MindmapIdentifiers.generateId(prefix: "att"),
                type: .sketch,
                filename: filename,
                mimeType: "image/svg+xml",
                width: Double(SketchSVGCodec.canvasWidth),
                height: Double(SketchSVGCodec.canvasHeight),
                alt: "Skizze",
                createdAt: MindmapIdentifiers.isoTimestamp()
            ))
            completion(nil)
            return
        }

        whenOnServer(mapId: mapId, in: session) { client, problem in
            guard let client = client else { return completion(problem) }
            client.createSketchAsset(mapId: mapId, svg: svg, alt: "Skizze") { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let uploaded):
                        attach(uploaded.attachment)
                        completion(nil)
                    case .failure(let err):
                        completion(err.userText("Die Skizze konnte nicht gespeichert werden."))
                    }
                }
            }
        }
    }

    /// Files need their map on the server. Waits if it is just being created there.
    private func whenOnServer(
        mapId: String, in session: ServerSession?, _ body: @escaping (_ client: MindmapAPIClient?, _ problem: String?) -> Void
    ) {
        guard let session = session else { return body(nil, "Die Server-Adresse ist ungültig.") }
        guard !session.saver.isOnServer(mapId: mapId) else { return body(session.client, nil) }
        session.saver.flush(mapId: mapId) { _ in
            if session.saver.isOnServer(mapId: mapId) {
                body(session.client, nil)
            } else {
                body(nil, session.saver.state(mapId: mapId).error?.userText("Die Mindmap ist noch nicht auf dem Server."))
            }
        }
    }

    func removeAttachment(from nodeId: String, attachment: NodeAttachment) {
        // The file stays: undo, older versions and other devices still need it.
        let next = MindmapOperations.removeAttachment(in: currentDocument, nodeId: nodeId, attachmentId: attachment.id)
        guard next != currentDocument else { return }
        applyDocumentEdit(next)
        postUndoToast(message: attachment.type == .sketch ? "Skizze gelöscht" : "Bild gelöscht")
    }

    // MARK: - Etappe 4: Paperless-ngx Links

    func addPaperlessLink(to nodeId: String, link: PaperlessLink) {
        let next = MindmapOperations.addPaperlessLink(in: currentDocument, nodeId: nodeId, link: link)
        applyDocumentEdit(next)
    }

    func removePaperlessLink(from nodeId: String, documentId: Int) {
        freshlyCreatedNodeId = nil
        let next = MindmapOperations.removePaperlessLink(in: currentDocument, nodeId: nodeId, documentId: documentId)
        guard next != currentDocument else { return }
        applyDocumentEdit(next, actionName: "Dokument entfernen")
        postUndoToast(message: "Dokumentverknüpfung entfernt")
    }

    func searchPaperless(query: String, completion: @escaping (PaperlessSearchResponse) -> Void) {
        if isDemoMode {
            let res = demoStore.searchDemoPaperless(query: query)
            setPaperlessBaseURL(res.baseUrl)
            completion(res)
            return
        }
        guard let client = apiClient else {
            completion(PaperlessSearchResponse(
                configured: false,
                reachable: false,
                baseUrl: paperlessBaseURLString ?? "",
                results: [],
                error: "Kein Server konfiguriert."
            ))
            return
        }
        client.searchPaperless(query: query) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let resp):
                    self.setPaperlessBaseURL(resp.baseUrl)
                    completion(resp)
                case .failure(let err):
                    completion(PaperlessSearchResponse(
                        configured: false,
                        reachable: false,
                        baseUrl: self.paperlessBaseURLString ?? "",
                        results: [],
                        error: err.userText("Die Dokumente konnten nicht geladen werden.")
                    ))
                }
            }
        }
    }

    func paperlessDetailsURL(for documentId: Int) -> URL? {
        guard var base = paperlessBaseURLString, !base.isEmpty else { return nil }
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/documents/\(documentId)/details")
    }

    // MARK: - Etappe 5: Global Search, Import/Export, History & ZIP

    /// Answers of the client arrive on the main queue. Without a valid address there is an answer too.
    private func ask<Value>(
        _ completion: @escaping (Result<Value, MindmapAPIError>) -> Void,
        _ request: (MindmapAPIClient, @escaping (Result<Value, MindmapAPIError>) -> Void) -> Void
    ) {
        guard let client = apiClient else { return completion(.failure(.invalidURL(serverURLString))) }
        request(client) { result in DispatchQueue.main.async { completion(result) } }
    }

    func searchAllMaps(query: String, completion: @escaping (Result<[SearchResultItem], MindmapAPIError>) -> Void) {
        if isDemoMode { return completion(.success(demoStore.searchAllMaps(query: query))) }
        ask(completion) { $0.searchAllMaps(query: query, completion: $1) }
    }

    func listHistory(completion: @escaping (Result<[HistoryVersionInfo], MindmapAPIError>) -> Void) {
        let mapId = currentDocument.id
        if isDemoMode { return completion(.success(demoStore.listHistory(mapId: mapId))) }
        ask(completion) { $0.listHistory(mapId: mapId, completion: $1) }
    }

    func fetchHistoryVersion(versionId: String, completion: @escaping (Result<MindmapDocument, MindmapAPIError>) -> Void) {
        let mapId = currentDocument.id
        if isDemoMode {
            let version = demoStore.getHistoryVersion(mapId: mapId, versionId: versionId)
            return completion(version.map { .success($0) } ?? .failure(.notFound(versionId)))
        }
        ask(completion) { $0.fetchHistoryVersion(mapId: mapId, versionId: versionId, completion: $1) }
    }

    /// Brings back an older version as a normal change, so that undo works. What is unsent goes out first:
    /// the server then has the present state as a version too.
    func restoreVersion(_ version: MindmapDocument, completion: @escaping (_ problem: String?) -> Void) {
        let mapId = currentDocument.id
        let apply = { [weak self] in
            guard let self = self, self.currentDocument.id == mapId else { return completion(nil) }
            var restored = version
            restored.id = mapId
            restored.revision = self.currentDocument.revision
            restored.createdAt = self.currentDocument.createdAt
            restored.updatedAt = MindmapIdentifiers.isoTimestamp()
            self.applyDocumentEdit(MindmapOperations.ensureMinimumNodeSizes(in: restored))
            self.postUndoToast(message: "Stand von \(MindmapIdentifiers.formatGermanMoment(version.updatedAt)) wiederhergestellt")
            completion(nil)
        }
        guard let saver = session?.saver else { return apply() }
        saver.flush(mapId: mapId) { done in
            if done { apply() } else { completion("Erst möglich, wenn alles übertragen ist.") }
        }
    }

    /// Brings back a lost branch from an older version as a single undoable edit (S6-06 / DESIGN.md §8.2a).
    func restoreBranch(from version: MindmapDocument, nodeId: String) {
        let next = VersionCompare.restoreBranch(into: currentDocument, from: version, nodeId: nodeId)
        guard next != currentDocument else { return }
        applyDocumentEdit(next, select: nodeId, actionName: "Ast zurückholen")
        postUndoToast(message: "Ast zurückgeholt")
    }

    func importDocument(_ doc: MindmapDocument, skippedCount: Int = 0, completion: ((MindmapDocument) -> Void)? = nil) {
        sendOpenChanges()
        openRequest += 1
        openingMapId = nil
        let request = openRequest
        let toastText: (MindmapDocument) -> String = { created in
            let count = created.nodes.count
            let base = "„\(created.title)“ importiert, \(count) Knoten"
            if skippedCount > 0 {
                let what = skippedCount == 1 ? "1 Querverbindung übersprungen" : "\(skippedCount) Querverbindungen übersprungen"
                return "\(base) (\(what))"
            }
            return base
        }
        if isDemoMode {
            let stored = demoStore.importMap(doc)
            mapSummaries = demoStore.listMaps()
            setCurrentDocument(stored, resetHistory: true)
            postToast(message: toastText(stored), actionTitle: nil, action: nil)
            notifyChange()
            completion?(stored)
            return
        }
        ask({ [weak self] (result: Result<EncodedMap, MindmapAPIError>) in
            guard let self = self else { return }
            switch result {
            case .success(let answer):
                let created = answer.document
                if self.openRequest == request { self.showFromServer(answer) }
                self.loadLists()
                self.postToast(message: toastText(created), actionTitle: nil, action: nil)
                self.notifyChange()
                completion?(created)
            case .failure(let error):
                self.postToast(message: error.userText("Der Import hat nicht geklappt."), actionTitle: nil, action: nil)
            }
        }) { $0.createMap(title: doc.title, id: doc.id, map: EncodedMap(doc), completion: $1) }
    }

    func downloadAllMapsZip(completion: @escaping (Result<URL, MindmapAPIError>) -> Void) {
        if isDemoMode {
            completion(.failure(.network("Sicherung aller Mindmaps erfordert eine Server-Verbindung.")))
            return
        }
        guard let client = apiClient else {
            completion(.failure(.invalidURL(serverURLString)))
            return
        }
        client.downloadAllMapsZip { result in
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func undo() {
        freshlyCreatedNodeId = nil
        guard let step = history.undoWithSelection() else { return }
        changeCount += 1
        currentDocument = step.value
        if let sel = step.selection, step.value.nodes[sel] != nil {
            selectedNodeId = sel
            lastSelectedNodeId = sel
        } else if let sel = selectedNodeId, step.value.nodes[sel] == nil {
            selectedNodeId = step.value.rootId
            lastSelectedNodeId = step.value.rootId
        }
        if let linkId = selectedLinkId, !step.value.crossLinks.contains(where: { $0.id == linkId }) {
            selectedLinkId = nil
        }
        saveCurrentDocument()
        notifyChange()
    }

    func redo() {
        freshlyCreatedNodeId = nil
        guard let step = history.redoWithSelection() else { return }
        changeCount += 1
        currentDocument = step.value
        if let sel = step.selection, step.value.nodes[sel] != nil {
            selectedNodeId = sel
            lastSelectedNodeId = sel
        } else if let sel = selectedNodeId, step.value.nodes[sel] == nil {
            selectedNodeId = step.value.rootId
            lastSelectedNodeId = step.value.rootId
        }
        if let linkId = selectedLinkId, !step.value.crossLinks.contains(where: { $0.id == linkId }) {
            selectedLinkId = nil
        }
        saveCurrentDocument()
        notifyChange()
    }

    // MARK: - Changes the Server Does Not Take (DESIGN.md §8.1)

    /// Copies keep their id over several attempts, so that a lost answer does not lead to a second copy.
    private var copyIds: [String: String] = [:]

    private func createCopy(
        of version: MindmapDocument,
        title: String,
        completion: @escaping (Result<EncodedMap, MindmapAPIError>) -> Void
    ) {
        guard let client = apiClient else { return completion(.failure(.invalidURL(serverURLString))) }
        let key = "\(title) \(MapFingerprint.of(version))"
        let id = copyIds[key] ?? MindmapIdentifiers.generateId(prefix: "map")
        copyIds[key] = id
        let finish: (Result<EncodedMap, MindmapAPIError>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        client.createMap(title: title, id: id, map: EncodedMap(version)) { result in
            if case .failure(.alreadyExists) = result {
                client.getMap(id: id, completion: finish)
            } else {
                finish(result)
            }
        }
    }

    /// The open map was deleted elsewhere: keeps the version on this Mac as a new map.
    func saveOpenMapAsNew(completion: @escaping (_ problem: String?) -> Void) {
        let local = currentDocument
        createCopy(of: local, title: local.title) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let created):
                self.forgetMap(id: local.id)
                if self.currentDocument.id == local.id { self.showFromServer(created) }
                self.loadLists()
                self.notifyChange()
                completion(nil)
            case .failure(let error):
                completion(error.userText("Das hat nicht geklappt."))
            }
        }
    }

    /// Drops the open map with everything unsent. Only for a decision of the user.
    func discardOpenMap() {
        forgetMap(id: currentDocument.id)
        closeMap(showing: .loading)
        openStartMap()
        loadLists()
        notifyChange()
    }

    /// `completion` gets nil if everything has arrived.
    func retrySaving(completion: @escaping (_ problem: String?) -> Void) {
        guard let saver = session?.saver else { return completion(nil) }
        let mapId = currentDocument.id
        saver.flush(mapId: mapId) { done in
            completion(done ? nil : saver.state(mapId: mapId).error?.userText("Der Server nimmt diese Fassung nicht an.") ?? "Das hat nicht geklappt.")
        }
    }

    // MARK: - Autosave & Conflict Resolution

    private func saveCurrentDocument() {
        if isDemoMode {
            let saved = demoStore.saveMap(currentDocument)
            currentDocument.revision = saved.revision
            history.replaceCurrent(currentDocument)
            // The map that was just changed is the newest.
            let summary = demoStore.summary(of: currentDocument)
            mapSummaries = [summary] + mapSummaries.filter { $0.id != summary.id }
        } else {
            session?.saver.change(currentDocument)
        }
    }

    /// Leaving a map must not wait for the pause after typing.
    private func sendOpenChanges() {
        session?.saver.flush(mapId: currentDocument.id)
        waitUntilStored()
    }

    /// Changes are written in the background. Before anything that could end or freeze the app, and when
    /// leaving a map, they have to be on the disk.
    func waitUntilStored() {
        session?.saver.waitUntilStored()
    }

    /// Memory is getting short. Everything dropped here comes back from the disk or the server when it is needed.
    func releaseMemory() {
        images.releaseMemory()
        session?.cache.forgetRecent(except: currentDocument.id)
    }

    /// The user goes to another app or the Mac falls asleep: nothing waits for the pause after typing any more.
    func leaveForeground() {
        session?.saver.sendNewChanges()
        waitUntilStored()
    }

    /// Sends what is left, but nobody waits longer than two seconds: the rest is stored on this Mac and
    /// goes out on the next start. `completion` gets false if something could not even be stored.
    func finishBeforeQuitting(completion: @escaping (_ isSafe: Bool) -> Void) {
        guard let saver = session?.saver else {
            // Drafts of a server that was left before.
            DraftCache.finishWriting()
            completion(true)
            return
        }
        var isFinished = false
        let finish = {
            guard !isFinished else { return }
            isFinished = true
            saver.waitUntilStored()
            completion(!saver.hasUnsecured)
        }
        saver.flushAll { _ in finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: finish)
    }

    private func currentSaveStatus() -> SaveStatus {
        guard let session = session else { return .demo }
        let state = session.saver.state(mapId: currentDocument.id)
        return .server(state.status, savedAt: savedAt, error: state.error)
    }

    /// Maps that were left are still being sent, but only the open one shows its status.
    private func handleSaveState(_ state: MapSaveState, saved: EncodedMap?) {
        if let answer = saved {
            let saved = answer.document
            if saved.id == currentDocument.id {
                savedAt = Date()
                currentDocument.revision = saved.revision
                history.replaceCurrent(currentDocument)
                if saved.revision == 1 && saved.nodes.values.contains(where: { !$0.attachments.isEmpty }) {
                    images.forgetUnreadable()
                    notifyChange()
                }
            }
            serverMaps = MapList.updating(serverMaps, with: saved)
            session?.cache.save(answer)
            if listProblem != nil { checkServer(resending: false) }
        }
        let listed = mapSummaries
        if saved != nil || session?.saver.waiting().map(ListedChange.init) != listedChanges { updateMapList() }
        // While typing, the change of the document updates everything anyway.
        if saved != nil, !listed.elementsEqual(mapSummaries, by: { $0.id == $1.id && $0.title == $1.title && $0.nodeCount == $1.nodeCount }) {
            notifyChange()
        }
        if state.mapId == currentDocument.id { refreshSaveStatus() }
    }

    private func refreshSaveStatus() {
        let before = saveStatus
        saveStatus = currentSaveStatus()
        guard saveStatus != before else { return }
        NotificationCenter.default.post(name: Self.saveStatusNotification, object: self)
    }

    /// The conflict of the open map.
    var currentConflict: MapConflict? {
        return session?.saver.state(mapId: currentDocument.id).conflict
    }

    enum ConflictResolution {
        case keepBoth
        case keepMine
        case useServer
    }

    private static let otherChanged = "Die andere Fassung wurde gerade noch geändert. Bitte noch einmal wählen."

    /// Loads the other version again. `changed` is true if the dialog has to show something else now.
    func refreshConflict(completion: @escaping (Result<Bool, MindmapAPIError>) -> Void) {
        guard let saver = session?.saver else { return completion(.success(false)) }
        saver.refreshConflict(mapId: currentDocument.id, completion: completion)
    }

    /// Nothing is ever decided about a version the user has not seen, and nothing is given up before it
    /// is safe. `completion` gets nil if there is nothing left to decide, otherwise the problem.
    func resolveConflict(_ resolution: ConflictResolution, completion: @escaping (_ problem: String?) -> Void) {
        refreshConflict { [weak self] result in
            guard let self = self else { return }
            guard let conflict = self.currentConflict else { return completion(nil) }
            switch result {
            case .failure(let error): completion(error.userText("Das hat nicht geklappt."))
            case .success(true): completion(Self.otherChanged)
            case .success(false):
                switch resolution {
                case .keepBoth: self.keepBoth(conflict, completion: completion)
                case .keepMine: self.keepMine(conflict, completion: completion)
                case .useServer: self.useServer(conflict, completion: completion)
                }
            }
        }
    }

    /// This version stays open, the other one becomes a new map.
    private func keepBoth(_ conflict: MapConflict, completion: @escaping (_ problem: String?) -> Void) {
        let other = conflict.details.serverMap
        createCopy(of: other, title: "\(other.title) (andere Fassung, \(MindmapIdentifiers.formatGermanShortDate()))") { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                completion(error.userText("Die Kopie konnte nicht gespeichert werden."))
            case .success(let copy):
                self.keepLocal(conflict, completion: completion) { _ in
                    self.postToast(message: "Beide Fassungen gespeichert", actionTitle: "Kopie öffnen") { [weak self] in
                        self?.openMap(id: copy.document.id)
                    }
                }
            }
        }
    }

    private func keepMine(_ conflict: MapConflict, completion: @escaping (_ problem: String?) -> Void) {
        keepLocal(conflict, completion: completion) { [weak self] hasArrived in
            self?.postToast(
                message: hasArrived
                    ? "Deine Fassung übernommen"
                    : "Deine Fassung wird übertragen, sobald der Server erreichbar ist",
                actionTitle: nil,
                action: nil
            )
        }
    }

    private func keepLocal(
        _ conflict: MapConflict,
        completion: @escaping (_ problem: String?) -> Void,
        report: @escaping (_ hasArrived: Bool) -> Void
    ) {
        guard let saver = session?.saver else { return completion(nil) }
        saver.keepLocal(mapId: conflict.mapId) { [weak self] hasArrived in
            guard saver.state(mapId: conflict.mapId).conflict == nil else { return completion(Self.otherChanged) }
            report(hasArrived)
            self?.loadLists()
            completion(nil)
        }
    }

    /// The version on this Mac goes to the trash first. If that fails, nothing is given up.
    private func useServer(_ conflict: MapConflict, completion: @escaping (_ problem: String?) -> Void) {
        let local = conflict.localDocument
        createCopy(of: local, title: "\(local.title) (verworfen, \(MindmapIdentifiers.formatGermanShortDate()))") { [weak self] result in
            guard let self = self, let session = self.session else { return }
            let failed: (MindmapAPIError) -> Void = {
                completion($0.userText("Deine Fassung konnte nicht in den Papierkorb gelegt werden."))
            }
            switch result {
            case .failure(let error): failed(error)
            case .success(let backup):
                session.client.deleteMap(id: backup.document.id) { result in
                    DispatchQueue.main.async {
                        if case .failure(let error) = result { return failed(error) }
                        session.saver.discard(mapId: conflict.mapId)
                        if self.currentDocument.id == conflict.mapId {
                            self.showFromServer(EncodedMap(conflict.details.serverMap))
                            self.notifyChange()
                        }
                        self.loadLists()
                        self.postToast(message: "Andere Fassung übernommen. Deine liegt im Papierkorb.", actionTitle: nil, action: nil)
                        completion(nil)
                    }
                }
            }
        }
    }

    // MARK: - Notifications

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    func postToast(message: String, actionTitle: String?, action: (() -> Void)?) {
        var info: [String: Any] = ["message": message]
        if let title = actionTitle { info["actionTitle"] = title }
        if let action = action { info["action"] = ToastAction(action) }
        NotificationCenter.default.post(name: Self.toastNotification, object: self, userInfo: info)
    }

    /// "Rückgängig" in a toast only means the change it reports, so it ends with the next one.
    private func postUndoToast(message: String) {
        let reported = changeCount
        let action = ToastAction(
            { [weak self] in self?.undo() },
            isValid: { [weak self] in self?.changeCount == reported }
        )
        NotificationCenter.default.post(name: Self.toastNotification, object: self, userInfo: [
            "message": message,
            "actionTitle": "Rückgängig",
            "action": action
        ])
    }
}

/// For `EfficiencyProbe`.
extension AppState {
    /// Nothing is being opened, saved or loaded any more.
    var isQuiet: Bool { openingMapId == nil && session?.saver.waiting().isEmpty != false && !images.isLoading }
    var cachedMapNodeCounts: [Int] { session?.cache.recentNodeCounts ?? [] }
}
