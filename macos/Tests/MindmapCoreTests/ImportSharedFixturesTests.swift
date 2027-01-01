import Foundation
import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import MindmapCore

final class ImportSharedFixturesTests: XCTestCase {

    private func treeValue(in doc: MindmapDocument, nodeId: String? = nil) -> Any {
        let id = nodeId ?? doc.rootId
        guard let node = doc.nodes[id] else { return "" }
        let box: String
        if let task = node.task {
            box = task.checked ? "[x] " : "[ ] "
        } else {
            box = ""
        }
        let notePart = (node.note?.isEmpty == false) ? " | \(node.note!)" : ""
        let label = "\(box)\(node.text)\(notePart)"
        if node.childIds.isEmpty {
            return label
        }
        return [label: node.childIds.map { treeValue(in: doc, nodeId: $0) }]
    }

    private func jsonEqual(_ lhs: Any, _ rhs: Any) -> Bool {
        if let a = lhs as? String, let b = rhs as? String { return a == b }
        if let a = lhs as? [Any], let b = rhs as? [Any] {
            guard a.count == b.count else { return false }
            return zip(a, b).allSatisfy { jsonEqual($0, $1) }
        }
        if let a = lhs as? [String: Any], let b = rhs as? [String: Any] {
            guard a.count == b.count else { return false }
            for (k, v) in a {
                guard let bv = b[k], jsonEqual(v, bv) else { return false }
            }
            return true
        }
        return false
    }

