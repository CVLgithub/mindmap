import Foundation

/// Reads Freeplane and FreeMind files with the same rules as `importExport.ts`. Not with `XMLParser`: that refuses files
/// other programs write (names like `&nbsp;`, an emoji as two numbers), and our own ones would have to agree with two parsers.
extension ImportExport {
    struct XMLNode {
        enum Child {
            case element(Int)
            case text(String)
        }

        let tag: String
        let attributes: [(name: String, value: String)]
        var children: [Child] = []

        /// Without regard to small and capital letters, exactly the same name first.
        func attribute(_ name: String) -> String? {
            if let exact = attributes.last(where: { $0.name == name }) { return exact.value }
            return attributes.first { $0.name.lowercased() == name.lowercased() }?.value
        }
    }

    /// All elements in the order of the file, so parents come before their children. In one list because elements inside
    /// each other are released one after the other, and that is too much for the stack in a very deep map.
    struct XMLTree {
        var elements: [XMLNode] = []
        /// Elements that are in no other one.
        var roots: [Int] = []
    }

    // MARK: - Characters

    /// Looks at scalars: for `String` a letter and the accent behind it are one character, and then neither is found.
    static func replacing(_ text: String, with replacement: (Unicode.Scalar) -> StaticString?) -> String {
        guard text.unicodeScalars.contains(where: { replacement($0) != nil }) else { return text }
        var replaced = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if let new = replacement(scalar) { replaced.append(contentsOf: new.description.unicodeScalars) } else { replaced.append(scalar) }
        }
        return String(replaced)
    }

    /// With `\n` for every `\r\n` and `\r`.
    static func withLineFeeds(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        var last: Unicode.Scalar?
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if !(scalar == "\n" && last == "\r") { scalars.append(scalar == "\r" ? "\n" : scalar) }
            last = scalar
        }
        return String(scalars)
    }

    /// Leaves out what XML does not allow, not even as a number. One of these and no program reads the file any more.
    static func withoutForbiddenCharacters(_ text: String) -> String {
        replacing(text) { scalar in
            switch scalar.value {
            case 0x00...0x08, 0x0E...0x1F, 0xFFFE, 0xFFFF: return ""
            default: return nil
            }
        }
    }

    /// Names of entities that the file defines itself stay as they are, nothing is ever loaded for them.
    private static func decodeEntities(_ bytes: ArraySlice<UInt8>) -> String {
        guard bytes.contains(UInt8(ascii: "&")) else { return withoutForbiddenCharacters(String(decoding: bytes, as: UTF8.self)) }
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count)
        var rest = bytes
        while let start = rest.firstIndex(of: UInt8(ascii: "&")) {
            units.append(contentsOf: String(decoding: rest[..<start], as: UTF8.self).utf16)
            rest = rest[start...]
            let length = rest.dropFirst().prefix { isAsciiLetter($0) || isDigit($0) || $0 == UInt8(ascii: "#") }.count
            let end = start + 1 + length
            if end < rest.endIndex, rest[end] == UInt8(ascii: ";"), let character = character(named: rest[(start + 1)..<end]) {
                units.append(contentsOf: character)
                rest = rest[(end + 1)...]
            } else {
                units.append(UInt16(UInt8(ascii: "&")))
                rest = rest.dropFirst()
            }
        }
        units.append(contentsOf: String(decoding: rest, as: UTF8.self).utf16)
        // Puts two halves of an emoji together, which is how FreeMind writes them, and U+FFFD for a single one
        return withoutForbiddenCharacters(String(decoding: units, as: UTF16.self))
    }

    private static func character(named name: ArraySlice<UInt8>) -> [UInt16]? {
        let text = String(decoding: name, as: UTF8.self)
        guard text.hasPrefix("#") else {
            return HTMLEntities.byName[Substring(text)].map { Array(String($0).utf16) }
        }
        let isHex = text.dropFirst().lowercased().hasPrefix("x")
        let digits = text.dropFirst(isHex ? 2 : 1)
        guard !digits.isEmpty, digits.allSatisfy({ isHex ? $0.isHexDigit : $0.isNumber }) else { return nil }
        guard let code = UInt32(digits, radix: isHex ? 16 : 10), code <= 0x10FFFF else { return [0xFFFD] }
        return Unicode.Scalar(code).map { Array(String($0).utf16) } ?? [UInt16(code)]
    }

    private static func isAsciiLetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        (0x09...0x0D).contains(byte) || byte == 0x20
    }

    // MARK: - Parser

    private static func parseAttributes(_ bytes: ArraySlice<UInt8>) -> [(name: String, value: String)] {
        func isNamePart(_ byte: UInt8) -> Bool {
            isAsciiLetter(byte) || isDigit(byte) || [UInt8(ascii: "_"), UInt8(ascii: ":"), UInt8(ascii: "."), UInt8(ascii: "-")].contains(byte)
        }
        var attributes: [(name: String, value: String)] = []
        var index = bytes.startIndex
        func skipSpaces(from start: Int) -> Int {
            bytes[start...].firstIndex { !isSpace($0) } ?? bytes.endIndex
        }
        while index < bytes.endIndex {
            guard isAsciiLetter(bytes[index]) || bytes[index] == UInt8(ascii: "_") else {
                index += 1
                continue
            }
            let nameEnd = bytes[index...].firstIndex { !isNamePart($0) } ?? bytes.endIndex
            let name = String(decoding: bytes[index..<nameEnd], as: UTF8.self)
            index = nameEnd
            let equals = skipSpaces(from: nameEnd)
            guard equals < bytes.endIndex, bytes[equals] == UInt8(ascii: "=") else { continue }
            let quote = skipSpaces(from: equals + 1)
            guard quote < bytes.endIndex, bytes[quote] == UInt8(ascii: "\"") || bytes[quote] == UInt8(ascii: "'"),
                  let end = bytes[(quote + 1)...].firstIndex(of: bytes[quote]) else { continue }
            let value = decodeEntities(bytes[(quote + 1)..<end])
            attributes.append((name, replacing(value) { $0 == "\u{0B}" || $0 == "\u{0C}" ? "\n" : nil }))
            index = end + 1
        }
        return attributes
    }

    /// Takes what it gets, except for a file that ends in the middle or nodes that are not closed: something is missing there.
    static func parseXMLTree(_ xml: String) throws -> XMLTree {
        let bytes = Array(withLineFeeds(xml).utf8)
        var tree = XMLTree()
        var open: [Int] = []
        var position = 0

        func error(at index: Int) -> ImportError {
            .invalidXml(line: 1 + bytes[..<min(index, bytes.count)].reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) })
        }
        func starts(_ text: StaticString, at index: Int) -> Bool {
            index + text.utf8CodeUnitCount <= bytes.count
                && text.withUTF8Buffer { bytes[index..<(index + $0.count)].elementsEqual($0) }
        }
        func end(of text: StaticString, from start: Int) throws -> Int {
            let first = text.utf8Start.pointee
            var index = start
            while index < bytes.count, let next = bytes[index...].firstIndex(of: first) {
                if starts(text, at: next) { return next }
                index = next + 1
            }
            throw error(at: bytes.count)
        }
        func add(_ text: String) {
            if let parent = open.last, !text.isEmpty { tree.elements[parent].children.append(.text(text)) }
        }

        while let start = bytes[position...].firstIndex(of: UInt8(ascii: "<")) {
            add(decodeEntities(bytes[position..<start]))
            if starts("<!--", at: start) {
                position = try end(of: "-->", from: start + 4) + 3
                continue
            }
            if starts("<![CDATA[", at: start) {
                let close = try end(of: "]]>", from: start + 9)
                add(withoutForbiddenCharacters(String(decoding: bytes[(start + 9)..<close], as: UTF8.self)))
                position = close + 3
                continue
            }
            if starts("<?", at: start) {
                position = try end(of: "?>", from: start + 2) + 2
                continue
            }
            if starts("<!", at: start) {
                position = try end(of: ">", from: start + 2) + 1
                continue
            }

            // There may be a > inside of a value
            var quote: UInt8?
            var close = start + 1
            while close < bytes.count {
                let byte = bytes[close]
                if let current = quote {
                    if byte == current { quote = nil }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == UInt8(ascii: ">") {
                    break
                }
                close += 1
            }
            guard close < bytes.count else { throw error(at: start) }
            position = close + 1

            var inner = bytes[(start + 1)..<close]
            inner = inner.drop { isSpace($0) }
            while let last = inner.last, isSpace(last) { inner = inner.dropLast() }
            guard !inner.isEmpty else { continue }

            if inner.first == UInt8(ascii: "/") {
                let tag = TextLines.trimmed(String(decoding: inner.dropFirst(), as: UTF8.self)).lowercased()
                guard let index = open.lastIndex(where: { tree.elements[$0].tag == tag }) else { continue }
                // HTML is not always tidy, but the map itself has to be
                if open[(index + 1)...].contains(where: { tree.elements[$0].tag == "node" }) { throw error(at: start) }
                open.removeSubrange(index...)
                continue
            }

            let isClosed = inner.last == UInt8(ascii: "/")
            if isClosed { inner = inner.dropLast() }
            let nameEnd = inner.firstIndex { isSpace($0) } ?? inner.endIndex
            let element = XMLNode(
                tag: String(decoding: inner[..<nameEnd], as: UTF8.self).lowercased(), attributes: parseAttributes(inner[nameEnd...])
            )
            let index = tree.elements.count
            tree.elements.append(element)
            if let parent = open.last { tree.elements[parent].children.append(.element(index)) } else { tree.roots.append(index) }
            if !isClosed { open.append(index) }
        }
        guard open.isEmpty else { throw error(at: bytes.count) }
        return tree
    }

    // MARK: - Rich text

    /// Begin and end a line. Without anything inside they are an empty one, which is how we write those ourselves.
    private static let paragraphTags: Set<String> = ["p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "pre"]
    /// Only begin and end a line.
    private static let blockTags: Set<String> = ["ul", "ol", "dl", "dt", "dd", "table", "caption", "tr", "blockquote", "hr", "body"]
    private static let skippedTags: Set<String> = ["head", "style", "script"]

    /// The lines of a text while it is read.
    private struct TextCollector {
        private(set) var lines: [String] = []
        private var line: String?
        /// Spaces before the first letter of a line. Only count if there is one, or if they are all there is in a paragraph.
        private var lead = ""
        /// Line breaks in the file are only there to make it readable, and mean a space at most.
        private var hasBreak = false

        mutating func add(_ text: String, isLiteral: Bool) {
            func isBlank(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" }
            // Arrays of scalars append in amortized O(1); `String.UnicodeScalarView.append(contentsOf:)` is quadratic in Swift 5.9 (F9-02).
            var words: [Unicode.Scalar] = []
            var blanks: [Unicode.Scalar] = []
            func flushWords() {
                guard !words.isEmpty else { return }
                add(words: String(String.UnicodeScalarView(words)))
                words.removeAll(keepingCapacity: true)
            }
            for scalar in text.unicodeScalars {
                if scalar == "\u{0B}" || scalar == "\u{0C}" || (isLiteral && scalar == "\n") {
                    if !blanks.isEmpty {
                        words.append(contentsOf: blanks)
                        blanks.removeAll(keepingCapacity: true)
                    }
                    flushWords()
                    breakLine()
                } else if scalar == "\n" {
                    flushWords()
                    hasBreak = true
                    blanks.removeAll(keepingCapacity: true)
                } else if isBlank(scalar) {
                    // Those after a line break belong to it, those before one as well
                    if !(hasBreak && words.isEmpty) { blanks.append(scalar) }
                } else {
                    if !blanks.isEmpty {
                        words.append(contentsOf: blanks)
                        blanks.removeAll(keepingCapacity: true)
                    }
                    words.append(scalar)
                }
            }
            if !blanks.isEmpty {
                words.append(contentsOf: blanks)
                blanks.removeAll(keepingCapacity: true)
            }
            flushWords()
        }

        private mutating func add(words: String) {
            guard !words.isEmpty else { return }
            if hasBreak, let last = line?.unicodeScalars.last, last != " ", last != "\t" { line?.append(" ") }
            hasBreak = false
            if line != nil {
                line?.append(words)
            } else if words.unicodeScalars.allSatisfy({ $0 == " " || $0 == "\t" }) {
                lead.append(words)
            } else {
                line = lead + words
            }
        }

        mutating func breakLine() {
            lines.append(line ?? lead)
            reset()
        }

        /// Nothing happens at the beginning of a line.
        mutating func endLine() {
            if let line = line { lines.append(line) }
            reset()
        }

        private mutating func reset() {
            line = nil
            lead = ""
            hasBreak = false
        }

        /// `start` is the number of lines before the paragraph.
        mutating func endParagraph(start: Int) {
            if line == nil, lines.count == start { breakLine() } else { endLine() }
        }
    }

    /// The text of HTML with its lines. The cells of a table are next to each other with a line between them.
    private static func richText(of element: Int, in tree: XMLTree) -> String {
        func isText(_ child: XMLNode.Child) -> Bool {
            if case .text = child { return true }
            return false
        }
        func read(_ children: [XMLNode.Child], into lines: inout TextCollector, isLiteral: Bool, depth: Int) {
            for child in children {
                guard case .element(let index) = child else {
                    if case .text(let text) = child { lines.add(text, isLiteral: isLiteral) }
                    continue
                }
                let element = tree.elements[index], tag = element.tag
                // Nobody has written anything that deep, and the stack is not endless
                if skippedTags.contains(tag) || depth > 200 { continue }
                if tag == "br" {
                    lines.breakLine()
                    continue
                }
                let isParagraph = paragraphTags.contains(tag), isBlock = blockTags.contains(tag)
                if isParagraph || isBlock { lines.endLine() }
                let start = lines.lines.count
                if tag == "tr" {
                    var row: [String] = []
                    for cell in element.children {
                        var inside = TextCollector()
                        read([cell], into: &inside, isLiteral: false, depth: depth + 1)
                        inside.endLine()
                        let text = TextLines.trimmed(inside.lines.joined(separator: " "))
                        if !isText(cell) || !text.isEmpty { row.append(text) }
                    }
                    if row.contains(where: { !$0.isEmpty }) { lines.add(row.joined(separator: " | "), isLiteral: false) }
                } else {
                    // Newer versions of Freeplane have <text> for notes without HTML
                    read(element.children, into: &lines, isLiteral: isLiteral || tag == "pre" || tag == "text", depth: depth + 1)
                }
                if isParagraph { lines.endParagraph(start: start) } else if isBlock { lines.endLine() }
            }
        }
        var lines = TextCollector()
        let children = tree.elements[element].children
        read(children, into: &lines, isLiteral: children.allSatisfy(isText), depth: 0)
        lines.endLine()
        return TextLines.trimmed(lines.lines.joined(separator: "\n"))
    }

    /// Where the links in a text lead to, because only their words are in `richText`.
    private static func linkTargets(in element: Int, of tree: XMLTree, depth: Int = 0) -> [String] {
        guard depth <= 200 else { return [] }
        return tree.elements[element].children.flatMap { child -> [String] in
            guard case .element(let index) = child, !skippedTags.contains(tree.elements[index].tag) else { return [] }
            let own = tree.elements[index].tag == "a" ? [tree.elements[index].attribute("HREF") ?? ""] : []
            return own + linkTargets(in: index, of: tree, depth: depth + 1)
        }
    }

    // MARK: - Map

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
        let tree = try parseXMLTree(xml)
        func elements(in index: Int) -> [Int] {
            tree.elements[index].children.compactMap { child -> Int? in
                if case .element(let index) = child { return index }
                return nil
            }
        }
        func childNodes(of index: Int) -> [Int] { elements(in: index).filter { tree.elements[$0].tag == "node" } }
        func attribute(_ name: String, of index: Int) -> String { tree.elements[index].attribute(name) ?? "" }

        guard let map = tree.roots.first(where: { tree.elements[$0].tag == "map" }) ?? tree.roots.first,
              let rootElement = tree.elements[map].tag == "node" ? map : childNodes(of: map).first else {
            throw ImportError.missingRootNode
        }

        // Parents first
        var order = [rootElement]
        var next = 0
        while next < order.count {
            order.append(contentsOf: childNodes(of: order[next]))
            next += 1
        }
        var idByElement: [Int: String] = [:], idByRawId: [String: String] = [:]
        var used: Set<String> = []
        var counter = 0
        // In the order of the file, so that of two nodes with one id always the same gets it
        for element in order.sorted() {
            let rawId = TextLines.trimmed(attribute("ID", of: element))
            var nodeId = rawId
            while !MindmapIdentifiers.isValidId(nodeId) || used.contains(nodeId) {
                counter += 1
                nodeId = "fp_\(counter)"
            }
            used.insert(nodeId)
            idByElement[element] = nodeId
            if !rawId.isEmpty { idByRawId[rawId] = nodeId }
        }

        var sizes: [Int: Int] = [:]
        for element in order.reversed() {
            sizes[element] = childNodes(of: element).reduce(1) { $0 + (sizes[$1] ?? 1) }
        }

        typealias Arrow = (from: String, destination: String, label: String, color: NodeColorId?)
        var nodes: [String: MindmapNode] = [:]
        nodes.reserveCapacity(order.count)
        var arrows: [Int: [Arrow]] = [:]

        func add(_ element: Int, parentId: String?, side: NodeSide) {
            guard let nodeId = idByElement[element] else { return }
            let inner = elements(in: element)
            func type(_ index: Int) -> String {
                tree.elements[index].tag == "richcontent" ? attribute("TYPE", of: index).uppercased() : ""
            }
            var text = attribute("TEXT", of: element)
            if TextLines.trimmed(text).isEmpty, let rich = inner.first(where: { type($0) == "NODE" }) {
                text = richText(of: rich, in: tree)
            }
            var task: NodeTask?
            var notes: [String] = []
            var outgoing: [Arrow] = []
            for child in inner {
                switch tree.elements[child].tag {
                case "icon":
                    switch attribute("BUILTIN", of: child).lowercased() {
                    case "button_ok", "checked", "yes": task = NodeTask(checked: true)
                    case "unchecked", "checkbox": task = NodeTask(checked: false)
                    default: break
                    }
                case "richcontent" where type(child) == "NOTE" || type(child) == "DETAILS":
                    // Freeplane has two texts besides the title, we have one
                    let note = richText(of: child, in: tree)
                    if !note.isEmpty { notes.append(note) }
                case "arrowlink":
                    let destination = TextLines.trimmed(attribute("DESTINATION", of: child))
                    if !destination.isEmpty {
                        let color = nodeColor(fromFreeplaneHex: attribute("COLOR", of: child))
                        outgoing.append((nodeId, destination, attribute("MIDDLE_LABEL", of: child), color))
                    }
                default: break
                }
            }

            let targets = inner.filter { ["NODE", "NOTE", "DETAILS"].contains(type($0)) }.flatMap { linkTargets(in: $0, of: tree) }
            for target in targets + [attribute("LINK", of: element)] {
                let link = TextLines.trimmed(target)
                if link.hasPrefix("#"), idByRawId[String(link.dropFirst())] != nil {
                    outgoing.append((nodeId, String(link.dropFirst()), "", nil))
                } else if !link.isEmpty, text.range(of: link, options: .literal) == nil,
                          !notes.contains(where: { $0.range(of: link, options: .literal) != nil }) {
                    notes.append(link)
                }
            }
            if !outgoing.isEmpty { arrows[element] = outgoing }

            let childIds = childNodes(of: element).compactMap { idByElement[$0] }
            nodes[nodeId] = MindmapNode(
                id: nodeId,
                parentId: parentId,
                childIds: childIds,
                text: text,
                color: nodeColor(fromFreeplaneHex: attribute("COLOR", of: element)),
                collapsed: attribute("FOLDED", of: element).lowercased() == "true" && !childIds.isEmpty,
                side: side,
                task: task,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: notes.isEmpty ? nil : notes.joined(separator: "\n"),
                createdAt: now,
                updatedAt: now
            )
        }

        var sides: [Int: NodeSide] = [rootElement: .center]
        var parents: [Int: String] = [:]
        for element in order {
            let side = sides[element] ?? .right
            add(element, parentId: parents[element], side: side)
            var left = (count: 0, size: 0), right = (count: 0, size: 0)
            for child in childNodes(of: element) {
                parents[child] = idByElement[element]
                guard side == .center else {
                    sides[child] = side
                    continue
                }
                let childSide = NodeSide(rawValue: attribute("POSITION", of: child).lowercased()).flatMap { $0 == .center ? nil : $0 }
                    ?? lighterSide(left: left, right: right)
                sides[child] = childSide
                if childSide == .left {
                    left = (left.count + 1, left.size + (sizes[child] ?? 1))
                } else {
                    right = (right.count + 1, right.size + (sizes[child] ?? 1))
                }
            }
        }

        var crossLinks = LinkCollector()
        var skippedLinks = 0
        for arrow in arrows.sorted(by: { $0.key < $1.key }).flatMap({ $0.value }) {
            guard let toId = idByRawId[arrow.destination], toId != arrow.from,
                  crossLinks.add(from: arrow.from, to: toId, label: arrow.label, color: arrow.color) else {
                skippedLinks += 1
                continue
            }
        }

        let rootId = idByElement[rootElement] ?? "root"
        let givenTitle = title.map(TextLines.trimmed) ?? ""
        let rootText = nodes[rootId]?.text ?? ""
        if rootText.isEmpty { nodes[rootId]?.text = givenTitle.isEmpty ? "Importierte Mindmap" : givenTitle }
        let titles = [givenTitle, singleLine(nodes[rootId]?.text ?? ""), "Importierte Mindmap"]

        var doc = MindmapDocument(
            formatVersion: mindmapFormatVersion,
            id: id,
            title: titles.first { !$0.isEmpty } ?? "",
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
}
