import Foundation
import XCTest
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

    func testSharedMarkdownImportFixturesMatchWeb() throws {
        // Resolve relative to this test file (resolving symlinks for Linux container test runner).
        let testFile = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        let repoRoot = testFile
            .deletingLastPathComponent() // MindmapCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
        let fixtureURL = repoRoot
            .appendingPathComponent("packages")
            .appendingPathComponent("core")
            .appendingPathComponent("test-fixtures")
            .appendingPathComponent("markdown-import-cases.json")

        let data = try Data(contentsOf: fixtureURL)
        let rootObj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try XCTUnwrap(rootObj["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 10)

        for entry in cases {
            let name = try XCTUnwrap(entry["name"] as? String)
            let markdown = try XCTUnwrap(entry["markdown"] as? String)
            let title = entry["title"] as? String
            let expectedTitle = try XCTUnwrap(entry["expectedTitle"] as? String)
            let expectedTree = try XCTUnwrap(entry["expectedTree"])
            let expectedLinks = try XCTUnwrap(entry["expectedLinks"] as? [[String]])

            let doc = ImportExport.parseMarkdownToMindmap(markdown, title: title)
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
        }
    }

    func testMarkdownRoundtripPreservesAllTextsAndNotes() {
        var doc = MindmapOperations.createMindmap(id: "round", title: "Rundlauf #1")
        doc = MindmapOperations.setNodeNote(in: doc, nodeId: doc.rootId, note: "Notiz zur Mitte\n\n- mit Strich")
        let samples = [
            "Weg", "Kraft\n– Reibung", "Kraft\n1) Feder", "Liste\n• Punkt",
            "Code\n```\nx = 1\n```", "# Raute", "Titel\n## Raute", "2024. Jahr", "A → B"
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
        let md = MindmapOperations.generateMarkdown(doc)
        let back = ImportExport.parseMarkdownToMindmap(md)
        XCTAssertTrue(jsonEqual(treeValue(in: back), treeValue(in: doc)))
        XCTAssertEqual(back.crossLinks.count, 1)
        XCTAssertEqual(back.crossLinks.first?.label, "A → C (Grund)")
    }

    func testDecodeTextDataSupportsUTF8UTF16AndWindows1252AndRejectsBinary() {
        // UTF-8 with BOM
        let utf8Data = Data("\u{FEFF}Übung Kraft".utf8)
        XCTAssertEqual(ImportExport.decodeTextData(utf8Data), "Übung Kraft")

        // UTF-16LE with BOM
        var utf16LE = Data([0xFF, 0xFE])
        utf16LE.append("Kräfte".data(using: .utf16LittleEndian)!)
        XCTAssertEqual(ImportExport.decodeTextData(utf16LE), "Kräfte")

        // UTF-16BE with BOM
        var utf16BE = Data([0xFE, 0xFF])
        utf16BE.append("Wärme".data(using: .utf16BigEndian)!)
        XCTAssertEqual(ImportExport.decodeTextData(utf16BE), "Wärme")

        // Windows-1252 ("Größe – €")
        let cp1252 = "Größe – €".data(using: .windowsCP1252)!
        XCTAssertEqual(ImportExport.decodeTextData(cp1252), "Größe – €")

        // Binary PNG header rejected
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        XCTAssertNil(ImportExport.decodeTextData(pngHeader))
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
}
