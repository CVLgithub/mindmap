import Foundation

/// Everything the canvas needs to know about a map to draw it and to find nodes under the pointer.
///
/// Built once per change of the document. Panning, zooming, selecting and dragging only read it.
/// The position of an item in `items` is its place in the drawing order: later items lie on top.
/// The order depends only on the node ids (root last), so overlapping nodes never swap places.
public struct CanvasScene {
    public struct Item {
        public let node: MindmapNode
        public let rect: CanvasRect
        public let depth: Int
        /// Own color or that of the nearest colored ancestor.
        public let color: NodeColorId?
        public let progress: TaskProgress
        /// Same as `MindmapOperations.isSubtreeCompleted`.
        public let isCompleted: Bool
        /// Number of nodes a collapsed node hides, otherwise 0.
        public let hiddenCount: Int
        /// Position of the parent in `items`, or -1 for the root.
        public let parent: Int
    }

    public private(set) var items: [Item] = []
    /// Positions of collapsed nodes in `items`.
    public private(set) var collapsed: [Int] = []
    /// Precomputed routes of all visible cross-links, built once per document change.
    public private(set) var crossLinkRoutes: [CrossLinkRoute] = []
    /// Same as `LayoutEngine.boundingBox`.
    public private(set) var bounds = CanvasRect(left: -100, top: -50, right: 100, bottom: 50)
    /// Bounding box covering all visible nodes and all visible cross-link routes and labels.
    public private(set) var boundsIncludingCrossLinks = CanvasRect(left: -100, top: -50, right: 100, bottom: 50)
    private var indexById: [String: Int] = [:]
    private var crossLinkIndexById: [String: Int] = [:]
    private var grid = Grid()

    /// - Parameter previous: The scene before the change. If it shows the same nodes, its order is reused.
    public init(document: MindmapDocument, previous: CanvasScene? = nil) {
        struct Entry {
            let node: MindmapNode
            let parent: Int
            let depth: Int
            let color: NodeColorId?
            let isVisible: Bool
            var done = 0
            var total = 0
            var descendants = 0
            var order = -1
        }

        // All connected nodes, parents before their children
        var entries: [Entry] = []
        entries.reserveCapacity(document.nodes.count)
        var seen: Set<String> = []
        seen.reserveCapacity(document.nodes.count)
        var visibleCount = 0
        func add(_ id: String, parent: Int) {
            guard let node = document.nodes[id], seen.insert(id).inserted else { return }
            let isVisible = parent < 0 || (entries[parent].isVisible && !entries[parent].node.collapsed)
            if isVisible { visibleCount += 1 }
            entries.append(Entry(
                node: node,
                parent: parent,
                depth: parent < 0 ? 0 : entries[parent].depth + 1,
                color: node.color ?? (parent < 0 ? nil : entries[parent].color),
                isVisible: isVisible
            ))
        }
        add(document.rootId, parent: -1)
        var current = 0
        while current < entries.count {
            for childId in entries[current].node.childIds { add(childId, parent: current) }
            current += 1
        }
        guard !entries.isEmpty else { return }

        for i in entries.indices.reversed() where entries[i].parent >= 0 {
            let entry = entries[i]
            entries[entry.parent].done += entry.done + (entry.node.task?.checked == true ? 1 : 0)
            entries[entry.parent].total += entry.total + (entry.node.task != nil ? 1 : 0)
            entries[entry.parent].descendants += entry.descendants + 1
        }

        // Drawing order
        if let known = previous?.indexById, known.count == visibleCount,
           previous?.items.last?.node.id == document.rootId,
           entries.indices.allSatisfy({ i in
               guard entries[i].isVisible else { return true }
               guard let order = known[entries[i].node.id] else { return false }
               entries[i].order = order
               return true
           }) {
            indexById = known
        } else {
            let sorted = entries.indices.filter { $0 > 0 && entries[$0].isVisible }
                .sorted { entries[$0].node.id < entries[$1].node.id } + [0]
            indexById.reserveCapacity(sorted.count)
            for (order, i) in sorted.enumerated() {
                entries[i].order = order
                indexById[entries[i].node.id] = order
            }
        }

        var byOrder = [Int](repeating: 0, count: visibleCount)
        for i in entries.indices where entries[i].isVisible { byOrder[entries[i].order] = i }
        items.reserveCapacity(visibleCount)
        for i in byOrder {
            let entry = entries[i]
            let progress = TaskProgress(done: entry.done, total: entry.total)
            let isOwnDone = entry.node.task?.checked
            let hiddenCount = entry.node.collapsed ? entry.descendants : 0
            if hiddenCount > 0 { collapsed.append(items.count) }
            items.append(Item(
                node: entry.node,
                rect: LayoutEngine.nodeRect(for: entry.node),
                depth: entry.depth,
                color: entry.color,
                progress: progress,
                isCompleted: progress.total > 0 ? (isOwnDone ?? true) && progress.isAllDone : isOwnDone == true,
                hiddenCount: hiddenCount,
                parent: entry.parent < 0 ? -1 : entries[entry.parent].order
            ))
        }

        bounds = items[0].rect
        for item in items { bounds = bounds.union(item.rect) }
        grid = Grid(items: items, bounds: bounds)

        boundsIncludingCrossLinks = bounds
        if !document.crossLinks.isEmpty {
            var nodeRects: [String: CanvasRect] = [:]
            nodeRects.reserveCapacity(items.count)
            for item in items { nodeRects[item.node.id] = item.rect }
            crossLinkRoutes = CrossLinkGeometry.computeRoutes(links: document.crossLinks, nodeRects: nodeRects)
            crossLinkIndexById.reserveCapacity(crossLinkRoutes.count)
            for (idx, route) in crossLinkRoutes.enumerated() {
                crossLinkIndexById[route.id] = idx
                boundsIncludingCrossLinks = boundsIncludingCrossLinks.union(route.bounds)
            }
        }
    }

