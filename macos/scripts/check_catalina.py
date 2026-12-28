#!/usr/bin/env python3
"""Finds Swift code that macOS 10.15 Catalina cannot run or never reaches.

Catalina is the target system, so newer APIs, SwiftUI, Swift Concurrency, SF Symbols,
and `NSBezierPath.cgPath` (macOS 14+) are rejected before compilation.
"""
import pathlib
import re
import sys

NEWER = r"macOS\s+(?:1[1-9]|[2-9]\d|10\.1[6-9])"

RULES = [
    (r"#(?:un)?available\s*\([^)]*" + NEWER, "Prüfung auf macOS 11 oder neuer"),
    (r"@available\s*\([^)]*" + NEWER, "Code für macOS 11 oder neuer"),
    (r"\bimport\s+SwiftUI\b", "SwiftUI ist auf macOS 10.15 nicht erlaubt"),
    (r"\bawait\b|\basync\s+(?:throws|let)\b|\)\s*async\b|\basync\s*->", "Swift Concurrency (libswift_Concurrency)"),
    (r"\bTask\s*(?:\.\s*detached\s*)?(?:\([^)]*\)\s*)?\{|\bactor\s+[A-Z]\w*\s*[:{]|@MainActor\b", "Swift Concurrency (libswift_Concurrency)"),
    (r"\bsystemSymbolName\b|\bSymbolConfiguration\b", "SF Symbols (erst ab macOS 11)"),
    (r"\bimport\s+UniformTypeIdentifiers\b", "UniformTypeIdentifiers (erst ab macOS 11)"),
    (r"\.cgPath\b", "NSBezierPath.cgPath ist erst ab macOS 14 verfügbar – nutze toCGPath() oder CGMutablePath"),
    (r"\bNSGlassEffectView\b", "NSGlassEffectView ist erst ab macOS 26 verfügbar"),
]


def without_comments(text):
    """Replaces comments and string contents by spaces; line numbers stay the same."""
    pattern = r'//[^\n]*|/\*.*?\*/|"""(?:\\.|.)*?"""|"(?:\\.|[^"\\\n])*"'
    return re.sub(pattern, lambda m: re.sub(r"[^\n]", " ", m.group()), text, flags=re.S)


def findings(text):
    code = without_comments(text)
    for pattern, reason in RULES:
        for match in re.finditer(pattern, code):
            yield code.count("\n", 0, match.start()) + 1, reason


SAMPLES = [
    ("if #available(macOS 11.0, *) { }", True),
    ("@available(macOS 12, *) func a() {}", True),
    ("import SwiftUI", True),
    ("func load() async throws -> Int { 1 }", True),
    ("let x = await load()", True),
    ("Task { load() }", True),
    ("actor Store { }", True),
    ("@MainActor final class A {}", True),
    ("NSImage(systemSymbolName: name, accessibilityDescription: nil)", True),
    ("let p = bezier.cgPath", True),
    ("import UniformTypeIdentifiers", True),
    ("if #available(macOS 10.15, *) { }", False),
    ("DispatchQueue.main.async { }", False),
    ("let p = bezier.toCGPath()", False),
    ("// NSBezierPath.cgPath needs macOS 14", False),
    ("let task = NodeTask(checked: true)", False),
]


def main():
    for sample, expected in SAMPLES:
        if any(findings(sample)) != expected:
            sys.exit(f"Die Prüfung selbst ist falsch: {sample}")

    root = pathlib.Path(__file__).resolve().parent.parent
    count = 0
    for folder in ("Sources", "Tests", "scripts"):
        folder_path = root / folder
        if not folder_path.exists():
            continue
        for path in sorted(folder_path.rglob("*.swift")):
            for line, reason in findings(path.read_text(encoding="utf-8")):
                name = path.relative_to(root)
                print(f"::error file={name},line={line}::{reason}; Ziel ist macOS 10.15")
                count += 1
    if count:
        sys.exit(f"{count} Stellen laufen nicht unter macOS 10.15.")
    print("Catalina-Prüfung bestanden: Kein Code für neuere Systeme gefunden.")


if __name__ == "__main__":
    main()
