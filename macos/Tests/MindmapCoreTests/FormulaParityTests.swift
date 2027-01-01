import Foundation
import XCTest
@testable import MindmapCore

/// Small deterministic generator, so that a failing case can be repeated.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
    mutating func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &self)] }
}

/// Reading and checking formulas against the version from before (`Referenz/LegacyMathSupport.swift`), and what they look like.
final class FormulaParityTests: XCTestCase {
    private static let formulas = [
        "x_\\text{max}", "e^\\frac{1}{2}", "\\sqrt\\pi", "x\\in\\alpha", "\\frac12", "\\frac{a+b}{c}", "\\frac{\\frac{1}{2}}{x}",
        "\\sqrt{\\frac{\\hbar}{2 m \\omega}}", "\\vec{F} = m \\vec{a}", "\\left(\\frac{a}{b}\\right)", "\\leftarrow x \\rightarrow",
        "E = \\hbar \\omega", "\\int_{0}^{\\infty} e^{-x^2} \\, dx = \\frac{\\sqrt{\\pi}}{2}", "\\sum_{i=1}^{n} x_i", "\\\\text{in}",
        "\\\\\\text{in} x", "\\\\sin x", "\\alpha\\beta\\gamma", "\\quad\\qquad a \\quadratic", "\\{x\\}", "{", "}", "\\frac{1}", "\\sqrt",
        "\\hat{ }", "\\bar{}", "\\dot x", "\\vec", "\\text{ä ö}_i", "x^{ab}", "x^{}", "x_{max}", "a  b", "\\operatorname{rot} \\vec{B}",
        "\\mathrm{d}x", "\\unbekannt{x}", "\\frac{a}{b", "x^\u{1F680}", "\\Delta x \\Delta p \\geq \\frac{\\hbar}{2}", "\\sqrt[3]{x}", "\\,\\;\\:\\!"
    ]
    private static let formulaTokens = [
        "\\text", "\\mathrm", "\\mathbf", "\\mathit", "\\operatorname", "\\vec", "\\hat", "\\bar", "\\dot", "\\frac", "\\sqrt",
        "\\left", "\\right", "\\quad", "\\qquad", "\\,", "\\;", "\\:", "\\!", "\\\\", "\\{", "\\}", "\\", "{", "}", "{", "}", "{", "}",
        "^", "_", "^", "_", "(", ")", "[", "]", "+", "-", "−", "=", " ", "  ", "a", "b", "x", "n", "i", "in", "max", "1", "2", "10", "ä",
        "e\u{301}", "\u{20D7}", "🚀", "\n", "\t", "\\alpha", "\\beta", "\\pi", "\\Pi", "\\in", "\\int", "\\infty", "\\notin", "\\le", "\\leq",
        "\\leftarrow", "\\leftrightarrow", "\\Rightarrow", "\\to", "\\sin", "\\ln", "\\lim", "\\log", "\\mu", "\\nu", "\\xi", "\\psi",
        "\\cdot", "\\partial", "\\nabla", "\\hbar", "\\sum", "\\foo", "\\subset", "\\subseteq", "\\ge", "\\geq", "\\eta", "\\beta", "\\theta"
    ]

    func testCheckingFormulasMatchesReference() {
        var rng = SeededGenerator(seed: 41)
        var formulas = Self.formulas + MathSupport.physicsSnippets.map { $0.latex }
        for _ in 0..<12_000 {
            formulas.append((0..<Int.random(in: 1...12, using: &rng)).map { _ in rng.pick(Self.formulaTokens) }.joined())
        }
        for latex in formulas {
            XCTAssertEqual(MathSupport.validateLatex(latex), LegacyMathSupport.validateLatex(latex), latex.debugDescription)
            // All of it or nothing: no rest of a command in the middle of a formula
            if let shown = MathSupport.renderMath(latex) { XCTAssertFalse(shown.contains("\\"), latex.debugDescription) }
        }
    }

    func testReadingTextWithFormulasMatchesReference() {
        var rng = SeededGenerator(seed: 43)
        let marks = ["$", "$", "$", "$$", "$$", "\\$", "\n", "Text ", "ü", " "]
        for _ in 0..<4_000 {
            let text = (0..<Int.random(in: 1...9, using: &rng))
                .map { _ in rng.chance(65) ? rng.pick(marks) : rng.pick(Self.formulas) }.joined()
            XCTAssertEqual(MathSupport.parseMathSegments(text), LegacyMathSupport.parseMathSegments(text), text.debugDescription)
        }
    }