    public func index(of nodeId: String) -> Int? { indexById[nodeId] }

    public func item(_ nodeId: String) -> Item? { indexById[nodeId].map { items[$0] } }

    public func crossLinkRoute(_ linkId: String) -> CrossLinkRoute? {
        crossLinkIndexById[linkId].map { crossLinkRoutes[$0] }
    }

    public func hitCrossLink(at point: CanvasPoint, worldTolerance: Double) -> String? {
        CrossLinkGeometry.hitTest(point: point, routes: crossLinkRoutes, worldTolerance: worldTolerance)
    }

    /// Items that touch `area`, in drawing order.
    public func items(in area: CanvasRect) -> [Int] {
        if area.left <= bounds.left && area.top <= bounds.top && area.right >= bounds.right && area.bottom >= bounds.bottom {
            return Array(items.indices)
        }
        var found: [Int] = []
        grid.forEachEntry(in: area) { found.append($0) }
        found.sort()
        var last = -1
        return found.filter { index in
            // Nodes that reach into several cells are found several times
            guard index != last else { return false }
            last = index
            let rect = items[index].rect
            return rect.touches(area)
        }
    }

    /// The uppermost item at a point.
    public func topItem(at point: CanvasPoint) -> Int? {
        var top: Int?
        grid.forEachEntry(in: CanvasRect(left: point.x, top: point.y, right: point.x, bottom: point.y)) { index in
            let rect = items[index].rect
            guard index > (top ?? -1), point.x >= rect.left, point.x < rect.right, point.y >= rect.top, point.y < rect.bottom else {
                return
            }
            top = index
        }
        return top
    }

    // MARK: - Grid

