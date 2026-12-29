import Foundation

/// Why the last attempt to reach the server failed.
public enum SaveProblem: Equatable {
    /// No answer at all.
    case offline
    /// The server answered with an error, the next attempt follows.
    case retrying
    /// The server rejects this version, trying again does not help.
    case failed
    /// The map no longer exists on the server.
    case deleted
}

/// Texts and rules in DESIGN.md §8.1, the same as in the web app (`apps/web/src/state/mapSaver.ts`).
public enum MapSaveStatus: Equatable, CaseIterable {
    case saved
    case saving
    /// Nothing is waiting, but the server could not be asked for a newer version.
    case disconnected
    /// Stored on this Mac, no connection.
    case offline
    /// Stored on this Mac, the server has an error. The next attempt follows.
    case retrying
    /// Neither on the server nor stored on this Mac (disk full).
    case unsecured
    case failed
    case deleted
    case conflict

    /// These states only end with a decision of the user.
    public var needsDecision: Bool {
        switch self {
        case .conflict, .deleted, .failed, .unsecured: return true
        case .saved, .saving, .disconnected, .offline, .retrying: return false
        }
    }
}

/// Both sides of a conflict. Carries its own map, so a dialog never compares two different maps.
public struct MapConflict: Equatable {
    public let mapId: String
    public let localDocument: MindmapDocument
    public let details: ConflictDetails

    public init(mapId: String, localDocument: MindmapDocument, details: ConflictDetails) {
        self.mapId = mapId
        self.localDocument = localDocument
        self.details = details
    }
}

public struct MapSaveState: Equatable {
    public let mapId: String
    public let status: MapSaveStatus
    public let conflict: MapConflict?
    /// Reason of the last failed attempt.
    public let error: MindmapAPIError?

    public init(mapId: String, status: MapSaveStatus, conflict: MapConflict? = nil, error: MindmapAPIError? = nil) {
        self.mapId = mapId
        self.status = status
        self.conflict = conflict
        self.error = error
    }
}

public struct WaitingMap: Equatable {
    public let document: MindmapDocument
    /// The server does not have this map yet.
    public let isNew: Bool
}

/// The three requests the saver needs. Completions have to arrive on the same queue as all other calls.
public protocol MapTransport: AnyObject {
    typealias Completion = (Result<MindmapDocument, MindmapAPIError>) -> Void

    func save(_ document: MindmapDocument, expectedRevision: Int, completion: @escaping Completion)
    /// Puts a map on the server that was created on this Mac.
    func create(_ document: MindmapDocument, completion: @escaping Completion)
    func load(mapId: String, completion: @escaping Completion)
}

/// Local copies of changes that are not on the server yet. They survive a restart.
public protocol PendingStore: AnyObject {
    /// Returns false if the copy could not be written.
    func save(_ draft: PendingDraft) -> Bool
    func load(mapId: String) -> PendingDraft?
    /// Fingerprints of versions the server may have although no answer came back.
    func saveSent(mapId: String, fingerprints: [String])
    func loadSent(mapId: String) -> [String]
    func clear(mapId: String)
    func list() -> [PendingDraft]
}

/// Time for the saver, replaceable in tests.
public protocol SaverClock: AnyObject {
    var now: TimeInterval { get }
    /// Runs `work` later and returns a function that cancels it.
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void
}

public final class MainQueueClock: SaverClock {
    public init() {}

    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        let item = DispatchWorkItem(block: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }
}

/// Brings local changes to the server, for the open map and for maps that were left or that still wait
/// from an earlier session. Rules: a change is stored locally before anything else, the local copy is
/// only removed once exactly this version is on the server, there is never more than one request per
/// map, and a conflict is never resolved here. Not thread-safe: use it from the main queue only.
public final class MapSaver {
    public static let sendDelay: TimeInterval = 0.45
    public static let maxSendDelay: TimeInterval = 2
    /// Fast saves should not make the status flicker (DESIGN.md §8.1).
    public static let slowAfter: TimeInterval = 0.85
    public static let retryDelays: [TimeInterval] = [2, 5, 15, 60]
    private static let maxSentFingerprints = 30

