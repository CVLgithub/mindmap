import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ConflictDetails: Equatable {
    public let serverMap: MindmapDocument
    public let serverRevision: Int
    public let expectedRevision: Int

    public init(serverMap: MindmapDocument, serverRevision: Int, expectedRevision: Int) {
        self.serverMap = serverMap
        self.serverRevision = serverRevision
        self.expectedRevision = expectedRevision
    }
}

public enum MindmapAPIError: Error, Equatable {
    case invalidURL(String)
    case tlsCertificate(String)
    case network(String)
    case conflict(ConflictDetails)
    /// A map with this id is already there (only when creating one).
    case alreadyExists(String)
    /// The server itself says that it is not there. A 404 from anything in between is a `server` error.
    case notFound(String)
    case server(Int, String)
    case decoding(String)

    /// Short form of `MindmapAPIClient.tlsErrorMessage`, which only fits into the settings.
    public static let untrustedCertificate = "Dem Zertifikat des Servers wird nicht vertraut."

    /// Text for the user (DESIGN.md §8.4a, as `errorText` in the web app). Texts of the server or the
    /// system are never shown. `fallback` says what did not work, for causes that need no explanation.
    public func userText(_ fallback: String) -> String {
        switch self {
        case .network:
            return "Der Server ist nicht erreichbar. Bitte prüfe die Verbindung."
        case .tlsCertificate:
            return Self.untrustedCertificate
        case .invalidURL:
            return "Die Server-Adresse ist ungültig."
        case .server(413, _):
            return "Das ist zu groß für den Server."
        case .server(let status, _) where [502, 503, 504].contains(status):
            return "Der Server ist gerade nicht erreichbar. Versuche es gleich noch einmal."
        case .server(let status, _) where status >= 500:
            return "\(fallback) Der Server hatte einen Fehler."
        case .server, .conflict, .alreadyExists, .notFound, .decoding:
            return fallback
        }
    }

    public var localizedDescriptionGerman: String {
        switch self {
        case .invalidURL(let url):
            return "Ungültige Server-Adresse: „\(url)“."
        case .tlsCertificate(let message):
            return message
        case .network(let message):
            return message
        case .conflict:
            return "Diese Mindmap wurde auf einem anderen Gerät geändert."
        case .alreadyExists:
            return "Eine Mindmap mit dieser ID gibt es schon."
        case .notFound(let message):
            return message.isEmpty ? "Eintrag nicht gefunden." : message
        case .server(let code, let message):
            return message.isEmpty ? "Serverfehler (\(code))." : "Serverfehler (\(code)): \(message)"
        case .decoding(let message):
            return "Antwort des Servers konnte nicht gelesen werden: \(message)"
        }
    }
}

/// Pure URLSession completion-handler REST client (strictly macOS 10.15, no Swift Concurrency).
/// Never disables TLS certificate validation.
public final class MindmapAPIClient {
    public static let defaultBaseURLString = "https://mindmap.pi"

    public let baseURL: URL
    private let session: URLSession
    /// A session that was handed in belongs to somebody else.
    private let ownsSession: Bool
    /// Large maps and images take a while to encode, so this never happens on the main queue.
    private static let encodeQueue = DispatchQueue(label: "de.cvl.mindmap-mac.encode", qos: .userInitiated)

    public init(baseURL: URL, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.session = session ?? URLSession(
            configuration: Self.makeConfiguration(), delegate: RedirectGuardDelegate(), delegateQueue: nil
        )
        ownsSession = session == nil
    }

    /// Read requests follow normal redirects. Writing requests only follow 307/308 when the method stays unchanged,
    /// so a proxy redirect (301/302) can never turn a PUT/POST into a GET.
    static func shouldFollowRedirect(originalMethod: String?, statusCode: Int, newMethod: String?) -> Bool {
        let orig = (originalMethod ?? "GET").uppercased()
        if orig == "GET" || orig == "HEAD" { return true }
        return (statusCode == 307 || statusCode == 308) && newMethod?.uppercased() == orig
    }

    /// For tests: a session of its own that answers without a network.
    init(baseURL: URL, configuration: URLSessionConfiguration, delegate: URLSessionDelegate) {
        self.baseURL = baseURL
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        ownsSession = true
    }

    /// A session stays in memory until it is told to end. Requests that are still running arrive as usual.
    deinit {
        if ownsSession { session.finishTasksAndInvalidate() }
    }

