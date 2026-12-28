import Foundation

public struct PendingDraft: Codable, Equatable {
    public let map: MindmapDocument
    public let expectedRevision: Int
    public let savedAt: String
    public let isNewMap: Bool

    public init(
        map: MindmapDocument,
        expectedRevision: Int,
        savedAt: String = MindmapIdentifiers.isoTimestamp(),
        isNewMap: Bool = false
    ) {
        self.map = map
        self.expectedRevision = expectedRevision
        self.savedAt = savedAt
        self.isNewMap = isNewMap
    }
}

/// Atomic local offline draft store under `~/Library/Application Support/MindmapMac/drafts/`.
/// Guarantees no edits are lost when the server is unreachable.
public final class DraftCache {
    public let directoryURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let dir = directoryURL {
            self.directoryURL = dir
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.directoryURL = appSupport
                .appendingPathComponent("MindmapMac", isDirectory: true)
                .appendingPathComponent("drafts", isDirectory: true)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    public func draftURL(for mapId: String) -> URL? {
        guard MindmapIdentifiers.isValidId(mapId) else { return nil }
        return directoryURL.appendingPathComponent("\(mapId).draft.json", isDirectory: false)
    }

    /// Writes a draft atomically via temporary file + `synchronizeFile()` + `rename()`.
    public func saveDraft(_ draft: PendingDraft) throws {
        guard let targetURL = draftURL(for: draft.map.id) else {
            throw NSError(domain: "DraftCache", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ungültige Map-ID."])
        }
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let data = try encoder.encode(draft)
        let tmpName = ".\(draft.map.id).tmp.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)"
        let tmpURL = directoryURL.appendingPathComponent(tmpName, isDirectory: false)

        fileManager.createFile(atPath: tmpURL.path, contents: nil, attributes: nil)
        do {
            let handle = try FileHandle(forWritingTo: tmpURL)
            handle.write(data)
            handle.synchronizeFile()
            handle.closeFile()

            if fileManager.fileExists(atPath: targetURL.path) {
                _ = try fileManager.replaceItemAt(targetURL, withItemAt: tmpURL)
            } else {
                try fileManager.moveItem(at: tmpURL, to: targetURL)
            }
        } catch {
            try? fileManager.removeItem(at: tmpURL)
            throw error
        }
    }

    public func loadDraft(for mapId: String) -> PendingDraft? {
        guard let url = draftURL(for: mapId),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? decoder.decode(PendingDraft.self, from: data)
    }

    public func removeDraft(for mapId: String) {
        guard let url = draftURL(for: mapId) else { return }
        try? fileManager.removeItem(at: url)
    }

    public func allDrafts() -> [PendingDraft] {
        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var drafts: [PendingDraft] = []
        for file in files where file.lastPathComponent.hasSuffix(".draft.json") {
            if let data = try? Data(contentsOf: file),
               let draft = try? decoder.decode(PendingDraft.self, from: data) {
                drafts.append(draft)
            }
        }
        return drafts.sorted { $0.savedAt > $1.savedAt }
    }
}
