import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Plain-text line parsed into a hierarchy level and optional task checkbox, matching `packages/core/src/textLines.ts`.
public struct ParsedTextLine: Equatable {
    public let text: String
    public let depth: Int
    public let task: NodeTask?

    public init(text: String, depth: Int, task: NodeTask?) {
        self.text = text
        self.depth = depth
        self.task = task
    }
}

public enum TextLines {
    // ICU has other ideas than JavaScript of what a space and a digit is, so both are spelled out here
    fileprivate static let space = #"[\t-\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]"#
    private static let listMarkRegex = try! NSRegularExpression(pattern: "^(?:[-*+•◦▪–]|[0-9]{1,3}[.)])\(space)+")
    private static let checkboxRegex = try! NSRegularExpression(pattern: #"^\[([ xX])\]"# + "\(space)+")

    /// The same characters as `\s` of JavaScript.
    static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
        default: return false
        }
    }

    /// Spaces without a width also come before the mark of a list item.
    private static func isIndent(_ scalar: Unicode.Scalar) -> Bool {
        isSpace(scalar) || scalar == "\u{200B}" || scalar == "\u{2060}"
    }

    /// Like `trim()` of JavaScript. Looks at scalars, because a space and an accent behind it are one `Character`.
    static func trimmed(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.first, let last = scalars.last else { return text }
        guard isSpace(first) || isSpace(last) else { return text }
        guard let start = scalars.firstIndex(where: { !isSpace($0) }),
              let end = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(scalars[start...end])
    }

    public static func measureIndent(_ space: String) -> Int {
        var count = 0
        for scalar in space.unicodeScalars where ![0x200B, 0x2060, 0xFEFF].contains(scalar.value) {
            count += (scalar == "\t") ? (4 - (count % 4)) : 1
        }
        return count
    }

    static func matchListMarkPrefix(in text: String) -> String? {
        // Most lines begin with a letter, no need to start the regular expression for them
        guard let first = text.utf8.first else { return nil }
        if first < 0x80 {
            let isDigit = first >= 48 && first <= 57
            guard isDigit || first == 45 || first == 42 || first == 43 else { return nil }
        }
        let ns = text as NSString
        guard let m = listMarkRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: m.range)
    }

    static func matchCheckbox(in text: String) -> (checked: Bool, length: Int)? {
        guard text.utf8.first == UInt8(ascii: "[") else { return nil }
        let ns = text as NSString
        guard let m = checkboxRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let mark = ns.substring(with: m.range(at: 1))
        return (checked: mark != " ", length: m.range.length)
    }

    /// The mark of a list item at the start of `rest`, with the space behind it. Numbers only if they count something.
    static func listMark(in rest: String, isCounting: Bool) -> String {
        guard let mark = matchListMarkPrefix(in: rest) else { return "" }
        let isNumber = mark.utf8.first.map { (48...57).contains($0) } ?? false
        return !isNumber || isCounting || matchCheckbox(in: dropping(mark, from: rest) + " ") != nil ? mark : ""
    }

    /// Without `prefix`, also if an accent follows it.
    static func dropping(_ prefix: String, from text: String) -> String {
        String(text.unicodeScalars.dropFirst(prefix.unicodeScalars.count))
    }

    /// The number of `3. Oktober` or `3)`.
    private static func number(of rest: String) -> Int? {
        let digits = rest.utf8.prefix(4).prefix { (48...57).contains($0) }
        guard (1...3).contains(digits.count) else { return nil }
        let behind = rest.unicodeScalars.dropFirst(digits.count)
        guard let end = behind.first, end == "." || end == ")", behind.dropFirst().first.map(isSpace) ?? true else { return nil }
        return Int(rest.prefix(digits.count))
    }

    /// Which lines are items of a numbered list: another one right above or below, with the same indentation and
    /// perhaps deeper lines between, has the number before or after. Alone, „3. Oktober“ is a date.
    static func countingLines(_ lines: [String]) -> Set<Int> {
        var counting: Set<Int> = []
        var open: [(indent: Int, number: Int, index: Int)] = []
        for (index, line) in lines.enumerated() {
            let (space, rest) = splitIndent(line)
            if rest.isEmpty { continue }
            let indent = measureIndent(space)
            while let last = open.last, last.indent > indent { open.removeLast() }
            let before = open.last?.indent == indent ? open.popLast() : nil
            guard let number = number(of: rest) else { continue }
            if let before = before, before.number == number - 1 { counting.formUnion([before.index, index]) }
            open.append((indent: indent, number: number, index: index))
        }
        return counting
    }

    /// Word processors, web pages and notes also have others than the usual line breaks.
    private static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var line = String.UnicodeScalarView()
        var isAfterReturn = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A where isAfterReturn: break
            case 0x0A...0x0D, 0x85, 0x2028, 0x2029:
                lines.append(String(line))
                line = String.UnicodeScalarView()
            default: line.append(scalar)
            }
            isAfterReturn = scalar == "\r"
        }
        return lines + [String(line)]
    }

    /// Parses plain text without Markdown structure into indented lines, stripping list marks and checkboxes.
    public static func parseTextLines(_ text: String) -> [ParsedTextLine] {
        let lines = splitLines(text)
        let counting = countingLines(lines)
        var result: [ParsedTextLine] = []
        var indents: [Int] = []

        for (index, line) in lines.enumerated() {
            let (space, untrimmed) = splitIndent(line)
            let rest = trimmed(untrimmed) + " "
            var content = dropping(listMark(in: rest, isCounting: counting.contains(index)), from: rest)
            var task: NodeTask?
            if let checkbox = matchCheckbox(in: content) {
                task = NodeTask(checked: checkbox.checked)
                content = (content as NSString).substring(from: checkbox.length)
            }
            content = trimmed(content)
            if content.isEmpty { continue }

            let indent = measureIndent(space)
            while let last = indents.last, last >= indent {
                indents.removeLast()
            }
            result.append(ParsedTextLine(text: content, depth: indents.count, task: task))
            indents.append(indent)
        }
        return result
    }

    private static func splitIndent(_ line: String) -> (space: String, rest: String) {
        let scalars = line.unicodeScalars
        let start = scalars.firstIndex { !isIndent($0) } ?? scalars.endIndex
        return (String(scalars[..<start]), String(scalars[start...]))
    }

    fileprivate static func splitLeadingWhitespace(_ line: String) -> (space: String, rest: String) {
        let scalars = line.unicodeScalars
        let start = scalars.firstIndex { !isSpace($0) } ?? scalars.endIndex
        return (String(scalars[..<start]), String(scalars[start...]))
    }
}

