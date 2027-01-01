import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import XCTest
@testable import MindmapCore

final class MindmapAPIClientTests: XCTestCase {
    func testKeepsNoSecondCopyOfAnswers() {
        XCTAssertNil(MindmapAPIClient.makeConfiguration().urlCache)
    }

    // MARK: - Backup

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backup-\(UUID().uuidString)", isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    /// What the app gets once a download has ended with `text` in its file.
    private func keep(_ text: String, status: Int = 200) throws -> Result<URL, MindmapAPIError> {
        let file = folder.appendingPathComponent("download.tmp")
        try Data(text.utf8).write(to: file)
        let url = try XCTUnwrap(URL(string: "https://mindmap.example/api/export/zip"))
        return MindmapAPIClient.keepZip(
            file, response: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil), host: "mindmap.example"
        )
    }

    func testBackupReplacesTheOldOneOnlyOnceItIsComplete() throws {
        let target = folder.appendingPathComponent("sicherung.zip")
        let kept = try keep("PK neu").get()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("download.tmp").path))
        try Data("PK alt".utf8).write(to: target)
        try LocalStorage.place(kept, at: target)
        XCTAssertEqual(try Data(contentsOf: target), Data("PK neu".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))

        let first = folder.appendingPathComponent("erste.zip")
        try LocalStorage.place(try keep("PK erste").get(), at: first)
        XCTAssertEqual(try Data(contentsOf: first), Data("PK erste".utf8))
        let rights = try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(rights?.intValue, 0o644)

        // There is no such folder: nothing is left behind
        let lost = try keep("PK weg").get()
        XCTAssertThrowsError(try LocalStorage.place(lost, at: folder.appendingPathComponent("fehlt/sicherung.zip")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lost.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["erste.zip", "sicherung.zip"])
    }

    func testBackupIsOnTheDiskBeforeItReplacesTheOldOne() throws {
        let target = folder.appendingPathComponent("sicherung.zip")
        let kept = try keep("PK neu").get()
        try Data("PK alt".utf8).write(to: target)
        var synced: [Data] = []
        try LocalStorage.place(kept, at: target) { file in
            XCTAssertEqual(try Data(contentsOf: target), Data("PK alt".utf8))
            try LocalStorage.sync(file)
            synced.append(try Data(contentsOf: file))
        }
        XCTAssertEqual(synced, [Data("PK neu".utf8)])
        XCTAssertEqual(try Data(contentsOf: target), Data("PK neu".utf8))

        // The disk reports only now that it is full: the old backup stays and nothing else is left
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let lost = try keep("PK halb").get()
        XCTAssertThrowsError(try LocalStorage.place(lost, at: target) { _ in throw full })
        XCTAssertEqual(try Data(contentsOf: target), Data("PK neu".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["sicherung.zip"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: lost.path))
        XCTAssertThrowsError(try LocalStorage.sync(folder.appendingPathComponent("fehlt.zip")))
    }

    /// Linux keeps /dev/shm on a file system of its own.
    func testBackupGoesOntoAnotherDisk() throws {
        let other = URL(fileURLWithPath: "/dev/shm/sicherung-\(UUID().uuidString).zip")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: "/dev/shm"))
        defer { try? FileManager.default.removeItem(at: other) }
        try Data("PK alt".utf8).write(to: other)
        try LocalStorage.place(try keep("PK neu").get(), at: other)
        XCTAssertEqual(try Data(contentsOf: other), Data("PK neu".utf8))
    }

    func testAnErrorIsNoBackup() throws {
        XCTAssertEqual(try keep(#"{"error":"busy","message":"Gerade nicht"}"#, status: 503), .failure(.server(503, "Gerade nicht")))
        XCTAssertEqual(try keep(#"{"error":"not_found","message":"Fehlt"}"#, status: 404), .failure(.notFound("Fehlt")))
        XCTAssertEqual(try keep("<html>Anmeldung</html>"), .failure(.decoding("keine ZIP-Datei")))
        XCTAssertEqual(try keep(""), .failure(.decoding("keine ZIP-Datei")))
        XCTAssertEqual(
            MindmapAPIClient.keepZip(nil, response: nil, host: "mindmap.example"),
            .failure(.network("Ungültige Serverantwort von „mindmap.example“."))
        )
    }

    /// Another server address, or just testing a connection, leaves a client behind while it still waits.
    func testRunningRequestArrivesAfterTheClientIsGoneAndThenTheSessionEnds() throws {
        let url = try XCTUnwrap(URL(string: "https://mindmap.example"))
        let configuration = MindmapAPIClient.makeConfiguration()
        configuration.protocolClasses = [SlowServer.self]
        let ended = expectation(description: "session ended")
        let started = expectation(description: "request started")
        let answered = expectation(description: "answer arrived")
        SlowServer.onStart = { started.fulfill() }
        defer { SlowServer.onStart = nil; SlowServer.waiting = nil }

        var client: MindmapAPIClient? = MindmapAPIClient(
            baseURL: url, configuration: configuration, delegate: EndWatcher { ended.fulfill() }
        )
        weak var gone = client
        client?.listMaps { result in
            XCTAssertEqual((try? result.get())?.count, 0)
            answered.fulfill()
        }
        wait(for: [started], timeout: 10)
        client = nil
        XCTAssertNil(gone)
        SlowServer.waiting?.answer(#"{"maps":[]}"#)
        wait(for: [answered, ended], timeout: 10)
    }

    /// This app with new and old servers: what comes back decides, not the version.
    func testSavingAsksForAShortAnswerAndTakesALongOne() throws {
        let configuration = MindmapAPIClient.makeConfiguration()
        configuration.protocolClasses = [SlowServer.self]
        let client = MindmapAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://mindmap.example")), session: URLSession(configuration: configuration)
        )
        defer { SlowServer.onStart = nil; SlowServer.waiting = nil }

        func save(_ map: MindmapDocument, status: Int = 200, answer: String) throws -> Result<EncodedMap, MindmapAPIError> {
            let started = expectation(description: "request started"), answered = expectation(description: "answer arrived")
            SlowServer.onStart = { started.fulfill() }
            var result: Result<EncodedMap, MindmapAPIError>?
            client.saveMap(EncodedMap(map), basedOn: SavedVersion(map)) {
                result = $0
                answered.fulfill()
            }
            wait(for: [started], timeout: 10)
            XCTAssertEqual(SlowServer.waiting?.request.httpMethod, "PUT")
            XCTAssertEqual(SlowServer.waiting?.request.value(forHTTPHeaderField: "Prefer"), "return=minimal")
            XCTAssertEqual(SlowServer.waiting?.request.value(forHTTPHeaderField: "Content-Type"), "application/json; charset=utf-8")
            SlowServer.waiting?.answer(answer, status: status)
            wait(for: [answered], timeout: 10)
            return try XCTUnwrap(result)
        }

        var map = MindmapOperations.createMindmap(id: "m", title: "Erfunden")
        map.revision = 4
        var saved = map
        saved.revision = 5
        saved.updatedAt = "2026-12-31T10:00:00.000Z"
        let whole = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        let short = #"{"saved":{"id":"m","revision":5,"updatedAt":"2026-12-31T10:00:00.000Z","nodeCount":1}}"#
        for answer in [short, #"{"map":\#(whole)}"#] {
            let result = try save(map, answer: answer).get()
            XCTAssertEqual(result.document, saved)
            XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: result.json()), saved)
        }
        // Nobody knows what was saved there, so it is sent again
        guard case .failure(let error) = try save(map, answer: short.replacingOccurrences(of: #""nodeCount":1"#, with: #""nodeCount":2"#)),
              case .decoding = error else { return XCTFail("a wrong answer counts as saved") }
        XCTAssertEqual(MapSaver.problem(of: error), .retrying)
        // A conflict still brings the whole map of the server
        let conflict = #"{"error":"conflict","serverRevision":5,"expectedRevision":4,"serverMap":\#(whole)}"#
        XCTAssertEqual(
            try save(map, status: 409, answer: conflict).map { $0.document },
            .failure(.conflict(ConflictDetails(serverMap: saved, serverRevision: 5, expectedRevision: 4)))
        )
    }

    func testCreateMapWithSourceMapIdSendsSourceIdInsideMapPayload() throws {
        let configuration = MindmapAPIClient.makeConfiguration()
        configuration.protocolClasses = [SlowServer.self]
        let client = MindmapAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://mindmap.example")), session: URLSession(configuration: configuration)
        )
        defer { SlowServer.onStart = nil; SlowServer.waiting = nil }

        let copy = MindmapOperations.createMindmap(id: "map-new", title: "Kopie")
        let started = expectation(description: "started"), answered = expectation(description: "answered")
        SlowServer.onStart = { started.fulfill() }
        var result: Result<EncodedMap, MindmapAPIError>?
        client.createMap(title: copy.title, id: copy.id, map: EncodedMap(copy), copiedFrom: "map-origin") {
            result = $0
            answered.fulfill()
        }
        wait(for: [started], timeout: 10)
        let req = try XCTUnwrap(SlowServer.waiting?.request)
        XCTAssertEqual(req.httpMethod, "POST")
        let bodyData = try XCTUnwrap(req.httpBody ?? req.httpBodyStream.map { stream -> Data in
            stream.open(); defer { stream.close() }
            var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n > 0 { d.append(buf, count: n) } else { break } }
            return d
        })
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(obj["id"] as? String, "map-new")
        XCTAssertEqual((obj["map"] as? [String: Any])?["id"] as? String, "map-origin")

        let whole = String(decoding: try JSONEncoder().encode(copy), as: UTF8.self)
        SlowServer.waiting?.answer(#"{"map":\#(whole)}"#)
        wait(for: [answered], timeout: 10)
        XCTAssertEqual(try result?.get().document.id, "map-new")
    }

    func testWritingRequestsDoNotFollowMethodChangingRedirects() {
        XCTAssertTrue(MindmapAPIClient.shouldFollowRedirect(originalMethod: "GET", statusCode: 301, newMethod: "GET"))
        XCTAssertTrue(MindmapAPIClient.shouldFollowRedirect(originalMethod: "GET", statusCode: 302, newMethod: "GET"))
        XCTAssertFalse(MindmapAPIClient.shouldFollowRedirect(originalMethod: "PUT", statusCode: 301, newMethod: "GET"))
        XCTAssertFalse(MindmapAPIClient.shouldFollowRedirect(originalMethod: "PUT", statusCode: 302, newMethod: "GET"))
        XCTAssertFalse(MindmapAPIClient.shouldFollowRedirect(originalMethod: "PUT", statusCode: 302, newMethod: "PUT"))
        XCTAssertFalse(MindmapAPIClient.shouldFollowRedirect(originalMethod: "POST", statusCode: 301, newMethod: "GET"))
        XCTAssertFalse(MindmapAPIClient.shouldFollowRedirect(originalMethod: "DELETE", statusCode: 302, newMethod: "GET"))
        XCTAssertTrue(MindmapAPIClient.shouldFollowRedirect(originalMethod: "PUT", statusCode: 307, newMethod: "PUT"))
        XCTAssertTrue(MindmapAPIClient.shouldFollowRedirect(originalMethod: "PUT", statusCode: 308, newMethod: "PUT"))
        XCTAssertFalse(MindmapAPIClient.shouldFollowRedirect(originalMethod: "PUT", statusCode: 307, newMethod: "GET"))
    }

    func testConfigurationAllowsLongActiveTransfersWhileAbortingStalls() {
        let config = MindmapAPIClient.makeConfiguration()
        XCTAssertEqual(config.timeoutIntervalForRequest, 15)
        XCTAssertGreaterThanOrEqual(config.timeoutIntervalForResource, 600)
    }

    /// Slow local mock server: steady progress past the inactivity timeout succeeds, a complete stall times out (A-2).
    func testSlowSteadyTransferSucceedsAndStallTimesOut() throws {
        let server = try LocalSlowHTTPServer()
        defer { server.stop() }

        let config = MindmapAPIClient.makeConfiguration(requestTimeout: 1.0, resourceTimeout: 10.0)
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = MindmapAPIClient(baseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)")), session: session)

        // 1. Steady progress: 6 chunks spaced 0.25 s apart (~1.5 s total > 1.0 s inactivity timeout) -> succeeds
        server.mode = .trickle(chunks: 6, interval: 0.25)
        let steadyDone = expectation(description: "steady transfer succeeds")
        var steadyResult: Result<HealthResponse, MindmapAPIError>?
        client.checkHealth {
            steadyResult = $0
            steadyDone.fulfill()
        }
        wait(for: [steadyDone], timeout: 8)
        XCTAssertEqual(try steadyResult?.get().status, "ok")

        // 2. Complete stall after headers (no progress for > 1.0 s) -> times out cleanly
        server.mode = .stall(seconds: 3.5)
        let stallDone = expectation(description: "stalled transfer fails")
        var stallResult: Result<HealthResponse, MindmapAPIError>?
        client.checkHealth {
            stallResult = $0
            stallDone.fulfill()
        }
        wait(for: [stallDone], timeout: 8)
        if case .failure(.network) = stallResult {
            // Expected timeout
        } else {
            XCTFail("expected network timeout on stalled server, got \(String(describing: stallResult))")
        }
    }

    func testURLNormalizationStripsFragmentsQueriesAndTrailingAPI() {
        XCTAssertEqual(try? ServerURLNormalizer.normalize("https://mindmap.example/#/map/plan").get(), "https://mindmap.example")
        XCTAssertEqual(try? ServerURLNormalizer.normalize("https://mindmap.example/?x=1").get(), "https://mindmap.example")
        XCTAssertEqual(try? ServerURLNormalizer.normalize("https://mindmap.example/api").get(), "https://mindmap.example")
        XCTAssertEqual(try? ServerURLNormalizer.normalize("https://mindmap.example/sub/api/?q=1#top").get(), "https://mindmap.example/sub")
        XCTAssertEqual(try? ServerURLNormalizer.normalize("http://mindmap.example:8109/").get(), "http://mindmap.example:8109")
    }

    func testErrorCodesAuthAndATSAreClearlyMapped() {
        // Upload & map rejection codes (Auftrag 4 Punkt 10)
        for (code, expectedSubstring) in [
            ("heic_not_supported", "HEIC"),
            ("image_not_supported", "Format"),
            ("invalid_filename", "Dateiname"),
            ("file_too_large", "15 MB"),
            ("body_too_large", "16 MB"),
            ("too_large_for_memory", "Speicher"),
            ("too_deep", "1000"),
            ("foreign_page", "Host")
        ] {
            let body = Data(#"{"error":"\#(code)","message":"dev text"}"#.utf8)
            let err = MindmapAPIClient.parseErrorResponse(statusCode: 400, data: body)
            XCTAssertTrue(err.userText("Fallback").contains(expectedSubstring), "code \(code) -> \(err.userText("Fallback"))")
            XCTAssertEqual(MapSaver.problem(of: err), .failed)
        }
        // Auth required (401/403)
        let auth = MindmapAPIClient.parseErrorResponse(statusCode: 401, data: Data())
        XCTAssertEqual(auth, .authRequired(401))
        XCTAssertTrue(auth.userText("Fallback").contains("Anmeldung"))
        // ATS blocked http:// (F6-12)
        let ats = MindmapAPIClient.classifyTransportError(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorAppTransportSecurityRequiresSecureConnection),
            host: "mindmap.example"
        )
        XCTAssertEqual(ats, .insecureHTTP("mindmap.example"))
        XCTAssertTrue(ats.userText("Fallback").contains("https://"))
        // Redirect detection (F6-12)
        XCTAssertEqual(
            MindmapAPIClient.redirectedBase(
                from: URL(string: "https://new.example/app/api/health")!,
                expectedBase: "https://old.example"
            ),
            "https://new.example/app"
        )
        XCTAssertNil(
            MindmapAPIClient.redirectedBase(
                from: URL(string: "https://same.example/api/health")!,
                expectedBase: "https://same.example"
            )
        )
    }
}

/// Minimal loopback TCP HTTP server for testing slow progress vs stalled transfers.
private final class LocalSlowHTTPServer {
    enum Mode {
        case trickle(chunks: Int, interval: TimeInterval)
        case stall(seconds: TimeInterval)
    }

    let port: UInt16
    var mode: Mode = .trickle(chunks: 1, interval: 0)
    private let listenFD: Int32
    private var stopped = false
    private let queue = DispatchQueue(label: "test.slow-http", attributes: .concurrent)

    init() throws {
        #if canImport(Glibc)
        let sockType = Int32(SOCK_STREAM.rawValue)
        #else
        let sockType = SOCK_STREAM
        #endif
        let fd = socket(AF_INET, sockType, 0)
        guard fd >= 0 else { throw NSError(domain: "socket", code: Int(errno)) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            close(fd)
            throw NSError(domain: "bind", code: Int(errno))
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: actual.sin_port)

        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        stopped = true
        shutdown(listenFD, Int32(SHUT_RDWR))
        close(listenFD)
    }

    private func acceptLoop() {
        while !stopped {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(listenFD, $0, &len)
                }
            }
            if client < 0 { break }
            let currentMode = self.mode
            queue.async { Self.handle(client: client, mode: currentMode) }
        }
    }

    private static func writeAll(_ fd: Int32, _ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return true }
            var sent = 0
            while sent < bytes.count {
                let n = send(fd, base.advanced(by: sent), bytes.count - sent, 0)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    private static func handle(client: Int32, mode: Mode) {
        defer { close(client) }
        var buf = [UInt8](repeating: 0, count: 2048)
        _ = recv(client, &buf, buf.count, 0)
        switch mode {
        case .trickle(let chunks, let interval):
            let padding = String(repeating: " ", count: 64)
            let bodyParts = [#"{"status":"ok","formatVersion":1,"#]
                + (0..<max(1, chunks - 2)).map { _ in padding }
                + [#""paperlessEnabled":false}"#]
            let totalLen = bodyParts.reduce(0) { $0 + $1.utf8.count }
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(totalLen)\r\nConnection: close\r\n\r\n"
            guard writeAll(client, header) else { return }
            for (idx, part) in bodyParts.enumerated() {
                if idx > 0 { Thread.sleep(forTimeInterval: interval) }
                if !writeAll(client, part) { return }
            }
        case .stall(let seconds):
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\nConnection: close\r\n\r\n"
            _ = writeAll(client, header)
            Thread.sleep(forTimeInterval: seconds)
        }
    }
}

private final class EndWatcher: NSObject, URLSessionDelegate {
    private let onEnd: () -> Void

    init(_ onEnd: @escaping () -> Void) { self.onEnd = onEnd }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) { onEnd() }
}

/// Answers inside the test, nothing goes to the network.
private final class SlowServer: URLProtocol {
    static var waiting: SlowServer?
    static var onStart: (() -> Void)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.waiting = self
        Self.onStart?()
    }

    func answer(_ text: String, status: Int = 200) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
