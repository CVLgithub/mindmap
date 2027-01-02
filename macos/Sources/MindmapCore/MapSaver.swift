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

/// What the server had when a change was made, apart from the content. `createdAt` tells apart maps that had the same id one
/// after the other, `updatedAt` also their versions. Nil if it is not known, as in drafts of older versions.
public struct SavedVersion: Equatable {
    public let revision: Int
    public let createdAt: String?
    public let updatedAt: String?

    public init(revision: Int, createdAt: String? = nil, updatedAt: String? = nil) {
        self.revision = revision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(_ document: MindmapDocument) {
        self.init(revision: document.revision, createdAt: document.createdAt, updatedAt: document.updatedAt)
    }
}

public struct WaitingMap: Equatable {
    public let document: MindmapDocument
    /// The server does not have this map yet.
    public let isNew: Bool
}

/// The three requests the saver needs. Completions have to arrive on the same queue as all other calls.
public protocol MapTransport: AnyObject {
    typealias Completion = (Result<EncodedMap, MindmapAPIError>) -> Void

    /// The server refuses it with a conflict if it has another version than `base`.
    func save(_ map: EncodedMap, basedOn base: SavedVersion, completion: @escaping Completion)
    /// Puts a map on the server that was created on this Mac. If `sourceMapId` is set, the server copies its images.
    func create(_ map: EncodedMap, copiedFrom sourceMapId: String?, completion: @escaping Completion)
    func load(mapId: String, completion: @escaping Completion)
}

/// Local copies of changes that are not on the server yet. They survive a restart.
public protocol PendingStore: AnyObject {
    /// Returns false if the copy could not be written.
    func save(_ draft: PendingDraft) -> Bool
    /// The same without waiting. `completion` runs on the main queue, or never if a newer version of the map
    /// replaces this one first or if it is cleared.
    func saveLater(_ draft: PendingDraft, completion: @escaping (Bool) -> Void)
    func load(mapId: String) -> PendingDraft?
    /// Fingerprints of versions the server may have although no answer came back.
    func saveSent(mapId: String, fingerprints: [String])
    func loadSent(mapId: String) -> [String]
    func clear(mapId: String)
    /// Only if the newest copy is the one with this stamp.
    func clear(mapId: String, ifStamp stamp: String?)
    func list() -> [PendingDraft]
    /// Maps with a local copy. Unlike `list()`, this need not read them.
    func mapIds() -> [String]
    /// Returns once everything has been written, with all results of `saveLater` reported.
    func waitUntilWritten()
}

/// For stores that write at once.
public extension PendingStore {
    func saveLater(_ draft: PendingDraft, completion: @escaping (Bool) -> Void) { completion(save(draft)) }
    func clear(mapId: String, ifStamp stamp: String?) {
        if let stored = load(mapId: mapId), stored.stamp == stamp { clear(mapId: mapId) }
    }
    func mapIds() -> [String] { list().map { $0.map.id } }
    func waitUntilWritten() {}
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
/// from an earlier session. Rules: a change goes to the local store before anything else, the local copy is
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
    public var onChange: ((_ state: MapSaveState, _ saved: EncodedMap?) -> Void)?

    private final class Entry {
        let mapId: String
        /// Newest local version, nil if the server has everything.
        var map: EncodedMap?
        /// Uncommitted text typed in an open field, written to disk on crash/sleep without uploading (F2-06).
        var openTextMap: EncodedMap?
        var document: MindmapDocument? { map?.document }
        /// What the local version is based on.
        var base: SavedVersion
        var isNew = false
        /// Where the server should copy images from when creating a duplicate.
        var sourceMapId: String?
        /// Counts local changes; the map is dirty while it is ahead of `syncedVersion`.
        var version = 0
        var syncedVersion = 0
        /// Up to this version nothing waits for a pause in typing: somebody leaves the map, quits or asked for it.
        var urgentVersion = 0
        var changedAt: TimeInterval = 0
        var sent: [String] = []
        /// Marks our own local copy, see `PendingDraft.stamp`.
        var stamp: String?
        var isSending = false
        /// Called once the running send loop has ended.
        var waiters: [(Bool) -> Void] = []
        var problem: SaveProblem?
        var error: MindmapAPIError?
        /// Result of the last finished attempt to store the map on this Mac.
        var isStored = true
        /// The newest version is on its way to the disk.
        var isWriting = false
        var attempts = 0
        /// Once more for a deleted map, it may have been restored.
        var askAgain = false
        var conflict: ConflictDetails?
        /// The change has been waiting long enough to say so.
        var isSlow = false
        var dirtySince: TimeInterval = 0
        var cancelSend: (() -> Void)?
        var cancelSlow: (() -> Void)?

