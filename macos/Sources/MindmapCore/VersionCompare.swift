import Foundation

/// Detailed comparison between two versions of a mindmap, matching `apps/web/src/utils/compareVersions.ts`
/// and `apps/web/src/state/restoreBranch.ts` (S6-06, DESIGN.md §8.2 & §8.2a).
public struct VersionComparison: Equatable {
    public let onlyHere: Set<String>
    public let onlyThere: Set<String>
    public let different: Set<String>
    public let summary: String

    public init(onlyHere: Set<String>, onlyThere: Set<String>, different: Set<String>, summary: String) {
        self.onlyHere = onlyHere
        self.onlyThere = onlyThere
        self.different = different
        self.summary = summary
    }
}

public struct MissingNodesInfo: Equatable {
    /// All node IDs present in `version` that no longer exist in `current` (excluding root).
    public let all: Set<String>
    /// Top-most missing node IDs (each is the root of a lost branch and gets a "Ast zurückholen" button).
    public let tops: Set<String>

    public init(all: Set<String>, tops: Set<String>) {
        self.all = all
        self.tops = tops
    }
}

/// One indented row of a readable tree preview (used in History, Conflict and Trash dialogs).
public struct TreePreviewRow: Equatable {
    public enum DiffMarker: Equatable {
        case unchanged
        case added     // "+"
        case changed   // "~"
        case removed   // "−" (strikethrough)
    }

    public let nodeId: String
    public let text: String
    public let depth: Int
    public let taskChecked: Bool?
    public let marker: DiffMarker
    public let isMissingTop: Bool
    /// Non-zero for placeholder gap rows replacing omitted unchanged nodes (F6-07).
    public let gapCount: Int
    public var isGap: Bool { gapCount > 0 }

    public init(
        nodeId: String,
        text: String,
        depth: Int,
        taskChecked: Bool?,
        marker: DiffMarker,
        isMissingTop: Bool,
        gapCount: Int = 0
    ) {
        self.nodeId = nodeId
        self.text = text
        self.depth = depth
        self.taskChecked = taskChecked
        self.marker = marker
        self.isMissingTop = isMissingTop
        self.gapCount = gapCount
    }

    public var markerSymbol: String {
        switch marker {
        case .unchanged: return ""
        case .added: return "+"
        case .changed: return "~"
        case .removed: return "−"
        }
    }
}

public struct TreePreviewData: Equatable {
    public let rows: [TreePreviewRow]
    public let omittedCount: Int
    public let firstMissingRowIndex: Int?
    /// Total missing nodes across the whole map, including any beyond `maxPreviewRows` (F6-07).
    public let totalMissingCount: Int

    public init(rows: [TreePreviewRow], omittedCount: Int, firstMissingRowIndex: Int?, totalMissingCount: Int? = nil) {
        self.rows = rows
        self.omittedCount = omittedCount
        self.firstMissingRowIndex = firstMissingRowIndex
        self.totalMissingCount = totalMissingCount ?? rows.filter { $0.marker == .removed }.count
    }
}

public struct HistoryDayGroup: Equatable {
    public let dayLabel: String
    public let versions: [HistoryVersionInfo]

    public init(dayLabel: String, versions: [HistoryVersionInfo]) {
        self.dayLabel = dayLabel
        self.versions = versions
    }
}

public enum VersionCompare {
    public static let maxPreviewRows = 400

