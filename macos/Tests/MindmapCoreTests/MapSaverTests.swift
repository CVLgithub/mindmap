import Foundation
import XCTest
@testable import MindmapCore

/// Runs everything that is due when the test moves the time, on the calling thread.
final class TestClock: SaverClock {
    private(set) var now: TimeInterval = 0
    private var jobs: [(id: Int, due: TimeInterval, work: () -> Void)] = []
    private var nextId = 0

    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        nextId += 1
        let id = nextId
        jobs.append((id, now + delay, work))
        return { [weak self] in self?.jobs.removeAll { $0.id == id } }
    }

    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while let next = jobs.filter({ $0.due <= end + 1e-9 }).min(by: { ($0.due, $0.id) < ($1.due, $1.id) }) {
            jobs.removeAll { $0.id == next.id }
            now = max(now, next.due)
            next.work()
        }
        now = end
    }
}

/// Behaves like the server: checks the revision, counts it up, can be slow, offline or lose answers.
final class FakeServer: MapTransport {
    var maps: [String: MindmapDocument] = [:]
    var halfFolders: Set<String> = []
    var received: [String] = []
    var createdSources: [String: String?] = [:]
    var isOffline = false
    var losesNextAnswer = false
    /// Returns a stale or wrong document as a 200 OK save response once (e.g. redirected PUT -> GET).
    var fakeNextAnswer: MindmapDocument?
    /// While set, every save fails with it.
    var error: MindmapAPIError?
    var holds = false
    private(set) var openRequests: [String: Int] = [:]
    private(set) var mostOpenRequestsPerMap = 0
    private var held: [() -> Void] = []
    /// Every attempt, also without connection
    var onAttempt: ((EncodedMap) -> Void)?

    /// What goes over the network is the JSON. It must never be the one of another version.
    private func check(_ map: EncodedMap) -> MindmapDocument {
        XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: map.json()), map.document)
        onAttempt?(map)
        return map.document
    }

    func add(_ document: MindmapDocument) -> MindmapDocument {
        maps[document.id] = document
        return document
    }

    func release() {
        holds = false
        let answers = held
        held = []
        for answer in answers { answer() }
    }

    func save(_ map: EncodedMap, basedOn base: SavedVersion, completion: @escaping Completion) {
        let document = check(map)
        if isOffline { return completion(.failure(.network("offline"))) }
        received.append(text(document))
        if let error = error { return completion(.failure(error)) }
        openRequests[document.id, default: 0] += 1
        mostOpenRequestsPerMap = max(mostOpenRequestsPerMap, openRequests[document.id] ?? 0)
        let fake = fakeNextAnswer
        fakeNextAnswer = nil
        let result = fake.map { Result<MindmapDocument, MindmapAPIError>.success($0) } ?? apply(document, base)
        let loses = losesNextAnswer
        losesNextAnswer = false
        let answer = {
            self.openRequests[document.id, default: 1] -= 1
            completion(loses ? .failure(.network("lost")) : result.map { EncodedMap($0) })
        }
        if holds { held.append(answer) } else { answer() }
    }

    func create(_ map: EncodedMap, copiedFrom sourceMapId: String?, completion: @escaping Completion) {
        let document = check(map)
        if isOffline { return completion(.failure(.network("offline"))) }
        received.append("neu: \(text(document))")
        createdSources[document.id] = sourceMapId
        if maps[document.id] != nil || halfFolders.contains(document.id) { return completion(.failure(.alreadyExists(""))) }
        var created = document
        created.revision = 1
        maps[document.id] = created
        let loses = losesNextAnswer
        losesNextAnswer = false
        let answer = { completion(loses ? .failure(.network("lost")) : .success(EncodedMap(created))) }
        if holds { held.append(answer) } else { answer() }
    }

    func load(mapId: String, completion: @escaping Completion) {
        if isOffline { return completion(.failure(.network("offline"))) }
        completion(maps[mapId].map { .success(EncodedMap($0)) } ?? .failure(.notFound("")))
    }

    private func apply(_ document: MindmapDocument, _ base: SavedVersion) -> Result<MindmapDocument, MindmapAPIError> {
        let expected = base.revision
        guard let current = maps[document.id] else { return .failure(.notFound("")) }
        guard current.revision == expected, base.createdAt == nil || base.createdAt == current.createdAt else {
            return .failure(.conflict(
                ConflictDetails(serverMap: current, serverRevision: current.revision, expectedRevision: expected)
            ))
        }
        var next = document
        next.revision = expected + 1
        next.updatedAt = "2026-12-29T12:00:00.000Z"
        maps[document.id] = next
        return .success(next)
    }

    func rootText(of id: String = "m") -> String? { maps[id].map(text) }
}

extension FakeServer {
    /// Another device
    func save(_ document: MindmapDocument, basedOn base: MindmapDocument, completion: @escaping Completion) {
        save(EncodedMap(document), basedOn: SavedVersion(base), completion: completion)
    }
}

extension PendingDraft {
    init(
        map: MindmapDocument, expectedRevision: Int, savedAt: String = MindmapIdentifiers.isoTimestamp(),
        isNewMap: Bool = false, stamp: String? = nil
    ) {
        self.init(map: EncodedMap(map), expectedRevision: expectedRevision, savedAt: savedAt, isNewMap: isNewMap, stamp: stamp)
    }
}

private final class MemoryStore: PendingStore {
    var drafts: [String: PendingDraft] = [:]
    var sent: [String: [String]] = [:]
    var isFull = false
    private(set) var loads = 0

    func save(_ draft: PendingDraft) -> Bool {
        XCTAssertEqual(try JSONDecoder().decode(PendingDraft.self, from: draft.json()), draft)
        if !isFull { drafts[draft.map.id] = draft }
        return !isFull
    }
    func load(mapId: String) -> PendingDraft? {
        loads += 1
        return drafts[mapId]
    }
    func mapIds() -> [String] { Array(drafts.keys) }
    func saveSent(mapId: String, fingerprints: [String]) { sent[mapId] = fingerprints }
    func loadSent(mapId: String) -> [String] { sent[mapId] ?? [] }
    func clear(mapId: String) {
        drafts[mapId] = nil
        sent[mapId] = nil
    }
    func list() -> [PendingDraft] { Array(drafts.values) }
}

private func text(_ document: MindmapDocument) -> String { document.nodes[document.rootId]?.text ?? "" }

private func write(_ document: MindmapDocument, _ value: String) -> MindmapDocument {
    MindmapOperations.renameNode(in: document, nodeId: document.rootId, text: value)
}

/// Same cases as `apps/web/src/state/__tests__/mapSaver.test.ts`, so both apps behave alike.
final class MapSaverTests: XCTestCase {
    private var server: FakeServer!
    private var store: MemoryStore!
    private var clock: TestClock!
    private var saver: MapSaver!
    private var base: MindmapDocument!
    private var statuses: [MapSaveStatus] = []

    override func setUp() {
        super.setUp()
        server = FakeServer()
        store = MemoryStore()
        clock = TestClock()
        statuses = []
        base = server.add(MindmapOperations.createMindmap(id: "m", title: "Start"))
        saver = start()
        saver.track(base)
    }

    private func start() -> MapSaver {
        // The app was closed: its timers are gone.
        clock = TestClock()
        let saver = MapSaver(transport: server, store: store, clock: clock)
        saver.onChange = { [weak self] state, _ in self?.statuses.append(state.status) }
        return saver
    }

    private func status(_ id: String = "m") -> MapSaveStatus { saver.state(mapId: id).status }
    private func stored(_ id: String = "m") -> String? { store.drafts[id].map { text($0.map) } }

    private func otherDevice(_ value: String, id: String = "m") {
        guard let current = server.maps[id] else { return XCTFail("no map") }
        server.save(write(current, value), basedOn: current) { _ in }
        server.received = []
    }

    // MARK: - Normal saving

    func testStoresAtOnceSendsAfterAPauseAndClears() {
        saver.change(write(base, "A"))
        XCTAssertEqual(stored(), "A")
        XCTAssertEqual(server.received, [])
        clock.advance(0.5)
        XCTAssertEqual(server.rootText(), "A")
        XCTAssertNil(stored())
        XCTAssertEqual(status(), .saved)
    }

    func testSendsAfterTwoSecondsEvenIfChangesKeepComing() {
        for i in 0..<12 {
            saver.change(write(base, "A\(i)"))
            clock.advance(0.2)
        }
        XCTAssertFalse(server.received.isEmpty)
    }

    /// A letter every 0.2 s while every answer takes 0.3 s.
    private func type(_ letters: Int) {
        for i in 1...letters {
            server.holds = true
            saver.change(write(base, String(repeating: "x", count: i)))
            XCTAssertEqual(stored()?.count, i) // every letter is stored at once
            clock.advance(0.1)
            if i % 3 == 0 { server.release() }
            clock.advance(0.1)
        }
    }