    func testFormulasOnOneLine() {
        let expected: [String: String] = [
            // Brackets wherever it would mean something else without them
            "\\frac{a}{\\frac{b}{c}}": "a/(b/c)", "\\frac{\\frac{a}{b}}{c}": "(a/b)/c", "\\frac{x}{yz}": "x/(yz)", "\\frac{x}{y}z": "x/y z",
            "\\frac{1}{2m}": "1/(2m)", "\\frac12": "1/2", "\\frac{12}{1,5}": "12/1,5", "\\frac{\\pi^2}{x_1}": "π²/x₁", "a/\\frac{b}{c}": "a/(b/c)",
            "\\frac{a}{b}^2": "(a/b)²", "\\sin\\frac{x}{2}": "sin (x/2)", "\\frac{\\sin x}{2}": "(sin x)/2", "2\\frac{1}{3}": "2 1/3",
            "\\sqrt{x}y": "√x y", "\\sqrt{xy}": "√(xy)", "\\sqrt{x}^2": "(√x)²", "\\sqrt{x^2}": "√(x²)", "\\sqrt[3]{x}": "³√x",
            "e^{-x^2}": "e^(-x²)", "e^{-x2}": "e^(-x2)", "x^\\pi y": "x^π y", "x^{\\pi y}": "x^(π y)", "10^{-3}": "10⁻³", "x_i^2": "xᵢ²",
            "\\{1,2\\}": "{1,2}", "\\left\\{x|x>0\\right\\}": "{x|x>0}", "\\left. x \\right|_0": "x |₀",
            // Two commands next to each other
            "x\\in\\alpha": "x∈α", "\\alpha\\beta": "αβ", "a\\sin\\alpha": "a sin α", "\\sqrt\\pi": "√π", "\\nabla\\cdot\\vec{B}": "∇·B\u{20D7}",
            "E_{\\text{kin}} = \\frac{1}{2} m v^2": "Eₖᵢₙ = 1/2 m v²", "\\text{für } x": "für x", "\\sum_{i=1}^{n} x_i": "∑ᵢ₌₁ⁿ xᵢ",
            "\\dfrac{1}{2}": "1/2", "\\epsilon\\varepsilon": "ϵε"
        ]
        for (latex, shown) in expected {
            XCTAssertNil(MathSupport.validateLatex(latex), latex)
            XCTAssertEqual(MathSupport.renderMath(latex), shown, latex)
        }
        let deep = String(repeating: "{", count: 5_000) + String(repeating: "}", count: 5_000)
        let impossible: [String] = [
            "\\mathbb{R}", "\\overline{AB}", "\\ddot{x}", "\\binom{n}{k}", "\\vec{AB}", "\\vec{}", "\\begin{matrix}a & b\\end{matrix}", "a \\\\ b", "x^",
            "\\alphax", "\\text{a $b$}", deep
        ]
        for latex in impossible {
            XCTAssertNil(MathSupport.renderMath(latex), latex)
            XCTAssertEqual(MathSupport.displayText(for: "So: $\(latex)$."), "So: $\(latex)$.")
        }
        for snippet in MathSupport.physicsSnippets {
            let filled = snippet.latex.replacingOccurrences(of: "{}", with: "{x}")
            let needsBase = filled.hasPrefix("^") || filled.hasPrefix("_")
            XCTAssertNotNil(MathSupport.renderMath(needsBase ? "x\(filled)" : filled), snippet.id)
        }
    }

    /// Writes random formulas. Whatever looks the same has to be the same.
    func testDifferentFormulasNeverLookTheSame() {
        var rng = SeededGenerator(seed: 47)
        func formula(_ depth: Int) -> String {
            let letter = rng.pick(["a", "b", "x", "\\pi ", "\\vec{v}"])
            guard depth > 0 else { return letter }
            func inner() -> String { formula(depth - 1) }
            func inBrackets() -> String { "\\left(\(inner())\\right)" }
            switch Int.random(in: 0..<11, using: &rng) {
            case 0, 1: return "\\frac{\(inner())}{\(inner())}"
            case 2: return "\\sqrt{\(inner())}"
            case 3: return "\(letter)^{\(inner())}"
            case 4: return "\(letter)_{\(inner())}"
            case 5: return "\(inBrackets())^{\(inner())}"
            case 6: return "\(inner())+\(inner())"
            case 7: return "\(inner())-\(inBrackets())"
            case 8: return "\\sin \(inBrackets())"
            case 9: return "\(inner())\(inner())"
            default: return "\(rng.pick(["2", "12", "0,5"]))\(letter)"
            }
        }
        var latexByText: [String: String] = [:]
        for _ in 0..<20_000 {
            let latex = formula(3)
            guard let shown = MathSupport.renderMath(latex) else { return XCTFail(latex) }
            // Spaces are only there to look at
            let same = latexByText.updateValue(latex, forKey: shown) ?? latex
            XCTAssertEqual(same, latex, shown)
        }
        XCTAssertGreaterThan(latexByText.count, 5_000)
    }
}
