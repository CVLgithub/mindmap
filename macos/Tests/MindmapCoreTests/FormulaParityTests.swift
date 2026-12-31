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

/// `MathSupport` against the version from before (`Referenz/LegacyMathSupport.swift`).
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

    func testFormulasMatchReference() {
        var rng = SeededGenerator(seed: 41)
        var formulas = Self.formulas + MathSupport.physicsSnippets.map { $0.latex }
        for _ in 0..<12_000 {
            formulas.append((0..<Int.random(in: 1...12, using: &rng)).map { _ in rng.pick(Self.formulaTokens) }.joined())
        }
        for _ in 0..<1_500 {
            let parts = (0..<Int.random(in: 2...3, using: &rng)).map { _ in "{\(rng.pick(Self.formulas))}" }
            formulas.append(rng.pick(Self.formulaTokens) + parts.joined(separator: rng.pick(["", " ", "^", "_", "\\frac"])))
        }
        for latex in formulas {
            let new = MathSupport.renderMathUnicode(latex)
            let old = LegacyMathSupport.renderMathUnicode(latex)
            // Scalars, because `==` treats different spellings of the same character as equal
            if Array(new.unicodeScalars) != Array(old.unicodeScalars) {
                XCTFail("\(latex.debugDescription): neu \(new.debugDescription) alt \(old.debugDescription)")
            }
            XCTAssertEqual(MathSupport.validateLatex(latex), LegacyMathSupport.validateLatex(latex), latex.debugDescription)
        }
    }

    func testTextWithFormulasMatchesReference() {
        var rng = SeededGenerator(seed: 43)
        let marks = ["$", "$", "$", "$$", "$$", "\\$", "\n", "Text ", "ü", " "]
        for _ in 0..<4_000 {
            let text = (0..<Int.random(in: 1...9, using: &rng))
                .map { _ in rng.chance(65) ? rng.pick(marks) : rng.pick(Self.formulas) }.joined()
            XCTAssertEqual(MathSupport.parseMathSegments(text), LegacyMathSupport.parseMathSegments(text), text.debugDescription)
            XCTAssertEqual(MathSupport.displayText(for: text), LegacyMathSupport.displayText(for: text), text.debugDescription)
        }
    }
}
