import Foundation

/// Writes a formula on one line with Unicode characters. What that looks like may never mean something else than the formula,
/// so whenever there is no such line, for an unknown command or an arrow over two letters, there is no result.
struct MathRenderer {
    private struct Unsupported: Error {}

    /// Part of a formula as it will be shown.
    private struct Rendered {
        var text = ""
        /// One character, number or bracket, with whatever belongs to it. Everything else gets brackets in a fraction.
        var isSingle = true
        var first = Kind.sign
        var last = Kind.sign
    }

    /// Decides about spaces and brackets between two parts.
    private enum Kind {
        case space, sign, operand
        /// `sin`, which takes what comes next with it.
        case name
        /// A fraction or root without brackets, or something raised without small characters for it. Ends at the next space.
        case open
    }

    private let chars: [Character]
    private var index = 0
    private var depth = 0

    static func render(_ latex: String) -> String? {
        var renderer = MathRenderer(chars: Array(latex))
        guard let result = try? renderer.sequence(until: nil) else { return nil }
        return result.text
    }

    private init(chars: [Character]) { self.chars = chars }

    // MARK: - Reading

    private var next: Character? { index < chars.count ? chars[index] : nil }

    /// Only the ones of LaTeX, others are shown as they are.
    private func isSpace(_ char: Character) -> Bool { char == " " || char == "\t" || char == "~" || char.isNewline }

    private mutating func skipSpaces() {
        while let char = next, isSpace(char) { index += 1 }
    }

    /// The name behind a backslash, or the one sign that stands there instead.
    private mutating func command() throws -> String {
        index += 1
        guard let first = next else { throw Unsupported() }
        index += 1
        var name = String(first)
        guard Self.isCommandLetter(first) else { return name }
        while let char = next, Self.isCommandLetter(char) {
            name.append(char)
            index += 1
        }
        return name
    }

    private static func isCommandLetter(_ char: Character) -> Bool {
        guard let ascii = char.asciiValue else { return false }
        return (65...90).contains(ascii) || (97...122).contains(ascii)
    }

    /// A group in braces or the next character or command.
    private mutating func argument() throws -> Rendered {
        skipSpaces()
        guard let char = next else { throw Unsupported() }
        if char == "{" {
            index += 1
            return try sequence(until: "}")
        }
        if char == "}" || char == "^" || char == "_" { throw Unsupported() }
        var line = Line()
        try item(into: &line)
        return line.rendered
    }

    /// Text that is no formula, without anything special in it.
    private mutating func plainArgument() throws -> String {
        skipSpaces()
        guard next == "{" else { return try argument().text }
        guard let end = chars[index...].firstIndex(of: "}") else { throw Unsupported() }
        let content = chars[(index + 1)..<end]
        guard !content.contains(where: { "\\{$%&#^_~".contains($0) }) else { throw Unsupported() }
        index = end + 1
        return String(content.map { $0.isNewline ? " " : $0 })
    }

    // MARK: - Writing

    /// One line. What was written last is kept apart, because an exponent belongs to all of it.
    private struct Line {
        private var head = ""
        private var item = ""
        private var itemCount = 0
        private var isItemSingle = true
        private var isItemNumber = false
        private var first: Kind?
        private(set) var last = Kind.sign

        private var end: Character? { item.last ?? head.last }

        mutating func space() {
            guard let end = end else { return }
            if end != " " {
                head += item + " "
                item = ""
            }
            isItemNumber = false
            if last != .name { last = .space }
        }

        mutating func add(_ text: String, as kind: Kind) {
            add(Rendered(text: text, isSingle: text.count <= 1, first: kind, last: kind))
        }

        mutating func add(_ part: Rendered) {
            guard let start = part.text.first else { return }
            var part = part
            let isNumber = part.text.allSatisfy { $0.isNumber }
            if isNumber, isItemNumber {
                item += part.text
                return
            }
            // `a/\frac{b}{c}` and `\sin\frac{x}{2}`
            let before = item.last ?? head.last { $0 != " " }
            if part.first == .open, part.text.contains("/"), before == "/" || before == ":" || last == .name {
                part = Rendered(text: "(\(part.text))", isSingle: true, first: .operand, last: .operand)
            }
            if let end = end, end != " " {
                let isWord = start.isLetter || start.isNumber
                let needsSpace: Bool
                switch last {
                case .open: needsSpace = isWord || "([{√".contains(start)
                // `a\sin x` would be the arcsine, and `2\frac{1}{3}` a third of 21
                case .operand: needsSpace = (part.first == .name && end.isLetter) || (part.first == .open && isWord)
                case .name: needsSpace = isWord
                case .space, .sign: needsSpace = false
                }
                if needsSpace { space() }
            }
            head += item
            item = part.text
            itemCount += 1
            isItemSingle = part.isSingle
            isItemNumber = isNumber
            if first == nil { first = part.first }
            last = part.last
        }

        /// For the point in 1.5
        mutating func continueNumber(with char: Character) -> Bool {
            guard isItemNumber else { return false }
            item.append(char)
            return true
        }

        /// For something that belongs to all of the last item.
        mutating func closeItem() {
            guard last == .open, !item.isEmpty else { return }
            item = "(\(item))"
            isItemSingle = true
            last = .operand
        }

