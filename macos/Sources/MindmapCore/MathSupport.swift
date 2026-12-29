import Foundation

/// Parsed segment of a node's text containing plain text, inline math (`$...$`), or display math (`$$...$$`).
public enum MathSegment: Equatable {
    case text(String)
    case inlineMath(String)
    case displayMath(String)

    public var content: String {
        switch self {
        case .text(let s), .inlineMath(let s), .displayMath(let s):
            return s
        }
    }

    public var raw: String {
        switch self {
        case .text(let s): return s
        case .inlineMath(let s): return "$\(s)$"
        case .displayMath(let s): return "$$\(s)$$"
        }
    }

    public var isMath: Bool {
        switch self {
        case .text: return false
        case .inlineMath, .displayMath: return true
        }
    }
}

public enum FormulaSnippetGroup: String, Equatable {
    case structure
    case calculus
    case greek
}

public struct PhysicsFormulaSnippet: Equatable {
    public let id: String
    public let label: String
    public let preview: String
    public let latex: String
    public let cursorBackOffset: Int
    public let group: FormulaSnippetGroup

    public init(
        id: String,
        label: String,
        preview: String,
        latex: String,
        cursorBackOffset: Int = 0,
        group: FormulaSnippetGroup
    ) {
        self.id = id
        self.label = label
        self.preview = preview
        self.latex = latex
        self.cursorBackOffset = cursorBackOffset
        self.group = group
    }
}

/// LaTeX math parsing, validation, typographic Unicode rendering for CoreGraphics, and physics snippet catalog.
public enum MathSupport {

    public static let physicsSnippets: [PhysicsFormulaSnippet] = [
        PhysicsFormulaSnippet(id: "frac", label: "Bruch", preview: "a/b", latex: "\\frac{}{}", cursorBackOffset: 3, group: .structure),
        PhysicsFormulaSnippet(id: "sqrt", label: "Wurzel", preview: "√x", latex: "\\sqrt{}", cursorBackOffset: 1, group: .structure),
        PhysicsFormulaSnippet(id: "sup", label: "Hoch", preview: "x²", latex: "^{}", cursorBackOffset: 1, group: .structure),
        PhysicsFormulaSnippet(id: "sub", label: "Tief", preview: "xᵢ", latex: "_{}", cursorBackOffset: 1, group: .structure),
        PhysicsFormulaSnippet(id: "vec", label: "Vektorpfeil", preview: "v⃗", latex: "\\vec{}", cursorBackOffset: 1, group: .structure),
        PhysicsFormulaSnippet(id: "int", label: "Integral", preview: "∫", latex: "\\int_{}^{} \\, dx", cursorBackOffset: 10, group: .calculus),
        PhysicsFormulaSnippet(id: "sum", label: "Summe", preview: "∑", latex: "\\sum_{i=1}^{n}", cursorBackOffset: 0, group: .calculus),
        PhysicsFormulaSnippet(id: "partial", label: "Partielle Ableitung", preview: "∂/∂x", latex: "\\frac{\\partial}{\\partial x}", cursorBackOffset: 1, group: .calculus),
        PhysicsFormulaSnippet(id: "alpha", label: "Alpha", preview: "α", latex: "\\alpha", group: .greek),
        PhysicsFormulaSnippet(id: "beta", label: "Beta", preview: "β", latex: "\\beta", group: .greek),
        PhysicsFormulaSnippet(id: "gamma", label: "Gamma", preview: "γ", latex: "\\gamma", group: .greek),
        PhysicsFormulaSnippet(id: "delta", label: "Delta", preview: "Δ", latex: "\\Delta", group: .greek),
        PhysicsFormulaSnippet(id: "theta", label: "Theta", preview: "θ", latex: "\\theta", group: .greek),
        PhysicsFormulaSnippet(id: "lambda", label: "Lambda", preview: "λ", latex: "\\lambda", group: .greek),
        PhysicsFormulaSnippet(id: "mu", label: "My", preview: "μ", latex: "\\mu", group: .greek),
        PhysicsFormulaSnippet(id: "pi", label: "Pi", preview: "π", latex: "\\pi", group: .greek),
        PhysicsFormulaSnippet(id: "rho", label: "Rho", preview: "ρ", latex: "\\rho", group: .greek),
        PhysicsFormulaSnippet(id: "sigma", label: "Sigma", preview: "σ", latex: "\\sigma", group: .greek),
        PhysicsFormulaSnippet(id: "varphi", label: "Phi", preview: "φ", latex: "\\varphi", group: .greek),
        PhysicsFormulaSnippet(id: "omega", label: "Omega", preview: "ω", latex: "\\omega", group: .greek),
        PhysicsFormulaSnippet(id: "Omega", label: "Großes Omega", preview: "Ω", latex: "\\Omega", group: .greek),
        PhysicsFormulaSnippet(id: "pm", label: "Plus-Minus", preview: "±", latex: "\\pm", group: .calculus),
        PhysicsFormulaSnippet(id: "cdot", label: "Malpunkt", preview: "·", latex: "\\cdot", group: .calculus),
        PhysicsFormulaSnippet(id: "to", label: "Pfeil", preview: "→", latex: "\\to", group: .calculus),
        PhysicsFormulaSnippet(id: "infty", label: "Unendlich", preview: "∞", latex: "\\infty", group: .calculus)
    ]

