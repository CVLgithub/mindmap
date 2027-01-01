import Foundation

/// Reads what a server sends, also if it is not quite right. Foundation refuses all of an answer if there is half an emoji
/// anywhere in it (`\ud83d` without the second part). The web app could leave that in a map, and older servers pass it on.
enum JSONAnswer {
    /// Also returns the JSON that was read in the end.
    static func decode<T: Decodable>(_ type: T.Type, from json: Data) throws -> (value: T, json: Data) {
        do {
            return (try JSONDecoder().decode(type, from: json), json)
        } catch {
            guard let whole = withWholeCharacters(json) else { throw error }
            return (try JSONDecoder().decode(type, from: whole), whole)
        }
    }

    /// Puts U+FFFD in place of every half character. Nil if there is none.
    static func withWholeCharacters(_ json: Data) -> Data? {
        let bytes = [UInt8](json)
        let backslash = UInt8(ascii: "\\"), replacement = Array("\\ufffd".utf8)
        /// The number in `\uXXXX`, if there is one at this place.
        func unit(at index: Int) -> UInt32? {
            guard index + 6 <= bytes.count, bytes[index] == backslash, bytes[index + 1] == UInt8(ascii: "u") else { return nil }
            return UInt32(String(decoding: bytes[(index + 2)..<(index + 6)], as: UTF8.self), radix: 16)
        }

        var out = Data(), copied = 0, index = 0
        while index < bytes.count {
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
                out.append(contentsOf: bytes[copied..<index])
                out.append(contentsOf: replacement)
                copied = index + 6
            }
            index += 6
        }
        guard copied > 0 else { return nil }
        out.append(contentsOf: bytes[copied...])
        return out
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