    func testTypingDoesNotSendOneVersionAfterTheOther() {
        type(50) // 10 s
        server.release()
        clock.advance(3)
        server.release()
        XCTAssertEqual(server.rootText()?.count, 50)
        XCTAssertEqual(status(), .saved)
        XCTAssertNil(stored())
        XCTAssertEqual(server.mostOpenRequestsPerMap, 1)
        // About one every two seconds and one at the end
        XCTAssertTrue((4...7).contains(server.received.count), "\(server.received.count)")
        // "Saving" appears once and stays until everything has arrived.
        let changes = statuses.reduce(into: [MapSaveStatus]()) { if $0.last != $1 { $0.append($1) } }
        XCTAssertEqual(changes, [.saved, .saving, .saved])
    }

    func testAChangeWhileSendingWaitsForThePauseAfterTyping() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        clock.advance(0.1)
        server.release()
        XCTAssertEqual(server.received, ["A"])
        XCTAssertEqual(stored(), "A+B")
        XCTAssertEqual(store.drafts["m"]?.expectedRevision, base.revision + 1)
        XCTAssertEqual(saver.waiting().map { text($0.document) }, ["A+B"])
        clock.advance(0.3)
        XCTAssertEqual(server.received, ["A"])
        clock.advance(0.1) // 0.45 s after the change, not after the answer
        XCTAssertEqual(server.received, ["A", "A+B"])
        XCTAssertNil(stored())
    }

    func testNobodyWaitsLongerThanTwoSecondsAfterAnAnswer() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "0"))
        server.release()
        for i in 1...9 {
            clock.advance(0.2)
            saver.change(write(base, "\(i)"))
        }
        XCTAssertEqual(server.received, ["A"])
        clock.advance(0.2)
        XCTAssertEqual(server.received, ["A", "9"])
    }

    func testFlushWhileSendingSendsTheRestAtOnce() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        var results: [Bool] = []
        saver.flush(mapId: "m") { results.append($0) }
        saver.change(write(base, "A+B+C")) // also belongs to what somebody waits for
        server.release()
        XCTAssertEqual(server.received, ["A", "A+B+C"])
        XCTAssertEqual(results, [true])
        XCTAssertNil(stored())
        XCTAssertEqual(server.mostOpenRequestsPerMap, 1)
    }

    /// The pause runs, nothing is on its way.
    func testFlushDuringThePauseSendsAtOnce() {
        for flush in [{ self.saver.flush(mapId: "m") }, { self.saver.flushAll() }, { self.saver.resume() },
                      { self.saver.sendNewChanges() }, { self.saver.close() }] as [() -> Void] {
            setUp()
            server.holds = true
            saver.change(write(base, "A"))
            clock.advance(0.5)
            saver.change(write(base, "A+B"))
            server.release()
            XCTAssertEqual(server.received, ["A"])
            flush()
            XCTAssertEqual(server.received, ["A", "A+B"])
            clock.advance(5)
            XCTAssertEqual(server.received, ["A", "A+B"])
        }
    }

    func testClosingWhileSendingSendsTheRestAtOnce() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        saver.close()
        server.release()
        XCTAssertEqual(server.received, ["A", "A+B"])
        XCTAssertEqual(server.mostOpenRequestsPerMap, 1)
        XCTAssertNil(stored())
    }

    func testGoingToTheBackgroundWhileSendingSendsTheRestAtOnce() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        saver.sendNewChanges()
        server.release()
        XCTAssertEqual(server.received, ["A", "A+B"])

        // Without connection it does not add attempts of its own.
        server.isOffline = true
        saver.change(write(base, "C"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .offline)
        server.isOffline = false
        saver.sendNewChanges()
        XCTAssertEqual(server.rootText(), "A+B")
        clock.advance(2)
        XCTAssertEqual(server.rootText(), "C")
    }

    func testAConflictFoundAfterThePauseIsReported() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        server.release()
        otherDevice("Vom iPhone")
        clock.advance(0.5)
        XCTAssertEqual(status(), .conflict)
        XCTAssertEqual(server.rootText(), "Vom iPhone")
        XCTAssertEqual(stored(), "A+B")
    }

    func testAnAnswerLostWhileTypingIsRecognised() {
        server.losesNextAnswer = true
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        server.release()
        XCTAssertEqual(status(), .offline)
        clock.advance(2)
        XCTAssertEqual(server.rootText(), "A+B")
        XCTAssertEqual(status(), .saved)
        XCTAssertFalse(statuses.contains(.conflict))
        XCTAssertNil(stored())
    }

    func testSaysSavingWhenAChangeTakesLonger() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(1)
        XCTAssertEqual(status(), .saving)
        server.release()
        XCTAssertEqual(status(), .saved)
    }

    func testFastSaveNeverShowsSaving() {
        saver.change(write(base, "A"))
        clock.advance(5)
        XCTAssertFalse(statuses.contains(.saving))
    }

    /// Each of two changes arrives quickly, only together they take longer.
    func testTypingWithShortPausesNeverShowsSaving() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        clock.advance(0.1)
        server.release()
        server.holds = true
        clock.advance(0.45)
        XCTAssertEqual(server.received, ["A", "A+B"])
        server.release()
        clock.advance(5)
        XCTAssertEqual(status(), .saved)
        XCTAssertFalse(statuses.contains(.saving))
    }

    func testSaysSavingWhenTheRestTakesLonger() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        clock.advance(0.1)
        server.release()
        server.holds = true
        clock.advance(0.8)
        XCTAssertEqual(status(), .saved)
        clock.advance(0.1)
        XCTAssertEqual(status(), .saving)
        // One that is shown already stays until everything has arrived.
        saver.change(write(base, "A+B+C"))
        server.release()
        server.holds = true
        XCTAssertEqual(status(), .saving)
        clock.advance(0.5)
        XCTAssertEqual(status(), .saving)
        server.release()
        XCTAssertEqual(status(), .saved)
    }

    func testKeepsNothingInMemoryOnceItIsSaved() {
        saver.change(write(base, "A"))
        XCTAssertEqual(saver.heldMapIds, ["m"])
        clock.advance(0.5)
        XCTAssertEqual(saver.heldMapIds, [])
        XCTAssertEqual(saver.version(mapId: "m")?.revision, base.revision + 1)
        saver.flush(mapId: "m")
        saver.resume()
        XCTAssertEqual(server.received, ["A"])

        saver.change(write(base, "B"))
        XCTAssertEqual(saver.unsent(mapId: "m").map(text), "B")
        clock.advance(0.5)
        XCTAssertEqual(server.rootText(), "B")
        XCTAssertEqual(saver.heldMapIds, [])

        // What still waits for the user stays.
        otherDevice("Vom iPhone")
        saver.change(write(base, "C"))
        clock.advance(0.5)
        XCTAssertEqual(saver.heldMapIds, ["m"])
        XCTAssertEqual(saver.state(mapId: "m").conflict.map { text($0.localDocument) }, "C")
        saver.keepLocal(mapId: "m") { _ in }
        XCTAssertEqual(saver.heldMapIds, [])
        server.maps["m"] = nil
        saver.change(write(base, "D"))
        clock.advance(0.5)
        XCTAssertEqual(saver.waitingForDecision().map { text($0.document) }, ["D"])
    }

    // MARK: - Leaving a map (S2-01, S5-01)

    // MARK: - One JSON for the local copy and the server

    func testOnlyTheVersionThatIsStillWaitingIsKeptEncoded() throws {
        var attempts: [EncodedMap] = []
        server.onAttempt = { attempts.append($0) }
        server.isOffline = true
        saver.change(write(base, "A"))
        let first = try XCTUnwrap(store.drafts["m"]?.encoded)
        clock.advance(100) // several attempts without connection
        XCTAssertGreaterThan(attempts.count, 3)
        XCTAssertTrue(attempts.allSatisfy { $0 === first })

        // A change between two attempts
        attempts = []
        saver.change(write(base, "B"))
        let second = try XCTUnwrap(store.drafts["m"]?.encoded)
        XCTAssertFalse(first === second)
        clock.advance(100)
        XCTAssertGreaterThan(attempts.count, 1)
        XCTAssertTrue(attempts.allSatisfy { $0 === second })
        server.isOffline = false
        saver.resume()
        XCTAssertEqual(server.rootText(), "B")
        XCTAssertNil(stored())
    }

    func testAConflictSendsTheSameBytesOnTopOfTheNewRevision() throws {
        var attempts: [EncodedMap] = []
        saver.change(write(base, "Meins"))
        let mine = try XCTUnwrap(store.drafts["m"]?.encoded)
        otherDevice("Anderes")
        server.onAttempt = { attempts.append($0) }
        clock.advance(0.5)
        XCTAssertEqual(status(), .conflict)
        saver.keepLocal(mapId: "m") { XCTAssertTrue($0) }
        XCTAssertEqual(server.rootText(), "Meins")
        XCTAssertEqual(attempts.count, 2)
        XCTAssertTrue(attempts.allSatisfy { $0 === mine })
        XCTAssertNil(stored())
    }

    func testNothingStaysEncodedOnceItHasArrived() {
        weak var sent: EncodedMap?
        server.onAttempt = { sent = $0 }
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        XCTAssertNotNil(sent)
        server.release()
        XCTAssertEqual(server.rootText(), "A")
        XCTAssertNil(sent)
        XCTAssertEqual(saver.heldMapIds, [])
    }

    func testChangeMadeWhileSavingSurvivesLeavingTheMap() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        saver.flush(mapId: "m")
        server.release()
        XCTAssertEqual(server.received, ["A", "A+B"])
        XCTAssertEqual(server.rootText(), "A+B")
        XCTAssertNil(stored())
        XCTAssertEqual(server.mostOpenRequestsPerMap, 1)
    }

    func testNewerChangeStaysStoredWithTheNewRevision() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        saver.flush(mapId: "m")
        server.isOffline = true
        server.release()
        XCTAssertEqual(stored(), "A+B")
        XCTAssertEqual(store.drafts["m"]?.expectedRevision, base.revision + 1)

        server.isOffline = false
        saver = start()
        saver.resume()
        XCTAssertEqual(server.rootText(), "A+B")
    }

    func testLeavingRightAfterAChangeSendsItAtOnce() {
        saver.change(write(base, "A"))
        clock.advance(0.1)
        saver.flush(mapId: "m")
        XCTAssertEqual(server.rootText(), "A")
    }

    func testReopeningAtOnceContinuesWithTheNewestText() throws {
        server.holds = true
        saver.change(write(base, "A"))
        saver.flush(mapId: "m")
        let unsent = try XCTUnwrap(saver.unsent(mapId: "m"))
        XCTAssertEqual(text(unsent), "A")
        saver.change(write(unsent, "A+B"))
        server.release()
        clock.advance(0.5)
        XCTAssertEqual(status(), .saved)
        XCTAssertEqual(server.rootText(), "A+B")
        XCTAssertNil(saver.unsent(mapId: "m"))
    }

    func testFlushReportsWhetherEverythingArrived() {
        var results: [Bool] = []
        saver.change(write(base, "A"))
        saver.flush(mapId: "m") { results.append($0) }
        server.isOffline = true
        saver.change(write(base, "B"))
        saver.flush(mapId: "m") { results.append($0) }
        saver.flush(mapId: "unknown") { results.append($0) }
        XCTAssertEqual(results, [true, false, true])
    }

    func testAnswerForOneMapNeverTouchesAnother() {
        let other = server.add(MindmapOperations.createMindmap(id: "n", title: "Zweite"))
        saver.track(other)
        server.holds = true
        saver.change(write(base, "A"))
        saver.flush(mapId: "m") // leaves map m, its answer takes a while
        saver.change(write(other, "B"))
        server.release()
        clock.advance(1)
        XCTAssertEqual([server.rootText(of: "m"), server.rootText(of: "n")], ["A", "B"])
        XCTAssertEqual([status("m"), status("n")], [.saved, .saved])
        XCTAssertFalse(statuses.contains(.conflict))
        XCTAssertEqual(saver.version(mapId: "n")?.revision, other.revision + 1)
    }

    func testSlowAnswersNeverLeadToAConflictWithItself() {
        server.holds = true
        for value in ["A", "B", "C"] {
            saver.change(write(base, value))
            clock.advance(3) // longer than any pause before sending
        }
        XCTAssertEqual(server.received, ["A"])
        server.release()
        XCTAssertEqual(server.received, ["A", "C"])
        XCTAssertEqual(server.mostOpenRequestsPerMap, 1)
        XCTAssertFalse(statuses.contains(.conflict))
    }

    func testFlushAllWaitsForEveryMap() {
        let other = server.add(MindmapOperations.createMindmap(id: "n", title: "Zweite"))
        saver.change(write(base, "A"))
        saver.change(write(other, "B"))
        server.holds = true
        var result: Bool?
        saver.flushAll { result = $0 }
        XCTAssertNil(result)
        server.release()
        XCTAssertEqual(result, true)
        saver.flushAll { result = $0 }
        XCTAssertEqual(result, true)
    }

    /// Changing the server or leaving the demo mode.
    func testClosedSaverSendsOnceMoreAndStaysQuiet() {
        saver.change(write(base, "A"))
        statuses = []
        saver.close()
        XCTAssertEqual(server.rootText(), "A")
        server.isOffline = true
        clock.advance(200)
        XCTAssertEqual(statuses, [])
    }

    // MARK: - Failures

    func testKeepsTheChangeAndTriesAgain() {
        server.isOffline = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .offline)
        XCTAssertEqual(stored(), "A")
        server.isOffline = false
        clock.advance(2)
        XCTAssertEqual(server.rootText(), "A")
        XCTAssertEqual(status(), .saved)
    }

    /// B6: sending on start and opening the first map must not send the same draft twice.
    func testDraftsOfAnEarlierSessionAreSentOnce() {
        let other = server.add(MindmapOperations.createMindmap(id: "n", title: "Zweite"))
        server.isOffline = true
        saver.track(other)
        saver.change(write(base, "A"))
        saver.change(write(other, "B"))
        clock.advance(0.5)

        server.isOffline = false
        server.holds = true
        saver = start()
        saver.resume()
        XCTAssertNotNil(saver.unsent(mapId: "m")) // the map gets opened while its draft is on the way
        saver.flush(mapId: "m")
        saver.resume()
        server.release()
        XCTAssertEqual(server.received.sorted(), ["A", "B"])
        XCTAssertEqual([server.rootText(of: "m"), server.rootText(of: "n")], ["A", "B"])
        XCTAssertTrue(store.drafts.isEmpty)
        XCTAssertEqual(server.mostOpenRequestsPerMap, 1)
        XCTAssertFalse(statuses.contains(.conflict))
    }

    func testResumeSendsImmediately() {
        server.isOffline = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        server.isOffline = false
        saver.resume()
        XCTAssertEqual(server.rootText(), "A")
    }

    /// Runs whenever the user comes back to the app.
    func testResumeReadsEveryDraftOnlyOnce() {
        server.isOffline = true
        saver.change(write(base, "A"))
        saver = start()
        let before = store.loads
        for _ in 0..<3 { saver.resume() }
        XCTAssertEqual(store.loads, before + 1)
        XCTAssertEqual(saver.unsent(mapId: "m").map(text), "A")
    }

    func testDoesNotClearACopySomebodyElseWrote() {
        server.holds = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        store.drafts["m"] = PendingDraft(map: write(base, "Anderer"), expectedRevision: 1, stamp: "other")
        server.release()
        XCTAssertEqual(stored(), "Anderer")
    }

    // MARK: - Changes that cannot arrive (S4-06, S5-04)

    /// Deleted for good elsewhere, and a new one got the same id and revision.
    func testAChangeNeverEndsUpInANewMapWithTheSameId() {
        for isRestarted in [false, true] {
            setUp()
            var new = write(base, "Neu")
            new.createdAt = "2026-12-31T10:00:00.000Z"
            new.revision = base.revision
            server.isOffline = true
            saver.change(write(base, "Alt"))
            clock.advance(1)
            XCTAssertEqual(store.drafts["m"]?.expectedCreatedAt, base.createdAt)
            server.maps["m"] = new
            server.isOffline = false
            if isRestarted { saver = start() }
            saver.resume()
            XCTAssertEqual(server.rootText(), "Neu")
            XCTAssertEqual(status(), .conflict)
            saver.keepLocal(mapId: "m") { XCTAssertTrue($0) }
            XCTAssertEqual(server.rootText(), "Alt")
            XCTAssertEqual(status(), .saved)
        }
    }

    func testStopsForADeletedMapAndKeepsTheChanges() {
        server.maps["m"] = nil
        saver.change(write(base, "A"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .deleted)
        saver.change(write(base, "B"))
        clock.advance(200)
        XCTAssertEqual(server.received, ["A"])
        XCTAssertEqual(stored(), "B")
        XCTAssertEqual(saver.waitingForDecision().map { text($0.document) }, ["B"])

        saver = start() // also after a restart, for a map that is in no list any more
        saver.resume()
        XCTAssertEqual(saver.waitingForDecision().map { $0.state.status }, [.deleted])
        saver.discard(mapId: "m")
        XCTAssertTrue(saver.waitingForDecision().isEmpty)
        XCTAssertNil(stored())
    }

    func testDeletedMapSavesAgainAfterRestoreOnResumeOrFlush() {
        for viaFlush in [false, true] {
            setUp()
            server.maps["m"] = nil
            saver.change(write(base, "Hier geschrieben"))
            clock.advance(0.5)
            XCTAssertEqual(status(), .deleted)

            // Restored on the server (same revision and createdAt, newer updatedAt)
            var restored = base!
            restored.updatedAt = "2026-12-31T12:00:00.000Z"
            server.maps["m"] = restored

            if viaFlush {
                var ok = false
                saver.flush(mapId: "m") { ok = $0 }
                XCTAssertTrue(ok)
            } else {
                saver.resume()
            }
            XCTAssertEqual(status(), .saved)
            XCTAssertEqual(server.rootText(), "Hier geschrieben")
            XCTAssertNil(stored())
        }

        // Restored map had another revision before deletion -> conflict instead of silent overwrite
        setUp()
        server.maps["m"] = nil
        saver.change(write(base, "Lokal"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .deleted)
        var other = write(base, "Woanders")
        other.revision = base.revision + 1
        server.maps["m"] = other
        saver.flush(mapId: "m") { XCTAssertFalse($0) }
        XCTAssertEqual(status(), .conflict)
        XCTAssertEqual(server.rootText(), "Woanders")

        // Resume while a 404 is in flight tries once more right after
        setUp()
        server.maps["m"] = nil
        server.holds = true
        saver.change(write(base, "Waehrenddessen"))
        clock.advance(0.5)
        server.maps["m"] = base
        saver.resume()
        server.release()
        XCTAssertEqual(status(), .saved)
        XCTAssertEqual(server.rootText(), "Waehrenddessen")
    }

    func testTrackNeverReplacesUnsentChanges() {
        // In memory
        server.maps["m"] = nil
        saver.change(write(base, "Lokal"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .deleted)
        saver.track(base)
        XCTAssertEqual(saver.unsent(mapId: "m").map(text), "Lokal")
        XCTAssertEqual(status(), .deleted)
        XCTAssertEqual(stored(), "Lokal")

        // Only on disk after a restart
        saver = start()
        saver.track(base)
        XCTAssertEqual(saver.unsent(mapId: "m").map(text), "Lokal")
        XCTAssertEqual(stored(), "Lokal")
    }

    func testDuplicateKeepsSourceMapIdAcrossOfflineEditsAndRestart() {
        server.isOffline = true
        var copy = base!
        copy.id = "map-copy"
        copy.title = "Start (Kopie)"
        copy.revision = 1
        saver.create(copy, copiedFrom: base.id)
        XCTAssertEqual(store.drafts["map-copy"]?.sourceMapId, base.id)

        // Further edits while offline keep the source id
        saver.change(write(copy, "Bearbeitet"))
        XCTAssertEqual(store.drafts["map-copy"]?.sourceMapId, base.id)

        // Restart before sending still keeps the source id and sends it when online
        saver = start()
        server.isOffline = false
        saver.resume()
        XCTAssertEqual(server.createdSources["map-copy"] ?? nil, base.id)
        XCTAssertEqual(status("map-copy"), .saved)
        XCTAssertNil(store.drafts["map-copy"])
    }

    func testAnswerWithoutHigherRevisionOrWrongIdNeverCountsAsSaved() {
        // Same revision returned (e.g. redirected PUT -> GET returning old state)
        server.fakeNextAnswer = base
        saver.change(write(base, "Wichtig"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .retrying)
        XCTAssertEqual(stored(), "Wichtig")
        XCTAssertEqual(server.rootText(), "Start")

        // Next retry succeeds normally
        clock.advance(2.0)
        XCTAssertEqual(status(), .saved)
        XCTAssertEqual(server.rootText(), "Wichtig")
        XCTAssertNil(stored())

        // Wrong map id with higher revision also rejected
        var wrongId = server.maps["m"]!
        wrongId.id = "andere"
        wrongId.revision += 5
        server.fakeNextAnswer = wrongId
        saver.change(write(server.maps["m"]!, "Noch wichtiger"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .retrying)
        XCTAssertEqual(stored(), "Noch wichtiger")
    }

    func testMarkDeletedKeepsLateChangesTypedDuringDelete() {
        saver.change(write(base, "Spät getippt"))
        // Delete finishes on the server before the debounced save goes out
        server.maps["m"] = nil
        saver.markDeleted(mapId: "m")
        XCTAssertEqual(status(), .deleted)
        XCTAssertEqual(saver.unsent(mapId: "m").map(text), "Spät getippt")
        XCTAssertEqual(stored(), "Spät getippt")
        // Debounced timer was cancelled; nothing is sent until user decides or map is restored
        clock.advance(10)
        XCTAssertTrue(server.received.isEmpty)
        XCTAssertEqual(status(), .deleted)
    }

    func testOpenTextDraftTimerStoresAfterPauseAndOncePerSecond() {
        let timer = OpenTextDraftTimer(clock: clock)
        var saved = 0
        timer.later(field: "a") { saved += 1 }
        clock.advance(0.29)
        XCTAssertEqual(saved, 0)
        clock.advance(0.02)
        XCTAssertEqual(saved, 1)

        saved = 0
        for _ in 0..<50 {
            timer.later(field: "a") { saved += 1 }
            clock.advance(0.10)
        }
        clock.advance(1.0)
        XCTAssertGreaterThanOrEqual(saved, 4)
        XCTAssertLessThanOrEqual(saved, 6)

        // Switching fields flushes the first field immediately; cancel drops pending save
        var first = 0, second = 0
        timer.later(field: "a") { first += 1 }
        timer.later(field: "b") { second += 1 }
        XCTAssertEqual(first, 1)
        timer.cancel()
        clock.advance(5)
        timer.saveNow()
        XCTAssertEqual(second, 0)
    }

    func testStageOpenTextSurvivesCrashWithoutUploadingAndClearsCleanly() {
        // Staging open text writes to disk without uploading or marking dirty
        saver.stageOpenText(write(base, "Noch offen"))
        clock.advance(5)
        XCTAssertTrue(server.received.isEmpty)
        XCTAssertNil(saver.unsent(mapId: "m"))
        XCTAssertEqual(stored(), "Noch offen")

        // Clearing removes the disk draft when nothing else is dirty
        saver.clearOpenText(mapId: "m")
        XCTAssertNil(stored())

        // After a crash (restart without clearOpenText), the open text is recovered and sent
        saver.stageOpenText(write(base, "Vor Absturz"))
        saver = start()
        XCTAssertEqual(saver.unsent(mapId: "m").map(text), "Vor Absturz")
        saver.resume()
        XCTAssertEqual(server.rootText(), "Vor Absturz")
        XCTAssertEqual(status(), .saved)
        XCTAssertNil(stored())

        // If an earlier committed save finishes while a newer open-text draft is staged, the open draft stays on disk
        let current = server.maps["m"]!
        saver.track(current)
        server.holds = true
        saver.change(write(current, "Fertig"))
        clock.advance(0.5)
        saver.stageOpenText(write(current, "Fertig + offen"))
        server.release()
        XCTAssertEqual(server.rootText(), "Fertig")
        XCTAssertEqual(stored(), "Fertig + offen")
        XCTAssertEqual(store.drafts["m"]?.expectedRevision, server.maps["m"]?.revision)
    }

    /// F9-05: A background `track` call while an open-field draft is staged must keep `openTextMap` and its stamp
    /// so `clearOpenText` after Esc still deletes the draft on disk and never sends aborted text after restart.
    func testBackgroundTrackDoesNotOrphanStagedOpenTextDraft() {
        saver.stageOpenText(write(base, "ABGEBROCHEN"))
        XCTAssertEqual(stored(), "ABGEBROCHEN")

        // Background poll reports offline and then online again while the user is still typing
        saver.track(base, problem: .offline)
        XCTAssertEqual(status(), .disconnected)
        saver.track(base, problem: nil)
        XCTAssertEqual(status(), .saved)

        // User cancels/reverts the open field: disk draft must be removed cleanly
        saver.clearOpenText(mapId: "m")
        XCTAssertNil(stored())

        // After restart, nothing aborted is sent to the server
        saver = start()
        saver.resume()
        XCTAssertNil(saver.unsent(mapId: "m"))
        XCTAssertTrue(server.received.isEmpty)
        XCTAssertEqual(server.rootText(), "Start")
    }

    /// F3-03: 409 alreadyExists followed by 404 notFound keeps the map as new and retries once clear.
    func testHalfFolderConflictFollowedByNotFoundKeepsNewMapUntilCreated() {
        var fresh = MindmapOperations.createMindmap(id: "neu", title: "Klausur")
        fresh.revision = 1
        server.halfFolders.insert("neu")
        saver.create(fresh)
        clock.advance(5)
        XCTAssertEqual(status("neu"), .deleted)
        XCTAssertEqual(saver.unsent(mapId: "neu").map(text), "Klausur")

        saver = start()
        saver.resume()
        clock.advance(5)
        XCTAssertEqual(saver.unsent(mapId: "neu").map(text), "Klausur")

        server.halfFolders.remove("neu")
        saver.resume()
        XCTAssertEqual(status("neu"), .saved)
        XCTAssertEqual(server.rootText(of: "neu"), "Klausur")
        XCTAssertNil(store.drafts["neu"])
    }

    func testDoesNotRepeatARejectedVersion() {
        for code in [400, 413, 422] {
            server.received = []
            server.error = .server(code, "No.")
            saver.change(write(base, "A\(code)"))
            clock.advance(200)
            XCTAssertEqual(server.received, ["A\(code)"])
            XCTAssertEqual(status(), .failed)
            XCTAssertEqual(saver.state(mapId: "m").error, .server(code, "No."))

            server.error = nil // the next change may be fine again
            saver.change(write(base, "B\(code)"))
            clock.advance(0.5)
            XCTAssertEqual(status(), .saved)
            XCTAssertNil(saver.state(mapId: "m").error)
            XCTAssertEqual(server.rootText(), "B\(code)")
        }
    }

    func testRepeatsAfterServerErrorsWithGrowingPauses() {
        for error in [MindmapAPIError.server(500, ""), .server(404, ""), .tlsCertificate("x"), .decoding("x")] {
            server.received = []
            server.error = error
            saver.change(write(base, "\(error)"))
            clock.advance(0.45)
            XCTAssertEqual(status(), .retrying)
            for (seconds, attempts) in [(2.0, 2), (5, 3), (15, 4), (60, 5), (60, 6)] {
                clock.advance(seconds)
                XCTAssertEqual(server.received.count, attempts)
            }
            server.error = nil
            clock.advance(60)
            XCTAssertEqual(status(), .saved)
        }
    }

    func testNeverClaimsToBeStoredIfTheDiskIsFull() {
        store.isFull = true
        server.isOffline = true
        saver.change(write(base, "A"))
        XCTAssertTrue(saver.hasUnsecured)
        clock.advance(0.5)
        XCTAssertEqual(status(), .unsecured)
        store.isFull = false
        clock.advance(2)
        XCTAssertEqual(status(), .offline)
        XCTAssertEqual(stored(), "A")
        XCTAssertFalse(saver.hasUnsecured)
        server.isOffline = false
        clock.advance(5)
        XCTAssertEqual(server.rootText(), "A")
    }

    func testAFullDiskDoesNotMatterWhileTheServerTakesTheChanges() {
        store.isFull = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        XCTAssertFalse(statuses.contains(.unsecured))
        XCTAssertEqual(status(), .saved)
        XCTAssertFalse(saver.hasUnsecured)
    }

    func testSaysDisconnectedButNotStoredWhileNothingWaits() {
        saver.track(base, problem: .offline)
        XCTAssertEqual(status(), .disconnected)
        server.isOffline = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .offline)
    }

    // MARK: - Answers that got lost (S4-03)

    func testRecognisesItsOwnSave() {
        server.losesNextAnswer = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        XCTAssertEqual(status(), .offline)
        clock.advance(2)
        XCTAssertEqual(status(), .saved)
        XCTAssertEqual(server.maps["m"]?.revision, base.revision + 1)
        XCTAssertNil(stored())
    }

    func testSendsNewerChangesOnTopOfItsOwnSave() {
        server.losesNextAnswer = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        saver.change(write(base, "A+B"))
        clock.advance(0.5)
        XCTAssertEqual(server.rootText(), "A+B")
        XCTAssertEqual(status(), .saved)
    }

    func testAlsoAfterSeveralLostAttemptsAndARestart() {
        server.losesNextAnswer = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        server.isOffline = true
        for value in ["A+B", "A+B+C"] {
            saver.change(write(base, value))
            clock.advance(0.5)
        }
        server.isOffline = false
        saver = start()
        saver.resume()
        XCTAssertEqual(server.rootText(), "A+B+C")
        XCTAssertEqual(status(), .saved)
    }

    func testIsStillAConflictIfAnotherDeviceSavedAfterTheLostAnswer() {
        server.losesNextAnswer = true
        saver.change(write(base, "A"))
        clock.advance(0.5)
        otherDevice("Vom iPhone")
        clock.advance(2)
        XCTAssertEqual(status(), .conflict)
        XCTAssertEqual(server.rootText(), "Vom iPhone")
    }

    // MARK: - Conflicts

    func testAConflictIsReportedAndNeverOverwritten() throws {
        otherDevice("Vom iPhone")
        saver.change(write(base, "Vom Mac"))
        clock.advance(0.5)
        let conflict = try XCTUnwrap(saver.state(mapId: "m").conflict)
        XCTAssertEqual(status(), .conflict)
        XCTAssertEqual(text(conflict.details.serverMap), "Vom iPhone")
        XCTAssertEqual(conflict.mapId, "m")
        XCTAssertEqual(stored(), "Vom Mac")

        saver.change(write(base, "Vom Mac 2")) // keeps working, still not sent
        saver.resume()
        clock.advance(120)
        XCTAssertEqual(server.rootText(), "Vom iPhone")
        XCTAssertEqual(server.received, ["Vom Mac"])
        XCTAssertEqual(stored(), "Vom Mac 2")
        XCTAssertEqual(saver.state(mapId: "m").conflict.map { text($0.localDocument) }, "Vom Mac 2")
    }

    func testAConflictIsFoundAgainAfterARestart() {
        server.isOffline = true
        saver.change(write(base, "Vom Mac"))
        clock.advance(0.5)
        server.isOffline = false
        otherDevice("Vom iPhone")
        saver = start()
        saver.resume()
        XCTAssertEqual(status(), .conflict)
        XCTAssertEqual(server.rootText(), "Vom iPhone")
        XCTAssertEqual(saver.unsent(mapId: "m").map(text), "Vom Mac")
    }

    func testKeepLocalOverwritesUnlessTheOtherSideChangedAgain() {
        otherDevice("Vom iPhone")
        saver.change(write(base, "Vom Mac"))
        clock.advance(0.5)
        otherDevice("Vom iPhone 2")
        var results: [Bool] = []
        saver.keepLocal(mapId: "m") { results.append($0) }
        XCTAssertEqual(server.rootText(), "Vom iPhone 2")
        XCTAssertEqual(saver.state(mapId: "m").conflict.map { text($0.details.serverMap) }, "Vom iPhone 2")
        saver.keepLocal(mapId: "m") { results.append($0) }
        XCTAssertEqual(results, [false, true])
        XCTAssertEqual(server.rootText(), "Vom Mac")
        XCTAssertNil(stored())
    }

    func testRefreshConflictBringsTheNewestOtherVersion() {
        otherDevice("Vom iPhone")
        saver.change(write(base, "Vom Mac"))
        clock.advance(0.5)
        var results: [Result<Bool, MindmapAPIError>] = []
        saver.refreshConflict(mapId: "m") { results.append($0) }
        otherDevice("Vom iPhone 2")
        saver.refreshConflict(mapId: "m") { results.append($0) }
        XCTAssertEqual(saver.state(mapId: "m").conflict.map { text($0.details.serverMap) }, "Vom iPhone 2")
        var kept = false
        saver.keepLocal(mapId: "m") { kept = $0 }
        XCTAssertTrue(kept)
        saver.refreshConflict(mapId: "m") { results.append($0) } // no conflict any more
        XCTAssertEqual(results, [.success(false), .success(true), .success(false)])
    }

    func testRefreshConflictEndsItIfTheMapWasDeleted() {
        otherDevice("Vom iPhone")
        saver.change(write(base, "Vom Mac"))
        clock.advance(0.5)
        var results: [Result<Bool, MindmapAPIError>] = []
        server.isOffline = true
        saver.refreshConflict(mapId: "m") { results.append($0) }
        XCTAssertEqual(status(), .conflict)
        server.isOffline = false
        server.maps["m"] = nil
        saver.refreshConflict(mapId: "m") { results.append($0) }
        XCTAssertEqual(results, [.failure(.network("offline")), .success(true)])
        XCTAssertEqual(status(), .deleted)
        XCTAssertEqual(saver.unsent(mapId: "m").map(text), "Vom Mac")
    }

    func testDiscardDropsTheLocalSide() {
        otherDevice("Vom iPhone")
        saver.change(write(base, "Vom Mac"))
        clock.advance(0.5)
        saver.discard(mapId: "m")
        XCTAssertNil(stored())
        XCTAssertNil(saver.unsent(mapId: "m"))
    }

    // MARK: - Maps created on this Mac (S5-02)

    private func fresh() -> MindmapDocument { MindmapOperations.createMindmap(id: "neu", title: "Neue Mindmap") }

    func testCreatesTheMapAtOnceAndSendsLaterChanges() {
        let doc = fresh()
        server.holds = true
        saver.create(doc)
        XCTAssertEqual(store.drafts["neu"]?.isNewMap, true)
        XCTAssertFalse(saver.isOnServer(mapId: "neu"))
        XCTAssertEqual(saver.waiting(), [WaitingMap(document: doc, isNew: true)])
        server.release()
        XCTAssertTrue(saver.isOnServer(mapId: "neu"))
        XCTAssertTrue(saver.waiting().isEmpty)
        saver.change(write(doc, "Klausur"))
        clock.advance(0.5)
        XCTAssertEqual(server.received, ["neu: Neue Mindmap", "Klausur"])
        XCTAssertEqual(server.maps["neu"]?.revision, 2)
        XCTAssertNil(stored("neu"))
    }

    func testTextTypedBeforeTheAnswerIsKept() {
        let doc = fresh()
        server.holds = true
        saver.create(doc)
        saver.change(write(doc, "Klausur"))
        XCTAssertEqual(store.drafts["neu"]?.isNewMap, true)
        server.release()
        clock.advance(0.5)
        XCTAssertEqual(server.received, ["neu: Neue Mindmap", "Klausur"])
        XCTAssertEqual(server.rootText(of: "neu"), "Klausur")
    }

    func testKeepsANewMapWithoutConnectionOverARestart() {
        server.isOffline = true
        let doc = fresh()
        saver.create(doc)
        saver.change(write(doc, "Klausur"))
        clock.advance(0.5)
        XCTAssertEqual(status("neu"), .offline)
        XCTAssertEqual(store.drafts["neu"]?.isNewMap, true)

        saver = start()
        XCTAssertEqual(saver.unsent(mapId: "neu").map(text), "Klausur")
        server.isOffline = false
        saver.resume()
        XCTAssertEqual(server.received, ["neu: Klausur"])
        XCTAssertNil(stored("neu"))
    }

    func testContinuesIfTheAnswerToCreatingWasLost() {
        server.losesNextAnswer = true
        let doc = fresh()
        saver.create(doc)
        saver.change(write(doc, "Klausur"))
        clock.advance(5)
        XCTAssertEqual(server.received, ["neu: Neue Mindmap", "neu: Klausur", "Klausur"])
        XCTAssertEqual(server.rootText(of: "neu"), "Klausur")
        XCTAssertEqual(status("neu"), .saved)
    }

    func testReportsAConflictIfANewMapWasChangedElsewhereAfterALostAnswer() {
        server.losesNextAnswer = true
        let doc = fresh()
        saver.create(doc)
        saver.change(write(doc, "Vom Mac"))
        otherDevice("Vom iPhone", id: "neu")
        clock.advance(5)
        XCTAssertEqual(status("neu"), .conflict)
        XCTAssertEqual(server.rootText(of: "neu"), "Vom iPhone")
        XCTAssertEqual(saver.unsent(mapId: "neu").map(text), "Vom Mac")
    }

    // MARK: - Fingerprint

    func testFingerprintIgnoresOnlyWhatTheServerSets() throws {
        var saved = base!
        saved.revision = 99
        saved.updatedAt = "2030-01-01T00:00:00.000Z"
        XCTAssertEqual(MapFingerprint.of(saved), MapFingerprint.of(base))
        XCTAssertNotEqual(MapFingerprint.of(write(base, "A")), MapFingerprint.of(base))

        var negativeZero = base!
        negativeZero.nodes[base.rootId]?.position = CanvasPoint(x: -0.0, y: 12.3)
        var zero = base!
        zero.nodes[base.rootId]?.position = CanvasPoint(x: 0, y: 12.3)
        XCTAssertEqual(MapFingerprint.of(negativeZero), MapFingerprint.of(zero))

        let copy = try JSONDecoder().decode(MindmapDocument.self, from: JSONEncoder().encode(zero))
        XCTAssertEqual(MapFingerprint.of(copy), MapFingerprint.of(zero))
    }
}

final class DraftCacheTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("drafts-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    /// Exactly what version 1.0.2 wrote: no stamp, no server.
    func testReadsDraftsOfOlderVersions() throws {
        let map = MindmapOperations.createMindmap(id: "alt", title: "Alt")
        let json = String(data: try JSONEncoder().encode(map), encoding: .utf8) ?? ""
        let old = "{\"map\": \(json), \"expectedRevision\": 7, \"savedAt\": \"2026-12-01T10:00:00.000Z\", \"isNewMap\": true}"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: directory.appendingPathComponent("alt.draft.json"))

        let cache = DraftCache(directoryURL: directory, server: "https://mindmap.example")
        XCTAssertNil(cache.load(mapId: "alt"))
        cache.adoptDraftsWithoutServer()
        XCTAssertEqual(
            cache.list(),
            [PendingDraft(map: map, expectedRevision: 7, savedAt: "2026-12-01T10:00:00.000Z", isNewMap: true)]
        )
    }

    func testAdoptingNeverOverwritesANewerDraft() throws {
        let map = MindmapOperations.createMindmap(id: "m", title: "Alt")
        try DraftCache(directoryURL: directory).saveDraft(PendingDraft(map: map, expectedRevision: 1))
        let cache = DraftCache(directoryURL: directory, server: "https://mindmap.example")
        XCTAssertTrue(cache.save(PendingDraft(map: write(map, "Neu"), expectedRevision: 2)))
        cache.adoptDraftsWithoutServer()
        XCTAssertEqual(cache.load(mapId: "m")?.expectedRevision, 2)
        XCTAssertEqual(DraftCache(directoryURL: directory).load(mapId: "m")?.expectedRevision, 1)
    }

    func testEveryServerHasItsOwnDrafts() {
        let map = MindmapOperations.createMindmap(id: "m", title: "Eins")
        let first = DraftCache(directoryURL: directory, server: "https://eins.example/")
        let second = DraftCache(directoryURL: directory, server: "https://zwei.example")
        XCTAssertTrue(first.save(PendingDraft(map: map, expectedRevision: 1)))
        XCTAssertTrue(second.list().isEmpty)
        XCTAssertEqual(DraftCache(directoryURL: directory, server: " HTTPS://eins.example").list().count, 1)
        XCTAssertNotEqual(LocalStorage.folderName(server: "https://a.example:1"), LocalStorage.folderName(server: "https://a.example/1"))
        for name in ["", "..", "../x", "https://a.example/b"] {
            XCTAssertFalse(LocalStorage.folderName(server: name).contains("/"))
            XCTAssertFalse(LocalStorage.folderName(server: name).hasPrefix("."))
        }
    }

    func testSentFingerprintsLiveAndDieWithTheDraft() {
        let cache = DraftCache(directoryURL: directory, server: "https://mindmap.example")
        let map = MindmapOperations.createMindmap(id: "m", title: "Eins")
        XCTAssertTrue(cache.save(PendingDraft(map: map, expectedRevision: 1, stamp: "s")))
        cache.saveSent(mapId: "m", fingerprints: ["a", "b"])
        XCTAssertEqual(cache.loadSent(mapId: "m"), ["a", "b"])
        XCTAssertEqual(cache.list().count, 1)
        XCTAssertEqual(cache.load(mapId: "m")?.stamp, "s")
        cache.clear(mapId: "m")
        XCTAssertEqual(cache.loadSent(mapId: "m"), [])
        XCTAssertNil(cache.load(mapId: "m"))
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: cache.directoryURL.path)) ?? ["?"], [])
    }

    func testReportsWhenNothingCanBeWritten() throws {
        try Data("no folder".utf8).write(to: directory)
        let cache = DraftCache(directoryURL: directory, server: "https://mindmap.example")
        XCTAssertFalse(cache.save(PendingDraft(map: MindmapOperations.createMindmap(id: "m", title: "Eins"), expectedRevision: 1)))
    }
}