    public static func hasMath(_ text: String) -> Bool {
        parseMathSegments(text).contains { $0.isMath }
    }

    /// Parses `$$...$$` (multiline) and `$...$` (single-line, non-empty, not escaped `\$`).
    /// Unclosed `$` or `$$` safely remain plain text.
    public static func parseMathSegments(_ text: String) -> [MathSegment] {
        guard text.contains("$") else {
            return text.isEmpty ? [] : [.text(text)]
        }

        let chars = Array(text)
        let n = chars.count
        var segments: [MathSegment] = []
        var textBuffer = ""
        var i = 0

        func flushText() {
            if !textBuffer.isEmpty {
                segments.append(.text(textBuffer))
                textBuffer = ""
            }
        }

        while i < n {
            // Escaped dollar sign `\$` -> literal `$`
            if chars[i] == "\\" && i + 1 < n && chars[i + 1] == "$" {
                textBuffer.append("$")
                i += 2
                continue
            }

            // Display math `$$...$$`
            if chars[i] == "$" && i + 1 < n && chars[i + 1] == "$" {
                var j = i + 2
                var foundClose = -1
                while j + 1 < n {
                    if chars[j] == "\\" && chars[j + 1] == "$" {
                        j += 2
                        continue
                    }
                    if chars[j] == "$" && chars[j + 1] == "$" {
                        foundClose = j
                        break
                    }
                    j += 1
                }
                if foundClose > i + 2 {
                    let body = String(chars[(i + 2)..<foundClose]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty {
                        flushText()
                        segments.append(.displayMath(body))
                        i = foundClose + 2
                        continue
                    }
                }
                textBuffer.append("$$")
                i += 2
                continue
            }

            // Inline math `$...$` (single line, non-empty)
            if chars[i] == "$" {
                var j = i + 1
                var foundClose = -1
                while j < n {
                    if chars[j].isNewline {
                        break
                    }
                    if chars[j] == "\\" && j + 1 < n && chars[j + 1] == "$" {
                        j += 2
                        continue
                    }
                    if chars[j] == "$" {
                        foundClose = j
                        break
                    }
                    j += 1
                }
                if foundClose > i + 1 {
                    let body = String(chars[(i + 1)..<foundClose])
                    if !body.trimmingCharacters(in: .whitespaces).isEmpty {
                        flushText()
                        segments.append(.inlineMath(body))
                        i = foundClose + 1
                        continue
                    }
                }
                textBuffer.append("$")
                i += 1
                continue
            }

            textBuffer.append(chars[i])
            i += 1
        }

        flushText()
        return segments
    }

    /// `true` if text appended to `prefix` lands inside a still open `$...$` or `$$...$$` formula.
    public static func endsInsideMath(_ prefix: String) -> Bool {
        let chars = Array(prefix)
        var open: Int = 0 // number of `$` that opened the current formula (0 = plain text)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\" && i + 1 < chars.count && chars[i + 1] == "$" {
                i += 2
                continue
            }
            if chars[i] == "$" {
                let isDouble = i + 1 < chars.count && chars[i + 1] == "$"
                if open == 0 {
                    open = isDouble ? 2 : 1
                    i += open
                    continue
                }
                if open == 1 || isDouble {
                    i += open
                    open = 0
                    continue
                }
            } else if chars[i].isNewline && open == 1 {
                open = 0 // inline formulas never span lines
            }
            i += 1
        }
        return open != 0
    }

    /// Validates basic LaTeX syntax (balanced braces & required command arguments).
    /// Returns a concise German error message if invalid, or `nil` if valid.
    public static func validateLatex(_ latex: String) -> String? {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Leere Formel"
        }

        let chars = Array(trimmed)
        let n = chars.count
        var braceDepth = 0
        var i = 0

        while i < n {
            let c = chars[i]
            if c == "\\" {
                // Skip escaped brace `\{` or `\}`
                if i + 1 < n && (chars[i + 1] == "{" || chars[i + 1] == "}" || chars[i + 1] == "\\") {
                    i += 2
                    continue
                }
                // Check `\frac` has two brace arguments and `\sqrt` has one argument
                let rest = String(chars[i..<n])
                if rest.hasPrefix("\\frac") {
                    let afterIdx = i + 5
                    if afterIdx < n && !chars[afterIdx].isLetter {
                        if !hasBraceArguments(chars, startingAt: afterIdx, count: 2) {
                            return "Unvollständiger Bruch (\\frac{a}{b})"
                        }
                    }
                } else if rest.hasPrefix("\\sqrt") {
                    let afterIdx = i + 5
                    if afterIdx < n && !chars[afterIdx].isLetter {
                        var cursor = afterIdx
                        while cursor < n && chars[cursor] == " " { cursor += 1 }
                        if cursor < n && chars[cursor] == "[" {
                            while cursor < n && chars[cursor] != "]" { cursor += 1 }
                            if cursor < n { cursor += 1 }
                        }
                        if !hasBraceArguments(chars, startingAt: cursor, count: 1) {
                            return "Unvollständige Wurzel (\\sqrt{x})"
                        }
                    }
                }
                i += 1
                continue
            }

            if c == "{" {
                braceDepth += 1
            } else if c == "}" {
                braceDepth -= 1
                if braceDepth < 0 {
                    return "Überzählige schließende Klammer „}“"
                }
            }
            i += 1
        }

        if braceDepth > 0 {
            return "Fehlende schließende Klammer „}“"
        }
        return nil
    }

    private static func hasBraceArguments(_ chars: [Character], startingAt start: Int, count: Int) -> Bool {
        var idx = start
        let n = chars.count
        for _ in 0..<count {
            while idx < n && chars[idx] == " " { idx += 1 }
            guard idx < n else { return false }
            if chars[idx] == "{" {
                var depth = 0
                while idx < n {
                    if chars[idx] == "\\" && idx + 1 < n {
                        idx += 2
                        continue
                    }
                    if chars[idx] == "{" { depth += 1 }
                    else if chars[idx] == "}" {
                        depth -= 1
                        if depth == 0 {
                            idx += 1
                            break
                        }
                    }
                    idx += 1
                }
                if depth != 0 { return false }
            } else {
                // Single-token argument like `\frac12`
                idx += 1
            }
        }
        return true
    }

    /// Converts LaTeX math into clean, readable typographic Unicode for CoreGraphics canvas rendering.
    public static func renderMathUnicode(_ latex: String) -> String {
        var s = latex.trimmingCharacters(in: .whitespacesAndNewlines)

        // Spacing commands
        for sp in ["\\,", "\\;", "\\:", "\\!", "\\quad", "\\qquad"] {
            s = s.replacingOccurrences(of: sp, with: " ")
        }
        // Whole tokens only: `\leftarrow` and `\rightarrow` must stay intact for the symbol table.
        s = replaceCommandToken(s, command: "\\left", replacement: "")
        s = replaceCommandToken(s, command: "\\right", replacement: "")

        // Unwrap `\text{...}`, `\mathrm{...}`, `\mathbf{...}`
        for cmd in ["\\text", "\\mathrm", "\\mathbf", "\\mathit", "\\operatorname"] {
            s = replaceSingleArgCommand(s, command: cmd) { inner in inner }
        }

        // Vector arrows `\vec{v}` -> `v⃗`
        s = replaceSingleArgCommand(s, command: "\\vec") { inner in
            let trimmed = inner.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? "⃗" : "\(trimmed)\u{20D7}"
        }
        s = replaceSingleArgCommand(s, command: "\\hat") { inner in
            let trimmed = inner.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? "̂" : "\(trimmed)\u{0302}"
        }
        s = replaceSingleArgCommand(s, command: "\\bar") { inner in
            let trimmed = inner.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? "̄" : "\(trimmed)\u{0304}"
        }
        s = replaceSingleArgCommand(s, command: "\\dot") { inner in
            let trimmed = inner.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? "̇" : "\(trimmed)\u{0307}"
        }

        // Fractions `\frac{a}{b}` -> `a/b` (compact) or `(a)/(b)` (compound)
        s = replaceTwoArgCommand(s, command: "\\frac") { num, den in
            let nStr = renderMathUnicode(num)
            let dStr = renderMathUnicode(den)
            let nWrap = needsParens(nStr) ? "(\(nStr))" : nStr
            let dWrap = needsParens(dStr) ? "(\(dStr))" : dStr
            return "\(nWrap)/\(dWrap)"
        }

        // Square roots `\sqrt{x}` -> `√(x)` or `√x`
        s = replaceSingleArgCommand(s, command: "\\sqrt") { inner in
            let rendered = renderMathUnicode(inner)
            return rendered.count <= 1 ? "√\(rendered)" : "√(\(rendered))"
        }

        // Replace named LaTeX symbols (longest commands first to avoid prefix collisions)
        for (cmd, glyph) in latexSymbols {
            s = replaceCommandToken(s, command: cmd, replacement: glyph)
        }

        // Superscripts `^{...}` and `^x`
        s = replaceScripts(s, marker: "^", table: superscriptMap)
        // Subscripts `_{...}` and `_x`
        s = replaceScripts(s, marker: "_", table: subscriptMap)

        // Clean leftover braces & collapse multiple spaces
        s = s.replacingOccurrences(of: "\\{", with: "{")
        s = s.replacingOccurrences(of: "\\}", with: "}")
        s = s.replacingOccurrences(of: "{", with: "")
        s = s.replacingOccurrences(of: "}", with: "")
        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Formats an entire node text string by replacing math segments with typographic Unicode
    /// (invalid math keeps its raw `$...$` source).
    public static func displayText(for nodeText: String) -> String {
        let segments = parseMathSegments(nodeText)
        guard segments.contains(where: { $0.isMath }) else { return nodeText }
        var out = ""
        for seg in segments {
            switch seg {
            case .text(let t):
                out += t
            case .inlineMath(let latex):
                if validateLatex(latex) != nil {
                    out += seg.raw
                } else {
                    out += renderMathUnicode(latex)
                }
            case .displayMath(let latex):
                if validateLatex(latex) != nil {
                    out += seg.raw
                } else {
                    out += renderMathUnicode(latex)
                }
            }
        }
        return out
    }

    // MARK: - Helpers

    private static func needsParens(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        return trimmed.contains(" ") || trimmed.contains("+") || trimmed.contains("-") || trimmed.contains("−")
    }

    private static func replaceCommandToken(_ input: String, command: String, replacement: String) -> String {
        guard input.contains(command) else { return input }
        let chars = Array(input)
        let cmdChars = Array(command)
        let n = chars.count
        let m = cmdChars.count
        var out = ""
        var i = 0
        while i < n {
            if i + m <= n && Array(chars[i..<(i + m)]) == cmdChars {
                let nextIdx = i + m
                if nextIdx >= n || !chars[nextIdx].isLetter {
                    out += replacement
                    i = nextIdx
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static func extractBraceGroup(_ chars: [Character], from index: Int) -> (content: String, nextIndex: Int)? {
        let n = chars.count
        var i = index
        while i < n && chars[i] == " " { i += 1 }
        guard i < n else { return nil }
        if chars[i] != "{" {
            return (String(chars[i]), i + 1)
        }
        var depth = 0
        let contentStart = i + 1
        while i < n {
            if chars[i] == "\\" && i + 1 < n {
                i += 2
                continue
            }
            if chars[i] == "{" { depth += 1 }
            else if chars[i] == "}" {
                depth -= 1
                if depth == 0 {
                    let content = String(chars[contentStart..<i])
                    return (content, i + 1)
                }
            }
            i += 1
        }
        return nil
    }

    private static func replaceSingleArgCommand(_ input: String, command: String, transform: (String) -> String) -> String {
        guard input.contains(command) else { return input }
        var current = input
        var iterations = 0
        while iterations < 20 {
            iterations += 1
            let chars = Array(current)
            let cmdChars = Array(command)
            let n = chars.count
            let m = cmdChars.count
            var replaced = false
            var out = ""
            var i = 0
            while i < n {
                if i + m <= n && Array(chars[i..<(i + m)]) == cmdChars {
                    let after = i + m
                    if after >= n || !chars[after].isLetter {
                        if let arg = extractBraceGroup(chars, from: after) {
                            out += transform(arg.content)
                            i = arg.nextIndex
                            replaced = true
                            continue
                        }
                    }
                }
                out.append(chars[i])
                i += 1
            }
            current = out
            if !replaced { break }
        }
        return current
    }

    private static func replaceTwoArgCommand(_ input: String, command: String, transform: (String, String) -> String) -> String {
        guard input.contains(command) else { return input }
        var current = input
        var iterations = 0
        while iterations < 20 {
            iterations += 1
            let chars = Array(current)
            let cmdChars = Array(command)
            let n = chars.count
            let m = cmdChars.count
            var replaced = false
            var out = ""
            var i = 0
            while i < n {
                if i + m <= n && Array(chars[i..<(i + m)]) == cmdChars {
                    let after = i + m
                    if after >= n || !chars[after].isLetter {
                        if let first = extractBraceGroup(chars, from: after),
                           let second = extractBraceGroup(chars, from: first.nextIndex) {
                            out += transform(first.content, second.content)
                            i = second.nextIndex
                            replaced = true
                            continue
                        }
                    }
                }
                out.append(chars[i])
                i += 1
            }
            current = out
            if !replaced { break }
        }
        return current
    }

    private static func replaceScripts(_ input: String, marker: Character, table: [Character: Character]) -> String {
        guard input.contains(marker) else { return input }
        let chars = Array(input)
        let n = chars.count
        var out = ""
        var i = 0
        while i < n {
            if chars[i] == marker && i + 1 < n {
                if let group = extractBraceGroup(chars, from: i + 1) {
                    let innerChars = Array(group.content)
                    if !innerChars.isEmpty && innerChars.allSatisfy({ table[$0] != nil }) {
                        for c in innerChars {
                            if let mapped = table[c] { out.append(mapped) }
                        }
                    } else if group.content.count == 1 {
                        out.append(marker)
                        out += group.content
                    } else {
                        out.append(marker)
                        out += "(\(group.content))"
                    }
                    i = group.nextIndex
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static let latexSymbols: [(String, String)] = [
        ("\\leftrightarrow", "↔"),
        ("\\Leftrightarrow", "⇔"),
        ("\\rightarrow", "→"),
        ("\\Rightarrow", "⇒"),
        ("\\leftarrow", "←"),
        ("\\Leftarrow", "⇐"),
        ("\\varepsilon", "ε"),
        ("\\vartheta", "ϑ"),
        ("\\partial", "∂"),
        ("\\epsilon", "ε"),
        ("\\upsilon", "υ"),
        ("\\approx", "≈"),
        ("\\varphi", "φ"),
        ("\\lambda", "λ"),
        ("\\Lambda", "Λ"),
        ("\\propto", "∝"),
        ("\\forall", "∀"),
        ("\\exists", "∃"),
        ("\\subset", "⊂"),
        ("\\subseteq", "⊆"),
        ("\\nabla", "∇"),
        ("\\infty", "∞"),
        ("\\times", "×"),
        ("\\alpha", "α"),
        ("\\gamma", "γ"),
        ("\\Gamma", "Γ"),
        ("\\delta", "δ"),
        ("\\Delta", "Δ"),
        ("\\theta", "θ"),
        ("\\Theta", "Θ"),
        ("\\kappa", "κ"),
        ("\\sigma", "σ"),
        ("\\Sigma", "Σ"),
        ("\\omega", "ω"),
        ("\\Omega", "Ω"),
        ("\\equiv", "≡"),
        ("\\notin", "∉"),
        ("\\cdot", "·"),
        ("\\beta", "β"),
        ("\\zeta", "ζ"),
        ("\\iota", "ι"),
        ("\\prod", "∏"),
        ("\\hbar", "ℏ"),
        ("\\circ", "∘"),
        ("\\perp", "⊥"),
        ("\\int", "∫"),
        ("\\sum", "∑"),
        ("\\eta", "η"),
        ("\\rho", "ρ"),
        ("\\tau", "τ"),
        ("\\phi", "φ"),
        ("\\Phi", "Φ"),
        ("\\chi", "χ"),
        ("\\psi", "ψ"),
        ("\\Psi", "Ψ"),
        ("\\neq", "≠"),
        ("\\leq", "≤"),
        ("\\geq", "≥"),
        ("\\sin", "sin"),
        ("\\cos", "cos"),
        ("\\tan", "tan"),
        ("\\exp", "exp"),
        ("\\lim", "lim"),
        ("\\log", "log"),
        ("\\ln", "ln"),
        ("\\pm", "±"),
        ("\\mp", "∓"),
        ("\\mu", "μ"),
        ("\\nu", "ν"),
        ("\\xi", "ξ"),
        ("\\Xi", "Ξ"),
        ("\\pi", "π"),
        ("\\Pi", "Π"),
        ("\\to", "→"),
        ("\\le", "≤"),
        ("\\ge", "≥"),
        ("\\in", "∈")
    ]

    private static let superscriptMap: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "n": "ⁿ", "i": "ⁱ"
    ]

    private static let subscriptMap: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎",
        "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ",
        "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ",
        "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ",
        "v": "ᵥ", "x": "ₓ"
    ]
}
