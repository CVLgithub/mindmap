import Foundation

/// Writes a map as JSON, with the same content as `JSONEncoder` but many times faster: every letter somebody types
/// stores the whole map. Keeps nothing between two calls.
///
/// A new field of a map has to be added here as well, `MapJSONTests` fails otherwise. `JSONEncoder` still works for
/// everything and is what the tests compare with.
enum MapJSON {
    static func data(of map: MindmapDocument) throws -> Data {
        // A node takes about 480 bytes without a note.
        var out = Output(capacity: 1024 + map.nodes.count * 600)
        do {
            try write(map, to: &out)
        } catch {
            out.discard()
            throw error
        }
        return out.data()
    }

    /// The JSON of `map`, made from `json`, the one of `sent`. Both are the same except for `revision` and `updatedAt`, which
    /// stand before the nodes, so the rest is only copied. Nil if `json` does not begin exactly as it would be written here.
    static func data(of map: MindmapDocument, from json: Data, of sent: MindmapDocument) -> Data? {
        let old = head(of: sent), new = head(of: map)
        guard json.starts(with: old) else { return nil }
        var data = Data(capacity: json.count - old.count + new.count)
        data.append(new)
        data.append(json.dropFirst(old.count))
        return data
    }

    private static func head(of map: MindmapDocument) -> Data {
        var out = Output(capacity: 1024)
        writeHead(map, to: &out)
        return out.data()
    }

    /// Ends after the name of the next field, so that one revision is never taken for the beginning of a longer one.
    private static func writeHead(_ map: MindmapDocument, to out: inout Output) {
        out.raw("{\"formatVersion\":")
        out.number(map.formatVersion)
        out.raw(",\"id\":")
        out.text(map.id)
        out.raw(",\"title\":")
        out.text(map.title)
        out.raw(",\"createdAt\":")
        out.text(map.createdAt)
        out.raw(",\"updatedAt\":")
        out.text(map.updatedAt)
        out.raw(",\"revision\":")
        out.number(map.revision)
        out.raw(",\"rootId\":")
    }

    private static func write(_ map: MindmapDocument, to out: inout Output) throws {
        writeHead(map, to: &out)
        out.text(map.rootId)
        out.raw(",\"layout\":{\"direction\":")
        out.text(map.layout.direction.rawValue)
        out.raw(",\"horizontalGap\":")
        try out.number(map.layout.horizontalGap)
        out.raw(",\"verticalGap\":")
        try out.number(map.layout.verticalGap)
        out.raw("},\"nodes\":{")
        var isFirst = true
        for (id, node) in map.nodes {
            if !isFirst { out.raw(",") }
            isFirst = false
            out.text(id)
            out.raw(":")
            try write(node, to: &out)
        }
        out.raw("},\"crossLinks\":")
        out.list(map.crossLinks) { link, out in
            out.raw("{\"id\":")
            out.text(link.id)
            out.raw(",\"fromId\":")
            out.text(link.fromId)
            out.raw(",\"toId\":")
            out.text(link.toId)
            out.raw(",\"label\":")
            out.text(link.label)
            out.raw(",\"color\":")
            out.textOrNull(link.color?.rawValue)
            out.raw("}")
        }
        out.raw("}")
    }