// MARK: - List of maps and demo maps

final class MapListTests: XCTestCase {
    private func summary(_ id: String, _ updatedAt: String, title: String = "T") -> MapSummary {
        return MapSummary(id: id, title: title, createdAt: updatedAt, updatedAt: updatedAt, revision: 1, nodeCount: 1)
    }

    private func document(_ id: String, _ title: String, _ updatedAt: String) -> MindmapDocument {
        return MindmapOperations.createMindmap(id: id, title: title, now: updatedAt)
    }

    func testMapsThatAreOnlyHereAndNewerVersionsAreListed() {
        let server = [summary("b", "2026-12-28T10:00:00.000Z"), summary("a", "2026-12-27T10:00:00.000Z", title: "Alt")]
        let list = MapList.merged(server, waiting: [
            WaitingMap(document: document("a", "Umbenannt", "2026-12-29T09:00:00.000Z"), isNew: false),
            WaitingMap(document: document("neu", "Offline angelegt", "2026-12-29T10:00:00.000Z"), isNew: true)
        ])
        XCTAssertEqual(list.map { $0.id }, ["neu", "a", "b"])
        XCTAssertEqual(list.map { $0.title }, ["Offline angelegt", "Umbenannt", "T"])
        XCTAssertEqual(MapList.merged(server, waiting: []), server)
    }

