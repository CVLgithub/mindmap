import Foundation

/// Answers `text.lowercased().contains(query)` for many texts, usually without creating a lowercase copy.
struct CaseInsensitiveSearch {
    private let query: String
    /// The query as bytes if it is plain ASCII without line breaks, otherwise nil.
    private let asciiQuery: [UInt8]?

    init(lowercased query: String) {
        self.query = query
        let bytes = Array(query.utf8)
        let isPlain = !bytes.isEmpty && bytes.allSatisfy { $0 < 0x80 && $0 != 10 && $0 != 13 }
        asciiQuery = isPlain ? bytes : nil
    }

    func matches(_ text: String) -> Bool {
        if let wanted = asciiQuery {
            var text = text
            if let answer = text.withUTF8({ Self.search(for: wanted, in: $0) }) { return answer }
        }
        return text.lowercased().contains(query)
    }

    /// Nil if only the full comparison can tell.
    private static func search(for wanted: [UInt8], in text: UnsafeBufferPointer<UInt8>) -> Bool? {
        // Characters outside ASCII can turn into ASCII letters (the Kelvin sign becomes "k") or belong to the
        // letter before them (combining marks). Letters like "ü" or "α" do neither.
        var isASCII = true
        var index = 0
        while index < text.count {
            let byte = text[index]
            if byte < 0x80 {
                index += 1
                continue
            }
            isASCII = false
            let next = index + 1 < text.count ? text[index + 1] : 0
            switch byte {
            case 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xCE, 0xCF: // up to "ǿ" and Greek
                index += 2
            case 0xC4 where next != 0xB0: // all but "İ", which becomes "i" with a dot
                index += 2
            case 0xE2 where (next == 0x80 && index + 2 < text.count && text[index + 2] >= 0x90) || next == 0x88:
                index += 3 // dashes, quotation marks, mathematical signs
            default:
                return nil
            }
        }

        guard text.count >= wanted.count else { return false }
        let first = wanted[0]
        var start = 0
        while start <= text.count - wanted.count {
            if lowercase(text[start]) == first {
                var offset = 1
                while offset < wanted.count, lowercase(text[start + offset]) == wanted[offset] { offset += 1 }
                if offset == wanted.count { return isASCII ? true : nil }
            }
            start += 1
        }
        return false
    }

    private static func lowercase(_ byte: UInt8) -> UInt8 {
        byte >= 65 && byte <= 90 ? byte + 32 : byte
    }
}