        init(mapId: String, base: SavedVersion) {
            self.mapId = mapId
            self.base = base
        }

        var isDirty: Bool { version != syncedVersion }
        /// After a conflict every attempt has the same result, and for a deleted map until somebody asks again.
        var canSend: Bool { conflict == nil && (problem != .deleted || askAgain) }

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
    /// Never replaces an entry that already has unsent local changes or an open-field draft on disk (F9-05).
    public func track(mapId: String, version: SavedVersion, problem: SaveProblem? = nil, error: MindmapAPIError? = nil) {
        if let existing = self.entry(mapId) {
            guard !existing.isDirty else { return }
            if existing.openTextMap != nil {
                existing.stopTimers()
                existing.base = version
                existing.problem = problem
                existing.error = error
                return
            }
            existing.stopTimers()
        }
        let entry = Entry(mapId: mapId, base: version)
        entry.problem = problem
        entry.error = error
        entries[mapId] = entry
    }

    public func track(_ document: MindmapDocument, problem: SaveProblem? = nil, error: MindmapAPIError? = nil) {
        track(mapId: document.id, version: SavedVersion(document), problem: problem, error: error)
    }

    /// Takes over a map that was just created on this Mac and sends it right away. Its id has to be
    /// random, so that no other device ever uses the same one.
    public func create(_ document: MindmapDocument, copiedFrom sourceMapId: String? = nil) {
        let entry = Entry(mapId: document.id, base: SavedVersion(document))
        entry.isNew = true
        entry.sourceMapId = sourceMapId
        entries[document.id] = entry
        change(document)
        send(entry)
    }

    public func change(_ document: MindmapDocument) {
        let entry = self.entry(document.id) ?? Entry(mapId: document.id, base: SavedVersion(revision: document.revision))
        entries[document.id] = entry
        entry.openTextMap = nil
        if !entry.isDirty {
            entry.dirtySince = clock.now
            noticeIfSlow(entry)
        }
        entry.map = EncodedMap(document)
        entry.changedAt = clock.now
        entry.version += 1
        persist(entry)
        if entry.canSend {
            let waited = clock.now - entry.dirtySince
            sendLater(entry, delay: max(0, min(Self.sendDelay, Self.maxSendDelay - waited)))
        }
        notify(entry)
    }

    private func noticeIfSlow(_ entry: Entry) {
        entry.cancelSlow?()
        entry.cancelSlow = clock.schedule(after: Self.slowAfter) { [weak self, weak entry] in
            guard let self = self, let entry = entry else { return }
            entry.isSlow = true
            self.notify(entry)
        }
    }