    /// A copied folder gives a server two maps with one id.
    func testTwoMapsWithTheSameIdAreOne() {
        let twice = [summary("a", "2026-12-28T10:00:00.000Z", title: "Eins"), summary("a", "2026-12-27T10:00:00.000Z", title: "Zwei")]
        XCTAssertEqual(MapList.sections(maps: twice, openedIds: ["a"]).all.count, 2)
        XCTAssertEqual(MapList.unique(twice + [summary("b", "")]).map { $0.title }, ["Eins", "T"])

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MapCache(directoryURL: directory, server: "https://mindmap.example")
        cache.saveList(twice) // as an older version of the app did
        cache.waitUntilWritten()
        XCTAssertEqual(MapCache(directoryURL: directory, server: "https://mindmap.example").loadList()?.map { $0.title }, ["Eins"])
    }

    func testSavedVersionMovesUp() {
        let server = [summary("b", "2026-12-28T10:00:00.000Z"), summary("a", "2026-12-27T10:00:00.000Z")]
        let list = MapList.updating(server, with: document("a", "Neu", "2026-12-29T09:00:00.000Z"))
        XCTAssertEqual(list.map { $0.id }, ["a", "b"])
        XCTAssertEqual(list[0].title, "Neu")
    }

    /// What decides, for a map that is open from its copy, whether it has to be loaded.
    func testOnlyTheSameVersionNeedsNoLoading() {
        func version(_ revision: Int, _ updatedAt: String? = "t1") -> SavedVersion { SavedVersion(revision: revision, updatedAt: updatedAt) }
        let server = [("a", 3), ("b", 7)].map {
            MapSummary(id: $0.0, title: "T", createdAt: "", updatedAt: "t1", revision: $0.1, nodeCount: 1)
        }
        XCTAssertTrue(MapList.isCurrent(mapId: "a", version: version(3), in: server))
        XCTAssertFalse(MapList.isCurrent(mapId: "a", version: version(2), in: server), "newer on the server")
        XCTAssertFalse(MapList.isCurrent(mapId: "a", version: version(4), in: server), "the server has an older backup")
        XCTAssertFalse(MapList.isCurrent(mapId: "a", version: version(3, "t0"), in: server), "deleted and created again")
        XCTAssertFalse(MapList.isCurrent(mapId: "a", version: version(3, nil), in: server), "time not known")
        XCTAssertFalse(MapList.isCurrent(mapId: "a", version: version(7), in: server), "the version of another map")
        XCTAssertFalse(MapList.isCurrent(mapId: "weg", version: version(1), in: server), "deleted on the server")
        XCTAssertFalse(MapList.isCurrent(mapId: "a", version: version(3), in: []))
    }