    /// `saved` is the server's answer if this change of state is a successful save.
    public var onChange: ((_ state: MapSaveState, _ saved: MindmapDocument?) -> Void)?

    private final class Entry {
        let mapId: String
        /// Newest local version, nil if nothing was changed since the map was loaded.
        var document: MindmapDocument?
        /// Server revision the local version is based on.
        var revision: Int
        var isNew = false
        /// Counts local changes; the map is dirty while it is ahead of `syncedVersion`.
        var version = 0
        var syncedVersion = 0
        var sent: [String] = []
        /// Marks our own local copy, see `PendingDraft.stamp`.
        var stamp: String?
        var isSending = false
        /// Called once the running send loop has ended.
        var waiters: [(Bool) -> Void] = []
        var problem: SaveProblem?
        var error: MindmapAPIError?
        /// The newest version is stored on this Mac.
        var isStored = true
        var attempts = 0
        var conflict: ConflictDetails?
        /// The change has been waiting long enough to say so.
        var isSlow = false
        var dirtySince: TimeInterval = 0
        var cancelSend: (() -> Void)?
        var cancelSlow: (() -> Void)?

        init(mapId: String, revision: Int) {
            self.mapId = mapId
            self.revision = revision
        }

        var isDirty: Bool { version != syncedVersion }
        /// After a conflict or for a deleted map every attempt has the same result.
        var canSend: Bool { conflict == nil && problem != .deleted }

        func stopTimers() {
            cancelSend?()
            cancelSlow?()
            cancelSend = nil
            cancelSlow = nil
        }
    }

    private var entries: [String: Entry] = [:]
    private let transport: MapTransport
    private let store: PendingStore
    private let clock: SaverClock

    public init(transport: MapTransport, store: PendingStore, clock: SaverClock = MainQueueClock()) {
        self.transport = transport
        self.store = store
        self.clock = clock
    }

    // MARK: - Changes

    /// Call after loading a map without unsent changes, with the problem if it came from the local cache.
    public func track(mapId: String, revision: Int, problem: SaveProblem? = nil, error: MindmapAPIError? = nil) {
        entries[mapId]?.stopTimers()
        let entry = Entry(mapId: mapId, revision: revision)
        entry.problem = problem
        entry.error = error
        entries[mapId] = entry
    }

    /// Takes over a map that was just created on this Mac and sends it right away. Its id has to be
    /// random, so that no other device ever uses the same one.
    public func create(_ document: MindmapDocument) {
        let entry = Entry(mapId: document.id, revision: document.revision)
        entry.isNew = true
        entries[document.id] = entry
        change(document)
        send(entry)
    }

    public func change(_ document: MindmapDocument) {
        let entry = self.entry(document.id) ?? Entry(mapId: document.id, revision: document.revision)
        entries[document.id] = entry
        if !entry.isDirty {
            entry.dirtySince = clock.now
            entry.cancelSlow?()
            entry.cancelSlow = clock.schedule(after: Self.slowAfter) { [weak self, weak entry] in
                guard let self = self, let entry = entry else { return }
                entry.isSlow = true
                self.notify(entry)
            }
        }
        entry.document = document
        entry.version += 1
        persist(entry)
        if entry.canSend {
            let waited = clock.now - entry.dirtySince
            sendLater(entry, delay: max(0, min(Self.sendDelay, Self.maxSendDelay - waited)))
        }
        notify(entry)
    }

    /// Sends now. `completion` gets true once everything is on the server, false if it did not work.
    public func flush(mapId: String, completion: ((Bool) -> Void)? = nil) {
        guard let entry = self.entry(mapId) else {
            completion?(true)
            return
        }
        send(entry, completion: completion)
    }

    /// Sends whatever is open. `completion` runs after every map had its attempt.
    public func flushAll(completion: ((Bool) -> Void)? = nil) {
        let dirty = entries.values.filter { $0.isDirty && $0.canSend }
        var open = dirty.count
        guard open > 0 else {
            completion?(entries.values.allSatisfy { !$0.isDirty })
            return
        }
        for entry in dirty {
            send(entry) { [weak self] _ in
                open -= 1
                if open == 0 { completion?(self?.entries.values.allSatisfy { !$0.isDirty } ?? true) }
            }
        }
    }

