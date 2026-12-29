import Foundation

public struct PendingDraft: Codable, Equatable {
    public let map: MindmapDocument
    public let expectedRevision: Int
    public let savedAt: String
    /// The server does not have this map yet.
    public let isNewMap: Bool
    /// Tells two writers apart, so nobody removes a draft that somebody else wrote. Missing in old drafts.
    public let stamp: String?

    public init(
        map: MindmapDocument,
        expectedRevision: Int,
        savedAt: String = MindmapIdentifiers.isoTimestamp(),
        isNewMap: Bool = false,
        stamp: String? = nil
    ) {
        self.map = map
        self.expectedRevision = expectedRevision
        self.savedAt = savedAt
        self.isNewMap = isNewMap
        self.stamp = stamp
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

    /// Writes to a temporary file first, waits until it is on the disk and then swaps it in.
    /// `FileHandle.write` is no option: on a full disk it ends the app instead of throwing.
    public static func writeAtomically(_ data: Data, to target: URL) throws {
        func failure() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

        let directory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)

        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw failure() }
        do {
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < buffer.count, let base = buffer.baseAddress {
                    let written = write(descriptor, base + offset, buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw failure()
                    }
                    offset += written
                }
            }
            guard fsync(descriptor) == 0 else { throw failure() }
        } catch {
            close(descriptor)
            unlink(temporary.path)
            throw error
        }
        close(descriptor)
        guard rename(temporary.path, target.path) == 0 else {
            let error = failure()
            unlink(temporary.path)
            throw error
        }
    }
}

/// Atomic local store for changes the server does not have yet.
public final class DraftCache: PendingStore {
    private static let draftSuffix = ".draft.json"
    private static let sentSuffix = ".sent.json"

    public let directoryURL: URL
    private let rootURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()

    /// Without `server`, drafts lie directly in `directoryURL`, as versions up to 1.0.2 wrote them.
    public init(directoryURL: URL? = nil, server: String? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let root = directoryURL ?? LocalStorage.directory("drafts", fileManager: fileManager)
        self.rootURL = root
        self.directoryURL = server.map {
            root.appendingPathComponent(LocalStorage.folderName(server: $0), isDirectory: true)
        } ?? root
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        self.encoder = encoder
    }

    /// Drafts of versions up to 1.0.2 do not know their server. They belong to the one in the settings.
    public func adoptDraftsWithoutServer() {
        guard directoryURL != rootURL else { return }
        for file in files(in: rootURL) where file.lastPathComponent.hasSuffix(Self.draftSuffix) {
            let target = directoryURL.appendingPathComponent(file.lastPathComponent, isDirectory: false)
            guard !fileManager.fileExists(atPath: target.path) else { continue }
            try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try? fileManager.moveItem(at: file, to: target)
        }
    }

    public func draftURL(for mapId: String) -> URL? {
        return url(for: mapId, suffix: Self.draftSuffix)
    }

    public func saveDraft(_ draft: PendingDraft) throws {
        guard let target = draftURL(for: draft.map.id) else {
            throw NSError(domain: "DraftCache", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ungültige Map-ID."])
        }
        try LocalStorage.writeAtomically(encoder.encode(draft), to: target)
    }

    public func loadDraft(for mapId: String) -> PendingDraft? {
        return draftURL(for: mapId).flatMap(read)
    }

    public func removeDraft(for mapId: String) {
        for suffix in [Self.sentSuffix, Self.draftSuffix] {
            if let url = url(for: mapId, suffix: suffix) { try? fileManager.removeItem(at: url) }
        }
    }

    public func allDrafts() -> [PendingDraft] {
        return files(in: directoryURL)
            .filter { $0.lastPathComponent.hasSuffix(Self.draftSuffix) }
            .compactMap(read)
            .sorted { $0.savedAt > $1.savedAt }
    }

    // MARK: - PendingStore

    public func save(_ draft: PendingDraft) -> Bool {
        return (try? saveDraft(draft)) != nil
    }

    public func load(mapId: String) -> PendingDraft? { loadDraft(for: mapId) }
    public func clear(mapId: String) { removeDraft(for: mapId) }
    public func list() -> [PendingDraft] { allDrafts() }

    public func saveSent(mapId: String, fingerprints: [String]) {
        guard let target = url(for: mapId, suffix: Self.sentSuffix) else { return }
        if fingerprints.isEmpty {
            try? fileManager.removeItem(at: target)
        } else if let data = try? encoder.encode(fingerprints) {
            // Only helps to recognise our own version later, so it need not wait for the disk.
            try? data.write(to: target, options: .atomic)
        }
    }

    public func loadSent(mapId: String) -> [String] {
        guard let url = url(for: mapId, suffix: Self.sentSuffix), let data = try? Data(contentsOf: url) else { return [] }
        return (try? decoder.decode([String].self, from: data)) ?? []
    }

    // MARK: - Files

    private func url(for mapId: String, suffix: String) -> URL? {
        guard MindmapIdentifiers.isValidId(mapId) else { return nil }
        return directoryURL.appendingPathComponent("\(mapId)\(suffix)", isDirectory: false)
    }

    private func read(_ url: URL) -> PendingDraft? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(PendingDraft.self, from: data)
    }

    private func files(in directory: URL) -> [URL] {
        return (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
    }
}
