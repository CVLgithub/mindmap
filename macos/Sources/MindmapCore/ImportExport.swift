import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Markdown and Freeplane (`.mm`) import/export compatible with `@mindmap/core` and `FORMAT.md`.
public enum ImportExport {

    // MARK: - Markdown Import

    public static func parseMarkdownToMindmap(
        _ markdown: String,
        id: String = MindmapIdentifiers.generateId(prefix: "map"),
        title: String? = nil,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var rootText = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var rootNoteLines: [String] = []
        var inCrossLinks = false
        var crossLinkRawLines: [String] = []

        struct ParsedBullet {
            let id: String
            let indent: Int
            var text: String
            let task: NodeTask?
            var noteLines: [String]
            var children: [String]
            var parentId: String?
        }

        var bullets: [String: ParsedBullet] = [:]
        var rootChildIds: [String] = []
        var stack: [(indent: Int, id: String)] = []
        var lastNodeId: String? = nil
        var idCounter = 0

        func nextNodeId() -> String {
            idCounter += 1
            return "n_\(idCounter)"
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            // Section header for cross-links; every other `## ` heading becomes a main branch (as in the web app).
            if trimmed.hasPrefix("## ") {
                let heading = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                inCrossLinks = ["querverbindungen", "cross-links", "crosslinks"].contains(heading.lowercased())
                if !inCrossLinks && !heading.isEmpty {
                    let headingId = nextNodeId()
                    bullets[headingId] = ParsedBullet(
                        id: headingId, indent: -1, text: heading, task: nil,
                        noteLines: [], children: [], parentId: nil
                    )
                    rootChildIds.append(headingId)
                    stack = [(indent: -1, id: headingId)]
                    lastNodeId = headingId
                }
                continue
            }

            // Root heading `# Title`
            if trimmed.hasPrefix("# ") && rootText.isEmpty && stack.isEmpty {
                rootText = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }

            if inCrossLinks {
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    crossLinkRawLines.append(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                }
                continue
            }

            // Blockquote note line `> ...`
            if trimmed.hasPrefix(">") {
                let noteBody: String
                if trimmed.hasPrefix("> ") {
                    noteBody = String(trimmed.dropFirst(2))
                } else {
                    noteBody = String(trimmed.dropFirst(1))
                }
                if let lastId = lastNodeId, var item = bullets[lastId] {
                    item.noteLines.append(noteBody)
                    bullets[lastId] = item
                } else {
                    rootNoteLines.append(noteBody)
                }
                continue
            }

            // Bullet line (`- `, `* `, `1. `)
            let expanded = rawLine.replacingOccurrences(of: "\t", with: "  ")
            var leadingSpaces = 0
            for ch in expanded {
                if ch == " " { leadingSpaces += 1 } else { break }
            }
            let afterIndent = String(expanded.dropFirst(leadingSpaces))

            if let parsed = parseBulletLine(afterIndent) {
                let nodeId = nextNodeId()
                while let top = stack.last, top.indent >= leadingSpaces {
                    stack.removeLast()
                }
                let parentId = stack.last?.id
                let item = ParsedBullet(
                    id: nodeId,
                    indent: leadingSpaces,
                    text: parsed.text,
                    task: parsed.task,
                    noteLines: [],
                    children: [],
                    parentId: parentId
                )
                bullets[nodeId] = item
                if let pid = parentId, var parent = bullets[pid] {
                    parent.children.append(nodeId)
                    bullets[pid] = parent
                } else {
                    rootChildIds.append(nodeId)
                }
                stack.append((indent: leadingSpaces, id: nodeId))
                lastNodeId = nodeId
                continue
            }

            // Continuation line for the previous bullet
            if let lastId = lastNodeId, var item = bullets[lastId] {
                item.text += "\n" + trimmed
                bullets[lastId] = item
            } else if rootText.isEmpty {
                rootText = trimmed
            }
        }

        let effectiveTitle = rootText.isEmpty ? "Importierte Mindmap" : rootText
        let rootId = "root"
        var nodes: [String: MindmapNode] = [:]

        nodes[rootId] = MindmapNode(
            id: rootId,
            parentId: nil,
            childIds: rootChildIds,
            text: effectiveTitle,
            color: nil,
            collapsed: false,
            side: .center,
            task: nil,
            position: .zero,
            size: LayoutEngine.estimateNodeSize(text: effectiveTitle, depth: 0),
            attachments: [],
            paperlessLinks: [],
            note: rootNoteLines.isEmpty ? nil : rootNoteLines.joined(separator: "\n"),
            createdAt: now,
            updatedAt: now
        )

        // Assign colors to top-level branches
        var topLevelColors: [String: NodeColorId] = [:]
        for (idx, cid) in rootChildIds.enumerated() {
            topLevelColors[cid] = NodeColorId.allCases[idx % NodeColorId.allCases.count]
        }

        for (_, item) in bullets {
            let parent = item.parentId ?? rootId
            let color = topLevelColors[item.id]
            nodes[item.id] = MindmapNode(
                id: item.id,
                parentId: parent,
                childIds: item.children,
                text: item.text,
                color: color,
                collapsed: false,
                side: nil,
                task: item.task,
                position: .zero,
                size: CanvasSize(width: 140, height: 42),
                attachments: [],
                paperlessLinks: [],
                note: item.noteLines.isEmpty ? nil : item.noteLines.joined(separator: "\n"),
                createdAt: now,
                updatedAt: now
            )
        }

        // Parse cross-links (`A → B (Label)` or `A -> B (Label)`)
        var textToId: [String: String] = [:]
        for (nid, node) in nodes {
            let key = singleLine(node.text)
            if textToId[key] == nil { textToId[key] = nid }
        }

        var crossLinks: [CrossLink] = []
        var linkCounter = 0
        for raw in crossLinkRawLines {
            let arrow: String
            if raw.contains(" → ") {
                arrow = " → "
            } else if raw.contains(" -> ") {
                arrow = " -> "
            } else {
                continue
            }
            let parts = raw.components(separatedBy: arrow)
            guard parts.count == 2 else { continue }
            let fromName = parts[0].trimmingCharacters(in: .whitespaces)
            var toPart = parts[1].trimmingCharacters(in: .whitespaces)
            var label = ""
            if toPart.hasSuffix(")"), let openIdx = toPart.lastIndex(of: "(") {
                let candidateLabel = String(toPart[toPart.index(after: openIdx)..<toPart.index(before: toPart.endIndex)])
                let candidateTo = String(toPart[..<openIdx]).trimmingCharacters(in: .whitespaces)
                if !candidateTo.isEmpty {
                    toPart = candidateTo
                    label = candidateLabel
                }
            }
            if let fromId = textToId[fromName], let toId = textToId[toPart], fromId != toId {
                linkCounter += 1
                crossLinks.append(CrossLink(id: "link_\(linkCounter)", fromId: fromId, toId: toId, label: label, color: nil))
            }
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
            crossLinks: crossLinks
        )
        doc = recalculateAllNodeSizes(doc)
        return LayoutEngine.computeLayout(doc)
    }