    /// The web app and the server run the same cases.
    private func sharedFixture(_ name: String) throws -> Any {
        // Resolve relative to this test file (resolving symlinks for Linux container test runner).
        let testFile = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        let repoRoot = testFile
            .deletingLastPathComponent() // MindmapCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
        let url = repoRoot.appendingPathComponent("packages/core/test-fixtures/\(name).json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }

    func testSharedImportFixturesMatchWeb() throws {
        for (kind, count) in [("markdown", 20), ("freeplane", 23)] {
            let rootObj = try XCTUnwrap(try sharedFixture("\(kind)-import-cases") as? [String: Any])
            let cases = try XCTUnwrap(rootObj["cases"] as? [[String: Any]])
            XCTAssertGreaterThanOrEqual(cases.count, count)

            for entry in cases {
                let name = try XCTUnwrap(entry["name"] as? String)
                let title = entry["title"] as? String
                let expectedTitle = try XCTUnwrap(entry["expectedTitle"] as? String)
                let expectedTree = try XCTUnwrap(entry["expectedTree"])
                let expectedLinks = try XCTUnwrap(entry["expectedLinks"] as? [[String]])

                let doc: MindmapDocument
                if let xml = entry["xml"] as? String {
                    doc = try ImportExport.importFromFreeplaneXml(xml, title: title)
                } else {
                    doc = ImportExport.parseMarkdownToMindmap(try XCTUnwrap(entry["markdown"] as? String), title: title)
                }
                XCTAssertEqual(doc.title, expectedTitle, "Title mismatch for fixture \(name)")

                let actualTree = treeValue(in: doc)
                XCTAssertTrue(
                    jsonEqual(actualTree, expectedTree),
                    "Tree mismatch for fixture \(name):\nActual: \(actualTree)\nExpected: \(expectedTree)"
                )

                let actualLinks = doc.crossLinks.map { link in
                    [doc.nodes[link.fromId]?.text ?? "", doc.nodes[link.toId]?.text ?? "", link.label]
                }
                XCTAssertEqual(actualLinks, expectedLinks, "Links mismatch for fixture \(name)")

                if let colors = entry["expectedColors"] as? [String] {
                    let actual = try XCTUnwrap(doc.nodes[doc.rootId]).childIds.map { doc.nodes[$0]?.color?.rawValue }
                    XCTAssertEqual(actual, colors, "Colors mismatch for fixture \(name)")
                }
            }
        }
    }

    func testSharedTextLineFixturesMatchWeb() throws {
        let cases = try XCTUnwrap(try sharedFixture("text-lines-cases") as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 10)
        for entry in cases {
            let text = try XCTUnwrap(entry["text"] as? String)
            let lines = TextLines.parseTextLines(text).map { line -> String in
                let box = line.task.map { $0.checked ? "[x] " : "[ ] " } ?? ""
                return String(repeating: ">", count: line.depth) + box + line.text
            }
            let expected = try XCTUnwrap(entry["lines"] as? [String])
            XCTAssertEqual(lines.map { Array($0.unicodeScalars) }, expected.map { Array($0.unicodeScalars) }, "\(entry["name"] ?? "")")
        }
    }

    func testMarkdownRoundtripPreservesAllTextsAndNotes() {
        var doc = MindmapOperations.createMindmap(id: "round", title: "Rundlauf #1")
        doc = MindmapOperations.setNodeNote(in: doc, nodeId: doc.rootId, note: "Notiz zur Mitte\n\n- mit Strich")
        let samples = [
            "Weg", "Kraft\n– Reibung", "Kraft\n1) Feder", "Liste\n• Punkt",
            "Code\n```\nx = 1\n```", "# Raute", "Titel\n## Raute", "2024. Jahr", "A → B",
            "[ ] offen", "[x]", "\\[ ] mit Strich", "\\[a] b", "zwei  Räume", "Seite\u{2028}Zeile"
        ]
        var ids: [String] = []
        for (i, text) in samples.enumerated() {
            let added = MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: text)!
            doc = added.document
            ids.append(added.newNodeId)
            if i % 2 == 0 {
                doc = MindmapOperations.setNodeNote(in: doc, nodeId: added.newNodeId, note: "Notiz \(i)\n# Raute")
            }
            if i % 3 == 0 {
                doc = MindmapOperations.toggleNodeTask(in: doc, nodeId: added.newNodeId)
                if i % 2 == 0 { doc = MindmapOperations.toggleTaskChecked(in: doc, nodeId: added.newNodeId) }
            }
        }
        doc = MindmapOperations.addCrossLink(in: doc, fromId: ids[0], toId: ids[5], label: "A → C (Grund)")!.document
        doc = MindmapOperations.addCrossLink(in: doc, fromId: ids[13], toId: ids[9], label: "")!.document
        doc = MindmapOperations.setNodeNote(in: doc, nodeId: ids[10], note: "eins\u{2028}zwei\u{0B}drei\n vier")
        let md = MindmapOperations.generateMarkdown(doc)
        let back = ImportExport.parseMarkdownToMindmap(md)
        XCTAssertTrue(jsonEqual(treeValue(in: back), treeValue(in: doc)))
        XCTAssertEqual(back.crossLinks.count, 2)
        XCTAssertEqual(back.crossLinks.first?.label, "A → C (Grund)")
    }

    func testLinkMeansTheFirstNodeWithTheTextFromAbove() throws {
        let doc = ImportExport.parseMarkdownToMindmap("# T\n- A\n  - A\n- B\n## Querverbindungen\n- A → B")
        let link = try XCTUnwrap(doc.crossLinks.first)
        XCTAssertEqual(doc.nodes[link.fromId]?.parentId, doc.rootId)
    }

    func testSharedTextDecodingFixturesMatchWeb() throws {
        let cases = try XCTUnwrap(try sharedFixture("text-decoding-cases") as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 10)
        for entry in cases {
            let name = try XCTUnwrap(entry["name"] as? String)
            let hex = Array(try XCTUnwrap(entry["hex"] as? String))
            let bytes = stride(from: 0, to: hex.count, by: 2).map { UInt8(String(hex[$0..<$0 + 2]), radix: 16)! }
            XCTAssertEqual(ImportExport.decodeTextData(Data(bytes)), entry["text"] as? String, name)
        }
    }

    func testDamagedFreeplaneFilesAreRefusedLikeOnTheWeb() throws {
        let fixture = try XCTUnwrap(try sharedFixture("freeplane-import-cases") as? [String: Any])
        let damaged = try XCTUnwrap(fixture["damaged"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(damaged.count, 9)
        for entry in damaged {
            let name = entry["name"] as? String ?? ""
            let expected = (entry["line"] as? Int).map { ImportExport.ImportError.invalidXml(line: $0) } ?? .missingRootNode
            XCTAssertThrowsError(try ImportExport.importFromFreeplaneXml(try XCTUnwrap(entry["xml"] as? String)), name) { error in
                XCTAssertEqual(error as? ImportExport.ImportError, expected, name)
            }
        }
    }

    func testFreeplaneImportErrorIsGermanWithLineNumber() {
        let brokenXml = "<map>\n  <node ID=\"1\" TEXT=\"Ok\">\n  <node TEXT=\"unclosed\">\n</map>"
        XCTAssertThrowsError(try ImportExport.importFromFreeplaneXml(brokenXml)) { error in
            let msg = error.localizedDescription
            XCTAssertTrue(msg.hasPrefix("Die Datei ist beschädigt oder keine Freeplane-Karte"), "Got: \(msg)")
            XCTAssertTrue(msg.contains("Zeile"), "Expected line number in: \(msg)")
        }
    }

    func testBackupZipFileNameIncludesISODate() {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 29
        let date = Calendar(identifier: .gregorian).date(from: comps)!
        XCTAssertEqual(ImportExport.backupZipFileName(date: date), "Mindmap-Sicherung 2026-12-29.zip")
    }

    func testSharedCrossLinkLabelFixturesMatchWeb() throws {
        let cases = try XCTUnwrap(try sharedFixture("cross-link-label-cases") as? [[String: String]])
        XCTAssertGreaterThanOrEqual(cases.count, 10)
        for entry in cases {
            let before = try XCTUnwrap(entry["before"]), typed = try XCTUnwrap(entry["typed"])
            XCTAssertEqual(MindmapOperations.crossLinkLabel(typed: typed, before: before), entry["expected"], entry["name"] ?? "")
        }
    }

    /// Same as the test of the web core, and the strict parser of Foundation reads them as well.
    func testFreeplaneFilesCanBeReadWhateverIsInAText() throws {
        let parts = ["a", "ü", "😀", " ", "\t", "\n", "\r\n", "\u{0B}", "\u{0C}", "\0", "\u{01}", "\u{1F}", "\u{FFFE}", "\u{301}", "&", "<", ">", "\"", "'", "]]>"]
        func text(_ seed: Int) -> String {
            var rng = SeededGenerator(seed: UInt64(seed))
            var text = "x"
            for _ in 0..<12 { text += rng.pick(parts) }
            return text + "x"
        }
        func allowed(_ text: String) -> String {
            var scalars = String.UnicodeScalarView()
            for scalar in text.unicodeScalars where !["\0", "\u{01}", "\u{1F}", "\u{FFFE}"].contains(scalar) {
                scalars.append(["\u{0B}", "\u{0C}"].contains(scalar) ? "\n" : scalar)
            }
            return String(scalars)
        }
        for seed in 1..<200 {
            var doc = MindmapOperations.createMindmap(id: "m", title: "T")
            doc.nodes[doc.rootId]?.text = text(seed)
            doc.nodes[doc.rootId]?.note = text(seed + 1000)
            let xml = ImportExport.exportToFreeplaneXml(doc)
            XCTAssertTrue(XMLParser(data: Data(xml.utf8)).parse(), xml)
            let back = try ImportExport.importFromFreeplaneXml(xml)
            XCTAssertEqual(back.nodes[back.rootId]?.text, allowed(text(seed)))
            XCTAssertEqual(back.nodes[back.rootId]?.note, allowed(text(seed + 1000)).replacingOccurrences(of: "\r\n", with: "\n", options: .literal))
        }
    }

    func testFreeplaneFileThatEndsInTheMiddleIsRefused() {
        let whole = "<map>\n<node TEXT=\"A\">\n<node TEXT=\"B\"/>\n</node>\n</map>"
        XCTAssertNoThrow(try ImportExport.importFromFreeplaneXml(whole))
        for length in [5, 20, 40, whole.count - 8, whole.count - 1] {
            XCTAssertThrowsError(try ImportExport.importFromFreeplaneXml(String(whole.prefix(length))), "\(length)")
        }
    }

    /// F9-02: long Freeplane rich-text notes must import in linear time, not O(n^2).
    func testFreeplaneLongNoteImportsInLinearTime() throws {
        let text = String(repeating: "wort ", count: 20_000) + "ende" // ~100 KB
        let xml = "<map version=\"1.0.1\"><node ID=\"root\" TEXT=\"Wurzel\"><richcontent TYPE=\"NOTE\"><html><body><p>\(text)</p></body></html></richcontent></node></map>"
        let start = Date()
        let doc = try ImportExport.importFromFreeplaneXml(xml)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(doc.nodes[doc.rootId]?.note?.count, text.count)
        XCTAssertLessThan(elapsed, 2.0, "Freeplane long note took \(elapsed)s (quadratic?)")
    }

    /// F9-03: deep Markdown import (>= 1,000 levels) must not overflow a 512 KB stack.
    func testDeepMarkdownImportsOnSmallStack() {
        let depth = 1200
        var lines: [String] = ["# Tief"]
        lines.reserveCapacity(depth + 1)
        for level in 0..<depth {
            lines.append("\(String(repeating: "  ", count: level))- k\(level)")
        }
        let markdown = lines.joined(separator: "\n")
        let done = expectation(description: "deep markdown finished")
        var nodeCount = 0
        let thread = Thread {
            let doc = ImportExport.parseMarkdownToMindmap(markdown)
            nodeCount = doc.nodes.count
            done.fulfill()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        wait(for: [done], timeout: 15)
        XCTAssertEqual(nodeCount, depth + 1)
    }
}