    func testLoadClosedMapChecksListAndFallsBackCleanly() {
        var v1 = MindmapOperations.createMindmap(id: "m", title: "Einkauf")
        v1.revision = 1
        v1.updatedAt = "2026-12-30T10:00:00.000Z"
        var v2 = MindmapOperations.addChild(in: v1, parentId: v1.rootId, text: "Vom Handy")!.document
        v2.revision = 2
        v2.updatedAt = "2026-12-30T11:00:00.000Z"

        var cached: MindmapDocument? = v1
        var unsentDoc: MindmapDocument? = nil
        var serverAnswer: Result<EncodedMap, MindmapAPIError> = .success(EncodedMap(v2))
        var serverAsked = 0

        func load(allowStale: Bool, down: Bool, list: [MapSummary]) -> Result<ClosedMapResult, MindmapAPIError> {
            var out: Result<ClosedMapResult, MindmapAPIError>?
            MapList.loadClosedMap(
                id: "m",
                allowStaleCopy: allowStale,
                isServerKnownDown: down,
                serverMaps: list,
                unsent: { _ in unsentDoc },
                loadCopy: { _, done in done(cached) },
                saveCopy: { cached = $0.document },
                loadFromServer: { _, done in
                    serverAsked += 1
                    done(serverAnswer)
                },
                completion: { out = $0 }
            )
            return out!
        }

        // Stale copy (rev 1) while list already knows rev 2 -> asks server and updates cache
        let r1 = try? load(allowStale: true, down: false, list: [MapSummary(v2)]).get()
        XCTAssertEqual(r1, ClosedMapResult(document: v2, isLastKnownCopy: false))
        XCTAssertEqual(serverAsked, 1)
        XCTAssertEqual(cached?.revision, 2)

        // Fresh copy matches fresh list -> no server call
        let r2 = try? load(allowStale: false, down: false, list: [MapSummary(v2)]).get()
        XCTAssertEqual(r2, ClosedMapResult(document: v2, isLastKnownCopy: false))
        XCTAssertEqual(serverAsked, 1)

        // Known offline: duplicate/export uses local copy immediately with flag, no server wait
        let r3 = try? load(allowStale: true, down: true, list: [MapSummary(v2)]).get()
        XCTAssertEqual(r3, ClosedMapResult(document: v2, isLastKnownCopy: true))
        XCTAssertEqual(serverAsked, 1)

        // Offline on rename (allowStale == false): refuses stale copy
        serverAnswer = .failure(.network("offline"))
        if case .failure(.network) = load(allowStale: false, down: true, list: [MapSummary(v2)]) {
            XCTAssertEqual(serverAsked, 2)
        } else {
            XCTFail("rename must not silently use a stale copy without server")
        }

        // Server unreachable during duplicate/export when not known down yet -> falls back with flag
        cached = v1
        let r4 = try? load(allowStale: true, down: false, list: [MapSummary(v2)]).get()
        XCTAssertEqual(r4, ClosedMapResult(document: v1, isLastKnownCopy: true))
        XCTAssertEqual(serverAsked, 3)

        // Deleted on server (404) -> never falls back to stale copy
        serverAnswer = .failure(.notFound("gone"))
        if case .failure(.notFound) = load(allowStale: true, down: false, list: [MapSummary(v2)]) {
            XCTAssertEqual(serverAsked, 4)
        } else {
            XCTFail("deleted map must not fall back to cached copy")
        }

        // Unsent local changes win even when offline and allowStale == false
        var local = v1
        local.title = "Lokal geändert"
        unsentDoc = local
        let r5 = try? load(allowStale: false, down: true, list: [MapSummary(v2)]).get()
        XCTAssertEqual(r5, ClosedMapResult(document: local, isLastKnownCopy: false))
        XCTAssertEqual(serverAsked, 4)
    }