    private static func parseBulletLine(_ line: String) -> (text: String, task: NodeTask?)? {
        var rest: String? = nil
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
            rest = String(line.dropFirst(2))
        } else if let dotRange = line.range(of: ". ") {
            let prefix = line[..<dotRange.lowerBound]
            if !prefix.isEmpty && prefix.allSatisfy({ $0.isNumber }) {
                rest = String(line[dotRange.upperBound...])
            }
        }
        guard let body = rest else { return nil }
        if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
            return (String(body.dropFirst(4)), NodeTask(checked: true))
        }
        if body.hasPrefix("[ ] ") {
            return (String(body.dropFirst(4)), NodeTask(checked: false))
        }
        return (body, nil)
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

    public static func exportToFreeplaneXml(_ doc: MindmapDocument) -> String {
        guard let root = doc.nodes[doc.rootId] else {
            return "<map version=\"freeplane 1.11.5\"/>\n"
        }

        var lines: [String] = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<map version=\"freeplane 1.11.5\">"]
        var visited: Set<String> = []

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

            let outgoingLinks = doc.crossLinks.filter { $0.fromId == node.id }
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

    public enum ImportError: Error, LocalizedError {
        case invalidXml(String)
        case missingRootNode

        public var errorDescription: String? {
            switch self {
            case .invalidXml(let msg): return "Ungültige Freeplane-Datei: \(msg)"
            case .missingRootNode: return "Keine Wurzel in der Freeplane-Datei gefunden."
            }
        }
    }

    public static func importFromFreeplaneXml(
        _ xml: String,
        id: String = MindmapIdentifiers.generateId(prefix: "map"),
        title: String? = nil,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) throws -> MindmapDocument {
        guard let data = xml.data(using: .utf8) else {
            throw ImportError.invalidXml("UTF-8-Kodierung fehlgeschlagen.")
        }
        let delegate = FreeplaneXMLDelegate(now: now)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            let msg = parser.parserError?.localizedDescription ?? "XML-Syntaxfehler"
            throw ImportError.invalidXml(msg)
        }
        guard let rootId = delegate.rootId, !delegate.nodes.isEmpty else {
            throw ImportError.missingRootNode
        }

        var nodes = delegate.nodes
        var crossLinks: [CrossLink] = []
        var linkCounter = 0
        for raw in delegate.pendingLinks {
            // `fromRawId` already is the resolved node id; mapping it again would break duplicate source ids.
            let fromId = raw.fromRawId
            let toId = delegate.idMap[raw.toRawId] ?? raw.toRawId
            if fromId != toId, nodes[fromId] != nil, nodes[toId] != nil {
                linkCounter += 1
                crossLinks.append(CrossLink(id: "link_\(linkCounter)", fromId: fromId, toId: toId, label: raw.label, color: raw.color))
            }
        }

        let effectiveTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? nodes[rootId]?.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? "Importierte Mindmap"

        if var root = nodes[rootId] {
            root.side = .center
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
            crossLinks: crossLinks
        )
        doc = recalculateAllNodeSizes(doc)
        return LayoutEngine.computeLayout(doc)
    }

    // MARK: - XML & Size Helpers

    private static func escapeXmlAttr(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
            .replacingOccurrences(of: "\r\n", with: "&#xa;")
            .replacingOccurrences(of: "\n", with: "&#xa;")
    }

    private static func escapeXmlText(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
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
        return NodeColorId.allCases.first { freeplaneHex(for: $0).lowercased() == raw }
    }

    private static func recalculateAllNodeSizes(_ doc: MindmapDocument) -> MindmapDocument {
        var updated = doc
        for (id, var node) in updated.nodes {
            let depth = MindmapOperations.nodeDepth(in: updated, nodeId: id)
            let progress = MindmapOperations.taskProgress(in: updated, for: id)
            node.size = LayoutEngine.estimateNodeSize(
                text: node.text,
                depth: depth,
                hasTask: node.task != nil,
                hasProgressPill: progress.total > 0,
                attachmentCount: node.attachments.count,
                paperlessLinkCount: node.paperlessLinks.count
            )
            updated.nodes[id] = node
        }
        return updated
    }
}

private final class FreeplaneXMLDelegate: NSObject, XMLParserDelegate {
    let now: String
    var rootId: String?
    var nodes: [String: MindmapNode] = [:]
    var idMap: [String: String] = [:]
    var pendingLinks: [(fromRawId: String, toRawId: String, label: String, color: NodeColorId?)] = []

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
            if let pid = parentId, var parent = nodes[pid] {
                parent.childIds.append(nodeId)
                nodes[pid] = parent
            }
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
            // NOTE = note, NODE = formatted node text (Freeplane then writes no TEXT attribute)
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
}
