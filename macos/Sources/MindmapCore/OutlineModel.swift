import Foundation

/// The rows of the outline, from top to bottom, with everything a row shows besides its own node.
///
/// Built once per change of the document. Scrolling, selecting and the arrow keys only read it.
public struct OutlineModel {
    public struct Row: Equatable {
        public let id: String
        public let depth: Int
        /// Own color or that of the nearest colored ancestor.
        public let color: NodeColorId?
        public let progress: TaskProgress
        /// Number of nodes a collapsed node hides, otherwise 0.
        public let hiddenCount: Int
    }

    public private(set) var rows: [Row] = []
    private var indexById: [String: Int] = [:]

    public init() {}

    public init(document: MindmapDocument) {
        struct Entry {
            let node: MindmapNode
            let parent: Int
            let depth: Int
            let color: NodeColorId?
            let isVisible: Bool
            var done = 0
            var total = 0
            var descendants = 0
        }

        // All connected nodes in reading order. A stack instead of recursion: maps can be thousands of levels deep.
        var entries: [Entry] = []
        entries.reserveCapacity(document.nodes.count)
        var seen: Set<String> = []
        seen.reserveCapacity(document.nodes.count)
        var stack: [(id: String, parent: Int)] = [(document.rootId, -1)]
        while let (id, parent) = stack.popLast() {
            guard let node = document.nodes[id], seen.insert(id).inserted else { continue }
            let index = entries.count
            entries.append(Entry(
                node: node,
                parent: parent,
                depth: parent < 0 ? 0 : entries[parent].depth + 1,
                color: node.color ?? (parent < 0 ? nil : entries[parent].color),
                isVisible: parent < 0 || (entries[parent].isVisible && !entries[parent].node.collapsed)
            ))
            for childId in node.childIds.reversed() { stack.append((childId, index)) }
        }

        for i in entries.indices.reversed() where entries[i].parent >= 0 {
            let entry = entries[i]
            entries[entry.parent].done += entry.done + (entry.node.task?.checked == true ? 1 : 0)
            entries[entry.parent].total += entry.total + (entry.node.task != nil ? 1 : 0)
            entries[entry.parent].descendants += entry.descendants + 1
        }

        rows.reserveCapacity(entries.count)
        indexById.reserveCapacity(entries.count)
        for entry in entries where entry.isVisible {
            indexById[entry.node.id] = rows.count
            rows.append(Row(
                id: entry.node.id,
                depth: entry.depth,
                color: entry.color,
                progress: TaskProgress(done: entry.done, total: entry.total),
                hiddenCount: entry.node.collapsed ? entry.descendants : 0
            ))
        }
    }

    public func index(of nodeId: String) -> Int? { indexById[nodeId] }
}