    func testDemoStoreKnowsWhatWouldBeLost() {
        let store = DemoStore()
        XCTAssertTrue(store.changedMaps.isEmpty)
        let created = store.createMap(title: "Eigene")
        XCTAssertEqual(store.changedMaps.map { $0.title }, ["Eigene"])
        store.deleteMap(id: created.id)
        XCTAssertTrue(store.changedMaps.isEmpty)
        if let first = store.listMaps().first.flatMap({ store.getMap(id: $0.id) }) { _ = store.saveMap(first) }
        XCTAssertEqual(store.changedMaps.count, 1)
        store.forgetChanges()
        XCTAssertTrue(store.changedMaps.isEmpty)
    }

    func testDemoStoreDuplicateCopiesAssets() {
        let store = DemoStore()
        var doc = store.createMap(title: "Original")
        let att = NodeAttachment(
            id: "att_1", type: .image, filename: "foto.png", mimeType: "image/png",
            width: 80, height: 40, alt: "foto.png", createdAt: MindmapIdentifiers.isoTimestamp()
        )
        doc = MindmapOperations.addAttachment(in: doc, nodeId: doc.rootId, attachment: att)
        doc = store.saveMap(doc)
        let bytes = Data([1, 2, 3, 4])
        store.saveAssetData(mapId: doc.id, filename: "foto.png", data: bytes)

        let copy = store.duplicateMap(id: doc.id)
        XCTAssertNotNil(copy)
        XCTAssertNotEqual(copy?.id, doc.id)
        XCTAssertEqual(copy.flatMap { store.loadAssetData(mapId: $0.id, filename: "foto.png") }, bytes)
    }