    /// `timeoutIntervalForRequest` aborts stalled requests without progress; `timeoutIntervalForResource`
    /// stays generous so large ZIP backups, image uploads and big maps are not cut off mid-transfer (A-2).
    static func makeConfiguration(
        requestTimeout: TimeInterval = 15,
        resourceTimeout: TimeInterval = 10 * 60
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.httpAdditionalHeaders = [
            "Accept": "application/json",
            "User-Agent": "MindmapMac/1.0 (macOS 10.15)"
        ]
        // Every request ignores it anyway, and maps and images have their own copies.
        config.urlCache = nil
        return config
    }

    public convenience init?(baseURLString: String, session: URLSession? = nil) {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return nil
        }
        self.init(baseURL: url, session: session)
    }

    // MARK: - TLS & Error Classification (matches paperless-mac)

    public static func isTLSCertificateError(_ error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain else { return false }
        let certCodes: Set<Int> = [
            NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateNotYetValid,
            NSURLErrorClientCertificateRejected,
            NSURLErrorClientCertificateRequired,
            NSURLErrorSecureConnectionFailed
        ]
        return certCodes.contains(error.code)
    }

    public static func tlsErrorMessage(host: String) -> String {
        return "Zertifikatsfehler bei „\(host)“: Das HTTPS-Zertifikat wird vom macOS-Schlüsselbund nicht als vertrauenswürdig erkannt. Wenn dein Server eine eigene CA nutzt, importiere das CA-Zertifikat in die macOS-Schlüsselbundverwaltung („System“ → „Immer vertrauen“). Die Zertifikatsprüfung wird aus Sicherheitsgründen nicht umgangen."
    }

    public static func classifyTransportError(_ error: Error, host: String) -> MindmapAPIError {
        let nsError = error as NSError
        if isTLSCertificateError(nsError) {
            return .tlsCertificate(tlsErrorMessage(host: host))
        }
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return .network("Keine Verbindung zum Server „\(host)“.")
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return .network("Server „\(host)“ wurde im Netzwerk nicht gefunden.")
            case NSURLErrorCannotConnectToHost:
                return .network("Verbindung zu „\(host)“ wurde abgelehnt.")
            case NSURLErrorTimedOut:
                return .network("Zeitüberschreitung bei der Verbindung zu „\(host)“.")
            default:
                break
            }
        }
        return .network(error.localizedDescription)
    }

    // MARK: - API Endpoints

    public func checkHealth(completion: @escaping (Result<HealthResponse, MindmapAPIError>) -> Void) {
        performRequest(method: "GET", path: "/api/health", bodyData: nil, completion: completion)
    }

    public func listMaps(completion: @escaping (Result<[MapSummary], MindmapAPIError>) -> Void) {
        struct ListResponse: Decodable { let maps: ReadableItems<MapSummary> }
        performRequest(method: "GET", path: "/api/maps", bodyData: nil) { (result: Result<ListResponse, MindmapAPIError>) in
            completion(result.map { MapList.unique($0.maps.items) })
        }
    }

    public func createMap(
        title: String,
        id: String,
        map: EncodedMap,
        copiedFrom sourceMapId: String? = nil,
        completion: @escaping (Result<EncodedMap, MindmapAPIError>) -> Void
    ) {
        struct Rest: Encodable {
            let id: String
            let title: String
        }
        // The server takes the source map for images from `map.id`, while `id` sets the id of the new map.
        let payload: EncodedMap
        if let sourceMapId = sourceMapId, sourceMapId != map.document.id {
            var doc = map.document
            doc.id = sourceMapId
            payload = EncodedMap(doc)
        } else {
            payload = map
        }
        performRequest(
            method: "POST", path: "/api/maps", body: { try payload.json(with: Rest(id: id, title: title)) },
            decode: EncodedMap.init(answer:), completion: completion
        )
    }

    public func getMap(id: String, completion: @escaping (Result<EncodedMap, MindmapAPIError>) -> Void) {
        guard let encodedId = encodePathComponent(id) else {
            completion(.failure(.invalidURL(id)))
            return
        }
        performRequest(method: "GET", path: "/api/maps/\(encodedId)", bodyData: nil, decode: EncodedMap.init(answer:), completion: completion)
    }

    public func saveMap(
        _ map: EncodedMap,
        basedOn base: SavedVersion,
        completion: @escaping (Result<EncodedMap, MindmapAPIError>) -> Void
    ) {
        guard let encodedId = encodePathComponent(map.document.id) else {
            completion(.failure(.invalidURL(map.document.id)))
            return
        }
        // Servers that do not know `expectedCreatedAt` ignore it
        struct Rest: Encodable {
            let expectedRevision: Int
            let expectedCreatedAt: String?
        }
        let rest = Rest(expectedRevision: base.revision, expectedCreatedAt: base.createdAt)
        // The answer need not repeat the map. Servers that do not know this send it anyway.
        performRequest(
            method: "PUT", path: "/api/maps/\(encodedId)", headers: ["Prefer": "return=minimal"], body: { try map.json(with: rest) },
            decode: { try EncodedMap(answer: $0, to: map) }, completion: completion
        )
    }

    public func setPinned(
        id: String,
        pinned: Bool,
        completion: @escaping (Result<Bool, MindmapAPIError>) -> Void
    ) {
        guard let encodedId = encodePathComponent(id) else {
            completion(.failure(.invalidURL(id)))
            return
        }
        struct PinBody: Encodable { let pinned: Bool }
        struct PinResponse: Decodable { let pinned: Bool }
        performRequest(method: "PUT", path: "/api/maps/\(encodedId)/pin", body: PinBody(pinned: pinned)) { (result: Result<PinResponse, MindmapAPIError>) in
            completion(result.map { $0.pinned })
        }
    }

    public func deleteMap(id: String, completion: @escaping (Result<TrashItem, MindmapAPIError>) -> Void) {
        guard let encodedId = encodePathComponent(id) else {
            completion(.failure(.invalidURL(id)))
            return
        }
        struct DeleteEnvelope: Decodable { let trashed: TrashItem }
        performRequest(method: "DELETE", path: "/api/maps/\(encodedId)", bodyData: nil) { (result: Result<DeleteEnvelope, MindmapAPIError>) in
            completion(result.map { $0.trashed })
        }
    }

    public func listTrash(completion: @escaping (Result<[TrashItem], MindmapAPIError>) -> Void) {
        struct TrashListResponse: Decodable { let items: ReadableItems<TrashItem> }
        performRequest(method: "GET", path: "/api/trash", bodyData: nil) { (result: Result<TrashListResponse, MindmapAPIError>) in
            completion(result.map { $0.items.items })
        }
    }

    public func getTrashedMap(id: String, completion: @escaping (Result<MindmapDocument, MindmapAPIError>) -> Void) {
        guard let encodedId = encodePathComponent(id) else {
            completion(.failure(.invalidURL(id)))
            return
        }
        struct MapEnvelope: Decodable { let map: MindmapDocument }
        performRequest(method: "GET", path: "/api/trash/\(encodedId)", bodyData: nil) { (result: Result<MapEnvelope, MindmapAPIError>) in
            completion(result.map { $0.map })
        }
    }

    public func restoreTrash(id: String, completion: @escaping (Result<RestoreTrashResult, MindmapAPIError>) -> Void) {
        guard let encodedId = encodePathComponent(id) else {
            completion(.failure(.invalidURL(id)))
            return
        }
        performRequest(method: "POST", path: "/api/trash/\(encodedId)/restore", bodyData: nil, completion: completion)
    }

    public func deleteTrash(id: String, completion: @escaping (Result<String, MindmapAPIError>) -> Void) {
        guard let encodedId = encodePathComponent(id) else {
            completion(.failure(.invalidURL(id)))
            return
        }
        struct DeletedEnvelope: Decodable { let deleted: String }
        performRequest(method: "DELETE", path: "/api/trash/\(encodedId)", bodyData: nil) { (result: Result<DeletedEnvelope, MindmapAPIError>) in
            completion(result.map { $0.deleted })
        }
    }

    // MARK: - Etappe 3: Assets (Images & Editable SVG Sketches)

    public func assetURL(mapId: String, filename: String) -> URL? {
        guard let encodedMap = encodePathComponent(mapId),
              let encodedFile = encodeAssetFilename(filename) else {
            return nil
        }
        return endpointURL(for: "/api/maps/\(encodedMap)/assets/\(encodedFile)")
    }

    public func uploadImageAsset(
        mapId: String,
        data: Data,
        filename: String,
        mimeType: String,
        width: Double? = nil,
        height: Double? = nil,
        alt: String? = nil,
        completion: @escaping (Result<AssetUploadResult, MindmapAPIError>) -> Void
    ) {
        guard let encodedMap = encodePathComponent(mapId) else {
            completion(.failure(.invalidURL(mapId)))
            return
        }
        Self.encodeQueue.async {
            let boundary = "MindmapBoundary-\(UUID().uuidString)"
            self.performRequest(
                method: "POST",
                path: "/api/maps/\(encodedMap)/assets",
                bodyData: Self.multipartBody(
                    boundary: boundary,
                    data: data,
                    filename: filename,
                    mimeType: mimeType,
                    width: width,
                    height: height,
                    alt: alt
                ),
                contentType: "multipart/form-data; boundary=\(boundary)",
                completion: completion
            )
        }
    }

    private static func multipartBody(
        boundary: String,
        data: Data,
        filename: String,
        mimeType: String,
        width: Double?,
        height: Double?,
        alt: String?
    ) -> Data {
        var body = Data()
        body.reserveCapacity(data.count + 1024)
        func appendText(_ string: String) {
            if let d = string.data(using: .utf8) { body.append(d) }
        }
        func appendField(name: String, value: String) {
            appendText("--\(boundary)\r\n")
            appendText("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            appendText("\(value)\r\n")
        }

        appendField(name: "type", value: "image")
        if let w = width { appendField(name: "width", value: "\(Int(w.rounded()))") }
        if let h = height { appendField(name: "height", value: "\(Int(h.rounded()))") }
        if let alt = alt, !alt.isEmpty { appendField(name: "alt", value: alt) }

        let safeFilename = filename.replacingOccurrences(of: "\"", with: "_")
        appendText("--\(boundary)\r\n")
        appendText("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeFilename)\"\r\n")
        appendText("Content-Type: \(mimeType)\r\n\r\n")
        body.append(data)
        appendText("\r\n--\(boundary)--\r\n")
        return body
    }

    public func createSketchAsset(
        mapId: String,
        svg: String,
        width: Double = 800,
        height: Double = 520,
        alt: String? = nil,
        completion: @escaping (Result<AssetUploadResult, MindmapAPIError>) -> Void
    ) {
        guard let encodedMap = encodePathComponent(mapId) else {
            completion(.failure(.invalidURL(mapId)))
            return
        }
        struct SketchBody: Encodable {
            let type: String
            let svg: String
            let width: Double
            let height: Double
            let alt: String?
        }
        let body = SketchBody(type: "sketch", svg: svg, width: width, height: height, alt: alt)
        performRequest(method: "POST", path: "/api/maps/\(encodedMap)/assets", body: body, completion: completion)
    }

    public func fetchAssetData(
        mapId: String,
        filename: String,
        completion: @escaping (Result<Data, MindmapAPIError>) -> Void
    ) {
        guard let encodedMap = encodePathComponent(mapId),
              let encodedFile = encodeAssetFilename(filename) else {
            completion(.failure(.invalidURL("\(mapId)/\(filename)")))
            return
        }
        performRawRequest(method: "GET", path: "/api/maps/\(encodedMap)/assets/\(encodedFile)", completion: completion)
    }

    // MARK: - Etappe 4: Paperless-ngx (strictly GET-only via backend proxy)

    public func fetchPaperlessStatus(completion: @escaping (Result<PaperlessStatusResponse, MindmapAPIError>) -> Void) {
        performRequest(method: "GET", path: "/api/paperless/status", bodyData: nil, completion: completion)
    }

    public func searchPaperless(
        query: String,
        completion: @escaping (Result<PaperlessSearchResponse, MindmapAPIError>) -> Void
    ) {
        let encoded = Self.encodeQueryValue(query)
        performRequest(method: "GET", path: "/api/paperless/search?q=\(encoded)", bodyData: nil, completion: completion)
    }

    // MARK: - Etappe 5: Global Search, History & ZIP Backup

    public func searchAllMaps(
        query: String,
        limit: Int = 50,
        completion: @escaping (Result<[SearchResultItem], MindmapAPIError>) -> Void
    ) {
        struct SearchResponse: Decodable {
            let query: String
            let results: ReadableItems<SearchResultItem>
        }
        let encoded = Self.encodeQueryValue(query)
        performRequest(method: "GET", path: "/api/search?q=\(encoded)&limit=\(limit)", bodyData: nil) { (result: Result<SearchResponse, MindmapAPIError>) in
            completion(result.map { $0.results.items })
        }
    }

    public func listHistory(
        mapId: String,
        completion: @escaping (Result<[HistoryVersionInfo], MindmapAPIError>) -> Void
    ) {
        guard let encodedMap = encodePathComponent(mapId) else {
            completion(.failure(.invalidURL(mapId)))
            return
        }
        struct HistoryListEnvelope: Decodable { let versions: ReadableItems<HistoryVersionInfo> }
        performRequest(method: "GET", path: "/api/maps/\(encodedMap)/history", bodyData: nil) { (result: Result<HistoryListEnvelope, MindmapAPIError>) in
            completion(result.map { $0.versions.items })
        }
    }

    public func fetchHistoryVersion(
        mapId: String,
        versionId: String,
        completion: @escaping (Result<MindmapDocument, MindmapAPIError>) -> Void
    ) {
        guard let encodedMap = encodePathComponent(mapId),
              let encodedVer = encodeAssetFilename(versionId) else {
            completion(.failure(.invalidURL("\(mapId)/\(versionId)")))
            return
        }
        struct MapEnvelope: Decodable { let map: MindmapDocument }
        performRequest(method: "GET", path: "/api/maps/\(encodedMap)/history/\(encodedVer)", bodyData: nil) { (result: Result<MapEnvelope, MindmapAPIError>) in
            completion(result.map { $0.map })
        }
    }

    /// The backup can be as large as all images together, so it goes directly onto the disk. The temporary file
    /// belongs to whoever gets it, see `LocalStorage.place`.
    public func downloadAllMapsZip(completion: @escaping (Result<URL, MindmapAPIError>) -> Void) {
        let path = "/api/export/zip"
        guard let url = endpointURL(for: path) else {
            completion(.failure(.invalidURL(path)))
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let host = baseURL.host ?? baseURL.absoluteString
        let task = session.downloadTask(with: request) { file, response, error in
            if let error = error { return completion(.failure(Self.classifyTransportError(error, host: host))) }
            completion(Self.keepZip(file, response: response, host: host))
        }
        task.resume()
    }

    /// The system deletes `file` as soon as the handler of the download returns, so it is moved away before that.
    static func keepZip(_ file: URL?, response: URLResponse?, host: String) -> Result<URL, MindmapAPIError> {
        guard let http = response as? HTTPURLResponse, let file = file else {
            return .failure(.network("Ungültige Serverantwort von „\(host)“."))
        }
        let handle = try? FileHandle(forReadingFrom: file)
        defer { handle?.closeFile() }
        guard (200...299).contains(http.statusCode) else {
            // A text of the server, but nobody knows what is in between.
            let text = handle?.readData(ofLength: 1024 * 1024) ?? Data()
            return .failure(parseErrorResponse(statusCode: http.statusCode, data: text))
        }
        // In a hotel, the page of its Wi-Fi comes instead. It must not replace an older backup.
        guard handle?.readData(ofLength: 2) == Data("PK".utf8) else { return .failure(.decoding("keine ZIP-Datei")) }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip", isDirectory: false)
        do {
            try FileManager.default.moveItem(at: file, to: kept)
            return .success(kept)
        } catch {
            return .failure(.decoding(error.localizedDescription))
        }
    }

    // MARK: - Conflict Payload Parsing (exposed for unit tests)

    public static func parseErrorResponse(statusCode: Int, data: Data) -> MindmapAPIError {
        if statusCode == 409 {
            struct ConflictPayload: Decodable {
                let error: String?
                let serverMap: MindmapDocument?
                let serverRevision: Int?
                let expectedRevision: Int?
                let message: String?
            }
            if let payload = try? JSONAnswer.decode(ConflictPayload.self, from: data).value,
               let serverMap = payload.serverMap {
                return .conflict(
                    ConflictDetails(
                        serverMap: serverMap,
                        serverRevision: payload.serverRevision ?? serverMap.revision,
                        expectedRevision: payload.expectedRevision ?? 0
                    )
                )
            }
        }

        struct ErrorEnvelope: Decodable {
            let error: String?
            let message: String?
        }
        let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
        let message = envelope?.message ?? ""
        if statusCode == 404 && envelope?.error == "not_found" {
            return .notFound(message)
        }
        if statusCode == 409 && envelope?.error == "already_exists" {
            return .alreadyExists(message)
        }
        return .server(statusCode, message)
    }

    // MARK: - Internal Transport

    private func encodePathComponent(_ id: String) -> String? {
        guard MindmapIdentifiers.isValidId(id) else { return nil }
        return id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
    }

    /// `.urlQueryAllowed` keeps `&`, `+` and `=`, which would cut off terms such as "A & B".
    static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private func encodeAssetFilename(_ name: String) -> String? {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), !name.contains(".."), !name.hasPrefix(".") else {
            return nil
        }
        return name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
    }

    private func endpointURL(for path: String) -> URL? {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + path)
    }

    private func performRawRequest(
        method: String,
        path: String,
        completion: @escaping (Result<Data, MindmapAPIError>) -> Void
    ) {
        guard let url = endpointURL(for: path) else {
            completion(.failure(.invalidURL(path)))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let host = baseURL.host ?? baseURL.absoluteString
        let dataTask = session.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(Self.classifyTransportError(error, host: host)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.network("Ungültige Serverantwort von „\(host)“.")))
                return
            }
            let responseData = data ?? Data()
            guard (200...299).contains(http.statusCode) else {
                completion(.failure(Self.parseErrorResponse(statusCode: http.statusCode, data: responseData)))
                return
            }
            completion(.success(responseData))
        }
        dataTask.resume()
    }

    private func performRequest<Body: Encodable, T: Decodable>(
        method: String,
        path: String,
        body: Body,
        completion: @escaping (Result<T, MindmapAPIError>) -> Void
    ) {
        performRequest(method: method, path: path, body: { try JSONEncoder().encode(body) }, decode: Self.decode, completion: completion)
    }

    private func performRequest<T>(
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: @escaping () throws -> Data,
        decode: @escaping (Data) throws -> T,
        completion: @escaping (Result<T, MindmapAPIError>) -> Void
    ) {
        Self.encodeQueue.async {
            do {
                let data = try body()
                self.performRequest(
                    method: method, path: path, headers: headers, bodyData: data, decode: decode, completion: completion
                )
            } catch {
                completion(.failure(.decoding(error.localizedDescription)))
            }
        }
    }

    private func performRequest<T: Decodable>(
        method: String,
        path: String,
        bodyData: Data?,
        contentType: String = "application/json; charset=utf-8",
        completion: @escaping (Result<T, MindmapAPIError>) -> Void
    ) {
        performRequest(
            method: method, path: path, bodyData: bodyData, contentType: contentType, decode: Self.decode, completion: completion
        )
    }

    /// Answers arrive on several threads at once, and a decoder must not be shared between them.
    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        return try JSONAnswer.decode(T.self, from: data).value
    }

    private func performRequest<T>(
        method: String,
        path: String,
        headers: [String: String] = [:],
        bodyData: Data?,
        contentType: String = "application/json; charset=utf-8",
        decode: @escaping (Data) throws -> T,
        completion: @escaping (Result<T, MindmapAPIError>) -> Void
    ) {
        guard let url = endpointURL(for: path) else {
            completion(.failure(.invalidURL(path)))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let bodyData = bodyData {
            request.httpBody = bodyData
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }

        let host = baseURL.host ?? baseURL.absoluteString

        let dataTask = session.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(Self.classifyTransportError(error, host: host)))
                return
            }

            guard let http = response as? HTTPURLResponse else {
                completion(.failure(.network("Ungültige Serverantwort von „\(host)“.")))
                return
            }

            let responseData = data ?? Data()
            guard (200...299).contains(http.statusCode) else {
                completion(.failure(Self.parseErrorResponse(statusCode: http.statusCode, data: responseData)))
                return
            }

            do {
                completion(.success(try decode(responseData)))
            } catch {
                completion(.failure(.decoding(error.localizedDescription)))
            }
        }
        dataTask.resume()
    }
}

private final class RedirectGuardDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let allow = MindmapAPIClient.shouldFollowRedirect(
            originalMethod: task.originalRequest?.httpMethod,
            statusCode: response.statusCode,
            newMethod: request.httpMethod
        )
        completionHandler(allow ? request : nil)
    }
}
