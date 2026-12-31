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
        let drafts = DraftCache(server: address)
        drafts.adoptDraftsWithoutServer()
        saver = MapSaver(transport: ClientTransport(client: client), store: drafts)
    }

    /// Custom dependency initializer for isolated headless benchmarks (uses temp directories and stub transport).
    init(address: String, client: MindmapAPIClient, saver: MapSaver, cache: MapCache) {
        self.address = address
        self.client = client
        self.saver = saver
        self.cache = cache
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

    func save(_ document: MindmapDocument, expectedRevision: Int, completion: @escaping Completion) {
        client.saveMap(document, expectedRevision: expectedRevision, completion: onMain(completion))
    }

    func create(_ document: MindmapDocument, completion: @escaping Completion) {
        let answer = onMain(completion)
        client.createMap(title: document.title, id: document.id, map: document) { answer($0.map { EncodedMap($0) }) }
    }

    func load(mapId: String, completion: @escaping Completion) {
        client.getMap(id: mapId, completion: onMain(completion))
    }
}
