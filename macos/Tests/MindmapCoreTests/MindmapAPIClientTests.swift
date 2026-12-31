import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MindmapCore

final class MindmapAPIClientTests: XCTestCase {
    func testKeepsNoSecondCopyOfAnswers() {
        XCTAssertNil(MindmapAPIClient.makeConfiguration().urlCache)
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

    func answer(_ text: String) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