    func testFileNamesAreSafeAndNeverOverwrite() {
        XCTAssertEqual(ImportExport.fileName(for: "Kraft/Weg: Übung", extension: "mm"), "Kraft-Weg- Übung.mm")
        XCTAssertEqual(ImportExport.fileName(for: " ..\n", extension: "mm"), "-.mm")
        XCTAssertEqual(ImportExport.fileName(for: "", extension: "mm"), "Mindmap.mm")
        let taken: Set<String> = ["Mechanik.mm", "Mechanik 2.mm"]
        XCTAssertEqual(ImportExport.fileName(for: "Mechanik", extension: "mm") { taken.contains($0) }, "Mechanik 3.mm")
    }
}

// MARK: - Copies for reading without connection

private extension MapCache {
    func save(_ document: MindmapDocument) { save(EncodedMap(document)) }
}

final class MapCacheTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    func testForgettingRecentMapsKeepsTheOpenOneAndTheFiles() {
        let cache = MapCache(directoryURL: folder, server: "https://eins.example")
        for (id, title) in [("a", "A"), ("b", "B"), ("c", "C")] { cache.save(MindmapOperations.createMindmap(id: id, title: title)) }
        XCTAssertEqual(cache.recentNodeCounts.count, 3)
        cache.forgetRecent(except: "b")
        XCTAssertEqual(cache.recentNodeCounts.count, 1)
        var isLoadedAtOnce = false
        cache.load(mapId: "b") { isLoadedAtOnce = $0?.title == "B" }
        XCTAssertTrue(isLoadedAtOnce)
        XCTAssertEqual(cache.load(mapId: "a")?.title, "A")
        cache.forgetRecent(except: nil)
        XCTAssertEqual(cache.recentNodeCounts, [])
        XCTAssertEqual(cache.load(mapId: "b")?.title, "B")
    }

    func testMapsAndListSurviveARestartPerServer() {
        let cache = MapCache(directoryURL: folder, server: "https://eins.example")
        XCTAssertNil(cache.loadList())
        let doc = MindmapOperations.createMindmap(id: "a", title: "Mechanik")
        cache.save(doc)
        cache.saveList([MapSummary(doc)])
        cache.waitUntilWritten()

        let next = MapCache(directoryURL: folder, server: "https://eins.example/")
        XCTAssertEqual(next.load(mapId: "a"), doc)
        XCTAssertEqual(next.loadList()?.map { $0.title }, ["Mechanik"])
        XCTAssertNil(MapCache(directoryURL: folder, server: "https://zwei.example").load(mapId: "a"))
    }

    func testMapsThatAreGoneAreForgotten() {
        let cache = MapCache(directoryURL: folder, server: "https://eins.example")
        let a = MindmapOperations.createMindmap(id: "a", title: "A")
        let b = MindmapOperations.createMindmap(id: "b", title: "B")
        cache.save(a)
        cache.save(b)
        cache.saveList([MapSummary(b)])
        XCTAssertEqual(cache.mapIds, ["b"])
        XCTAssertNil(cache.load(mapId: "a"))
        cache.waitUntilWritten()
        XCTAssertEqual(MapCache(directoryURL: folder, server: "https://eins.example").mapIds, ["b"])
    }

    func testLoadsInTheBackgroundAndKeepsTheLastMapsAtHand() throws {
        let server = "https://eins.example"
        let maps = ["a", "b", "c", "d"].map { MindmapOperations.createMindmap(id: $0, title: $0) }
        let first = MapCache(directoryURL: folder, server: server)
        for map in maps { first.save(map) }
        first.waitUntilWritten()

        let cache = MapCache(directoryURL: folder, server: server)
        var isAtOnce = false
        for map in maps {
            let read = expectation(description: map.id)
            isAtOnce = true
            cache.load(mapId: map.id) {
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertFalse(isAtOnce)
                XCTAssertEqual($0, map)
                read.fulfill()
            }
            isAtOnce = false
            wait(for: [read], timeout: 5)
        }

        // Without the files, only the last three are still there.
        cache.waitUntilWritten()
        try FileManager.default.removeItem(at: folder)
        var found: [String] = []
        for map in maps.dropFirst() { cache.load(mapId: map.id) { found.append($0?.id ?? "-") } }
        XCTAssertEqual(found, ["b", "c", "d"])
        let missing = expectation(description: "a")
        cache.load(mapId: "a") { XCTAssertNil($0); missing.fulfill() }
        cache.load(mapId: "unbekannt") { found.append($0?.id ?? "-") }
        XCTAssertEqual(found.last, "-")
        wait(for: [missing], timeout: 5)
    }

    func testAMapSavedOrRemovedWhileLoadingIsNeverShownInItsOldVersion() {
        let server = "https://eins.example"
        let old = MindmapOperations.createMindmap(id: "a", title: "Alt")
        let first = MapCache(directoryURL: folder, server: server)
        first.save(old)
        first.waitUntilWritten()

        let cache = MapCache(directoryURL: folder, server: server)
        let saved = expectation(description: "saved")
        cache.load(mapId: "a") { XCTAssertEqual($0?.title, "Neu"); saved.fulfill() }
        cache.save(MindmapOperations.renameMap(in: old, title: "Neu"))
        wait(for: [saved], timeout: 5)

        let other = MapCache(directoryURL: folder, server: server)
        other.waitUntilWritten()
        let removed = expectation(description: "removed")
        other.load(mapId: "a") { XCTAssertNil($0); removed.fulfill() }
        other.remove(mapId: "a")
        wait(for: [removed], timeout: 5)
    }

    func testAnUnchangedListIsNotWrittenAgain() throws {
        let list = [MapSummary(MindmapOperations.createMindmap(id: "a", title: "A"))]
        let cache = MapCache(directoryURL: folder, server: "https://eins.example")
        cache.saveList(list)
        cache.waitUntilWritten()
        let file = folder.appendingPathComponent(LocalStorage.folderName(server: "https://eins.example"))
            .appendingPathComponent("list.json")
        try FileManager.default.removeItem(at: file)
        cache.saveList(list)
        cache.waitUntilWritten()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        cache.saveList([])
        cache.waitUntilWritten()
        XCTAssertEqual(cache.loadList(), [])
    }

    func testAListThatCouldNotBeWrittenIsWrittenNextTime() throws {
        let list = [MapSummary(MindmapOperations.createMindmap(id: "a", title: "A"))]
        let server = "https://eins.example"
        let cache = MapCache(directoryURL: folder, server: server)
        // A file in the place of the folder, as if the disk were full
        let place = folder.appendingPathComponent(LocalStorage.folderName(server: server))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: place)
        cache.saveList(list)
        cache.waitUntilWritten()
        try FileManager.default.removeItem(at: place)

        // The failure is reported on the main queue
        let reported = expectation(description: "reported")
        DispatchQueue.main.async { reported.fulfill() }
        wait(for: [reported], timeout: 5)
        cache.saveList(list)
        cache.waitUntilWritten()
        XCTAssertEqual(MapCache(directoryURL: folder, server: server).loadList(), list)
    }

    func testDamagedCopyIsIgnored() throws {
        let cache = MapCache(directoryURL: folder, server: "https://eins.example")
        cache.save(MindmapOperations.createMindmap(id: "a", title: "A"))
        cache.waitUntilWritten()
        let file = folder.appendingPathComponent(LocalStorage.folderName(server: "https://eins.example"))
            .appendingPathComponent("a.map.json")
        try Data("{".utf8).write(to: file)
        XCTAssertNil(MapCache(directoryURL: folder, server: "https://eins.example").load(mapId: "a"))
    }
}