    /// Sends now. `completion` gets true once everything is on the server, false if it did not work.
    public func flush(mapId: String, completion: ((Bool) -> Void)? = nil) {
        guard let entry = self.entry(mapId) else {
            completion?(true)
            return
        }
        entry.askAgain = true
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

    /// When the app goes to the background: nothing waits for the pause after typing any more. What the server
    /// did not take keeps its own times for the next attempt.
    public func sendNewChanges() {
        for entry in Array(entries.values) where entry.isDirty && entry.canSend && entry.problem == nil { send(entry) }
    }

    /// On start, on wake-up and when the connection may be back: send everything that is still waiting.
    public func resume() {
        for mapId in store.mapIds() where entries[mapId] == nil { _ = entry(mapId) }
        for entry in Array(entries.values) {
            entry.attempts = 0
            entry.askAgain = true
            send(entry)
        }
    }

    /// The server or the mode changed: sends once more, but reports nothing any more.
    public func close() {
        onChange = nil
        flushAll()
        for entry in entries.values { entry.stopTimers() }
        isClosed = true
        waitUntilStored()
    }

    /// Before leaving a map, the app or the server: waits until the local copies are on the disk.
    public func waitUntilStored() {
        store.waitUntilWritten()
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

    /// The version of the server newer changes are based on.
    public func version(mapId: String) -> SavedVersion? {
        return entries[mapId]?.base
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

    /// True while quitting would lose changes. Call `waitUntilStored()` first, unless something is lost
    /// anyway while it is still being written.
    public var hasUnsecured: Bool {
        return entries.values.contains { $0.isDirty && ($0.isWriting || !$0.isStored) }
    }

    /// Maps this saver keeps in memory, for tests.
    var heldMapIds: [String] { entries.values.filter { $0.document != nil }.map { $0.mapId } }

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
            case .success(let answer):
                let server = answer.document
                if entry.conflict == known, server.revision == known.serverRevision, server.createdAt == known.serverMap.createdAt {
                    completion(.success(false))
                    return
                }
                if entry.conflict == known {
                    entry.conflict = ConflictDetails(
                        serverMap: server,
                        serverRevision: server.revision,
                        expectedRevision: entry.base.revision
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
        entry.base = SavedVersion(conflict.serverMap)
        entry.conflict = nil
        persist(entry)
        send(entry, completion: completion)
    }

    /// Stores text currently being typed in an open field on disk so it survives a crash or sleep,
    /// without starting an upload or changing the committed local state (F2-06).
    public func stageOpenText(_ document: MindmapDocument) {
        let entry = self.entry(document.id) ?? Entry(mapId: document.id, base: SavedVersion(document))
        entries[document.id] = entry
        entry.openTextMap = EncodedMap(document)
        persist(entry)
    }

    /// Removes a staged open-field draft when editing ends. Committed unsent changes stay intact.
    public func clearOpenText(mapId: String) {
        guard let entry = entries[mapId], entry.openTextMap != nil else { return }
        entry.openTextMap = nil
        if entry.isDirty {
            persist(entry)
        } else {
            store.clear(mapId: entry.mapId, ifStamp: entry.stamp)
            entry.stamp = nil
            entry.isStored = true
            entry.isWriting = false
        }
    }

    /// Drops unsent changes. Only for decisions of the user.
    public func discard(mapId: String) {
        entries[mapId]?.stopTimers()
        entries[mapId] = nil
        store.clear(mapId: mapId)
    }

    /// The map was deleted on the server while newer local changes arrived. Keep the draft and ask the user.
    public func markDeleted(mapId: String) {
        guard let entry = self.entry(mapId), entry.isDirty else { return }
        entry.stopTimers()
        entry.isNew = false
        entry.sourceMapId = nil
        entry.conflict = nil
        entry.problem = .deleted
        entry.error = .notFound("Gelöscht")
        notify(entry)
    }

    // MARK: - Internals

    /// From memory, otherwise from a local copy of an earlier session.
    private func entry(_ mapId: String) -> Entry? {
        if let known = entries[mapId] { return known }
        guard let stored = store.load(mapId: mapId) else { return nil }
        let entry = Entry(mapId: mapId, base: SavedVersion(revision: stored.expectedRevision, createdAt: stored.expectedCreatedAt))
        entry.map = stored.encoded
        entry.version = 1
        entry.isNew = stored.isNewMap
        entry.sourceMapId = stored.sourceMapId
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

    private func notify(_ entry: Entry, saved: EncodedMap? = nil) {
        // An entry that was discarded or replaced while sending no longer speaks for its map.
        guard entries[entry.mapId] === entry else { return }
        onChange?(state(mapId: entry.mapId), saved)
    }

    private func persist(_ entry: Entry) {
        guard let map = entry.openTextMap ?? entry.map else { return }
        let stamp = UUID().uuidString
        entry.stamp = stamp
        entry.isWriting = true
        let draft = PendingDraft(
            map: map, expectedRevision: entry.base.revision, expectedCreatedAt: entry.base.createdAt,
            isNewMap: entry.isNew, sourceMapId: entry.isNew ? entry.sourceMapId : nil, stamp: stamp
        )
        store.saveLater(draft) { [weak self, weak entry] isWritten in
            // A newer version is on its way, or the server has this one by now.
            guard let self = self, let entry = entry, entry.stamp == stamp else { return }
            let before = self.status(entry)
            entry.isWriting = false
            entry.isStored = isWritten
            if self.status(entry) != before { self.notify(entry) }
        }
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
            // Otherwise `sendRest` decides once the answer is there.
            if !entry.isSending { self.send(entry) }
        }
    }

    /// Sends at once until this version has arrived or an attempt fails. Never runs twice for one map.
    private func send(_ entry: Entry, completion: ((Bool) -> Void)? = nil) {
        if let completion = completion { entry.waiters.append(completion) }
        entry.urgentVersion = entry.version
        guard !entry.isSending else { return }
        entry.isSending = true
        sendNext(entry)
    }

    /// After a confirmed version. Changes made since then wait for a pause in typing as always, unless somebody
    /// waits for them. Without this, one save follows the other for as long as somebody types.
    private func sendRest(_ entry: Entry) {
        let pause = Self.sendDelay - (clock.now - entry.changedAt)
        guard isCurrent(entry), entry.isDirty, !isClosed, pause > 0,
              entry.waiters.isEmpty, entry.urgentVersion <= entry.syncedVersion else {
            sendNext(entry)
            return
        }
        finishSending(entry)
        sendLater(entry, delay: pause)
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
        guard isCurrent(entry), let map = entry.map, entry.isDirty, entry.canSend else {
            finishSending(entry)
            return
        }
        entry.cancelSend?()
        entry.cancelSend = nil
        entry.askAgain = false
        let version = entry.version
        let fingerprint = map.fingerprint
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
                let doc = saved.document
                let isValid = doc.id == entry.mapId && (isNew ? doc.revision >= 1 : doc.revision > entry.base.revision)
                guard isValid else {
                    self.handleFailure(
                        entry, version: version, fingerprint: fingerprint,
                        error: .decoding("Die Antwort des Servers passt nicht zur Mindmap.")
                    )
                    return
                }
                self.confirm(entry, version: version, saved: saved)
                self.sendRest(entry)
            case .failure(.alreadyExists) where isNew:
                self.findExisting(entry, version: version, fingerprint: fingerprint)
            case .failure(let error):
                self.handleFailure(entry, version: version, fingerprint: fingerprint, error: error)
            }
        }
        if isNew {
            transport.create(map, copiedFrom: entry.sourceMapId, completion: handle)
        } else {
            transport.save(map, basedOn: entry.base, completion: handle)
        }
    }

    private func handleFailure(_ entry: Entry, version: Int, fingerprint: String, error: MindmapAPIError) {
        if case .conflict(let details) = error {
            // The answer to an earlier attempt may have been lost: then the server has our own version.
            let serverFingerprint = MapFingerprint.of(details.serverMap)
            if serverFingerprint == fingerprint {
                confirm(entry, version: version, saved: EncodedMap(details.serverMap))
                sendRest(entry)
                return
            }
            if MapFingerprint.list(entry.sent, contains: details.serverMap, fingerprint: serverFingerprint) {
                entry.base = SavedVersion(details.serverMap)
                setSent(entry, [])
                persist(entry)
                sendNext(entry)
                return
            }
        }
        fail(entry, error)
        // Somebody came back or restored the map while this was on its way.
        if entry.problem == .deleted && entry.askAgain {
            sendNext(entry)
            return
        }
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
            case .success(let answer):
                let existing = answer.document
                entry.isNew = false
                entry.sourceMapId = nil
                let expected = entry.base.revision
                entry.base = SavedVersion(existing)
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

    private func confirm(_ entry: Entry, version: Int, saved: EncodedMap) {
        entry.isNew = false
        entry.sourceMapId = nil
        entry.base = SavedVersion(saved.document)
        entry.syncedVersion = version
        entry.problem = nil
        entry.error = nil
        entry.attempts = 0
        if entry.isDirty {
            setSent(entry, [])
            entry.dirtySince = clock.now
            // What is left is newer than the change the clock was started for.
            if !entry.isSlow, !isClosed { noticeIfSlow(entry) }
            persist(entry)
        } else {
            entry.sent = []
            // Otherwise every map that was ever changed stays in memory until the app quits.
            entry.map = nil
            entry.stopTimers()
            entry.isSlow = false
            if entry.openTextMap != nil {
                // Keep the staged open-field draft on disk with the updated base version.
                persist(entry)
            } else {
                store.clear(mapId: entry.mapId, ifStamp: entry.stamp)
                entry.stamp = nil
                entry.isStored = true
                entry.isWriting = false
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
        if !entry.isStored, !entry.isWriting { persist(entry) }
        if entry.problem == .offline || entry.problem == .retrying {
            let delay = Self.retryDelays[min(entry.attempts, Self.retryDelays.count - 1)]
            entry.attempts += 1
            sendLater(entry, delay: delay)
        }
        notify(entry)
    }

    public static func problem(of error: MindmapAPIError) -> SaveProblem {
        switch error {
        case .network, .insecureHTTP: return .offline
        case .notFound: return .deleted
        case .rejected(let status, _, _) where [400, 413, 422].contains(status): return .failed
        case .server(let status, _) where [400, 413, 422].contains(status): return .failed
        case .rejected, .server, .tlsCertificate, .authRequired, .decoding, .invalidURL, .alreadyExists, .conflict: return .retrying
        }
    }
}

/// Fingerprint of what the user wrote and arranged. Leaves out `revision` and `updatedAt`, the only two
/// fields the server changes when saving, so a document and its saved version have the same fingerprint.
/// Everything else that is stored has to be in it, or a change made elsewhere could pass for our own.
public enum MapFingerprint {
    /// Fingerprints are also stored, see `PendingStore.saveSent`. A new way to calculate them needs a new
    /// prefix, and `list(_:contains:fingerprint:)` has to know the old one.
    private static let prefix = "v2-"

    public static func of(_ document: MindmapDocument) -> String {
        var hash = Hasher()
        hash.add(document.formatVersion)
        hash.add(document.id)
        hash.add(document.title)
        hash.add(document.createdAt)
        hash.add(document.rootId)
        hash.add(document.layout.direction.rawValue)
        hash.add(document.layout.horizontalGap)
        hash.add(document.layout.verticalGap)
        hash.add(document.nodes.count)
        for id in document.nodes.keys.sorted() {
            hash.add(id)
            if let node = document.nodes[id] { hash.add(node) }
        }
        hash.add(document.crossLinks.count)
        for link in document.crossLinks {
            hash.add(link.id)
            hash.add(link.fromId)
            hash.add(link.toId)
            hash.add(link.label)
            hash.add(link.color?.rawValue)
        }
        return prefix + String(hash.value, radix: 36)
    }

    /// Whether `document`, whose fingerprint is `fingerprint`, is one of the versions in `list`. That list
    /// may come from an older version of the app, whose fingerprints were made differently.
    static func list(_ list: [String], contains document: MindmapDocument, fingerprint: String) -> Bool {
        if list.contains(fingerprint) { return true }
        return list.contains { !$0.hasPrefix(prefix) } && list.contains(version1(of: document))
    }

    /// FNV-1a with 64 bits. Every value ends with a byte that is in no text, so that none runs into the next.
    private struct Hasher {
        private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

        private mutating func add(byte: UInt8) {
            value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }

        mutating func add(_ text: String) {
            let isDone: Void? = text.utf8.withContiguousStorageIfAvailable { for byte in $0 { add(byte: byte) } }
            if isDone == nil { for byte in text.utf8 { add(byte: byte) } }
            add(byte: 0xff)
        }

        mutating func add(_ text: String?) {
            if let text = text { add(text) } else { add(byte: 0xfe) }
        }

        private mutating func add(bits: UInt64) {
            var rest = bits
            for _ in 0..<8 {
                add(byte: UInt8(truncatingIfNeeded: rest))
                rest >>= 8
            }
        }

        mutating func add(_ number: Int) { add(bits: UInt64(bitPattern: Int64(number))) }

        /// JavaScript writes -0 as 0, so a saved map comes back with 0.
        mutating func add(_ number: Double) { add(bits: (number == 0 ? 0 : number).bitPattern) }

        mutating func add(_ number: Double?) {
            add(byte: number == nil ? 0 : 1)
            if let number = number { add(number) }
        }

        mutating func add(_ isOn: Bool) { add(byte: isOn ? 1 : 0) }

        mutating func add(_ node: MindmapNode) {
            add(node.id)
            add(node.parentId)
            add(node.childIds.count)
            for id in node.childIds { add(id) }
            add(node.text)
            add(node.color?.rawValue)
            add(node.collapsed)
            add(node.side?.rawValue)
            add(byte: node.task.map { $0.checked ? 2 : 1 } ?? 0)
            add(node.position.x)
            add(node.position.y)
            // Only `true` is ever stored.
            add(node.manualPosition == true)
            add(node.size.width)
            add(node.size.height)
            add(node.attachments.count)
            for attachment in node.attachments {
                add(attachment.id)
                add(attachment.type.rawValue)
                add(attachment.filename)
                add(attachment.mimeType)
                add(attachment.width)
                add(attachment.height)
                add(attachment.alt)
                add(attachment.createdAt)
            }
            add(node.paperlessLinks.count)
            for link in node.paperlessLinks {
                add(link.documentId)
                add(link.title)
                add(link.correspondent)
                add(link.documentType)
            }
            add(node.note)
            add(node.createdAt)
            add(node.updatedAt)
        }
    }

    /// What versions up to 1.1.0 calculated: over the sorted JSON.
    static func version1(of document: MindmapDocument) -> String {
        var content = document
        content.revision = 0
        content.updatedAt = ""
        for (id, var node) in content.nodes where node.position.x == 0 || node.position.y == 0 {
            node.position.x += 0
            node.position.y += 0
            content.nodes[id] = node
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(content) else { return "" }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return "\(data.count)-\(String(hash, radix: 36))"
    }
}

/// Stores text being typed in an open field after a short pause (300 ms) or at most once a second while
/// typing continues, so little is lost on crash or sleep without uploading or redrawing per keystroke (F2-06).
public final class OpenTextDraftTimer {
    public static let pauseDelay: TimeInterval = 0.30
    public static let maxDelay: TimeInterval = 1.00

    private let clock: SaverClock
    private var waiting: (field: String, save: () -> Void, since: TimeInterval)?
    private var cancelTimer: (() -> Void)?

    public init(clock: SaverClock = MainQueueClock()) {
        self.clock = clock
    }

    public func later(field: String, _ save: @escaping () -> Void) {
        if let existing = waiting, existing.field != field { saveNow() }
        let since = waiting?.since ?? clock.now
        cancelTimer?()
        waiting = (field, save, since)
        let left = since + Self.maxDelay - clock.now
        let delay = max(0, min(Self.pauseDelay, left))
        cancelTimer = clock.schedule(after: delay) { [weak self] in self?.saveNow() }
    }

    public func saveNow() {
        let current = waiting
        cancel()
        current?.save()
    }

    public func cancel() {
        cancelTimer?()
        cancelTimer = nil
        waiting = nil
    }
}
