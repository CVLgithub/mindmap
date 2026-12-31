import Foundation

/// Images and sketches of one server in `cache/<server>/assets/`. They never change under the same name, so
/// a copy stays valid for ever. Files that were not used for the longest time go first once there is too much.
public final class AssetCache {
    private let directoryURL: URL
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "de.cvl.mindmap-mac.assets", qos: .utility)
    /// Since the last look at the size of the folder. Only used on the queue.
    private var bytesWritten = 0

    public init(directoryURL: URL? = nil, server: String, maxBytes: Int = 100 * 1024 * 1024) {
        self.directoryURL = (directoryURL ?? LocalStorage.directory("cache"))
            .appendingPathComponent(LocalStorage.folderName(server: server), isDirectory: true)
            .appendingPathComponent("assets", isDirectory: true)
        self.maxBytes = maxBytes
        queue.async { self.trim() }
    }

    /// `completion` runs in the background, with nil if there is no copy.
    public func load(mapId: String, filename: String, completion: @escaping (Data?) -> Void) {
        guard let url = url(mapId: mapId, filename: filename) else {
            queue.async { completion(nil) }
            return
        }
        // Somebody is waiting for this one, unlike for the writes.
        queue.async(qos: .userInitiated, flags: .enforceQoS) {
            let data = try? Data(contentsOf: url)
            if data != nil {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            }
            completion(data)
        }
    }

    public func save(_ data: Data, mapId: String, filename: String) {
        guard data.count <= maxBytes / 4, let url = url(mapId: mapId, filename: filename) else { return }
        queue.async {
            try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
            guard (try? data.write(to: url, options: .atomic)) != nil else { return }
            self.bytesWritten += data.count
            if self.bytesWritten > self.maxBytes / 4 { self.trim() }
        }
    }

    /// For tests: returns once everything is on the disk.
    func waitUntilWritten() {
        queue.sync {}
    }

    /// Both names come from the server, so neither may lead out of the folder. Capital letters are encoded
    /// too, because the disk of a Mac usually does not tell them from small ones.
    func url(mapId: String, filename: String) -> URL? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_.")
        guard MindmapIdentifiers.isValidId(mapId), !filename.isEmpty,
              let map = mapId.addingPercentEncoding(withAllowedCharacters: allowed),
              let file = filename.addingPercentEncoding(withAllowedCharacters: allowed),
              map.utf8.count + file.utf8.count < 250 else { return nil }
        return directoryURL.appendingPathComponent("\(map)~\(file)", isDirectory: false)
    }

    private func trim() {
        bytesWritten = 0
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: Array(keys), options: []
        )) ?? []
        var entries = files.map { url -> (url: URL, size: Int, date: Date) in
            let values = try? url.resourceValues(forKeys: keys)
            return (url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        // A little more than necessary, so that not every new image leads here again
        for entry in entries where total > maxBytes / 10 * 9 {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}