/// Markdown and Freeplane (`.mm`) import/export compatible with `@mindmap/core` and `FORMAT.md`.
public enum ImportExport {

    // MARK: - Text File Decoding (UTF-16 with BOM -> UTF-8 -> Windows-1252)

    /// The text of a file. Older programs write Windows-1252, which is no valid UTF-8 as soon as there is an umlaut.
    /// Returns nil if it is no text at all. Same rules as `decodeText` of the web app.
    public static func decodeTextData(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xFE, 0xFF]) { return decodeUtf16(bytes.dropFirst(2), isBigEndian: true) }
        if bytes.starts(with: [0xFF, 0xFE]) { return decodeUtf16(bytes.dropFirst(2), isBigEndian: false) }
        if bytes.contains(0) { return nil }

        if let utf8 = String(data: data, encoding: .utf8) { return utf8.strippingBOM() }
        if looksLikeBinary(bytes) { return nil }
        let repaired = String(decoding: bytes, as: UTF8.self)
        if isMostlyUtf8(repaired) { return repaired.strippingBOM() }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: bytes.lazy.map { windows1252[Int($0)] })
        return String(text)
    }

    private static func decodeUtf16(_ bytes: ArraySlice<UInt8>, isBigEndian: Bool) -> String {
        let units = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map { at -> UInt16 in
            let (first, second) = (UInt16(bytes[at]), UInt16(bytes[at + 1]))
            return isBigEndian ? first << 8 | second : second << 8 | first
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// UTF-8 in which a few characters are broken, for example because the file was cut off.
    private static func isMostlyUtf8(_ repaired: String) -> Bool {
        var (broken, intact) = (0, 0)
        for scalar in repaired.unicodeScalars where scalar.value >= 0x80 {
            if scalar == "\u{FFFD}" { broken += 1 } else { intact += 1 }
        }
        return intact >= broken
    }

    /// Foundation refuses the five bytes that mean nothing, browsers keep them.
    private static let windows1252: [Unicode.Scalar] = {
        let special: [UInt32] = [
            0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F,
            0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178
        ]
        return (0..<256).map { byte in
            Unicode.Scalar(0x80..<0xA0 ~= byte ? special[byte - 0x80] : UInt32(byte))!
        }
    }()

    /// Text has tabs, line breaks and page breaks below the space, and hardly anything else.
    private static func looksLikeBinary(_ bytes: [UInt8]) -> Bool {
        let sample = bytes.prefix(4096)
        let control = sample.reduce(0) { $0 + ($1 < 0x09 || (0x0E..<0x20).contains($1) ? 1 : 0) }
        return control * 20 > sample.count
    }

    // MARK: - Markdown & Plain Text Import (matches packages/core/src/importMarkdown.ts)

    private final class ParsedItem {
        var text: String
        var task: NodeTask?
        var note: [String]
        var children: [ParsedItem]

        init(text: String, task: NodeTask? = nil) {
            self.text = text
            self.task = task
            self.note = []
            self.children = []
        }
    }

    private struct OpenItem {
        let item: ParsedItem
        let indent: Int
        let contentIndent: Int
        let isMarkdown: Bool
    }

    private struct ParsedMarkdown {
        let root: ParsedItem
        let title: String?
        let links: [String]
    }

    private static let space = TextLines.space
    private static let headingRegex = try! NSRegularExpression(pattern: "^(#{1,6})\(space)+((?s:.+))\\z")
    private static let fenceRegex = try! NSRegularExpression(pattern: #"^(`{3,}|~{3,})"#)
    private static let ruleRegex = try! NSRegularExpression(pattern: "^([-*_])(?:\(space)*\\1){2,}$")
    private static let yamlEndRegex = try! NSRegularExpression(pattern: #"^(?:---|\.\.\.)"# + "\(space)*$")
    private static let yamlLineRegex = try! NSRegularExpression(pattern: "^(?:\(space)|#|-\(space)|[A-Za-z0-9_-]+\(space)*:|$)")
    private static let linkEntryRegex = try! NSRegularExpression(pattern: "^[-*+]\(space)+((?s:.+))\\z")
    private static let linkArrowPresenceRegex = try! NSRegularExpression(pattern: "(?:^|\(space))(?:→|->)(?:\(space)|$)")
    private static let arrowSplitRegex = try! NSRegularExpression(pattern: "\(space)(?:→|->)\(space)+")
    private static let markdownMarkRegex = try! NSRegularExpression(pattern: #"^(?:[-*+]|[0-9]+\.)$"#)
    private static let quoteRegex = try! NSRegularExpression(pattern: "^>\(space)?((?s:.*))\\z")
    private static let linkSections: Set<String> = ["querverbindungen", "cross-links", "crosslinks"]

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func indentOf(_ line: String) -> Int {
        TextLines.measureIndent(TextLines.splitLeadingWhitespace(line).space)
    }

    private static func outdent(_ line: String, count: Int) -> String {
        var rest = line.unicodeScalars[...]
        var removed = 0
        while removed < count, let first = rest.first, first == " " || first == "\t" {
            removed += (first == " ") ? 1 : 2
            rest = rest.dropFirst()
        }
        return String(rest)
    }

    private static func trimTrailingWhitespace(_ line: String) -> String {
        let scalars = line.unicodeScalars
        guard let end = scalars.lastIndex(where: { !TextLines.isSpace($0) }) else { return "" }
        return String(scalars[...end])
    }

    private static func afterFrontmatter(_ lines: [String]) -> Int {
        guard let first = lines.first, TextLines.trimmed(first) == "---" else { return 0 }
        var end = -1
        for i in 1..<lines.count {
            if matches(yamlEndRegex, in: lines[i]) {
                end = i
                break
            }
        }
        guard end > 0 else { return 0 }
        let isYaml = lines[1..<end].allSatisfy { matches(yamlLineRegex, in: $0) }
        return isYaml ? end + 1 : 0
    }

    private static func closingFence(lines: [String], start: Int, mark: String, indent: Int) -> Int {
        guard let fenceChar = mark.first else { return -1 }
        var i = start
        while i < lines.count {
            let trimmed = TextLines.trimmed(lines[i])
            if trimmed.isEmpty {
                i += 1
                continue
            }
            let lineIndent = indentOf(lines[i])
            if lineIndent < indent { return -1 }
            let isFence = trimmed.count >= mark.count && trimmed.allSatisfy { $0 == fenceChar }
            if isFence && lineIndent == indent { return i }
            i += 1
        }
        return -1
    }

    private static func linkSection(lines: [String], start: Int) -> (entries: [String], end: Int)? {
        var entries: [String] = []
        var i = start
        while i < lines.count {
            let trimmed = TextLines.trimmed(lines[i])
            if trimmed.isEmpty {
                i += 1
                continue
            }
            if trimmed.utf8.first == UInt8(ascii: "#"), matches(headingRegex, in: trimmed) { break }
            let ns = trimmed as NSString
            guard let match = linkEntryRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) else {
                return nil
            }
            let entry = ns.substring(with: match.range(at: 1))
            guard matches(linkArrowPresenceRegex, in: entry) else { return nil }
            entries.append(TextLines.trimmed(entry))
            i += 1
        }
        return entries.isEmpty ? nil : (entries: entries, end: i)
    }

    private static func parseStructure(lines: [String], start: Int) -> ParsedMarkdown? {
        let root = ParsedItem(text: "")
        var title: String? = nil
        var links: [String] = []
        var sections: [(level: Int, item: ParsedItem)] = [(level: 0, item: root)]
        var open: [OpenItem] = []
        var isStructured = false
        var isFirst = true
        var afterBlank = false
        var inParagraph = false
        let counting = TextLines.countingLines(lines)

        var i = start
        while i < lines.count {
            let line = lines[i]
            let trimmed = TextLines.trimmed(line)
            if trimmed.isEmpty {
                afterBlank = true
                inParagraph = false
                i += 1
                continue
            }
            let indent = indentOf(line)
            let top = open.last
            let isInside = top != nil && indent >= top!.contentIndent
            let owner: OpenItem? = (top != nil && (isInside || !afterBlank)) ? top : nil
            let section = sections[sections.count - 1].item
            let wasFirst = isFirst
            let wasAfterBlank = afterBlank
            let wasInParagraph = inParagraph
            isFirst = false
            afterBlank = false
            inParagraph = false

            func addToNote(_ text: [String]) {
                if wasAfterBlank && !section.note.isEmpty { section.note.append("") }
                section.note.append(contentsOf: text)
                open = []
            }

            let firstByte = trimmed.utf8.first
            if !isInside && indent <= 3, firstByte == UInt8(ascii: "#"), let headingMatch = firstMatch(headingRegex, in: trimmed) {
                isStructured = true
                open = []
                let ns = trimmed as NSString
                let level = headingMatch.range(at: 1).length
                let text = TextLines.trimmed(ns.substring(with: headingMatch.range(at: 2)))
                if wasFirst && level == 1 {
                    title = text
                    i += 1
                    continue
                }
                if linkSections.contains(text.lowercased()), let linked = linkSection(lines: lines, start: i + 1) {
                    links.append(contentsOf: linked.entries)
                    i = linked.end
                    continue
                }
                while let last = sections.last, last.level >= level {
                    sections.removeLast()
                }
                let item = ParsedItem(text: text)
                sections[sections.count - 1].item.children.append(item)
                sections.append((level: level, item: item))
                i += 1
                continue
            }

            if firstByte == UInt8(ascii: "`") || firstByte == UInt8(ascii: "~"),
               let fenceMatch = firstMatch(fenceRegex, in: trimmed) {
                let mark = (trimmed as NSString).substring(with: fenceMatch.range(at: 1))
                let fenceEnd = closingFence(lines: lines, start: i + 1, mark: mark, indent: indent)
                if fenceEnd > 0 {
                    let block = lines[i...fenceEnd].map { outdent($0, count: indent) }
                    if let owner = owner {
                        owner.item.text += "\n" + block.joined(separator: "\n")
                    } else {
                        addToNote(block)
                    }
                    i = fenceEnd + 1
                    continue
                }
            }

            let rest = TextLines.splitLeadingWhitespace(line).rest
            let rawMark = TextLines.matchListMarkPrefix(in: rest)
            let mark = rawMark.map(TextLines.trimmed)
            let isMarkdown = mark.map { matches(markdownMarkRegex, in: $0) } ?? false
            let startsWithDigitNotOne: Bool = {
                guard let m = mark, let first = m.first, first.isNumber else { return false }
                if first == "1", m.count >= 2 {
                    let second = m[m.index(after: m.startIndex)]
                    if !second.isNumber { return false }
                }
                return true
            }()
            let isListItem: Bool = {
                guard mark != nil else { return false }
                if !(isMarkdown || !(top?.isMarkdown ?? false) || indent != top?.contentIndent) {
                    return false
                }
                if wasInParagraph && startsWithDigitNotOne {
                    return false
                }
                return true
            }()

            if isListItem {
                isStructured = true
                let body = TextLines.dropping(TextLines.listMark(in: rest, isCounting: counting.contains(i)), from: rest)
                let task: NodeTask?
                let itemText: String
                if let cb = TextLines.matchCheckbox(in: body + " ") {
                    task = NodeTask(checked: cb.checked)
                    let ns = body as NSString
                    itemText = ns.substring(from: min(cb.length, ns.length))
                } else {
                    task = nil
                    itemText = body
                }
                let item = ParsedItem(text: itemText, task: task)
                while let last = open.last, last.indent >= indent {
                    open.removeLast()
                }
                (open.last?.item ?? section).children.append(item)
                let contentIndent = indent + 2
                open.append(OpenItem(item: item, indent: indent, contentIndent: contentIndent, isMarkdown: isMarkdown))

                if body.utf8.first == UInt8(ascii: "`") || body.utf8.first == UInt8(ascii: "~"),
                   let itemFence = firstMatch(fenceRegex, in: body) {
                    let fMark = (body as NSString).substring(with: itemFence.range(at: 1))
                    let end = closingFence(lines: lines, start: i + 1, mark: fMark, indent: contentIndent)
                    if end > 0 {
                        let extra = lines[(i + 1)...end].map { outdent($0, count: contentIndent) }
                        item.text = ([item.text] + extra).joined(separator: "\n")
                        i = end + 1
                        continue
                    }
                }
                i += 1
                continue
            }

            if rest.utf8.first == UInt8(ascii: ">"), let quoteMatch = firstMatch(quoteRegex, in: rest) {
                let quoteText = (rest as NSString).substring(with: quoteMatch.range(at: 1))
                if let owner = owner {
                    owner.item.note.append(quoteText)
                } else {
                    addToNote([quoteText])
                }
                i += 1
                continue
            }

            if let owner = owner {
                owner.item.text += "\n" + outdent(line, count: owner.contentIndent)
            } else if matches(ruleRegex, in: trimmed) {
                open = []
            } else {
                addToNote([trimTrailingWhitespace(line)])
                inParagraph = true
            }
            i += 1
        }
        return isStructured ? ParsedMarkdown(root: root, title: title, links: links) : nil
    }

    private static func parsePlainText(_ lines: [String]) -> ParsedMarkdown {
        let root = ParsedItem(text: "")
        var path: [ParsedItem] = [root]
        for entry in TextLines.parseTextLines(lines.joined(separator: "\n")) {
            let item = ParsedItem(text: entry.text, task: entry.task)
            path[entry.depth].children.append(item)
            if path.count > entry.depth + 1 {
                path.removeSubrange((entry.depth + 1)...)
            }
            path.append(item)
        }
        return ParsedMarkdown(root: root, title: nil, links: [])
    }

    /// Cross links of a map that is being imported, at most one between two nodes, as when drawing them. Other
    /// programs allow more, and so did our own earlier versions: those are left out. Same as `linkCollector.ts`.
    private struct LinkCollector {
        private(set) var links: [CrossLink] = []
        private var pairs: Set<Set<String>> = []

        /// Returns false if the nodes are connected already, in whatever direction.
        mutating func add(from fromId: String, to toId: String, label: String, color: NodeColorId?) -> Bool {
            guard pairs.insert([fromId, toId]).inserted else { return false }
            links.append(CrossLink(id: "link_\(links.count + 1)", fromId: fromId, toId: toId, label: label, color: color))
            return true
        }
    }

    /// Adds „from → to (label)“, found by the texts of the nodes, which may contain arrows and brackets as well.
    /// Of several nodes with the text of `to` the first that is not connected yet, our export has one line for each.
    /// Returns false if there are no such nodes, and true as well if they are connected already.
    private static func addLink(entry: String, idsByText: [String: [String]], links: inout LinkCollector) -> Bool {
        var isKnown = false
        let ns = entry as NSString
        for match in arrowSplitRegex.matches(in: entry, range: NSRange(location: 0, length: ns.length)) {
            guard let fromId = idsByText[TextLines.trimmed(ns.substring(to: match.range.location))]?.first else { continue }
            let right = TextLines.trimmed(ns.substring(from: match.range.location + match.range.length)) as NSString
            var candidates: [(to: String, label: String)] = [(to: right as String, label: "")]
            if right.hasSuffix(")") {
                var searchEnd = right.length
                while true {
                    let found = right.range(of: " (", options: [.backwards, .literal], range: NSRange(location: 0, length: searchEnd))
                    guard found.location != NSNotFound, found.location > 0 else { break }
                    let start = found.location + 2
                    candidates.append((
                        to: TextLines.trimmed(right.substring(to: found.location)),
                        label: TextLines.trimmed(right.substring(with: NSRange(location: start, length: max(right.length - 1 - start, 0))))
                    ))
                    searchEnd = found.location
                }
            }
            for (to, label) in candidates {
                for toId in idsByText[to] ?? [] where toId != fromId {
                    if links.add(from: fromId, to: toId, label: label, color: nil) { return true }
                    isKnown = true
                }
            }
        }
        return isKnown
    }

    private static func splitByArrow(_ entry: String) -> [String] {
        let ns = entry as NSString
        let matches = arrowSplitRegex.matches(in: entry, range: NSRange(location: 0, length: ns.length))
        var parts: [String] = []
        var cursor = 0
        for m in matches {
            parts.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
        }
        parts.append(ns.substring(from: cursor))
        return parts
    }

    private static func stripEdgeArrows(_ text: String) -> String {
        var s = TextLines.trimmed(text)
        for prefix in ["→", "->"] {
            if s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)) }
        }
        for suffix in ["→", "->"] {
            if s.hasSuffix(suffix) { s = String(s.dropLast(suffix.count)) }
        }
        return TextLines.trimmed(s)
    }

    public static func parseMarkdownToMindmap(
        _ markdown: String,
        id: String = MindmapIdentifiers.generateId(prefix: "map"),
        title: String? = nil,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        let cleaned = markdown.strippingBOM()
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")
        let start = afterFrontmatter(lines)
        let parsed = parseStructure(lines: lines, start: start) ?? parsePlainText(Array(lines[start...]))

        let mapTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? parsed.title
            ?? "Importierte Mindmap"
        parsed.root.text = parsed.title ?? mapTitle

        let rootId = "root"
        var nodes: [String: MindmapNode] = [:]
        var idsByText: [String: [String]] = [:]
        var idCounter = 0

        func nextNodeId() -> String {
            idCounter += 1
            return "n_\(idCounter)"
        }

        func register(_ nodeId: String, text: String) {
            let key = singleLine(text)
            idsByText[key, default: []].append(nodeId)
        }

        func lighterSide(left: (count: Int, size: Int), right: (count: Int, size: Int)) -> NodeSide {
            if left.count != right.count {
                return right.count < left.count ? .right : .left
            }
            return right.size <= left.size ? .right : .left
        }

        @discardableResult
        func build(_ item: ParsedItem, nodeId: String, parentId: String?, side: NodeSide, color: NodeColorId?) -> Int {
            var childIds: [String] = []
            var totalSize = 1
            var leftWeight = (count: 0, size: 0)
            var rightWeight = (count: 0, size: 0)

            for (idx, child) in item.children.enumerated() {
                let childSide: NodeSide
                if side == .left || side == .right {
                    childSide = side
                } else {
                    childSide = lighterSide(left: leftWeight, right: rightWeight)
                }
                let childColor: NodeColorId? = (parentId == nil)
                    ? NodeColorId.allCases[idx % NodeColorId.allCases.count]
                    : nil
                let childId = nextNodeId()
                childIds.append(childId)
                let childSize = build(child, nodeId: childId, parentId: nodeId, side: childSide, color: childColor)
                if childSide == .left {
                    leftWeight.count += 1
                    leftWeight.size += childSize
                } else {
                    rightWeight.count += 1
                    rightWeight.size += childSize
                }
                totalSize += childSize
            }

            let noteText = item.note.isEmpty ? nil : item.note.joined(separator: "\n")
            nodes[nodeId] = MindmapNode(
                id: nodeId,
                parentId: parentId,
                childIds: childIds,
                text: item.text,
                color: color,
                collapsed: false,
                side: side,
                task: item.task,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: noteText,
                createdAt: now,
                updatedAt: now
            )
            register(nodeId, text: item.text)
            return totalSize
        }

        build(parsed.root, nodeId: rootId, parentId: nil, side: .center, color: nil)

        var crossLinks = LinkCollector()
        var unresolved: [String] = []

        for entry in parsed.links {
            if !addLink(entry: entry, idsByText: idsByText, links: &crossLinks) {
                let parts = splitByArrow(entry)
                let hasMissingEndpoint = parts.contains { idsByText[stripEdgeArrows($0)] == nil }
                if hasMissingEndpoint {
                    unresolved.append(entry)
                }
            }
        }

        var doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: id,
            title: mapTitle,
            createdAt: now,
            updatedAt: now,
            revision: 1,
            rootId: rootId,
            layout: .default,
            nodes: nodes,
            crossLinks: crossLinks.links
        )

        if !unresolved.isEmpty, var rootNode = doc.nodes[rootId] {
            let branchId = nextNodeId()
            let usedColors = rootNode.childIds.compactMap { doc.nodes[$0]?.color }
            let branchColor = NodeColorId.nextBranchColor(usedColors: usedColors)
            let rightCount = rootNode.childIds.filter { doc.nodes[$0]?.side != .left }.count
            let leftCount = rootNode.childIds.count - rightCount
            let branchSide: NodeSide = rightCount <= leftCount ? .right : .left
            var branchChildren: [String] = []
            for text in unresolved {
                let cid = nextNodeId()
                branchChildren.append(cid)
                doc.nodes[cid] = MindmapNode(
                    id: cid,
                    parentId: branchId,
                    childIds: [],
                    text: text,
                    color: nil,
                    collapsed: false,
                    side: branchSide,
                    task: nil,
                    position: .zero,
                    size: CanvasSize(width: 140, height: 42),
                    attachments: [],
                    paperlessLinks: [],
                    note: nil,
                    createdAt: now,
                    updatedAt: now
                )
            }
            doc.nodes[branchId] = MindmapNode(
                id: branchId,
                parentId: rootId,
                childIds: branchChildren,
                text: "Querverbindungen",
                color: branchColor,
                collapsed: false,
                side: branchSide,
                task: nil,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: nil,
                createdAt: now,
                updatedAt: now
            )
            rootNode.childIds.append(branchId)
            doc.nodes[rootId] = rootNode
        }

        MindmapOperations.recalculateAllSizes(in: &doc)
        LayoutEngine.computeLayout(in: &doc)
        return doc
    }

    // MARK: - Freeplane XML Export (`.mm`)

    /// File name for a map, without characters Finder or the system cannot handle. `isTaken` decides about
    /// numbers behind the name, so that nothing gets overwritten.
    public static func fileName(for title: String, extension ext: String, isTaken: (String) -> Bool = { _ in false }) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        var base = title.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        base = String(base.prefix(80)).trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "Mindmap" }
        var name = "\(base).\(ext)"
        var number = 2
        while isTaken(name) {
            name = "\(base) \(number).\(ext)"
            number += 1
        }
        return name
    }

    /// Dated ZIP backup filename, e.g. `Mindmap-Sicherung 2026-12-29.zip`.
    public static func backupZipFileName(date: Date = Date()) -> String {
        let df = MindmapIdentifiers.dateFormatter("yyyy-MM-dd", locale: Locale(identifier: "en_US_POSIX"))
        return "Mindmap-Sicherung \(df.string(from: date)).zip"
    }

    public static func exportToFreeplaneXml(_ doc: MindmapDocument) -> String {
        guard let root = doc.nodes[doc.rootId] else {
            return "<map version=\"freeplane 1.11.5\"/>\n"
        }

        var lines: [String] = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<map version=\"freeplane 1.11.5\">"]
        var visited: Set<String> = []
        let linksBySource = Dictionary(grouping: doc.crossLinks, by: { $0.fromId })

        func appendNode(_ node: MindmapNode, depth: Int) {
            guard !visited.contains(node.id) else { return }
            visited.insert(node.id)

            let indent = String(repeating: "  ", count: depth + 1)
            var attrs = "ID=\"\(escapeXmlAttr(node.id))\" TEXT=\"\(escapeXmlAttr(node.text))\""
            if depth == 1, let side = node.side, side == .left || side == .right {
                attrs += " POSITION=\"\(side.rawValue)\""
            }
            if node.collapsed && !node.childIds.isEmpty {
                attrs += " FOLDED=\"true\""
            }
            if let color = node.color {
                attrs += " COLOR=\"\(freeplaneHex(for: color))\""
            }

            let outgoingLinks = linksBySource[node.id] ?? []
            let hasNote = (node.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            let hasBody = node.task != nil || hasNote || !outgoingLinks.isEmpty || !node.childIds.isEmpty

            if !hasBody {
                lines.append("\(indent)<node \(attrs)/>")
                return
            }

            lines.append("\(indent)<node \(attrs)>")
            let innerIndent = String(repeating: "  ", count: depth + 2)

            if let task = node.task {
                let iconName = task.checked ? "button_ok" : "unchecked"
                lines.append("\(innerIndent)<icon BUILTIN=\"\(iconName)\"/>")
            }

            if let note = node.note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("\(innerIndent)<richcontent TYPE=\"NOTE\"><html><body>")
                for noteLine in note.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
                    lines.append("\(innerIndent)  <p>\(escapeXmlText(noteLine))</p>")
                }
                lines.append("\(innerIndent)</body></html></richcontent>")
            }

            for link in outgoingLinks {
                var linkAttrs = "DESTINATION=\"\(escapeXmlAttr(link.toId))\""
                if !link.label.isEmpty {
                    linkAttrs += " MIDDLE_LABEL=\"\(escapeXmlAttr(link.label))\""
                }
                if let color = link.color {
                    linkAttrs += " COLOR=\"\(freeplaneHex(for: color))\""
                }
                lines.append("\(innerIndent)<arrowlink \(linkAttrs)/>")
            }

            for cid in node.childIds {
                if let child = doc.nodes[cid] {
                    appendNode(child, depth: depth + 1)
                }
            }

            lines.append("\(indent)</node>")
        }

        appendNode(root, depth: 0)
        lines.append("</map>")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Freeplane XML Import (`.mm`, Foundation.XMLParser)

    public enum ImportError: Error, LocalizedError, Equatable {
        case unreadableText
        case invalidXml(line: Int)
        case missingRootNode

        public var errorDescription: String? {
            switch self {
            case .unreadableText:
                return "Diese Datei ist keine lesbare Textdatei."
            case .invalidXml(let line):
                if line > 0 {
                    return "Die Datei ist beschädigt oder keine Freeplane-Karte (Zeile \(line))."
                }
                return "Die Datei ist beschädigt oder keine Freeplane-Karte."
            case .missingRootNode:
                return "Die Datei ist beschädigt oder keine Freeplane-Karte."
            }
        }
    }

    public struct FreeplaneImportResult: Equatable {
        public let document: MindmapDocument
        public let skippedLinks: Int

        public init(document: MindmapDocument, skippedLinks: Int) {
            self.document = document
            self.skippedLinks = skippedLinks
        }
    }

    public static func importFromFreeplaneXml(
        _ xml: String,
        id: String = MindmapIdentifiers.generateId(prefix: "map"),
        title: String? = nil,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) throws -> MindmapDocument {
        try importFromFreeplaneXmlWithReport(xml, id: id, title: title, now: now).document
    }

    public static func importFromFreeplaneXmlWithReport(
        _ xml: String,
        id: String = MindmapIdentifiers.generateId(prefix: "map"),
        title: String? = nil,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) throws -> FreeplaneImportResult {
        guard let data = xml.data(using: .utf8) else {
            throw ImportError.unreadableText
        }
        let delegate = FreeplaneXMLDelegate(now: now)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let ok = parser.parse()
        if !ok || parser.parserError != nil || delegate.hadParseError {
            throw ImportError.invalidXml(line: delegate.errorLine > 0 ? delegate.errorLine : parser.lineNumber)
        }
        guard let rootId = delegate.rootId, !delegate.nodes.isEmpty else {
            throw ImportError.missingRootNode
        }

        var nodes = delegate.nodes
        var crossLinks = LinkCollector()
        var skippedLinks = 0
        for raw in delegate.pendingLinks {
            let fromId = raw.fromRawId
            let toId = delegate.idMap[raw.toRawId] ?? raw.toRawId
            if fromId == toId || nodes[fromId] == nil || nodes[toId] == nil
                || !crossLinks.add(from: fromId, to: toId, label: raw.label, color: raw.color) {
                skippedLinks += 1
            }
        }

        let fallbackTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let rootTextTrimmed = nodes[rootId]?.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let effectiveTitle = fallbackTitle ?? rootTextTrimmed ?? "Importierte Mindmap"

        if var root = nodes[rootId] {
            root.side = .center
            if rootTextTrimmed == nil {
                root.text = effectiveTitle
            }
            nodes[rootId] = root
        }

        var doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: id,
            title: effectiveTitle,
            createdAt: now,
            updatedAt: now,
            revision: 1,
            rootId: rootId,
            layout: .default,
            nodes: nodes,
            crossLinks: crossLinks.links
        )
        MindmapOperations.recalculateAllSizes(in: &doc)
        LayoutEngine.computeLayout(in: &doc)
        return FreeplaneImportResult(document: doc, skippedLinks: skippedLinks)
    }

    // MARK: - XML & Size Helpers

    /// True if `s` contains one of the ASCII characters `special`.
    private static func contains(_ s: String, anyOf special: StaticString) -> Bool {
        special.withUTF8Buffer { bytes in s.utf8.contains { bytes.contains($0) } }
    }

    private static func escapeXmlAttr(_ s: String) -> String {
        guard contains(s, anyOf: "&<>\"'\n") else { return s }
        return s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
            .replacingOccurrences(of: "\r\n", with: "&#xa;")
            .replacingOccurrences(of: "\n", with: "&#xa;")
    }

    private static func escapeXmlText(_ s: String) -> String {
        guard contains(s, anyOf: "&<>") else { return s }
        return s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func singleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Same hex values as `COLOR_TO_HEX` in `@mindmap/core`, so `.mm` files keep their colors between web and Mac.
    fileprivate static func freeplaneHex(for color: NodeColorId) -> String {
        switch color {
        case .blue: return "#2563EB"
        case .teal: return "#0D9488"
        case .green: return "#16A34A"
        case .amber: return "#D97706"
        case .orange: return "#EA580C"
        case .red: return "#DC2626"
        case .purple: return "#7C3AED"
        case .slate: return "#475569"
        }
    }

    fileprivate static func nodeColor(fromFreeplaneHex hex: String?) -> NodeColorId? {
        guard let raw = hex?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return colorByFreeplaneHex[raw]
    }

    private static let colorByFreeplaneHex: [String: NodeColorId] = Dictionary(
        uniqueKeysWithValues: NodeColorId.allCases.map { (freeplaneHex(for: $0).lowercased(), $0) }
    )
}