// MARK: - Texts about versions

final class VersionTextTests: XCTestCase {
    func testDifferencesNameNoOlderVersion() {
        let base = MindmapOperations.createMindmap(id: "a", title: "Mechanik")
        XCTAssertEqual(MindmapOperations.diffDocuments(local: base, server: base).summaryText, "Beide haben denselben Inhalt.")

        let here = MindmapOperations.addChild(in: base, parentId: base.rootId, text: "Kraft")!.document
        let there = MindmapOperations.addChild(in: base, parentId: base.rootId, text: "Energie")!.document
        let diff = MindmapOperations.diffDocuments(local: here, server: MindmapOperations.renameMap(in: there, title: "Mechanik I"))
        XCTAssertEqual(diff.addedIds.count, 1)
        XCTAssertEqual(diff.removedIds.count, 1)
        XCTAssertTrue(diff.summaryText.hasPrefix("nur hier: 1 Knoten · nur dort: 1 Knoten · verschieden: "), diff.summaryText)
        XCTAssertTrue(diff.summaryText.hasSuffix("Titel"), diff.summaryText)
    }

    func testMoments() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 18))!
        func iso(_ day: Int) -> String {
            let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 14, minute: 32))!
            return MindmapIdentifiers.isoTimestamp(from: date)
        }
        XCTAssertEqual(MindmapIdentifiers.formatGermanMoment(iso(29), now: now, calendar: calendar), "heute, 14:32")
        XCTAssertEqual(MindmapIdentifiers.formatGermanMoment(iso(28), now: now, calendar: calendar), "gestern, 14:32")
        XCTAssertEqual(MindmapIdentifiers.formatGermanMoment(iso(27), now: now, calendar: calendar), "27.12.2026, 14:32")
    }
}
