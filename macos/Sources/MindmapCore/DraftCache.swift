import Foundation

public struct PendingDraft: Decodable, Equatable {
    /// The same one that goes to the server, so that it is only encoded once.
    public let encoded: EncodedMap
    public var map: MindmapDocument { encoded.document }
    public let expectedRevision: Int
    /// See `SavedVersion`. Missing in old drafts.
    public let expectedCreatedAt: String?
    public let savedAt: String
    /// The server does not have this map yet.
    public let isNewMap: Bool
    /// When duplicating a map, the server copies its images from this id when creating the new map.
    public let sourceMapId: String?
    /// Tells two writers apart, so nobody removes a draft that somebody else wrote. Missing in old drafts.
    public let stamp: String?

    public init(
        map: EncodedMap,
        expectedRevision: Int,
        expectedCreatedAt: String? = nil,
        savedAt: String = MindmapIdentifiers.isoTimestamp(),
        isNewMap: Bool = false,
        sourceMapId: String? = nil,
        stamp: String? = nil
    ) {
        encoded = map
        self.expectedRevision = expectedRevision
        self.expectedCreatedAt = expectedCreatedAt
        self.savedAt = savedAt
        self.isNewMap = isNewMap
        self.sourceMapId = sourceMapId
        self.stamp = stamp
    }

    /// Everything in the file except the map
    private struct Rest: Codable, Equatable {
        let expectedRevision: Int
        let expectedCreatedAt: String?
        let savedAt: String
        let isNewMap: Bool
        let sourceMapId: String?
        let stamp: String?
    }

    private var rest: Rest {
        Rest(
            expectedRevision: expectedRevision, expectedCreatedAt: expectedCreatedAt,
            savedAt: savedAt, isNewMap: isNewMap, sourceMapId: sourceMapId, stamp: stamp
        )
    }

    private enum CodingKeys: String, CodingKey { case map }

    public init(from decoder: Decoder) throws {
        let map = try decoder.container(keyedBy: CodingKeys.self).decode(MindmapDocument.self, forKey: .map)
        let rest = try Rest(from: decoder)
        self.init(
            map: EncodedMap(map), expectedRevision: rest.expectedRevision, expectedCreatedAt: rest.expectedCreatedAt,
            savedAt: rest.savedAt, isNewMap: rest.isNewMap, sourceMapId: rest.sourceMapId, stamp: rest.stamp
        )
    }

    func json() throws -> Data { try encoded.json(with: rest) }

    public static func == (one: PendingDraft, other: PendingDraft) -> Bool {
        return one.rest == other.rest && one.map == other.map
    }
}

/// `~/Library/Application Support/MindmapMac/`, with one folder per server address below `drafts/`:
/// the same map id may exist on two servers, and changes must only go to the server they came from.
public enum LocalStorage {
    public static func directory(_ name: String, fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport
            .appendingPathComponent("MindmapMac", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    /// Readable folder name for a server address. Case, a final slash and spaces make no difference.
    public static func folderName(server: String) -> String {
        var address = server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while address.hasSuffix("/") { address.removeLast() }
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        allowed.insert(".")
        let name = address.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return name.isEmpty || name.hasPrefix(".") ? "server-\(name)" : name
    }

    /// Tells one written file from every other one, without reading it.
    public struct FileIdentity: Equatable {
        private let device: UInt64
        private let inode: UInt64
        private let size: Int64
        private let seconds: Int64
        private let nanoseconds: Int64

        init(_ info: stat) {
            #if os(Linux)
            let modified = info.st_mtim
            #else
            let modified = info.st_mtimespec
            #endif
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(truncatingIfNeeded: info.st_ino)
            size = Int64(info.st_size)
            seconds = Int64(modified.tv_sec)
            nanoseconds = Int64(modified.tv_nsec)
        }

        /// The file that lies there now, nil if there is none.
        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            self.init(info)
        }
    }

    private static func failure() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

    /// `FileHandle.write` is no option: on a full disk it ends the app instead of throwing.
    private static func write(_ buffer: UnsafeRawBufferPointer, to descriptor: Int32) throws {
        var offset = 0
        while offset < buffer.count, let base = buffer.baseAddress {
            #if os(Linux)
            let written = Glibc.write(descriptor, base + offset, buffer.count - offset)
            #else
            let written = Darwin.write(descriptor, base + offset, buffer.count - offset)
            #endif
            if written < 0 {
                if errno == EINTR { continue }
                throw failure()
            }
            offset += written
        }
    }

    /// Creates a file that is written piece by piece. If that fails, nothing is left of it.
    public static func create(_ file: URL, writing body: (_ write: @escaping (UnsafeRawBufferPointer) throws -> Void) throws -> Void) throws {
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw failure() }
        do {
            try body { try write($0, to: descriptor) }
        } catch {
            close(descriptor)
            unlink(file.path)
            throw error
        }
        guard close(descriptor) == 0 else {
            let error = failure()
            unlink(file.path)
            throw error
        }
    }