    /// What is missing and what is `null` is the same as in `MindmapNode.encode(to:)`.
    private static func write(_ node: MindmapNode, to out: inout Output) throws {
        out.raw("{\"id\":")
        out.text(node.id)
        out.raw(",\"parentId\":")
        out.textOrNull(node.parentId)
        out.raw(",\"childIds\":")
        out.list(node.childIds) { $1.text($0) }
        out.raw(",\"text\":")
        out.text(node.text)
        out.raw(",\"color\":")
        out.textOrNull(node.color?.rawValue)
        out.raw(",\"collapsed\":")
        out.bool(node.collapsed)
        if let side = node.side {
            out.raw(",\"side\":")
            out.text(side.rawValue)
        }
        out.raw(",\"task\":")
        if let task = node.task {
            out.raw("{\"checked\":")
            out.bool(task.checked)
            out.raw("}")
        } else {
            out.raw("null")
        }
        out.raw(",\"position\":{\"x\":")
        try out.number(node.position.x)
        out.raw(",\"y\":")
        try out.number(node.position.y)
        out.raw("}")
        if node.manualPosition == true { out.raw(",\"manualPosition\":true") }
        out.raw(",\"size\":{\"width\":")
        try out.number(node.size.width)
        out.raw(",\"height\":")
        try out.number(node.size.height)
        out.raw("},\"attachments\":")
        try out.list(node.attachments) { try write($0, to: &$1) }
        out.raw(",\"paperlessLinks\":")
        out.list(node.paperlessLinks) { link, out in
            out.raw("{\"documentId\":")
            out.number(link.documentId)
            out.raw(",\"title\":")
            out.text(link.title)
            out.field(",\"correspondent\":", link.correspondent)
            out.field(",\"documentType\":", link.documentType)
            out.raw("}")
        }
        out.field(",\"note\":", node.note)
        out.raw(",\"createdAt\":")
        out.text(node.createdAt)
        out.raw(",\"updatedAt\":")
        out.text(node.updatedAt)
        out.raw("}")
    }

    private static func write(_ attachment: NodeAttachment, to out: inout Output) throws {
        out.raw("{\"id\":")
        out.text(attachment.id)
        out.raw(",\"type\":")
        out.text(attachment.type.rawValue)
        out.raw(",\"filename\":")
        out.text(attachment.filename)
        out.raw(",\"mimeType\":")
        out.text(attachment.mimeType)
        if let width = attachment.width {
            out.raw(",\"width\":")
            try out.number(width)
        }
        if let height = attachment.height {
            out.raw(",\"height\":")
            try out.number(height)
        }
        out.field(",\"alt\":", attachment.alt)
        out.raw(",\"createdAt\":")
        out.text(attachment.createdAt)
        out.raw("}")
    }

    // MARK: - Output

    /// Bytes that grow as needed. Ends with either `data()` or `discard()`.
    private struct Output {
        private var bytes: UnsafeMutablePointer<UInt8>
        private var capacity: Int
        private var count = 0

        init(capacity: Int) {
            self.capacity = capacity
            bytes = Self.allocate(nil, capacity)
        }

        private static func allocate(_ old: UnsafeMutablePointer<UInt8>?, _ capacity: Int) -> UnsafeMutablePointer<UInt8> {
            guard let memory = realloc(old, capacity) else { fatalError("out of memory") }
            return memory.assumingMemoryBound(to: UInt8.self)
        }

        func discard() { free(bytes) }

        /// Takes over the memory instead of copying it.
        func data() -> Data {
            Data(bytesNoCopy: Self.allocate(bytes, max(count, 1)), count: count, deallocator: .free)
        }

        private mutating func reserve(_ more: Int) {
            guard count + more > capacity else { return }
            capacity = max(count + more, capacity * 2)
            bytes = Self.allocate(bytes, capacity)
        }

        private mutating func copy(_ source: UnsafePointer<UInt8>, _ length: Int) {
            (bytes + count).initialize(from: source, count: length)
            count += length
        }

        private mutating func byte(_ value: UInt8) {
            bytes[count] = value
            count += 1
        }

        /// JSON as it stands in the program.
        mutating func raw(_ json: StaticString) {
            reserve(json.utf8CodeUnitCount)
            copy(json.utf8Start, json.utf8CodeUnitCount)
        }

        mutating func bool(_ value: Bool) { raw(value ? "true" : "false") }

        mutating func text(_ value: String) {
            var value = value
            value.withUTF8 { text($0) }
        }

        mutating func textOrNull(_ value: String?) {
            if let value = value { text(value) } else { raw("null") }
        }