    /// Compares two versions symmetrically (neither counts as older).
    public static func compare(here: MindmapDocument, there: MindmapDocument) -> VersionComparison {
        let hereKeys = Set(here.nodes.keys)
        let thereKeys = Set(there.nodes.keys)
        let onlyHere = hereKeys.subtracting(thereKeys)
        let onlyThere = thereKeys.subtracting(hereKeys)

        var different: Set<String> = []
        for id in hereKeys.intersection(thereKeys) {
            if let a = here.nodes[id], let b = there.nodes[id], !sameNode(a, b) {
                different.insert(id)
            }
        }

        let linksHere = Dictionary(here.crossLinks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let linksThere = Dictionary(there.crossLinks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changedLinks = here.crossLinks.filter { link in
            guard let other = linksThere[link.id] else { return false }
            return !sameLink(link, other)
        }.count
        let onlyHereLinks = here.crossLinks.filter { linksThere[$0.id] == nil }.count
        let onlyThereLinks = there.crossLinks.filter { linksHere[$0.id] == nil }.count

        let filesHere = attachmentsOfShared(doc: here, other: there)
        let filesThere = attachmentsOfShared(doc: there, other: here)

        func countStr(_ n: Int, _ one: String, _ many: String) -> String? {
            n == 0 ? nil : "\(n) \(n == 1 ? one : many)"
        }
        func group(_ label: String, _ parts: [String?]) -> String? {
            let present = parts.compactMap { $0 }
            return present.isEmpty ? nil : "\(label): \(present.joined(separator: ", "))"
        }

        let hereParts: [String?] = [
            countStr(onlyHere.count, "Knoten", "Knoten"),
            countStr(onlyHereLinks, "Querverbindung", "Querverbindungen"),
            countStr(filesHere.images.subtracting(filesThere.images).count, "Bild", "Bilder"),
            countStr(filesHere.documents.subtracting(filesThere.documents).count, "Dokument", "Dokumente")
        ]
        let thereParts: [String?] = [
            countStr(onlyThere.count, "Knoten", "Knoten"),
            countStr(onlyThereLinks, "Querverbindung", "Querverbindungen"),
            countStr(filesThere.images.subtracting(filesHere.images).count, "Bild", "Bilder"),
            countStr(filesThere.documents.subtracting(filesHere.documents).count, "Dokument", "Dokumente")
        ]
        let diffParts: [String?] = [
            countStr(different.count, "Knoten", "Knoten"),
            countStr(changedLinks, "Querverbindung", "Querverbindungen"),
            here.title == there.title ? nil : "Titel"
        ]

        let summaryParts = [
            group("nur hier", hereParts),
            group("nur dort", thereParts),
            group("verschieden", diffParts)
        ].compactMap { $0 }

        return VersionComparison(
            onlyHere: onlyHere,
            onlyThere: onlyThere,
            different: different,
            summary: summaryParts.isEmpty ? "Beide haben denselben Inhalt." : summaryParts.joined(separator: " · ")
        )
    }

    private static func sameOrder(_ a: MindmapNode, _ b: MindmapNode) -> Bool {
        if a.childIds == b.childIds { return true }
        let inA = Set(a.childIds)
        let inB = Set(b.childIds)
        let sharedA = a.childIds.filter { inB.contains($0) }
        let sharedB = b.childIds.filter { inA.contains($0) }
        return sharedA == sharedB
    }

    private static func sameNode(_ a: MindmapNode, _ b: MindmapNode) -> Bool {
        a.text == b.text
            && a.parentId == b.parentId
            && a.color == b.color
            && a.task?.checked == b.task?.checked
            && (a.note ?? "") == (b.note ?? "")
            && sameOrder(a, b)
    }

    private static func sameLink(_ a: CrossLink, _ b: CrossLink) -> Bool {
        a.fromId == b.fromId && a.toId == b.toId && a.label == b.label && a.color == b.color
    }

    private static func attachmentsOfShared(doc: MindmapDocument, other: MindmapDocument) -> (images: Set<String>, documents: Set<String>) {
        var images: Set<String> = []
        var documents: Set<String> = []
        for (id, node) in doc.nodes where other.nodes[id] != nil {
            for att in node.attachments { images.insert("\(id)/\(att.filename)") }
            for link in node.paperlessLinks { documents.insert("\(id)/\(link.documentId)") }
        }
        return (images, documents)
    }

    // MARK: - Missing Nodes & Restore Branch (DESIGN.md §8.2a)

    public static func missingNodes(in version: MindmapDocument, comparedTo current: MindmapDocument) -> MissingNodesInfo {
        var all = Set(version.nodes.keys.filter { current.nodes[$0] == nil })
        all.remove(version.rootId)
        let tops = Set(all.filter { id in
            guard let parentId = version.nodes[id]?.parentId else { return true }
            return !all.contains(parentId)
        })
        return MissingNodesInfo(all: all, tops: tops)
    }

    /// Brings back a lost branch from `version` into `current` under its old parent (if still present),
    /// otherwise as a main branch. Nodes that were only moved away stay where they are today.
    public static func restoreBranch(
        into current: MindmapDocument,
        from version: MindmapDocument,
        nodeId: String,
        now: String = MindmapIdentifiers.isoTimestamp()
    ) -> MindmapDocument {
        guard let top = version.nodes[nodeId], current.nodes[nodeId] == nil else {
            return current
        }
        let oldParent = top.parentId.flatMap { version.nodes[$0] }
        let targetParentId: String
        if let op = oldParent, current.nodes[op.id] != nil {
            targetParentId = op.id
        } else {
            targetParentId = current.rootId
        }
        guard var targetParent = current.nodes[targetParentId] else { return current }

        var nodes = current.nodes
        var visited: Set<String> = []

        func bringBack(_ id: String, parentId: String) {
            guard !visited.contains(id), let node = version.nodes[id] else { return }
            visited.insert(id)
            let childIds = node.childIds.filter { version.nodes[$0] != nil && current.nodes[$0] == nil }
            var restored = node
            restored.parentId = parentId
            restored.childIds = childIds
            restored.updatedAt = now
            nodes[id] = restored
            for cid in childIds {
                bringBack(cid, parentId: id)
            }
        }

        bringBack(nodeId, parentId: targetParentId)

        if targetParentId != oldParent?.id, var restoredTop = nodes[nodeId] {
            restoredTop.color = MindmapOperations.effectiveColor(in: version, for: nodeId)
            restoredTop.side = nil
            nodes[nodeId] = restoredTop
        }

        // Insert right after the nearest preceding sibling from the old version that still exists.
        var insertIndex: Int
        let atOldPlace = (targetParentId == oldParent?.id)
        if let oldChildren = oldParent?.childIds, let oldIdx = oldChildren.firstIndex(of: nodeId) {
            let before = oldChildren[..<oldIdx].reversed()
            if let neighbour = before.first(where: { targetParent.childIds.contains($0) }),
               let neighbourIdx = targetParent.childIds.firstIndex(of: neighbour) {
                insertIndex = neighbourIdx + 1
            } else {
                insertIndex = atOldPlace ? 0 : targetParent.childIds.count
            }
        } else {
            insertIndex = targetParent.childIds.count
        }
        targetParent.childIds.insert(nodeId, at: insertIndex)
        targetParent.collapsed = false
        targetParent.updatedAt = now
        nodes[targetParentId] = targetParent

        let knownLinks = Set(current.crossLinks.map { $0.id })
        let restoredLinks = version.crossLinks.filter { link in
            !knownLinks.contains(link.id)
                && nodes[link.fromId] != nil
                && nodes[link.toId] != nil
                && (current.nodes[link.fromId] == nil || current.nodes[link.toId] == nil)
        }

        var updated = current
        updated.updatedAt = now
        updated.nodes = nodes
        updated.crossLinks = current.crossLinks + restoredLinks
        LayoutEngine.computeLayout(in: &updated)
        return updated
    }

    // MARK: - Readable Indented Tree Preview

    /// Builds a readable indented text list for History preview (comparing `version` against `current`),
    /// Conflict preview (`doc` vs `other`), or Trash preview (`other == nil`).
    /// In `.history` mode, every lost branch beyond `maxPreviewRows` is still included (with its ancestors)
    /// and unchanged ranges in between are collapsed into gap rows, matching web `previewRows.ts` (F6-07).
    public static func buildTreePreview(
        for doc: MindmapDocument,
        comparingWith other: MindmapDocument? = nil,
        mode: PreviewMode = .plain,
        maxRows: Int = maxPreviewRows
    ) -> TreePreviewData {
        var ordered: [(id: String, depth: Int)] = []
        ordered.reserveCapacity(doc.nodes.count)
        var visited: Set<String> = []
        visited.reserveCapacity(doc.nodes.count)
        var stack: [(id: String, depth: Int)] = [(doc.rootId, 0)]
        while let (id, depth) = stack.popLast() {
            guard visited.insert(id).inserted, let node = doc.nodes[id] else { continue }
            ordered.append((id, depth))
            for cid in node.childIds.reversed() {
                stack.append((cid, depth + 1))
            }
        }

        let missing: MissingNodesInfo? = (mode == .history && other != nil)
            ? missingNodes(in: doc, comparedTo: other!)
            : nil

        var shown: Set<String> = Set(ordered.prefix(maxRows).map { $0.id })
        if let missing = missing {
            for top in missing.tops {
                var current: String? = top
                while let id = current, !shown.contains(id) {
                    shown.insert(id)
                    current = doc.nodes[id]?.parentId
                }
            }
            var room = maxRows
            for (id, _) in ordered where room > 0 && missing.all.contains(id) && !shown.contains(id) {
                shown.insert(id)
                room -= 1
            }
        }

        var rows: [TreePreviewRow] = []
        var firstMissingIdx: Int? = nil
        var omitted = 0
        var pendingGap = 0
        var gapCounter = 0

        func flushGap() {
            guard pendingGap > 0 else { return }
            gapCounter += 1
            let n = pendingGap
            rows.append(TreePreviewRow(
                nodeId: "__gap_\(gapCounter)",
                text: n == 1 ? "… 1 weiterer Knoten" : "… \(n) weitere Knoten",
                depth: 0,
                taskChecked: nil,
                marker: .unchanged,
                isMissingTop: false,
                gapCount: n
            ))
            pendingGap = 0
        }

        for (id, depth) in ordered {
            guard let node = doc.nodes[id] else { continue }
            guard shown.contains(id) else {
                omitted += 1
                pendingGap += 1
                continue
            }
            flushGap()

            let marker: TreePreviewRow.DiffMarker
            let isTop: Bool
            switch mode {
            case .plain:
                marker = .unchanged
                isTop = false
            case .history:
                if let missing = missing, missing.all.contains(id) {
                    marker = .removed
                    isTop = missing.tops.contains(id)
                } else {
                    marker = other?.nodes[id].map { sameNode(node, $0) } == false ? .changed : .unchanged
                    isTop = false
                }
            case .conflict:
                if let other = other, other.nodes[id] == nil {
                    marker = .added
                } else {
                    marker = other?.nodes[id].map { sameNode(node, $0) } == false ? .changed : .unchanged
                }
                isTop = false
            }

            if isTop && firstMissingIdx == nil {
                firstMissingIdx = rows.count
            }
            let display = node.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Leerer Knoten"
                : MathSupport.displayText(for: node.text).replacingOccurrences(of: "\n", with: " ")
            rows.append(TreePreviewRow(
                nodeId: id,
                text: display,
                depth: depth,
                taskChecked: node.task?.checked,
                marker: marker,
                isMissingTop: isTop
            ))
        }
        if missing != nil {
            flushGap()
        }

        return TreePreviewData(
            rows: rows,
            omittedCount: omitted,
            firstMissingRowIndex: firstMissingIdx,
            totalMissingCount: missing?.all.count ?? rows.filter { $0.marker == .removed }.count
        )
    }

    public enum PreviewMode {
        case plain
        case history
        case conflict
    }

    // MARK: - History Day Grouping & Change Text

    public static func changesText(for changes: HistoryChanges?) -> String? {
        guard let c = changes else { return nil }
        var parts: [(count: Int, what: String)] = []
        if c.removed > 0 { parts.append((c.removed, "entfernt")) }
        if c.added > 0 { parts.append((c.added, "hinzugefügt")) }
        if c.changed > 0 { parts.append((c.changed, "geändert")) }
        guard !parts.isEmpty else { return nil }
        let joined = parts.enumerated().map { idx, part in
            "\(part.count) \(idx == 0 ? "Knoten " : "")\(part.what)"
        }.joined(separator: ", ")
        return "danach \(joined)"
    }

    public static func formatGermanDay(_ isoString: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = MindmapIdentifiers.parseISOTimestamp(isoString) else { return isoString }
        if calendar.isDate(date, inSameDayAs: now) { return "Heute" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Gestern"
        }
        return MindmapIdentifiers.dateFormatter("EEEE, dd.MM.yyyy").string(from: date)
    }

    public static func groupByDay(
        _ versions: [HistoryVersionInfo],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [HistoryDayGroup] {
        var groups: [(label: String, versions: [HistoryVersionInfo])] = []
        for ver in versions {
            let label = formatGermanDay(ver.savedAt, now: now, calendar: calendar)
            if groups.last?.label == label {
                groups[groups.count - 1].versions.append(ver)
            } else {
                groups.append((label, [ver]))
            }
        }
        return groups.map { HistoryDayGroup(dayLabel: $0.label, versions: $0.versions) }
    }
}
