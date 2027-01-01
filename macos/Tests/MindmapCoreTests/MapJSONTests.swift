import Foundation
import XCTest
@testable import MindmapCore

/// The writer has to say exactly the same as `JSONEncoder`.
final class MapJSONTests: XCTestCase {
    /// The same numbers in every run (SplitMix64).
    private struct Dice: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func pick<T>(_ items: [T]) -> T { items.randomElement(using: &self)! }
        mutating func bool() -> Bool { Bool.random(using: &self) }
        mutating func maybe<T>(_ value: (inout Dice) -> T) -> T? { bool() ? value(&self) : nil }
        mutating func many<T>(_ most: Int, _ value: (inout Dice) -> T) -> [T] {
            (0..<Int.random(in: 0...most, using: &self)).map { _ in value(&self) }
        }
    }

    private static let texts = [
        "", " ", "Wort", "\"", "\\", "\\\"", "\"\"", "/", "</script>", "\n", "\r\n", "\t", "\u{0}", "\u{0}\u{0}a", "\u{1}\u{8}\u{b}\u{c}\u{1f}",
        "\u{7f}\u{80}\u{9f}", "\u{2027}\u{2028}\u{2029}\u{202a}", "\u{2028}", "a\u{2029}", "\u{20a8}\u{2068}\u{2069}", "ä", "a\u{308}", "ß€", "😀", "👨‍👩‍👧‍👦🇩🇪", "\u{feff}",
        "\u{fffd}\u{ffff}\u{10ffff}", "漢字かな", "עברית", "{\"map\":{}}", "}}", "null", "\\u0041", "\\n", "$\\frac{a}{b}$",
        String(repeating: "Ein langer Text mit \"Zitat\" und Umbruch.\n", count: 40), String(repeating: "\u{1}", count: 700)
    ]

    private static let numbers: [Double] = [
        0, -0.0, 1, -1, 42, 140, 0.1, 0.1 + 0.2, 1.0 / 3, -2.5, 1e-7, 1.5e-10, 5e-324, .leastNormalMagnitude, 1e15, 123_456_789.125,
        9_007_199_254_740_991, 9_007_199_254_740_992, -9_007_199_254_740_992, 9_007_199_254_740_994, 1e16, 12_345_678_901_234_567_890, 1e21, 1e22,
        1e100, -1e300, .greatestFiniteMagnitude, .pi, 99_999.999_999, 4_294_967_296, -0.000_1
    ]

    private func text(_ dice: inout Dice) -> String {
        if dice.bool() { return dice.pick(Self.texts) + dice.pick(Self.texts) }
        return String(String.UnicodeScalarView(dice.many(12) { dice in
            // Every scalar there is, half of them from the beginning
            Unicode.Scalar(UInt32.random(in: 0...(dice.bool() ? 0x2ff : 0x10ffff), using: &dice)) ?? "x"
        }))
    }

    private func number(_ dice: inout Dice) -> Double {
        switch Int.random(in: 0..<4, using: &dice) {
        case 0: return dice.pick(Self.numbers)
        case 1: return Double(Int.random(in: -5000...5000, using: &dice))
        case 2: return Double.random(in: -5000...5000, using: &dice)
        default:
            let any = Double(bitPattern: dice.next())
            return any.isFinite ? any : 0.5
        }
    }

    private func color(_ dice: inout Dice) -> NodeColorId? { dice.maybe { $0.pick(NodeColorId.allCases) } }

    private func randomMap(_ dice: inout Dice) -> MindmapDocument {
        var nodes: [String: MindmapNode] = [:]
        for _ in 0..<Int.random(in: 0...12, using: &dice) {
            var node = MindmapNode(
                id: text(&dice), parentId: dice.maybe(text), childIds: dice.many(4, text), text: text(&dice), color: color(&dice),
                collapsed: dice.bool(), side: dice.maybe { $0.pick([.left, .right, .center]) }, task: dice.maybe { NodeTask(checked: $0.bool()) },
                position: CanvasPoint(x: number(&dice), y: number(&dice)), manualPosition: dice.maybe { $0.bool() },
                size: CanvasSize(width: number(&dice), height: number(&dice)), createdAt: text(&dice), updatedAt: text(&dice)
            )
            node.note = dice.maybe(text)
            node.attachments = dice.many(3) { dice in
                NodeAttachment(
                    id: text(&dice), type: dice.pick([.image, .sketch]), filename: text(&dice), mimeType: text(&dice),
                    width: dice.maybe(number), height: dice.maybe(number), alt: dice.maybe(text), createdAt: text(&dice)
                )
            }
            node.paperlessLinks = dice.many(3) { dice in
                PaperlessLink(
                    documentId: dice.pick([0, 1, -1, 12345, .max, .min, Int.random(in: 0...99_999, using: &dice)]),
                    title: text(&dice), correspondent: dice.maybe(text), documentType: dice.maybe(text)
                )
            }
            let key = text(&dice)
            // `JSONSerialization` on macOS leaves out U+FEFF at the beginning of a text. It makes one of two keys that
            // differ in nothing else, and which node is left depends on the order in the file.
            if !nodes.keys.contains(where: { withoutMark($0) == withoutMark(key) }) { nodes[key] = node }
        }
        return MindmapDocument(
            formatVersion: dice.pick([1, 0, -7]), id: text(&dice), title: text(&dice), createdAt: text(&dice), updatedAt: text(&dice),
            revision: Int.random(in: 0...1_000_000, using: &dice), rootId: text(&dice),
            layout: LayoutSettings(direction: dice.pick([.balanced, .right]), horizontalGap: number(&dice), verticalGap: number(&dice)),
            nodes: nodes,
            crossLinks: dice.many(4) { CrossLink(id: text(&$0), fromId: text(&$0), toId: text(&$0), label: text(&$0), color: color(&$0)) }
        )
    }

    private func withoutMark(_ text: String) -> [Unicode.Scalar] {
        let scalars = Array(text.unicodeScalars)
        return scalars.first == "\u{feff}" ? Array(scalars.dropFirst()) : scalars
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    /// `manualPosition == false` is not stored, neither here nor before.
    private func asStored(_ map: MindmapDocument) -> MindmapDocument {
        var map = map
        map.nodes = map.nodes.mapValues { node in
            var node = node
            if node.manualPosition == false { node.manualPosition = nil }
            return node
        }
        return map
    }

    private func check(_ map: MindmapDocument, _ name: String, line: UInt = #line) throws {
        let data = try MapJSON.data(of: map)
        XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: data), asStored(map), name, line: line)
        XCTAssertEqual(try object(data), try object(JSONEncoder().encode(map)), name, line: line)

        // After saving: not one byte may differ from writing the whole map again. Copies of a map keep the order of its nodes.
        var saved = map
        saved.revision = map.revision &+ 1
        saved.updatedAt = "2027-01-01T10:00:00.000Z"
        XCTAssertEqual(MapJSON.data(of: saved, from: data, of: map), try MapJSON.data(of: saved), name, line: line)
        XCTAssertNil(MapJSON.data(of: saved, from: data, of: saved), "JSON of another version, \(name)", line: line)
    }

    func testSaysTheSameAsJSONEncoderForRandomMaps() throws {
        var dice = Dice(state: 2027)
        for number in 0..<600 { try check(randomMap(&dice), "map \(number)") }
    }

    func testLargeMapsAndAnEmptyOne() throws {
        for count in [100, 1000] { try check(SyntheticMindmapGenerator.generate(nodeCount: count).document, "\(count)") }
        try check(MindmapDocument(id: "", title: "", createdAt: "", updatedAt: "", rootId: "", nodes: [:]), "empty")
    }

    /// Byte by byte, because two strings with different characters can count as equal.
    func testEveryCharacterComesBack() throws {
        var map = MindmapOperations.createMindmap(id: "m", title: "")
        func comesBack(_ text: String, line: UInt = #line) throws {
            map.title = text
            let data = try MapJSON.data(of: map)
            // Not with `text`, `JSONSerialization` on macOS leaves out U+FEFF at the beginning. `JSONDecoder` does not.
            let title = try XCTUnwrap(try object(data)["title"] as? String)
            let before = try XCTUnwrap(try object(JSONEncoder().encode(map))["title"] as? String)
            XCTAssertEqual(Array(title.utf8), Array(before.utf8), line: line)
            XCTAssertEqual(Array(try JSONDecoder().decode(MindmapDocument.self, from: data).title.utf8), Array(text.utf8), line: line)
        }
        for first in stride(from: UInt32(0), to: 0x3000, by: 64) {
            try comesBack(String(String.UnicodeScalarView((first..<first + 64).compactMap(Unicode.Scalar.init))))
        }
        for value in 0..<UInt32(0x100) { try comesBack("a\(Unicode.Scalar(UInt8(value)))") }
        for text in Self.texts { try comesBack(text) }
        // What stands in the file for the difficult ones
        map.title = "\"\\/\n\u{1}\u{0}\u{1f}\u{2028}\u{2029}😀"
        let json = String(decoding: try MapJSON.data(of: map), as: UTF8.self)
        XCTAssertTrue(json.contains(#""title":"\"\\/\n\u0001\u0000\u001f\u2028\u2029😀""#), String(json.prefix(200)))
    }

    #if canImport(ObjectiveC)
    /// Text from AppKit is not stored as UTF-8.
    func testTextOfTheSystem() throws {
        var map = MindmapOperations.createMindmap(id: "m", title: "")
        for text in Self.texts {
            map.title = NSMutableString(string: text) as String
            try check(map, text)
            XCTAssertEqual(try JSONDecoder().decode(MindmapDocument.self, from: MapJSON.data(of: map)).title, text)
        }
    }
    #endif

    func testNumbersAreExact() throws {
        var dice = Dice(state: 7)
        var map = MindmapOperations.createMindmap(id: "m", title: "")
        for value in Self.numbers + (0..<3000).map({ _ in number(&dice) }) {
            map.layout.horizontalGap = value
            let data = try MapJSON.data(of: map)
            let back = try JSONDecoder().decode(MindmapDocument.self, from: data).layout.horizontalGap
            XCTAssertEqual(back, value)
            let json = String(decoding: data, as: UTF8.self)
            let written = try XCTUnwrap(json.components(separatedBy: "\"horizontalGap\":").last?.components(separatedBy: ",").first)
            XCTAssertEqual(Double(written)?.bitPattern, value.bitPattern, written)
            XCTAssertFalse(written.hasSuffix(".0"), written)
        }
    }

    func testThereIsNoJSONForNumbersThatAreNone() throws {
        let base = SyntheticMindmapGenerator.generate(nodeCount: 20).document
        let changes: [(inout MindmapDocument, Double) -> Void] = [
            { $0.layout.verticalGap = $1 }, { $0.layout.horizontalGap = $1 },
            { (map: inout MindmapDocument, value: Double) in map.nodes[map.rootId]!.position.x = value },
            { (map: inout MindmapDocument, value: Double) in map.nodes[map.rootId]!.size.height = value },
            { (map: inout MindmapDocument, value: Double) in
                map.nodes[map.rootId]!.attachments = [
                    NodeAttachment(id: "a", type: .image, filename: "a", mimeType: "", width: value, createdAt: "")
                ]
            }
        ]
        for change in changes {
            for value in [Double.nan, .infinity, -.infinity] {
                var map = base
                change(&map, value)
                XCTAssertThrowsError(try JSONEncoder().encode(map))
                XCTAssertThrowsError(try MapJSON.data(of: map)) { XCTAssertTrue($0 is EncodingError) }
                XCTAssertThrowsError(try EncodedMap(map).json())
            }
        }
    }

    // MARK: - New fields

    /// Every field has a value here, also the optional ones.
    private func fullMap() -> MindmapDocument {
        MindmapDocument(
            id: "m", title: "Alles", createdAt: "1", updatedAt: "2", revision: 3, rootId: "root",
            layout: LayoutSettings(direction: .right, horizontalGap: 1, verticalGap: 2),
            nodes: ["root": MindmapNode(
                id: "root", parentId: "p", childIds: ["c"], text: "Text", color: .teal, collapsed: true, side: .left,
                task: NodeTask(checked: true), position: CanvasPoint(x: 1, y: 2), manualPosition: true, size: CanvasSize(width: 3, height: 4),
                attachments: [NodeAttachment(
                    id: "a", type: .sketch, filename: "a.svg", mimeType: "image/svg+xml", width: 5, height: 6, alt: "Alt", createdAt: "7"
                )],
                paperlessLinks: [PaperlessLink(documentId: 8, title: "Titel", correspondent: "Absender", documentType: "Art")],
                note: "Notiz", createdAt: "9", updatedAt: "10"
            )],
            crossLinks: [CrossLink(id: "l", fromId: "root", toId: "c", label: "Weg", color: .red)]
        )
    }

    /// Goes through everything a value consists of. The JSON needs all of it.
    private func compare(_ value: Any, _ json: Any?, _ path: String) {
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .optional?:
            guard let some = mirror.children.first?.value else {
                return XCTFail("\(path) is new: it needs a value in `fullMap` and a line in `MapJSON`")
            }
            compare(some, json, path)
        case .struct? where !(value is String):
            guard let object = json as? [String: Any] else { return XCTFail("\(path) is missing in the JSON") }
            let fields = mirror.children.compactMap { $0.label }
            XCTAssertEqual(Set(object.keys), Set(fields), "\(path): `MapJSON` writes other fields than there are")
            for child in mirror.children {
                if let label = child.label { compare(child.value, object[label], "\(path).\(label)") }
            }
        case .collection?:
            let list = json as? [Any] ?? []
            XCTAssertFalse(mirror.children.isEmpty, "\(path) is empty in `fullMap`")
            XCTAssertEqual(list.count, mirror.children.count, path)
            for (child, element) in zip(mirror.children, list) { compare(child.value, element, "\(path)[]") }
        case .dictionary?:
            guard let object = json as? [String: Any], let nodes = value as? [String: MindmapNode] else { return XCTFail("\(path) is new") }
            XCTAssertEqual(Set(object.keys), Set(nodes.keys), path)
            for (key, node) in nodes { compare(node, object[key], "\(path).\(key)") }
        default:
            XCTAssertNotNil(json, "\(path) is missing in the JSON")
        }
    }

    func testKnowsEveryField() throws {
        let map = fullMap()
        try check(map, "everything")
        for data in [try MapJSON.data(of: map), try JSONEncoder().encode(map)] {
            compare(map, try JSONSerialization.jsonObject(with: data), "map")
        }
    }
}
