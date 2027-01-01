import Foundation

/// A map together with its JSON. Neither can change, so the JSON is always the one of this version.
/// May be used on several threads.
public final class EncodedMap {
    public let document: MindmapDocument

    private let lock = NSLock()
    private var known: Data?
    /// Its own lock: the main queue must not wait for the JSON of a large map.
    private let fingerprintLock = NSLock()
    private var knownFingerprint: String?

    /// `json` only if it is exactly this map.
    public init(_ document: MindmapDocument, json: Data? = nil) {
        self.document = document
        known = json
    }

    /// Encoded when it is needed for the first time.
    public func json() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let known = known { return known }
        let data = try MapJSON.data(of: document)
        known = data
        return data
    }

    /// See `MapFingerprint`. Calculated when it is needed for the first time.
    public var fingerprint: String {
        fingerprintLock.lock()
        defer { fingerprintLock.unlock() }
        if let known = knownFingerprint { return known }
        let fingerprint = MapFingerprint.of(document)
        knownFingerprint = fingerprint
        return fingerprint
    }

    /// `{"map":{…},…}` with everything that `rest` has. The map itself is not encoded again for it.
    func json<Rest: Encodable>(with rest: Rest) throws -> Data {
        let map = try json(), others = try JSONEncoder().encode(rest)
        var data = Data(#"{"map":"#.utf8)
        data.reserveCapacity(data.count + map.count + others.count + 1)
        data.append(map)
        // `{}` or `{"name":…}`
        if others.count > 2 { data.append(UInt8(ascii: ",")) }
        data.append(others.dropFirst())
        return data
    }

    // MARK: - Answers of the server

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private struct Answer: Decodable {
        let map: MindmapDocument
        let isAlone: Bool

        init(from decoder: Decoder) throws {
            let content = try decoder.container(keyedBy: AnyKey.self)
            map = try content.decode(MindmapDocument.self, forKey: AnyKey("map"))
            isAlone = content.allKeys.count == 1
        }
    }

    /// What the server changes when it saves a map, and enough of the rest to see that it is the same one. Servers that know
    /// `Prefer: return=minimal` send just that as `saved`, older ones the whole `map`.
    private struct SavedAnswer: Decodable {
        let id: String
        let revision: Int
        let updatedAt: String
        let nodeCount: Int
        let isBrief: Bool
        let isAlone: Bool

        init(from decoder: Decoder) throws {
            let content = try decoder.container(keyedBy: AnyKey.self)
            isAlone = content.allKeys.count == 1
            isBrief = content.contains(AnyKey("saved"))
            let saved = try content.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey(isBrief ? "saved" : "map"))
            id = try saved.decode(String.self, forKey: AnyKey("id"))
            revision = try saved.decode(Int.self, forKey: AnyKey("revision"))
            updatedAt = try saved.decode(String.self, forKey: AnyKey("updatedAt"))
            nodeCount = isBrief
                ? try saved.decode(Int.self, forKey: AnyKey("nodeCount"))
                : try saved.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("nodes")).allKeys.count
        }
    }

    /// Reads the answer to saving `sent`. The server only sets `revision` and `updatedAt`, so everything else is taken
    /// from `sent`, whose nodes are in memory anyway. Any doubt leads to the whole answer. If that has no map either, this
    /// was no successful save: sending it again shows what the server has.
    convenience init(answer: Data, to sent: EncodedMap) throws {
        guard let saved = try? JSONDecoder().decode(SavedAnswer.self, from: answer),
              saved.id == sent.document.id, saved.nodeCount == sent.document.nodes.count
        else {
            try self.init(answer: answer)
            return
        }
        var document = sent.document
        document.revision = saved.revision
        document.updatedAt = saved.updatedAt
        let json: Data?
        if saved.isBrief {
            json = MapJSON.data(of: document, from: try sent.json(), of: sent.document)
        } else {
            json = saved.isAlone ? Self.map(in: answer) : nil
        }
        self.init(document, json: json)
    }

    /// Reads `{"map":{…}}`.
    convenience init(answer: Data) throws {
        let (content, json) = try JSONAnswer.decode(Answer.self, from: answer)
        self.init(content.map, json: content.isAlone ? Self.map(in: json) : nil)
    }

    /// Cuts the map out of an answer that holds nothing else. Nil if it does not look exactly as the server writes it.
    private static func map(in answer: Data) -> Data? {
        let start = Data(#"{"map":{"#.utf8), end = Data("}}".utf8)
        guard answer.count > start.count + end.count, answer.starts(with: start), answer.suffix(end.count) == end else { return nil }
        return answer.dropFirst(start.count - 1).dropLast()
    }
}
