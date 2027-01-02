import Foundation
import MindmapCore

/// Everything that belongs to one server address: the client, and the changes waiting for this server.
/// Another address gets another session, so nothing ever goes to the wrong server.
final class ServerSession {
    let address: String
    let client: MindmapAPIClient
    let saver: MapSaver
    let cache: MapCache
    /// Nil in benchmarks.
    let drafts: DraftCache?
    /// Nil in benchmarks.
    let assets: AssetCache?
    /// For settings that belong to this server.
    var key: String { return LocalStorage.folderName(server: address) }

    /// Nil if the address is not a valid URL.
    init?(address: String) {
        guard let client = MindmapAPIClient(baseURLString: address) else { return nil }
        self.address = address
        self.client = client
        cache = MapCache(server: address)
        assets = AssetCache(server: address)
        let draftCache = DraftCache(server: address)
        draftCache.adoptDraftsWithoutServer()
        drafts = draftCache
        saver = MapSaver(transport: ClientTransport(client: client), store: draftCache)
    }

    /// Custom dependency initializer for isolated headless benchmarks (uses temp directories and stub transport).
    init(address: String, client: MindmapAPIClient, saver: MapSaver, cache: MapCache) {
        self.address = address
        self.client = client
        self.saver = saver
        self.cache = cache
        drafts = nil
        assets = nil
    }
}

/// Hands the answers of the client over on the main queue, where everything else runs.
private final class ClientTransport: MapTransport {
    private let client: MindmapAPIClient

    init(client: MindmapAPIClient) {
        self.client = client
    }

    private func onMain(_ completion: @escaping Completion) -> Completion {
        return { result in DispatchQueue.main.async { completion(result) } }
    }

    func save(_ map: EncodedMap, basedOn base: SavedVersion, completion: @escaping Completion) {
        client.saveMap(map, basedOn: base, completion: onMain(completion))
    }

    func create(_ map: EncodedMap, copiedFrom sourceMapId: String?, completion: @escaping Completion) {
        client.createMap(title: map.document.title, id: map.document.id, map: map, copiedFrom: sourceMapId, completion: onMain(completion))
    }

    func load(mapId: String, completion: @escaping Completion) {
        client.getMap(id: mapId, completion: onMain(completion))
    }
}