    /// On start, on wake-up and when the connection may be back: send everything that is still waiting.
    public func resume() {
        for draft in store.list() { _ = entry(draft.map.id) }
        for entry in Array(entries.values) {
            entry.attempts = 0
            send(entry)
        }
    }

    /// The server or the mode changed: sends once more, but reports nothing any more.
    public func close() {
        onChange = nil
        flushAll()
        for entry in entries.values { entry.stopTimers() }
        isClosed = true
    }

    private var isClosed = false

    // MARK: - State

    /// The newest local version if the server does not have it yet.
    public func unsent(mapId: String) -> MindmapDocument? {
        guard let entry = self.entry(mapId), entry.isDirty else { return nil }
        return entry.document
    }

    /// False if the map exists only on this Mac so far.
    public func isOnServer(mapId: String) -> Bool {
        return self.entry(mapId)?.isNew != true
    }

    /// The server revision newer changes are based on.
    public func revision(mapId: String) -> Int? {
        return entries[mapId]?.revision
    }

    public func state(mapId: String) -> MapSaveState {
        guard let entry = entries[mapId] else { return MapSaveState(mapId: mapId, status: .saved) }
        var conflict: MapConflict?
        if let details = entry.conflict, let document = entry.document {
            conflict = MapConflict(mapId: mapId, localDocument: document, details: details)
        }
        return MapSaveState(mapId: mapId, status: status(entry), conflict: conflict, error: entry.error)
    }

    /// Maps with changes that are only on this Mac.
    public func waiting() -> [WaitingMap] {
        return entries.values.compactMap { entry in
            guard let document = entry.document, entry.isDirty else { return nil }
            return WaitingMap(document: document, isNew: entry.isNew)
        }
    }

    /// Maps whose changes will not reach the server without a decision of the user.
    public func waitingForDecision() -> [(state: MapSaveState, document: MindmapDocument)] {
        return entries.values.compactMap { entry in
            let state = self.state(mapId: entry.mapId)
            guard let document = entry.document, state.status.needsDecision else { return nil }
            return (state, document)
        }
    }

    /// True while quitting would lose changes.
    public var hasUnsecured: Bool {
        return entries.values.contains { $0.isDirty && !$0.isStored }
    }

    // MARK: - Decisions

