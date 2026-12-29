import AppKit
import Foundation
import MindmapCore

enum SaveStatus: Equatable {
    /// Demo maps live in memory only.
    case demo
    case server(MapSaveStatus, savedAt: Date?, error: MindmapAPIError?)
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
    }

    private let demoStore = DemoStore()

    private var assetDataCache: [String: Data] = [:]
    private var assetImageCache: [String: NSImage] = [:]
    private var inFlightAssetKeys: Set<String> = []
    private(set) var paperlessBaseURLString: String = "https://paperless.pi"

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
    /// The last answer of the server.
    private var serverMaps: [MapSummary] = []
    private(set) var trashItems: [TrashItem] = []
    private(set) var currentDocument: MindmapDocument
    private(set) var history: UndoHistory<MindmapDocument>
    private(set) var selectedNodeId: String?
    private(set) var saveStatus: SaveStatus = .demo

    /// Late answers must not open or list anything any more: only the last request counts.
    private var openRequest = 0
    private var listRequest = 0
    private var savedAt: Date?
    /// Counts what happens to the document on screen.
    private var changeCount = 0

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

        startSession()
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
        startSession()
        mapSummaries = demoStore.listMaps()
        trashItems = demoStore.listTrash()
        if let mechanik = demoStore.getMap(id: "demo-mechanik-1") {
            setCurrentDocument(mechanik, resetHistory: true)
            selectedNodeId = "b_dyn"
        }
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
        sendOpenChanges()
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        serverURLString = trimmed.isEmpty ? MindmapAPIClient.defaultBaseURLString : trimmed
        isDemoMode = demoMode
        UserDefaults.standard.set(serverURLString, forKey: Keys.serverURL)
        UserDefaults.standard.set(isDemoMode, forKey: Keys.demoMode)
        startSession()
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

    /// The previous session sends once more and then only keeps its changes on this Mac.
    private func startSession() {
        session?.saver.close()
        session = isDemoMode ? nil : ServerSession(address: serverURLString)
        serverMaps = []
        openRequest += 1
        listRequest += 1
        session?.saver.onChange = { [weak self] state, saved in
            self?.handleSaveState(state, saved: saved)
        }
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
            notifyChange()
            return
        }

        guard let session = session else {
            postToast(message: "Ungültige Server-Adresse.", actionTitle: nil, action: nil)
            notifyChange()
            return
        }

        session.saver.resume()
        updateMapList()

        listRequest += 1
        let request = listRequest
        session.client.listMaps { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.listRequest == request else { return }
                switch result {
                case .success(let maps):
                    self.serverMaps = maps
                    self.updateMapList()
                    if let first = self.mapSummaries.first {
                        self.openMap(id: first.id)
                    } else {
                        self.createNewMap(title: "Meine erste Mindmap")
                    }
                case .failure(let err):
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

    // MARK: - Map Lifecycle

    /// `completion` runs once after the map has really been opened (server answers take their time).
    func openMap(id: String, selecting nodeId: String? = nil, completion: (() -> Void)? = nil) {
        sendOpenChanges()
        openRequest += 1

        guard let session = session else {
            guard isDemoMode, let doc = demoStore.getMap(id: id) else { return }
            setCurrentDocument(doc, resetHistory: true)
            selectIfPresent(nodeId)
            notifyChange()
            completion?()
            return
        }

        // Unsent changes come first, also while they are being sent right now. If the map was changed
        // elsewhere in the meantime, sending them reports the conflict.
        func openUnsent() -> Bool {
            guard let unsent = session.saver.unsent(mapId: id) else { return false }
            setCurrentDocument(unsent, resetHistory: true)
            selectIfPresent(nodeId)
            notifyChange()
            completion?()
            session.saver.flush(mapId: id)
            return true
        }
        if openUnsent() { return }

        let request = openRequest
        session.client.getMap(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.openRequest == request else { return }
                switch result {
                case .success(let document):
                    if openUnsent() { return }
                    self.showFromServer(document)
                    self.selectIfPresent(nodeId)
                    self.notifyChange()
                    completion?()
                case .failure(let err):
                    self.postToast(message: err.localizedDescriptionGerman, actionTitle: nil, action: nil)
                }
            }
        }
    }

    /// Shows a version the server has right now, as a map without unsent changes.
    private func showFromServer(_ document: MindmapDocument) {
        session?.saver.track(mapId: document.id, revision: document.revision)
        savedAt = MindmapIdentifiers.parseISOTimestamp(document.updatedAt)
        setCurrentDocument(document, resetHistory: true)
    }

    /// A new map is on screen at once and goes to the server in the background.
    func createNewMap(title: String = "Neue Mindmap", completion: ((MindmapDocument) -> Void)? = nil) {
        sendOpenChanges()
        openRequest += 1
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
        let quickTitle = "Schnellnotizen"
        if let existing = mapSummaries.first(where: { $0.title == quickTitle }) {
            if currentDocument.id == existing.id {
                if let added = addChild(to: currentDocument.rootId, text: "Neue Notiz") {
                    completion?(added)
                }
                return
            }
            openMap(id: existing.id) { [weak self] in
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

        guard let session = session else { return }
        // What is still unsent belongs into the trash with the rest of the map.
        session.saver.flush(mapId: id) { [weak self] isComplete in
            guard let self = self else { return }
            guard isComplete else {
                self.postToast(
                    message: "Noch nicht übertragene Änderungen. Bitte öffne die Mindmap zuerst.",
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
                    session.saver.discard(mapId: id)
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

        sendOpenChanges()
        openRequest += 1
        let request = openRequest
        apiClient?.restoreTrash(id: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let restored):
                    if self.openRequest == request { self.showFromServer(restored.map) }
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
        listRequest += 1
        let request = listRequest
        apiClient?.listMaps { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.listRequest == request else { return }
                if case .success(let maps) = result {
                    self.serverMaps = maps
                    self.updateMapList()
                    self.notifyChange()
                }
            }
        }
    }

    private func updateMapList() {
        guard let session = session else { return }
        mapSummaries = MapList.merged(serverMaps, waiting: session.saver.waiting())
    }

    // MARK: - Demo Mode

    /// Maps that are lost when the app quits.
    var changedDemoMaps: [MindmapDocument] {
        return demoStore.changedMaps
    }

    func forgetDemoChanges() {
        demoStore.forgetChanges()
    }

    // MARK: - Editing & Undo/Redo

    func selectNode(_ nodeId: String?) {
        selectedNodeId = nodeId
        notifyChange()
    }

    private func selectIfPresent(_ nodeId: String?) {
        if let nodeId = nodeId, currentDocument.nodes[nodeId] != nil { selectedNodeId = nodeId }
    }

    /// Called while the previous document is still there: last chance to hand over text being typed.
    var willReplaceDocument: (() -> Void)?

    private func setCurrentDocument(_ doc: MindmapDocument, resetHistory: Bool) {
        willReplaceDocument?()
        if doc.id != currentDocument.id { sendOpenChanges() }
        currentDocument = doc
        changeCount += 1
        saveStatus = currentSaveStatus()
        if resetHistory {
            history.reset(to: doc)
            selectedNodeId = doc.rootId
        }
    }

    func applyDocumentEdit(_ next: MindmapDocument, select newSelection: String? = nil) {
        guard next != currentDocument else { return }
        history.push(next)
        currentDocument = next
        changeCount += 1
        if let sel = newSelection {
            selectedNodeId = sel
        } else if let sel = selectedNodeId, next.nodes[sel] == nil {
            selectedNodeId = next.rootId
        }
        saveCurrentDocument()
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
        // Editors also report text that was only looked at.
        guard currentDocument.nodes[nodeId]?.text != text else { return }
        let next = MindmapOperations.renameNode(in: currentDocument, nodeId: nodeId, text: text)
        applyDocumentEdit(next)
    }

    func renameCurrentMap(title: String) {
        guard title != currentDocument.title else { return }
        let next = MindmapOperations.renameMap(in: currentDocument, title: title)
        applyDocumentEdit(next)
    }

    func deleteNode(_ nodeId: String) {
        let result = MindmapOperations.deleteNode(in: currentDocument, nodeId: nodeId)
        guard result.deletedCount > 0 else { return }
        applyDocumentEdit(result.document, select: result.nextSelectionId)
        if result.deletedCount > 1 {
            let childrenCount = result.deletedCount - 1
            postUndoToast(message: "Knoten und \(childrenCount) Unterknoten gelöscht")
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

    // MARK: - Etappe 3: Attachments (Images & Editable SVG Sketches)

    private func assetCacheKey(mapId: String, filename: String) -> String {
        "\(mapId)/\(filename)"
    }

    func cachedImage(mapId: String, attachment: NodeAttachment) -> NSImage? {
        let key = assetCacheKey(mapId: mapId, filename: attachment.filename)
        if let img = assetImageCache[key] { return img }

        if let data = assetDataCache[key] ?? demoStore.loadAssetData(mapId: mapId, filename: attachment.filename) {
            if let decoded = decodeImage(data: data, attachment: attachment) {
                assetImageCache[key] = decoded
                return decoded
            }
        }

        if !isDemoMode && !inFlightAssetKeys.contains(key) {
            inFlightAssetKeys.insert(key)
            apiClient?.fetchAssetData(mapId: mapId, filename: attachment.filename) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.inFlightAssetKeys.remove(key)
                    if case .success(let data) = result {
                        self.assetDataCache[key] = data
                        if let img = self.decodeImage(data: data, attachment: attachment) {
                            self.assetImageCache[key] = img
                            self.notifyChange()
                        }
                    }
                }
            }
        }
        return nil
    }

    func loadSketchSVG(mapId: String, attachment: NodeAttachment, completion: @escaping (String?) -> Void) {
        let key = assetCacheKey(mapId: mapId, filename: attachment.filename)
        if let data = assetDataCache[key] ?? demoStore.loadAssetData(mapId: mapId, filename: attachment.filename),
           let svg = String(data: data, encoding: .utf8) {
            completion(svg)
            return
        }
        guard !isDemoMode else {
            completion(nil)
            return
        }
        apiClient?.fetchAssetData(mapId: mapId, filename: attachment.filename) { [weak self] result in
            DispatchQueue.main.async {
                if case .success(let data) = result {
                    self?.assetDataCache[key] = data
                    completion(String(data: data, encoding: .utf8))
                } else {
                    completion(nil)
                }
            }
        }
    }

    private func decodeImage(data: Data, attachment: NodeAttachment) -> NSImage? {
        if attachment.type == .sketch || attachment.mimeType == "image/svg+xml" {
            if let svg = String(data: data, encoding: .utf8),
               let rendered = SketchSVGCodec.renderImage(svg: svg) {
                return rendered
            }
        }
        return NSImage(data: data)
    }

    func attachImage(to nodeId: String, data: Data, filename: String, mimeType: String, size: NSSize?) {
        let mapId = currentDocument.id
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
            let key = assetCacheKey(mapId: mapId, filename: storedName)
            assetDataCache[key] = data
            if let img = NSImage(data: data) { assetImageCache[key] = img }
            let next = MindmapOperations.addAttachment(in: currentDocument, nodeId: nodeId, attachment: att)
            applyDocumentEdit(next)
            postToast(message: "Bild angehängt", actionTitle: nil, action: nil)
            return
        }

        whenOnServer(mapId: mapId) { [weak self] client, problem in
            guard let client = client else {
                self?.postToast(message: problem ?? "", actionTitle: nil, action: nil)
                return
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
                    self?.handleUploadedImage(result, data: data, mapId: mapId, nodeId: nodeId)
                }
            }
        }
    }

    private func handleUploadedImage(
        _ result: Result<AssetUploadResult, MindmapAPIError>,
        data: Data,
        mapId: String,
        nodeId: String
    ) {
        switch result {
        case .success(let uploaded):
            let key = assetCacheKey(mapId: mapId, filename: uploaded.attachment.filename)
            assetDataCache[key] = data
            if let img = NSImage(data: data) { assetImageCache[key] = img }
            // Every map has a "root" node: never attach to a map opened during the upload.
            guard currentDocument.id == mapId else {
                postToast(message: "Hochgeladen, aber nicht angehängt: Die Mindmap wurde gewechselt.", actionTitle: nil, action: nil)
                return
            }
            applyDocumentEdit(MindmapOperations.addAttachment(in: currentDocument, nodeId: nodeId, attachment: uploaded.attachment))
            postToast(message: "Bild hinzugefügt", actionTitle: nil, action: nil)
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
        completion: @escaping (_ problem: String?) -> Void
    ) {
        let mapId = currentDocument.id
        let data = Data(svg.utf8)
        let attach: (NodeAttachment) -> Void = { [weak self] attachment in
            guard let self = self, self.currentDocument.id == mapId else { return }
            let key = self.assetCacheKey(mapId: mapId, filename: attachment.filename)
            self.assetDataCache[key] = data
            self.assetImageCache[key] = SketchSVGCodec.renderImage(svg: svg)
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

        whenOnServer(mapId: mapId) { client, problem in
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
    private func whenOnServer(mapId: String, _ body: @escaping (_ client: MindmapAPIClient?, _ problem: String?) -> Void) {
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
        let mapId = currentDocument.id
        let key = assetCacheKey(mapId: mapId, filename: attachment.filename)
        assetDataCache.removeValue(forKey: key)
        assetImageCache.removeValue(forKey: key)
        if isDemoMode {
            demoStore.deleteAssetData(mapId: mapId, filename: attachment.filename)
        } else {
            apiClient?.deleteAsset(mapId: mapId, filename: attachment.filename) { _ in }
        }
        let next = MindmapOperations.removeAttachment(in: currentDocument, nodeId: nodeId, attachmentId: attachment.id)
        applyDocumentEdit(next)
    }

    // MARK: - Etappe 4: Paperless-ngx Links

    func addPaperlessLink(to nodeId: String, link: PaperlessLink) {
        let next = MindmapOperations.addPaperlessLink(in: currentDocument, nodeId: nodeId, link: link)
        applyDocumentEdit(next)
    }

    func removePaperlessLink(from nodeId: String, documentId: Int) {
        let next = MindmapOperations.removePaperlessLink(in: currentDocument, nodeId: nodeId, documentId: documentId)
        applyDocumentEdit(next)
    }

    func searchPaperless(query: String, completion: @escaping (PaperlessSearchResponse) -> Void) {
        if isDemoMode {
            let res = demoStore.searchDemoPaperless(query: query)
            paperlessBaseURLString = res.baseUrl
            completion(res)
            return
        }
        guard let client = apiClient else {
            completion(PaperlessSearchResponse(
                configured: false,
                reachable: false,
                baseUrl: paperlessBaseURLString,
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
                    self.paperlessBaseURLString = resp.baseUrl
                    completion(resp)
                case .failure(let err):
                    completion(PaperlessSearchResponse(
                        configured: false,
                        reachable: false,
                        baseUrl: self.paperlessBaseURLString,
                        results: [],
                        error: err.localizedDescriptionGerman
                    ))
                }
            }
        }
    }

    func paperlessDetailsURL(for documentId: Int) -> URL? {
        var base = paperlessBaseURLString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/documents/\(documentId)/details")
    }

    // MARK: - Etappe 5: Global Search, Import/Export, History & ZIP

    func searchAllMaps(query: String, completion: @escaping ([SearchResultItem]) -> Void) {
        if isDemoMode {
            completion(demoStore.searchAllMaps(query: query))
            return
        }
        apiClient?.searchAllMaps(query: query) { result in
            DispatchQueue.main.async {
                if case .success(let items) = result {
                    completion(items)
                } else {
                    completion([])
                }
            }
        }
    }

    func listHistory(completion: @escaping ([HistoryVersionInfo]) -> Void) {
        let mapId = currentDocument.id
        if isDemoMode {
            completion(demoStore.listHistory(mapId: mapId))
            return
        }
        apiClient?.listHistory(mapId: mapId) { result in
            DispatchQueue.main.async {
                if case .success(let versions) = result {
                    completion(versions)
                } else {
                    completion([])
                }
            }
        }
    }

    func fetchHistoryVersion(versionId: String, completion: @escaping (MindmapDocument?) -> Void) {
        let mapId = currentDocument.id
        if isDemoMode {
            completion(demoStore.getHistoryVersion(mapId: mapId, versionId: versionId))
            return
        }
        apiClient?.fetchHistoryVersion(mapId: mapId, versionId: versionId) { result in
            DispatchQueue.main.async {
                if case .success(let doc) = result {
                    completion(doc)
                } else {
                    completion(nil)
                }
            }
        }
    }

    func restoreHistoryVersion(versionId: String, completion: @escaping (Bool) -> Void) {
        let mapId = currentDocument.id
        if isDemoMode {
            guard let restored = demoStore.restoreHistoryVersion(mapId: mapId, versionId: versionId) else {
                completion(false)
                return
            }
            setCurrentDocument(restored, resetHistory: true)
            mapSummaries = demoStore.listMaps()
            postToast(message: "Stand wiederhergestellt (Revision \(restored.revision))", actionTitle: nil, action: nil)
            notifyChange()
            completion(true)
            return
        }
        apiClient?.restoreHistoryVersion(mapId: mapId, versionId: versionId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let restored):
                    if self.currentDocument.id == mapId { self.showFromServer(restored) }
                    self.refreshMapListOnly()
                    self.postToast(message: "Stand wiederhergestellt (Revision \(restored.revision))", actionTitle: nil, action: nil)
                    self.notifyChange()
                    completion(true)
                case .failure(let err):
                    self.postToast(message: err.localizedDescriptionGerman, actionTitle: nil, action: nil)
                    completion(false)
                }
            }
        }
    }

    func importDocument(_ doc: MindmapDocument, completion: ((MindmapDocument) -> Void)? = nil) {
        sendOpenChanges()
        openRequest += 1
        if isDemoMode {
            let stored = demoStore.importMap(doc)
            mapSummaries = demoStore.listMaps()
            setCurrentDocument(stored, resetHistory: true)
            postToast(message: "„\(stored.title)“ importiert", actionTitle: nil, action: nil)
            notifyChange()
            completion?(stored)
            return
        }
        apiClient?.createMap(title: doc.title, id: doc.id, map: doc) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let created):
                    self.showFromServer(created)
                    self.refreshMapListOnly()
                    self.postToast(message: "„\(created.title)“ importiert", actionTitle: nil, action: nil)
                    self.notifyChange()
                    completion?(created)
                case .failure(let err):
                    self.postToast(message: err.localizedDescriptionGerman, actionTitle: nil, action: nil)
                }
            }
        }
    }

    func downloadAllMapsZip(completion: @escaping (Result<Data, MindmapAPIError>) -> Void) {
        if isDemoMode {
            completion(.failure(.network("ZIP-Sicherung aller Maps erfordert eine Server-Verbindung.")))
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
        guard let previous = history.undo() else { return }
        changeCount += 1
        currentDocument = previous
        if let sel = selectedNodeId, previous.nodes[sel] == nil {
            selectedNodeId = previous.rootId
        }
        saveCurrentDocument()
        notifyChange()
    }

    func redo() {
        guard let next = history.redo() else { return }
        changeCount += 1
        currentDocument = next
        if let sel = selectedNodeId, next.nodes[sel] == nil {
            selectedNodeId = next.rootId
        }
        saveCurrentDocument()
        notifyChange()
    }

    // MARK: - Autosave & Conflict Resolution

    private func saveCurrentDocument() {
        if isDemoMode {
            let saved = demoStore.saveMap(currentDocument)
            currentDocument.revision = saved.revision
            history.replaceCurrent(currentDocument)
            mapSummaries = demoStore.listMaps()
        } else {
            session?.saver.change(currentDocument)
        }
    }

    /// Leaving a map must not wait for the pause after typing.
    private func sendOpenChanges() {
        session?.saver.flush(mapId: currentDocument.id)
    }

    /// Sends what is left, but nobody waits longer than two seconds: the rest is stored on this Mac and
    /// goes out on the next start. `completion` gets false if something could not even be stored.
    func finishBeforeQuitting(completion: @escaping (_ isSafe: Bool) -> Void) {
        guard let saver = session?.saver else {
            completion(true)
            return
        }
        var isFinished = false
        let finish = {
            guard !isFinished else { return }
            isFinished = true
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
    private func handleSaveState(_ state: MapSaveState, saved: MindmapDocument?) {
        if let saved = saved {
            if saved.id == currentDocument.id {
                savedAt = Date()
                currentDocument.revision = saved.revision
                history.replaceCurrent(currentDocument)
            }
            serverMaps = MapList.updating(serverMaps, with: saved)
        }
        let listed = mapSummaries
        updateMapList()
        // While typing, the change of the document updates everything anyway.
        if saved != nil, !listed.elementsEqual(mapSummaries, by: { $0.id == $1.id && $0.title == $1.title && $0.nodeCount == $1.nodeCount }) {
            notifyChange()
        }
        guard state.mapId == currentDocument.id else { return }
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

    func resolveConflict(_ resolution: ConflictResolution, conflict: MapConflict) {
        guard let session = session else { return }
        switch resolution {
        case .keepBoth:
            // Save the other version as a copy ("Titel (andere Fassung, 29.12.)"), then keep this one.
            let other = conflict.details.serverMap
            let title = "\(other.title) (andere Fassung, \(MindmapIdentifiers.formatGermanShortDate()))"
            session.client.createMap(title: title, id: MindmapIdentifiers.generateId(prefix: "map"), map: other) { result in
                DispatchQueue.main.async {
                    if case .success = result { session.saver.keepLocal(mapId: conflict.mapId) { _ in } }
                }
            }

        case .keepMine:
            session.saver.keepLocal(mapId: conflict.mapId) { _ in }

        case .useServer:
            session.saver.discard(mapId: conflict.mapId)
            if currentDocument.id == conflict.mapId {
                showFromServer(conflict.details.serverMap)
                notifyChange()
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
