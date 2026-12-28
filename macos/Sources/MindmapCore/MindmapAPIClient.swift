import Foundation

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
    case notFound(String)
    case server(Int, String)
    case decoding(String)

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
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(baseURL: URL, session: URLSession? = nil) {
        self.baseURL = baseURL
        if let session = session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            config.httpAdditionalHeaders = [
                "Accept": "application/json",
                "User-Agent": "MindmapMac/1.0 (macOS 10.15)"
            ]
            self.session = URLSession(configuration: config)
        }
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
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
        struct ListResponse: Decodable { let maps: [MapSummary] }
        performRequest(method: "GET", path: "/api/maps", bodyData: nil) { (result: Result<ListResponse, MindmapAPIError>) in
            completion(result.map { $0.maps })
        }
    }

    public func createMap(
        title: String? = nil,
        id: String? = nil,
        map: MindmapDocument? = nil,
        completion: @escaping (Result<MindmapDocument, MindmapAPIError>) -> Void
    ) {
        struct CreateBody: Encodable {
            let id: String?
            let title: String?
            let map: MindmapDocument?
        }
        struct MapEnvelope: Decodable { let map: MindmapDocument }
        do {
            let data = try encoder.encode(CreateBody(id: id, title: title, map: map))
            performRequest(method: "POST", path: "/api/maps", bodyData: data) { (result: Result<MapEnvelope, MindmapAPIError>) in
                completion(result.map { $0.map })
            }
        } catch {
            completion(.failure(.decoding(error.localizedDescription)))
        }
    }

    public func getMap(id: String, completion: @escaping (Result<MindmapDocument, MindmapAPIError>) -> Void) {
        guard let encodedId = encodePathComponent(id) else {
            completion(.failure(.invalidURL(id)))
            return
        }
        struct MapEnvelope: Decodable { let map: MindmapDocument }
        performRequest(method: "GET", path: "/api/maps/\(encodedId)", bodyData: nil) { (result: Result<MapEnvelope, MindmapAPIError>) in
            completion(result.map { $0.map })
        }
    }

    public func saveMap(
        _ map: MindmapDocument,
        expectedRevision: Int? = nil,
        completion: @escaping (Result<MindmapDocument, MindmapAPIError>) -> Void
    ) {
        guard let encodedId = encodePathComponent(map.id) else {
            completion(.failure(.invalidURL(map.id)))
            return
        }
        struct SaveBody: Encodable {
            let map: MindmapDocument
            let expectedRevision: Int?
        }
        struct MapEnvelope: Decodable { let map: MindmapDocument }
        do {
            let data = try encoder.encode(SaveBody(map: map, expectedRevision: expectedRevision))
            performRequest(method: "PUT", path: "/api/maps/\(encodedId)", bodyData: data) { (result: Result<MapEnvelope, MindmapAPIError>) in
                completion(result.map { $0.map })
            }
        } catch {
            completion(.failure(.decoding(error.localizedDescription)))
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
        struct TrashListResponse: Decodable { let items: [TrashItem] }
        performRequest(method: "GET", path: "/api/trash", bodyData: nil) { (result: Result<TrashListResponse, MindmapAPIError>) in
            completion(result.map { $0.items })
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

    // MARK: - Conflict Payload Parsing (exposed for unit tests)

    public static func parseErrorResponse(statusCode: Int, data: Data) -> MindmapAPIError {
        let decoder = JSONDecoder()

        if statusCode == 409 {
            struct ConflictPayload: Decodable {
                let error: String?
                let serverMap: MindmapDocument?
                let serverRevision: Int?
                let expectedRevision: Int?
                let message: String?
            }
            if let payload = try? decoder.decode(ConflictPayload.self, from: data),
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
        let message = (try? decoder.decode(ErrorEnvelope.self, from: data))?.message ?? ""
        if statusCode == 404 {
            return .notFound(message)
        }
        return .server(statusCode, message)
    }

    // MARK: - Internal Transport

    private func encodePathComponent(_ id: String) -> String? {
        guard MindmapIdentifiers.isValidId(id) else { return nil }
        return id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
    }

    private func endpointURL(for path: String) -> URL? {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + path)
    }

    private func performRequest<T: Decodable>(
        method: String,
        path: String,
        bodyData: Data?,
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
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        let host = baseURL.host ?? baseURL.absoluteString
        let decoder = self.decoder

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
                let decoded = try decoder.decode(T.self, from: responseData)
                completion(.success(decoded))
            } catch {
                completion(.failure(.decoding(error.localizedDescription)))
            }
        }
        dataTask.resume()
    }
}