    /// Loads the other side of a conflict again. Succeeds with true if it has changed since. A map that
    /// was deleted in the meantime is no conflict any more.
    public func refreshConflict(mapId: String, completion: @escaping (Result<Bool, MindmapAPIError>) -> Void) {
        guard let entry = self.entry(mapId), let known = entry.conflict else {
            completion(.success(false))
            return
        }
        transport.load(mapId: mapId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                guard Self.problem(of: error) == .deleted else {
                    completion(.failure(error))
                    return
                }
                if entry.conflict == known {
                    entry.conflict = nil
                    entry.problem = .deleted
                    entry.error = error
                    self.notify(entry)
                }
                completion(.success(true))
            case .success(let server):
                if entry.conflict == known, server.revision == known.serverRevision {
                    completion(.success(false))
                    return
                }
                if entry.conflict == known {
                    entry.conflict = ConflictDetails(
                        serverMap: server,
                        serverRevision: server.revision,
                        expectedRevision: entry.revision
                    )
                    self.notify(entry)
                }
                completion(.success(true))
            }
        }
    }

    /// Solves a conflict in favour of this Mac. `completion` gets false if it could not be saved.
    public func keepLocal(mapId: String, completion: @escaping (Bool) -> Void) {
        guard let entry = self.entry(mapId), let conflict = entry.conflict else {
            completion(false)
            return
        }
        entry.revision = conflict.serverRevision
        entry.conflict = nil
        persist(entry)
        send(entry, completion: completion)
    }

    /// Drops unsent changes. Only for decisions of the user.
    public func discard(mapId: String) {
        entries[mapId]?.stopTimers()
        entries[mapId] = nil
        store.clear(mapId: mapId)
    }

    // MARK: - Internals

    /// From memory, otherwise from a local copy of an earlier session.
    private func entry(_ mapId: String) -> Entry? {
        if let known = entries[mapId] { return known }
        guard let stored = store.load(mapId: mapId) else { return nil }
        let entry = Entry(mapId: mapId, revision: stored.expectedRevision)
        entry.document = stored.map
        entry.version = 1
        entry.isNew = stored.isNewMap
        entry.stamp = stored.stamp
        entry.sent = store.loadSent(mapId: mapId)
        entry.isSlow = true
        entries[mapId] = entry
        return entry
    }

    private func status(_ entry: Entry) -> MapSaveStatus {
        if entry.conflict != nil { return .conflict }
        switch entry.problem {
        case .deleted?: return .deleted
        case .failed?: return .failed
        case .offline?, .retrying?:
            if !entry.isDirty { return .disconnected }
            if !entry.isStored { return .unsecured }
            return entry.problem == .offline ? .offline : .retrying
        case nil:
            return entry.isDirty && entry.isSlow ? .saving : .saved
        }
    }

    private func notify(_ entry: Entry, saved: MindmapDocument? = nil) {
        // An entry that was discarded or replaced while sending no longer speaks for its map.
        guard entries[entry.mapId] === entry else { return }
        onChange?(state(mapId: entry.mapId), saved)
    }

    private func persist(_ entry: Entry) {
        guard let document = entry.document else { return }
        let stamp = UUID().uuidString
        entry.stamp = stamp
        entry.isStored = store.save(PendingDraft(
            map: document,
            expectedRevision: entry.revision,
            isNewMap: entry.isNew,
            stamp: stamp
        ))
    }

    private func setSent(_ entry: Entry, _ fingerprints: [String]) {
        guard fingerprints != entry.sent else { return }
        entry.sent = fingerprints
        store.saveSent(mapId: entry.mapId, fingerprints: fingerprints)
    }

    private func sendLater(_ entry: Entry, delay: TimeInterval) {
        guard !isClosed else { return }
        entry.cancelSend?()
        entry.cancelSend = clock.schedule(after: delay) { [weak self, weak entry] in
            guard let self = self, let entry = entry else { return }
            entry.cancelSend = nil
            self.send(entry)
        }
    }

    /// Sends until the newest version has arrived or an attempt fails. Never runs twice for one map.
    private func send(_ entry: Entry, completion: ((Bool) -> Void)? = nil) {
        if let completion = completion { entry.waiters.append(completion) }
        guard !entry.isSending else { return }
        entry.isSending = true
        sendNext(entry)
    }

    private func finishSending(_ entry: Entry) {
        entry.isSending = false
        let waiters = entry.waiters
        entry.waiters = []
        for waiter in waiters { waiter(!entry.isDirty) }
    }

    private func isCurrent(_ entry: Entry) -> Bool {
        return entries[entry.mapId] === entry
    }

    // The closures keep the saver alive on purpose: an answer has to be handled even after `close()`.
    private func sendNext(_ entry: Entry) {
        guard isCurrent(entry), let document = entry.document, entry.isDirty, entry.canSend else {
            finishSending(entry)
            return
        }
        entry.cancelSend?()
        entry.cancelSend = nil
        let version = entry.version
        let fingerprint = MapFingerprint.of(document)
        if !entry.sent.contains(fingerprint) {
            setSent(entry, Array((entry.sent + [fingerprint]).suffix(Self.maxSentFingerprints)))
        }
        let isNew = entry.isNew
        let handle: MapTransport.Completion = { result in
            guard self.isCurrent(entry) else {
                self.finishSending(entry)
                return
            }
            switch result {
            case .success(let saved):
                self.confirm(entry, version: version, saved: saved)
                self.sendNext(entry)
            case .failure(.alreadyExists) where isNew:
                self.findExisting(entry, version: version, fingerprint: fingerprint)
            case .failure(let error):
                self.handleFailure(entry, version: version, fingerprint: fingerprint, error: error)
            }
        }
        if isNew {
            transport.create(document, completion: handle)
        } else {
            transport.save(document, expectedRevision: entry.revision, completion: handle)
        }
    }

    private func handleFailure(_ entry: Entry, version: Int, fingerprint: String, error: MindmapAPIError) {
        if case .conflict(let details) = error {
            // The answer to an earlier attempt may have been lost: then the server has our own version.
            let serverFingerprint = MapFingerprint.of(details.serverMap)
            if serverFingerprint == fingerprint {
                confirm(entry, version: version, saved: details.serverMap)
                sendNext(entry)
                return
            }
            if entry.sent.contains(serverFingerprint) {
                entry.revision = details.serverRevision
                setSent(entry, [])
                persist(entry)
                sendNext(entry)
                return
            }
        }
        fail(entry, error)
        finishSending(entry)
    }

    /// The answer to creating the map was lost. Untouched since, it is certainly our own version, because
    /// the id comes from this Mac: newer changes go out as usual.
    private func findExisting(_ entry: Entry, version: Int, fingerprint: String) {
        transport.load(mapId: entry.mapId) { result in
            guard self.isCurrent(entry) else {
                self.finishSending(entry)
                return
            }
            switch result {
            case .success(let existing):
                entry.isNew = false
                let expected = entry.revision
                entry.revision = existing.revision
                self.persist(entry)
                if existing.revision == 1 {
                    self.sendNext(entry)
                } else {
                    self.handleFailure(entry, version: version, fingerprint: fingerprint, error: .conflict(
                        ConflictDetails(serverMap: existing, serverRevision: existing.revision, expectedRevision: expected)
                    ))
                }
            case .failure(let error):
                self.handleFailure(entry, version: version, fingerprint: fingerprint, error: error)
            }
        }
    }

    private func confirm(_ entry: Entry, version: Int, saved: MindmapDocument) {
        entry.isNew = false
        entry.revision = saved.revision
        entry.syncedVersion = version
        entry.problem = nil
        entry.error = nil
        entry.attempts = 0
        if entry.isDirty {
            setSent(entry, [])
            entry.dirtySince = clock.now
            persist(entry)
        } else {
            entry.sent = []
            entry.stopTimers()
            entry.isSlow = false
            entry.isStored = true
            if let stored = store.load(mapId: entry.mapId), stored.stamp == entry.stamp {
                store.clear(mapId: entry.mapId)
            }
        }
        notify(entry, saved: saved)
    }

    private func fail(_ entry: Entry, _ error: MindmapAPIError) {
        entry.error = error
        if case .conflict(let details) = error {
            entry.conflict = details
            entry.problem = nil
        } else {
            entry.problem = Self.problem(of: error)
        }
        // There may be room again since the last attempt.
        if !entry.isStored { persist(entry) }
        if entry.problem == .offline || entry.problem == .retrying {
            let delay = Self.retryDelays[min(entry.attempts, Self.retryDelays.count - 1)]
            entry.attempts += 1
            sendLater(entry, delay: delay)
        }
        notify(entry)
    }

    public static func problem(of error: MindmapAPIError) -> SaveProblem {
        switch error {
        case .network: return .offline
        case .notFound: return .deleted
        case .server(let status, _) where [400, 413, 422].contains(status): return .failed
        case .server, .tlsCertificate, .decoding, .invalidURL, .alreadyExists, .conflict: return .retrying
        }
    }
}

/// Fingerprint of what the user wrote and arranged. Leaves out `revision` and `updatedAt`, the only two
/// fields the server changes when saving, so a document and its saved version have the same fingerprint.
public enum MapFingerprint {
    public static func of(_ document: MindmapDocument) -> String {
        var content = document
        content.revision = 0
        content.updatedAt = ""
        // JavaScript writes -0 as 0, so a saved map comes back with 0.
        for (id, var node) in content.nodes where node.position.x == 0 || node.position.y == 0 {
            node.position.x += 0
            node.position.y += 0
            content.nodes[id] = node
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(content) else { return "" }
        // FNV-1a, 64 bits
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return "\(data.count)-\(String(hash, radix: 36))"
    }
}
