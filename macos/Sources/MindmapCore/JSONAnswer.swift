import Foundation

/// Reads what a server sends, also if it is not quite right. Foundation refuses all of an answer if there is half an emoji
/// anywhere in it (`\ud83d` without the second part). The web app could leave that in a map, and older servers pass it on.
enum JSONAnswer {
    /// Also returns the JSON that was read in the end.
    /// Cleans lone UTF-16 surrogates up front so lazy decoders (macOS Foundation) inside `ReadableItems`
    /// do not silently skip an entry that only has half an emoji.
    static func decode<T: Decodable>(_ type: T.Type, from json: Data) throws -> (value: T, json: Data) {
        let data = withWholeCharacters(json) ?? json
        return (try JSONDecoder().decode(type, from: data), data)
    }

    /// Puts U+FFFD in place of every half character. Nil if there is none.
    static func withWholeCharacters(_ json: Data) -> Data? {
        json.withUnsafeBytes { raw -> Data? in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            guard count >= 6 else { return nil }
            let backslash = UInt8(ascii: "\\"), letterU = UInt8(ascii: "u")
            let replacement = Array("\\ufffd".utf8)

            func hexNibble(_ b: UInt8) -> UInt32? {
                switch b {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): return UInt32(b - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): return UInt32(b - UInt8(ascii: "a") + 10)
                case UInt8(ascii: "A")...UInt8(ascii: "F"): return UInt32(b - UInt8(ascii: "A") + 10)
                default: return nil
                }
            }

            /// The number in `\uXXXX`, if there is one at this place.
            func unit(at index: Int) -> UInt32? {
                guard index + 6 <= count, bytes[index] == backslash, bytes[index + 1] == letterU,
                      let d0 = hexNibble(bytes[index + 2]), let d1 = hexNibble(bytes[index + 3]),
                      let d2 = hexNibble(bytes[index + 4]), let d3 = hexNibble(bytes[index + 5]) else { return nil }
                return (d0 << 12) | (d1 << 8) | (d2 << 4) | d3
            }

            var out = Data(), copied = 0, index = 0
            while index < count {
                guard bytes[index] == backslash else {
                    index += 1
                    continue
                }
                guard let first = unit(at: index) else {
                    // Whatever is escaped here, it may be a backslash itself
                    index += 2
                    continue
                }
                if (0xD800...0xDBFF).contains(first), let second = unit(at: index + 6), (0xDC00...0xDFFF).contains(second) {
                    index += 12
                    continue
                }
                if (0xD800...0xDFFF).contains(first) {
                    if copied == 0 { out.reserveCapacity(count) }
                    out.append(contentsOf: bytes[copied..<index])
                    out.append(contentsOf: replacement)
                    copied = index + 6
                }
                index += 6
            }
            guard copied > 0 else { return nil }
            out.append(contentsOf: bytes[copied..<count])
            return out
        }
    }
}

/// A list without the entries that cannot be read, so that one of them does not hide all others. If that is every
/// entry, the server speaks another language, and an empty list would look as if everything was gone.
struct ReadableItems<Item: Decodable>: Decodable {
    let items: [Item]

    private struct Entry: Decodable {
        let item: Item?

        init(from decoder: Decoder) throws {
            item = try? Item(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        let entries = try decoder.singleValueContainer().decode([Entry].self)
        items = entries.compactMap { $0.item }
        guard items.isEmpty, !entries.isEmpty else { return }
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No entry can be read."))
    }
}
