import Foundation

/// Copies of what the server had last, per server address in `cache/`, next to `drafts/`. Only for reading
/// without connection and for opening at once: unsent changes live in `DraftCache`, never here.
/// Use it from the main queue. Writing happens in the background and never waits for the disk.
public final class MapCache {
    private static let mapSuffix = ".map.json"

    private let directoryURL: URL
    private let queue = DispatchQueue(label: "de.cvl.mindmap-mac.cache", qos: .utility)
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
        write(maps, to: listURL)
    }

    public func loadList() -> [MapSummary]? {
        return read([MapSummary].self, from: listURL)
    }

    // MARK: - Maps

    public func save(_ document: MindmapDocument) {
        guard let url = url(for: document.id) else { return }
        mapIds.insert(document.id)
        write(document, to: url)
    }

    public func load(mapId: String) -> MindmapDocument? {
        guard mapIds.contains(mapId), let url = url(for: mapId),
              let document = read(MindmapDocument.self, from: url), document.id == mapId else { return nil }
        return document
    }

    public func remove(mapId: String) {
        guard let url = url(for: mapId) else { return }
        mapIds.remove(mapId)
        queue.async { try? FileManager.default.removeItem(at: url) }
    }

    /// For tests: returns once everything is on the disk.
    func waitUntilWritten() {
        queue.sync {}
    }

    // MARK: - Files

    private func write<Value: Encodable>(_ value: Value, to url: URL) {
        queue.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Waits for writes that are still under way, so that nothing older is read.
    private func read<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        return queue.sync {
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
    }
}