private final class FreeplaneXMLDelegate: NSObject, XMLParserDelegate {
    let now: String
    var rootId: String?
    var nodes: [String: MindmapNode] = [:]
    var idMap: [String: String] = [:]
    var pendingLinks: [(fromRawId: String, toRawId: String, label: String, color: NodeColorId?)] = []
    var hadParseError = false
    var errorLine = 0

    private var nodeStack: [String] = []
    private var idCounter = 0
    private var inNoteRichContent = false
    private var richContentIsNodeText = false
    private var inParagraph = false
    private var currentParagraph = ""
    private var noteLines: [String] = []

    init(now: String) {
        self.now = now
    }

    private func sanitizeId(_ raw: String?) -> String {
        if let raw = raw, MindmapIdentifiers.isValidId(raw), nodes[raw] == nil {
            return raw
        }
        idCounter += 1
        var candidate = "fp_\(idCounter)"
        while nodes[candidate] != nil {
            idCounter += 1
            candidate = "fp_\(idCounter)"
        }
        return candidate
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        switch lower {
        case "node":
            let rawId = attributeDict["ID"] ?? ""
            let nodeId = sanitizeId(rawId.isEmpty ? nil : rawId)
            if !rawId.isEmpty { idMap[rawId] = nodeId }

            let parentId = nodeStack.last
            if parentId == nil { rootId = nodeId }

            let text = attributeDict["TEXT"] ?? ""
            let collapsed = (attributeDict["FOLDED"]?.lowercased() == "true")
            let side: NodeSide?
            switch attributeDict["POSITION"]?.lowercased() {
            case "left": side = .left
            case "right": side = .right
            default: side = (parentId == nil) ? .center : nil
            }
            let color = ImportExport.nodeColor(fromFreeplaneHex: attributeDict["COLOR"])

            let node = MindmapNode(
                id: nodeId,
                parentId: parentId,
                childIds: [],
                text: text,
                color: color,
                collapsed: collapsed,
                side: side,
                task: nil,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: nil,
                createdAt: now,
                updatedAt: now
            )
            nodes[nodeId] = node
            // In place: a copy of the parent would copy its whole list of children every time
            if let pid = parentId { nodes[pid]?.childIds.append(nodeId) }
            nodeStack.append(nodeId)

        case "icon":
            guard let currentId = nodeStack.last, var node = nodes[currentId] else { return }
            let builtin = attributeDict["BUILTIN"]?.lowercased() ?? ""
            if builtin == "button_ok" || builtin == "checked" {
                node.task = NodeTask(checked: true)
                nodes[currentId] = node
            } else if builtin == "unchecked" || builtin == "button_cancel" {
                node.task = NodeTask(checked: false)
                nodes[currentId] = node
            }

        case "arrowlink":
            guard let currentId = nodeStack.last,
                  let dest = attributeDict["DESTINATION"], !dest.isEmpty else { return }
            let label = attributeDict["MIDDLE_LABEL"] ?? ""
            let color = ImportExport.nodeColor(fromFreeplaneHex: attributeDict["COLOR"])
            pendingLinks.append((fromRawId: currentId, toRawId: dest, label: label, color: color))

        case "richcontent":
            let type = attributeDict["TYPE"]?.uppercased()
            if type == "NOTE" || type == "NODE" {
                richContentIsNodeText = (type == "NODE")
                inNoteRichContent = true
                noteLines = []
                currentParagraph = ""
            }

        case "p":
            if inNoteRichContent {
                inParagraph = true
                currentParagraph = ""
            }

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        hadParseError = true
        if errorLine == 0 { errorLine = parser.lineNumber }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inNoteRichContent {
            if inParagraph {
                currentParagraph += string
            } else {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { currentParagraph += string }
            }
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        switch lower {
        case "node":
            _ = nodeStack.popLast()

        case "p":
            if inNoteRichContent && inParagraph {
                noteLines.append(currentParagraph.trimmingCharacters(in: .newlines))
                currentParagraph = ""
                inParagraph = false
            }

        case "richcontent":
            if inNoteRichContent {
                if !currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    noteLines.append(currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                if let currentId = nodeStack.last, var node = nodes[currentId] {
                    let combined = noteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !combined.isEmpty {
                        if richContentIsNodeText { node.text = combined } else { node.note = combined }
                        nodes[currentId] = node
                    }
                }
                inNoteRichContent = false
                inParagraph = false
                currentParagraph = ""
                noteLines = []
            }

        default:
            break
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    func strippingBOM() -> String {
        if hasPrefix("\u{FEFF}") {
            return String(dropFirst())
        }
        return self
    }
}