    /// Writes to a temporary file first, waits until it is on the disk and then swaps it in.
    /// Returns what identifies the written file. It is taken before the swap: afterwards somebody else's file
    /// could already lie there.
    @discardableResult
    public static func writeAtomically(_ data: Data, to target: URL) throws -> FileIdentity? {
        let directory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)

        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw failure() }
        do {
            try data.withUnsafeBytes { try write($0, to: descriptor) }
            guard fsync(descriptor) == 0 else { throw failure() }
        } catch {
            close(descriptor)
            unlink(temporary.path)
            throw error
        }
        var info = stat()
        let identity = fstat(descriptor, &info) == 0 ? FileIdentity(info) : nil
        close(descriptor)
        guard rename(temporary.path, target.path) == 0 else {
            let error = failure()
            unlink(temporary.path)
            throw error
        }
        return identity
    }

    /// Waits until the file is on the disk. Only some disks, such as shared folders, cannot do that.
    static func sync(_ file: URL) throws {
        let descriptor = open(file.path, O_RDONLY)
        guard descriptor >= 0 else { throw failure() }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 || [EINVAL, ENOTSUP, EOPNOTSUPP].contains(errno) else { throw failure() }
    }

    /// Moves a finished file to where the user wants it, also onto another disk. What lies there stays until the new
    /// file is complete next to it and on the disk. The file is gone from its old place afterwards, even if this fails.
    /// Takes a moment and belongs in the background.
    public static func place(_ file: URL, at target: URL) throws { try place(file, at: target, syncing: sync) }

    static func place(_ file: URL, at target: URL, syncing sync: (URL) throws -> Void) throws {
        let staged = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        defer {
            unlink(file.path)
            unlink(staged.path)
        }
        try FileManager.default.moveItem(at: file, to: staged)
        // A download may only be read by its owner. Disks without permissions refuse this, which does not matter.
        let known = try? FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
        try? FileManager.default.setAttributes([.posixPermissions: known ?? 0o644], ofItemAtPath: staged.path)
        // Otherwise a power failure could leave neither the old file nor the whole new one.
        try sync(staged)
        guard rename(staged.path, target.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}

/// Atomic local store for changes the server does not have yet. Use it from the main queue: it encodes,
/// writes and waits for the disk in the background, strictly in the order of the calls. Of several versions
/// of one map that are waiting, only the newest is written, so a crash costs at most the write that is
/// running and the one behind it.
public final class DraftCache: PendingStore {
    private static let draftSuffix = ".draft.json"
    private static let sentSuffix = ".sent.json"
    /// One queue for all of them: a session that was left may still finish while the next one already
    /// works on the same files.
    private static let queue = DispatchQueue(label: "de.cvl.mindmap-mac.drafts", qos: .userInitiated)

    /// Returns once nothing is waiting any more, whichever session it came from.
    public static func finishWriting() {
        queue.sync {}
    }

    private final class Job {
        let draft: PendingDraft
        let completion: (Bool) -> Void

        init(_ draft: PendingDraft, _ completion: @escaping (Bool) -> Void) {
            self.draft = draft
            self.completion = completion
        }
    }

    public let directoryURL: URL
    private let rootURL: URL
    private let fileManager: FileManager
    /// Encoder and decoder are only used on the queue.
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// For tests with a slow or a full disk. Runs on the queue.
    var writeFile: (Data, URL) throws -> LocalStorage.FileIdentity? = LocalStorage.writeAtomically

    /// Newest stamp this cache was asked to store or has handed out, per map. Main queue only.
    private var newestStamps: [String: String] = [:]
    /// Stamp of the file this cache has written or read, per map. Only used on the queue.
    private var ownStamps: [String: String] = [:]
    /// The file this cache has written last, per map. Only used on the queue.
    private var ownFiles: [String: LocalStorage.FileIdentity] = [:]

    private let lock = NSLock()
    /// The next write of a map, until it starts. Guarded by `lock`.
    private var waitingJobs: [String: Job] = [:]
    /// Results that still have to be reported on the main queue. Guarded by `lock`.
    private var results: [() -> Void] = []
    /// Number of damaged draft files moved aside instead of being silently overwritten (A-4 #9).
    public private(set) var damagedDraftCount: Int = 0
    /// Called once on the main queue whenever damaged draft files were quarantined.
    public var onDamagedDraft: ((Int) -> Void)?

    /// Without `server`, drafts lie directly in `directoryURL`, as versions up to 1.0.2 wrote them.
    public init(directoryURL: URL? = nil, server: String? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let root = directoryURL ?? LocalStorage.directory("drafts", fileManager: fileManager)
        self.rootURL = root
        self.directoryURL = server.map {
            root.appendingPathComponent(LocalStorage.folderName(server: $0), isDirectory: true)
        } ?? root
    }

    /// Drafts of versions up to 1.0.2 do not know their server. They belong to the one in the settings.
    public func adoptDraftsWithoutServer() {
        guard directoryURL != rootURL else { return }
        Self.queue.sync {
            for file in files(in: rootURL) where file.lastPathComponent.hasSuffix(Self.draftSuffix) {
                let target = directoryURL.appendingPathComponent(file.lastPathComponent, isDirectory: false)
                guard !fileManager.fileExists(atPath: target.path) else { continue }
                try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                try? fileManager.moveItem(at: file, to: target)
            }
        }
    }

    public func draftURL(for mapId: String) -> URL? {
        return url(for: mapId, suffix: Self.draftSuffix)
    }

    /// Waits for the disk. While somebody is typing, use `saveLater`.
    public func saveDraft(_ draft: PendingDraft) throws {
        newestStamps[draft.map.id] = Self.key(draft.stamp)
        replaceWaitingJob(of: draft.map.id, with: nil)
        try Self.queue.sync { try write(draft) }
    }

    public func loadDraft(for mapId: String) -> PendingDraft? {
        guard let url = draftURL(for: mapId) else { return nil }
        let draft: PendingDraft? = Self.queue.sync {
            let draft = read(url)
            if let draft = draft { ownStamps[mapId] = Self.key(draft.stamp) }
            return draft
        }
        if let draft = draft, newestStamps[mapId] == nil { newestStamps[mapId] = Self.key(draft.stamp) }
        return draft
    }

    public func removeDraft(for mapId: String) {
        newestStamps[mapId] = nil
        replaceWaitingJob(of: mapId, with: nil)
        Self.queue.async { self.removeFiles(of: mapId) }
    }

    public func allDrafts() -> [PendingDraft] {
        return Self.queue.sync {
            files(in: directoryURL)
                .filter { $0.lastPathComponent.hasSuffix(Self.draftSuffix) }
                .compactMap(read)
        }.sorted { $0.savedAt > $1.savedAt }
    }

    // MARK: - PendingStore

    public func save(_ draft: PendingDraft) -> Bool {
        return (try? saveDraft(draft)) != nil
    }

    public func saveLater(_ draft: PendingDraft, completion: @escaping (Bool) -> Void) {
        let mapId = draft.map.id
        let job = Job(draft, completion)
        newestStamps[mapId] = Self.key(draft.stamp)
        replaceWaitingJob(of: mapId, with: job)
        Self.queue.async {
            // Replaced by a newer version or dropped by now.
            guard self.start(job, of: mapId) else { return }
            let isWritten = (try? self.write(job.draft)) != nil
            self.lock.lock()
            self.results.append { job.completion(isWritten) }
            self.lock.unlock()
            DispatchQueue.main.async { self.reportResults() }
        }
    }

    public func load(mapId: String) -> PendingDraft? { loadDraft(for: mapId) }
    public func clear(mapId: String) { removeDraft(for: mapId) }
    public func list() -> [PendingDraft] { allDrafts() }

    /// Also drops an older version of our own that is still on the disk because writing this one failed or
    /// was no longer necessary. Anything newer and anything somebody else wrote stays.
    public func clear(mapId: String, ifStamp stamp: String?) {
        guard newestStamps[mapId] == Self.key(stamp) else { return }
        newestStamps[mapId] = nil
        replaceWaitingJob(of: mapId, with: nil)
        Self.queue.async {
            guard let url = self.draftURL(for: mapId) else { return }
            // Our own file need not be read again to know its stamp, which takes long for a large map.
            // Any doubt leads to the comparison of the stamps.
            let isOwnFile = self.ownFiles[mapId].map { $0 == LocalStorage.FileIdentity(path: url.path) } ?? false
            if !isOwnFile, self.fileManager.fileExists(atPath: url.path) {
                guard let onDisk = self.readStamp(url),
                      onDisk == Self.key(stamp) || onDisk == self.ownStamps[mapId] else { return }
            }
            self.removeFiles(of: mapId)
        }
    }

    public func mapIds() -> [String] {
        return Self.queue.sync { files(in: directoryURL) }
            .map { $0.lastPathComponent }
            .filter { $0.hasSuffix(Self.draftSuffix) }
            .map { String($0.dropLast(Self.draftSuffix.count)) }
    }

    public func waitUntilWritten() {
        Self.finishWriting()
        reportResults()
    }

    public func saveSent(mapId: String, fingerprints: [String]) {
        guard let target = url(for: mapId, suffix: Self.sentSuffix) else { return }
        Self.queue.async {
            if fingerprints.isEmpty {
                try? self.fileManager.removeItem(at: target)
            } else if let data = try? self.encoder.encode(fingerprints) {
                // The folder is missing if the server was faster than the very first draft.
                try? self.fileManager.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
                // Only helps to recognise our own version later, so it need not wait for the disk.
                try? data.write(to: target, options: .atomic)
            }
        }
    }

    public func loadSent(mapId: String) -> [String] {
        guard let url = url(for: mapId, suffix: Self.sentSuffix) else { return [] }
        return Self.queue.sync {
            (try? Data(contentsOf: url)).flatMap { try? decoder.decode([String].self, from: $0) } ?? []
        }
    }

    // MARK: - Order

    /// Drafts of old versions have no stamp.
    private static func key(_ stamp: String?) -> String { stamp ?? "" }

    private func replaceWaitingJob(of mapId: String, with job: Job?) {
        lock.lock()
        waitingJobs[mapId] = job
        lock.unlock()
    }

    private func start(_ job: Job, of mapId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard waitingJobs[mapId] === job else { return false }
        waitingJobs[mapId] = nil
        return true
    }

    private func reportResults() {
        lock.lock()
        let ready = results
        results = []
        lock.unlock()
        for report in ready { report() }
    }

    // MARK: - Files (only on the queue)

    private func write(_ draft: PendingDraft) throws {
        guard let target = draftURL(for: draft.map.id) else {
            throw NSError(domain: "DraftCache", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ungültige Map-ID."])
        }
        ownFiles[draft.map.id] = try writeFile(draft.json(), target)
        ownStamps[draft.map.id] = Self.key(draft.stamp)
    }

    private func removeFiles(of mapId: String) {
        ownStamps[mapId] = nil
        ownFiles[mapId] = nil
        for suffix in [Self.sentSuffix, Self.draftSuffix] {
            if let url = url(for: mapId, suffix: suffix) { try? fileManager.removeItem(at: url) }
        }
    }

    private func read(_ url: URL) -> PendingDraft? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let decoded = try? decoder.decode(PendingDraft.self, from: data) { return decoded }
        quarantineDamaged(url)
        return nil
    }

    /// Moves a corrupt draft file aside so the next save does not silently overwrite it (A-4 #9).
    private func quarantineDamaged(_ url: URL) {
        let base = url.lastPathComponent.hasSuffix(Self.draftSuffix)
            ? String(url.lastPathComponent.dropLast(Self.draftSuffix.count))
            : url.deletingPathExtension().lastPathComponent
        let stamp = Int(Date().timeIntervalSince1970)
        var target = directoryURL.appendingPathComponent("\(base).damaged-\(stamp).json", isDirectory: false)
        var n = 2
        while fileManager.fileExists(atPath: target.path) {
            target = directoryURL.appendingPathComponent("\(base).damaged-\(stamp)-\(n).json", isDirectory: false)
            n += 1
        }
        guard (try? fileManager.moveItem(at: url, to: target)) != nil else { return }
        lock.lock()
        damagedDraftCount += 1
        let total = damagedDraftCount
        let callback = onDamagedDraft
        lock.unlock()
        if let callback = callback {
            DispatchQueue.main.async { callback(total) }
        }
    }

    private func readStamp(_ url: URL) -> String? {
        struct Stamp: Decodable { let stamp: String? }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? decoder.decode(Stamp.self, from: data)).map { Self.key($0.stamp) }
    }

    private func url(for mapId: String, suffix: String) -> URL? {
        guard MindmapIdentifiers.isValidId(mapId) else { return nil }
        return directoryURL.appendingPathComponent("\(mapId)\(suffix)", isDirectory: false)
    }

    private func files(in directory: URL) -> [URL] {
        return (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
    }
}