        mutating func addScript(_ script: String, isSmall: Bool) {
            item += script
            itemCount = max(itemCount, 1)
            isItemNumber = false
            if first == nil { first = .operand }
            if !isSmall { isItemSingle = false }
            if last != .name { last = isSmall || script.last == ")" ? .operand : .open }
        }

        var rendered: Rendered {
            let text = (head + item).trimmingCharacters(in: .whitespaces)
            let isSingle = (itemCount <= 1 && isItemSingle) || Self.isInBrackets(text)
            return Rendered(text: text, isSingle: isSingle, first: first ?? .sign, last: last == .space ? .operand : last)
        }

        private static func isInBrackets(_ text: String) -> Bool {
            guard text.first == "(", text.last == ")" else { return false }
            var depth = 0
            for (i, char) in text.enumerated() {
                if char == "(" { depth += 1 }
                if char == ")" { depth -= 1 }
                if depth == 0 { return i == text.count - 1 }
            }
            return false
        }
    }

    private mutating func sequence(until end: Character?) throws -> Rendered {
        depth += 1
        defer { depth -= 1 }
        // Nobody can read that on one line, and the stack is not endless
        guard depth < 40 else { throw Unsupported() }
        var line = Line()
        while true {
            guard let char = next else {
                guard end == nil else { throw Unsupported() }
                return line.rendered
            }
            if char == end {
                index += 1
                return line.rendered
            }
            try item(into: &line)
        }
    }

    private mutating func item(into line: inout Line) throws {
        guard let char = next else { return }
        if isSpace(char) {
            index += 1
            line.space()
            return
        }
        switch char {
        case "\\": try command(into: &line)
        case "^", "_":
            index += 1
            try script(char, into: &line)
        case "{":
            index += 1
            line.add(try sequence(until: "}"))
        case "}", "&", "#", "%", "$": throw Unsupported()
        case "'", "!":
            index += 1
            line.closeItem()
            line.addScript(String(char), isSmall: true)
        default:
            index += 1
            if char == "." || char == ",", next?.isNumber == true, line.continueNumber(with: char) { return }
            line.add(String(char), as: kind(of: String(char)))
        }
    }

    private func kind(of text: String) -> Kind {
        guard let last = text.last else { return .sign }
        return last.isLetter || last.isNumber || ")]}∞ℏ∂∇".contains(last) ? .operand : .sign
    }

    private mutating func script(_ marker: Character, into line: inout Line) throws {
        let content = try argument()
        guard !content.text.isEmpty else { return }
        let table = marker == "^" ? MathSupport.superscriptMap : MathSupport.subscriptMap
        let small = content.text.compactMap { table[$0] }
        line.closeItem()
        if small.count == content.text.count {
            line.addScript(String(small), isSmall: true)
        } else {
            line.addScript(content.text.count == 1 ? "\(marker)\(content.text)" : "\(marker)(\(content.text))", isSmall: false)
        }
    }

    private mutating func command(into line: inout Line) throws {
        let name = try command()
        if let symbol = MathSupport.symbols[name] {
            line.add(symbol, as: symbol.count > 1 ? .name : kind(of: symbol))
            return
        }
        switch name {
        case ",", ";", ":", ">", " ", "quad", "qquad": line.space()
        case "!": break
        case "{", "}", "%", "$", "&", "#", "_": line.add(name, as: kind(of: name))
        case "left", "right":
            skipSpaces()
            guard let delimiter = next else { throw Unsupported() }
            if delimiter == "\\" {
                let name = try command()
                guard name == "{" || name == "}" else { throw Unsupported() }
                line.add(name, as: kind(of: name))
            } else {
                index += 1
                if delimiter != "." { line.add(String(delimiter), as: kind(of: String(delimiter))) }
            }
        case "text":
            let text = try plainArgument()
            if text.hasPrefix(" ") { line.space() }
            let words = text.trimmingCharacters(in: .whitespaces)
            line.add(words, as: kind(of: words))
            if text.hasSuffix(" ") { line.space() }
        case "mathrm", "mathbf", "mathit":
            line.add(try argument())
        case "operatorname": line.add(try argument().text, as: .name)
        case "vec", "hat", "bar", "dot":
            let letter = try argument().text
            // The sign only stands over one character, and over two letters it would belong to the second one
            guard letter.count == 1, letter.first?.isLetter == true || letter.first?.isNumber == true,
                  let mark = MathSupport.accents[name] else { throw Unsupported() }
            line.add(letter + mark, as: .operand)
        case "frac", "dfrac", "tfrac": try fraction(into: &line)
        case "sqrt": try root(into: &line)
        default: throw Unsupported()
        }
    }

    private mutating func fraction(into line: inout Line) throws {
        let parts = [try argument(), try argument()].map { $0.isSingle ? $0.text : "(\($0.text))" }
        line.add(Rendered(text: parts.joined(separator: "/"), isSingle: false, first: .open, last: .open))
    }

    private mutating func root(into line: inout Line) throws {
        skipSpaces()
        var degree = ""
        if next == "[" {
            index += 1
            let small = try sequence(until: "]").text.map { MathSupport.superscriptMap[$0] }
            guard !small.contains(nil) else { throw Unsupported() }
            degree = String(small.compactMap { $0 })
        }
        let content = try argument().text
        let isShort = content.count <= 1
        let text = isShort ? "\(degree)√\(content)" : "\(degree)√(\(content))"
        line.add(Rendered(text: text, isSingle: true, first: isShort ? .open : .operand, last: isShort ? .open : .operand))
    }
}