    /// Square cells of 256 pt, each with the items that touch it. Maps with nodes far away get larger cells,
    /// so that there are never many more cells than nodes.
    private struct Grid {
        private var bounds = CanvasRect(left: 0, top: 0, right: 0, bottom: 0)
        private var cellSize = 256.0
        private var columns = 0
        private var rows = 0
        /// Cell `c` holds `entries[starts[c]..<starts[c + 1]]`.
        private var starts: [Int] = []
        private var entries: [Int] = []

        init() {}

        init(items: [Item], bounds: CanvasRect) {
            self.bounds = bounds
            let limit = Double(max(1024, items.count * 4))
            if bounds.width.isFinite && bounds.height.isFinite {
                while (bounds.width / cellSize + 1) * (bounds.height / cellSize + 1) > limit { cellSize *= 2 }
                columns = Int(bounds.width / cellSize) + 1
                rows = Int(bounds.height / cellSize) + 1
            } else {
                columns = 1
                rows = 1
            }

            var counts = [Int](repeating: 0, count: columns * rows + 1)
            for item in items { forEachCell(in: item.rect) { counts[$0 + 1] += 1 } }
            for cell in 1..<counts.count { counts[cell] += counts[cell - 1] }
            starts = counts
            entries = [Int](repeating: 0, count: counts[counts.count - 1])
            for (index, item) in items.enumerated() {
                forEachCell(in: item.rect) { cell in
                    entries[counts[cell]] = index
                    counts[cell] += 1
                }
            }
        }

        func forEachEntry(in area: CanvasRect, _ body: (Int) -> Void) {
            forEachCell(in: area) { cell in
                for position in starts[cell]..<starts[cell + 1] { body(entries[position]) }
            }
        }

        private func forEachCell(in area: CanvasRect, _ body: (Int) -> Void) {
            guard columns > 0, area.right >= bounds.left, area.left <= bounds.right,
                  area.bottom >= bounds.top, area.top <= bounds.bottom else { return }
            func cell(_ value: Double, from start: Double, count: Int) -> Int {
                let position = (value - start) / cellSize
                return position >= Double(count) ? count - 1 : (position > 0 ? Int(position) : 0)
            }
            let left = cell(area.left, from: bounds.left, count: columns)
            let right = cell(area.right, from: bounds.left, count: columns)
            for row in cell(area.top, from: bounds.top, count: rows)...cell(area.bottom, from: bounds.top, count: rows) {
                for column in left...right { body(row * columns + column) }
            }
        }
    }
}

extension CanvasRect {
    public func union(_ other: CanvasRect) -> CanvasRect {
        CanvasRect(
            left: min(left, other.left), top: min(top, other.top),
            right: max(right, other.right), bottom: max(bottom, other.bottom)
        )
    }

    public func touches(_ other: CanvasRect) -> Bool {
        left <= other.right && right >= other.left && top <= other.bottom && bottom >= other.top
    }
}

/// What another version of a map means for the canvas.
public enum CanvasChange {
    case none
    /// Only notes and dates of nodes, which the canvas does not show.
    case invisible
    /// Everything else, also in collapsed branches.
    case visible
}

public extension MindmapDocument {
    /// Compares the content of the nodes and not `updatedAt`: undo, a reset position or the version of the server can
    /// bring other nodes with any date.
    func canvasChange(since other: MindmapDocument) -> CanvasChange {
        guard id == other.id, rootId == other.rootId, crossLinks == other.crossLinks, nodes.count == other.nodes.count else {
            return .visible
        }
        // Mostly nothing has changed, and then both are the same table in memory.
        let isSameTable = withUnsafeBytes(of: nodes) { one in withUnsafeBytes(of: other.nodes) { one.elementsEqual($0) } }
        if isSameTable { return .none }
        var change = CanvasChange.none
        for (id, node) in nodes {
            guard var before = other.nodes[id] else { return .visible }
            if before == node { continue }
            before.note = node.note
            before.createdAt = node.createdAt
            before.updatedAt = node.updatedAt
            guard before == node else { return .visible }
            change = .invisible
        }
        return change
    }
}