        /// `name` with the comma before it and the colon after it. Nothing at all without a value.
        mutating func field(_ name: StaticString, _ value: String?) {
            guard let value = value else { return }
            raw(name)
            text(value)
        }

        mutating func list<Element>(_ items: [Element], _ write: (Element, inout Output) throws -> Void) rethrows {
            raw("[")
            for index in items.indices {
                if index > 0 { raw(",") }
                try write(items[index], &self)
            }
            raw("]")
        }

        private mutating func text(_ utf8: UnsafeBufferPointer<UInt8>) {
            reserve(utf8.count + 2)
            byte(UInt8(ascii: "\""))
            guard let start = utf8.baseAddress else { return byte(UInt8(ascii: "\"")) }
            /// Everything before it is already written.
            var open = 0
            var index = 0
            while index < utf8.count {
                let value = utf8[index]
                // U+2028 and U+2029 are E2 80 A8 and E2 80 A9. They are allowed, but not in JavaScript.
                let isSeparator = value == 0xe2 && index + 2 < utf8.count && utf8[index + 1] == 0x80 && utf8[index + 2] & 0xfe == 0xa8
                guard value < 0x20 || value == UInt8(ascii: "\"") || value == UInt8(ascii: "\\") || isSeparator else {
                    index += 1
                    continue
                }
                copy(start + open, index - open)
                // The longest replacement, the rest and the closing mark
                reserve(6 + utf8.count - index + 1)
                if value >= 0x20, !isSeparator {
                    byte(UInt8(ascii: "\\"))
                    byte(value)
                } else {
                    escape(isSeparator ? 0x2000 | UInt16(utf8[index + 2] & 0x3f) : UInt16(value))
                }
                index += isSeparator ? 3 : 1
                open = index
            }
            copy(start + open, utf8.count - open)
            byte(UInt8(ascii: "\""))
        }

        private mutating func escape(_ unit: UInt16) {
            byte(UInt8(ascii: "\\"))
            switch unit {
            case 0x08: byte(UInt8(ascii: "b"))
            case 0x09: byte(UInt8(ascii: "t"))
            case 0x0a: byte(UInt8(ascii: "n"))
            case 0x0c: byte(UInt8(ascii: "f"))
            case 0x0d: byte(UInt8(ascii: "r"))
            default:
                byte(UInt8(ascii: "u"))
                for shift in [12, 8, 4, 0] as [UInt16] {
                    let digit = UInt8(truncatingIfNeeded: unit >> shift & 0xf)
                    byte(digit < 10 ? UInt8(ascii: "0") + digit : UInt8(ascii: "a") + digit - 10)
                }
            }
        }

        mutating func number(_ value: Int) {
            // 64 bits have at most 19 digits.
            reserve(20)
            if value < 0 { byte(UInt8(ascii: "-")) }
            var rest = value.magnitude
            let first = count
            repeat {
                byte(UInt8(ascii: "0") + UInt8(rest % 10))
                rest /= 10
            } while rest > 0
            var (left, right) = (first, count - 1)
            while left < right {
                (bytes[left], bytes[right]) = (bytes[right], bytes[left])
                (left, right) = (left + 1, right - 1)
            }
        }

        /// The shortest digits that lead back to exactly this number, and whole numbers without `.0`.
        mutating func number(_ value: Double) throws {
            guard value.isFinite else {
                throw EncodingError.invalidValue(value, .init(codingPath: [], debugDescription: "JSON has no \(value)."))
            }
            // Up to here, every whole number is exact.
            if value.magnitude < 9_007_199_254_740_992, value == value.rounded(.towardZero), value != 0 || value.sign == .plus {
                return number(Int(value))
            }
            var digits = value.description
            if digits.hasSuffix(".0") { digits.removeLast(2) }
            reserve(digits.utf8.count)
            digits.withUTF8 { utf8 in
                if let start = utf8.baseAddress { copy(start, utf8.count) }
            }
        }
    }
}
