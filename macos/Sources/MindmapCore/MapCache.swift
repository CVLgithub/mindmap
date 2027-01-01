import Foundation

/// Copies of what the server had last, per server address in `cache/`, next to `drafts/`. Only for reading
/// without connection and for opening at once: unsent changes live in `DraftCache`, never here.
/// Use it from the main queue. Writing happens in the background and never waits for the disk.
public final class MapCache {
    private static let mapSuffix = ".map.json"

    private let directoryURL: URL
    private let queue = DispatchQueue(label: "de.cvl.mindmap-mac.cache", qos: .utility)
    /// Encoder and decoder are only used on the queue.
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// The maps used last, newest first, so that going back and forth between them does not read anything.
    private var recent: [MindmapDocument] = []
    private static let maxRecent = 3
    /// What `list.json` holds, or will hold once it is written.
    private var storedList: [MapSummary]?
    /// Maps that can be opened without connection.
    public private(set) var mapIds: Set<String>

    public init(directoryURL: URL? = nil, server: String) {
        let directory = (directoryURL ?? LocalStorage.directory("cache"))
            .appendingPathComponent(LocalStorage.folderName(server: server), isDirectory: true)
        self.directoryURL = directory
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        mapIds = Set(files.filter { $0.hasSuffix(Self.mapSuffix) }.map { String($0.dropLast(Self.mapSuffix.count)) })
    }

    private var listURL: URL { return directoryURL.appendingPathComponent("list.json", isDirectory: false) }

    private func url(for mapId: String) -> URL? {
        guard MindmapIdentifiers.isValidId(mapId) else { return nil }
        return directoryURL.appendingPathComponent(mapId + Self.mapSuffix, isDirectory: false)
    }

    // MARK: - List

    /// Also forgets the maps that are no longer in the list.
    public func saveList(_ maps: [MapSummary]) {
        for id in mapIds.subtracting(maps.map { $0.id }) { remove(mapId: id) }
        guard maps != storedList else { return }
        storedList = maps
        write({ [encoder] in try encoder.encode(maps) }, to: listURL) { [weak self] in
            // Otherwise the same list would never be written again, not even once the disk has room.
            if self?.storedList == maps { self?.storedList = nil }
        }
    }

    /// Small enough to read at once, also with hundreds of maps.
    public func loadList() -> [MapSummary]? {
        storedList = read([MapSummary].self, from: listURL)
        return storedList.map(MapList.unique)
    }

    // MARK: - Maps

    public func save(_ map: EncodedMap) {
        guard let url = url(for: map.document.id) else { return }
        mapIds.insert(map.document.id)
        remember(map.document)
        write(map.json, to: url)
    }

    /// Reads in the background. `completion` runs on the main queue, at once for a map that was just used.
    public func load(mapId: String, completion: @escaping (MindmapDocument?) -> Void) {
        guard mapIds.contains(mapId), let url = url(for: mapId) else { return completion(nil) }
        if let known = recent.first(where: { $0.id == mapId }) {
            remember(known)
            return completion(known)
        }
        // The user waits for this one, so it does not stay at the low priority of the queue.
        queue.async(qos: .userInitiated, flags: .enforceQoS) {
            let document = self.decode(MindmapDocument.self, from: url)
            DispatchQueue.main.async {
                // Removed or replaced in the meantime
                guard self.mapIds.contains(mapId) else { return completion(nil) }
                if let newer = self.recent.first(where: { $0.id == mapId }) { return completion(newer) }
                guard let document = document, document.id == mapId else { return completion(nil) }
                self.remember(document)
                completion(document)
            }
        }
    }

    /// The same, but waits for the disk.
    public func load(mapId: String) -> MindmapDocument? {
        guard mapIds.contains(mapId), let url = url(for: mapId) else { return nil }
        if let known = recent.first(where: { $0.id == mapId }) { return known }
        guard let document = read(MindmapDocument.self, from: url), document.id == mapId else { return nil }
        return document
    }

    private func remember(_ document: MindmapDocument) {
        recent = [document] + recent.filter { $0.id != document.id }.prefix(Self.maxRecent - 1)
    }

    public func remove(mapId: String) {
        guard let url = url(for: mapId) else { return }
        mapIds.remove(mapId)
        recent.removeAll { $0.id == mapId }
        queue.async { try? FileManager.default.removeItem(at: url) }
    }

    /// Memory is getting short. Other maps are read from the disk again when they are opened.
    public func forgetRecent(except mapId: String?) {
        recent.removeAll { $0.id != mapId }
    }

    /// Sizes of the maps kept in memory, for measurements.
    public var recentNodeCounts: [Int] { recent.map { $0.nodes.count } }

    /// For tests: returns once everything is on the disk.
    func waitUntilWritten() {
        queue.sync {}
    }

    // MARK: - Files

    /// `onFailure` runs on the main queue.
    private func write(_ content: @escaping () throws -> Data, to url: URL, onFailure: (() -> Void)? = nil) {
        queue.async {
            guard let data = try? content() else { return }
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                if let onFailure = onFailure { DispatchQueue.main.async(execute: onFailure) }
            }
        }
    }

    /// Waits for writes that are still under way, so that nothing older is read.
    private func read<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        return queue.sync { decode(type, from: url) }
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(type, from: $0) }
    }
}
