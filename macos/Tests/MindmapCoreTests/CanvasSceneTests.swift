import Foundation
import XCTest
@testable import MindmapCore

/// The cached scene against the functions that answer the same questions node by node.
final class CanvasSceneTests: XCTestCase {
    private let now = "2026-12-31T12:00:00.000Z"

    /// Random map in which most nodes lie freely, so that many of them overlap.
    private func randomMap(_ rng: inout SeededGenerator, nodeCount: Int, spread: Double) -> MindmapDocument {
        var doc = MindmapOperations.createMindmap(id: "szene", title: "Szene", now: now)
        var ids = ["root"]
        for i in 0..<nodeCount {
            let parentId = rng.pick(ids)
            let id = "n\(Int.random(in: 0..<1_000_000, using: &rng))_\(i)"
            doc = MindmapOperations.addChild(in: doc, parentId: parentId, text: "Knoten \(i)", now: now, idGenerator: { id })!.document
            ids.append(id)
            if rng.chance(30) { doc.nodes[id]?.task = NodeTask(checked: rng.chance(60)) }
            if rng.chance(20) { doc.nodes[id]?.color = rng.pick(NodeColorId.allCases) }
            if rng.chance(70) {
                doc.nodes[id]?.manualPosition = true
                doc.nodes[id]?.position = CanvasPoint(
                    x: Double.random(in: -spread...spread, using: &rng), y: Double.random(in: -spread...spread, using: &rng)
                )
            }
            // Some nodes reach into several cells
            if rng.chance(5) { doc.nodes[id]?.size = CanvasSize(width: 700, height: 600) }
        }
        for id in ids.sorted() where rng.chance(10) { doc.nodes[id]?.collapsed = true }
        return doc
    }

    func testValuesMatchTheFunctionsForSingleNodes() {
        var rng = SeededGenerator(seed: 61)
        for _ in 0..<25 {
            let doc = randomMap(&rng, nodeCount: 80, spread: 900)
            let scene = CanvasScene(document: doc)
            let visible = MindmapOperations.visibleNodeIds(in: doc)
            XCTAssertEqual(Set(scene.items.map { $0.node.id }), visible)
            XCTAssertEqual(scene.items.count, visible.count)
            XCTAssertEqual(scene.bounds, LayoutEngine.boundingBox(of: doc))
            for (index, item) in scene.items.enumerated() {
                let id = item.node.id
                XCTAssertEqual(scene.index(of: id), index)
                XCTAssertEqual(item.node, doc.nodes[id])
                XCTAssertEqual(item.rect, LayoutEngine.nodeRect(for: item.node))
                XCTAssertEqual(item.depth, MindmapOperations.nodeDepth(in: doc, nodeId: id))
                XCTAssertEqual(item.color, MindmapOperations.effectiveColor(in: doc, for: id))
                XCTAssertEqual(item.progress, MindmapOperations.taskProgress(in: doc, for: id))
                XCTAssertEqual(item.isCompleted, MindmapOperations.isSubtreeCompleted(in: doc, nodeId: id))
                XCTAssertEqual(item.hiddenCount, MindmapOperations.hiddenDescendantCount(in: doc, for: id))
                XCTAssertEqual(item.parent < 0 ? nil : scene.items[item.parent].node.id, item.node.parentId)
            }
            XCTAssertEqual(scene.collapsed, scene.items.indices.filter { scene.items[$0].hiddenCount > 0 })
        }
    }

    func testDrawingOrderIsFixedAndRootIsOnTop() {
        var rng = SeededGenerator(seed: 62)
        let doc = randomMap(&rng, nodeCount: 120, spread: 300)
        let order = CanvasScene(document: doc).items.map { $0.node.id }
        XCTAssertEqual(order.last, "root")
        XCTAssertEqual(Array(order.dropLast()), order.dropLast().sorted())

        // Same content in a dictionary with another internal order
        var rebuilt = doc
        rebuilt.nodes = [:]
        rebuilt.nodes.reserveCapacity(5000)
        for id in doc.nodes.keys.sorted().reversed() { rebuilt.nodes[id] = doc.nodes[id] }
        XCTAssertEqual(CanvasScene(document: rebuilt).items.map { $0.node.id }, order)
    }

    func testSceneFromPreviousOneEqualsNewOne() {
        var rng = SeededGenerator(seed: 63)
        for _ in 0..<20 {
            var doc = randomMap(&rng, nodeCount: 60, spread: 700)
            var scene = CanvasScene(document: doc)
            for step in 0..<12 {
                let id = rng.pick(doc.nodes.keys.sorted())
                switch step % 5 {
                case 0: doc = MindmapOperations.renameNode(in: doc, nodeId: id, text: "neu \(step)", now: now)
                case 1: doc = MindmapOperations.toggleCollapse(in: doc, nodeId: id, now: now)
                case 2: doc = MindmapOperations.setNodePosition(in: doc, nodeId: id, position: CanvasPoint(x: -4000, y: 12), now: now)
                case 3: doc = MindmapOperations.addChild(in: doc, parentId: id, now: now, idGenerator: { "neu\(step)" })!.document
                default: doc = MindmapOperations.deleteNode(in: doc, nodeId: id, now: now).document
                }
                scene = CanvasScene(document: doc, previous: scene)
                let fresh = CanvasScene(document: doc)
                XCTAssertEqual(scene.items.map { $0.node }, fresh.items.map { $0.node })
                XCTAssertEqual(scene.items.map { $0.parent }, fresh.items.map { $0.parent })
                XCTAssertEqual(scene.bounds, fresh.bounds)
            }
        }
    }

    func testAreaAndPointFindTheSameNodesAsASearchThroughAll() {
        var rng = SeededGenerator(seed: 64)
        for spread in [150.0, 1_200, 60_000, 3e12] {
            for _ in 0..<6 {
                let doc = randomMap(&rng, nodeCount: 90, spread: spread)
                let scene = CanvasScene(document: doc)
                for _ in 0..<300 {
                    let anchor = rng.pick(scene.items).rect
                    let point = CanvasPoint(
                        x: anchor.left + Double.random(in: -80...260, using: &rng), y: anchor.top + Double.random(in: -80...120, using: &rng)
                    )
                    let top = scene.items.indices.last { index in
                        let r = scene.items[index].rect
                        return point.x >= r.left && point.x < r.right && point.y >= r.top && point.y < r.bottom
                    }
                    XCTAssertEqual(scene.topItem(at: point), top)

                    let size = Double.random(in: 0...(spread * 1.5), using: &rng)
                    let area = CanvasRect(left: point.x, top: point.y, right: point.x + size, bottom: point.y + size / 2)
                    XCTAssertEqual(scene.items(in: area), scene.items.indices.filter { index in
                        let r = scene.items[index].rect
                        return r.left <= area.right && r.right >= area.left && r.top <= area.bottom && r.bottom >= area.top
                    })
                }
                XCTAssertEqual(scene.items(in: scene.bounds), Array(scene.items.indices))
                XCTAssertNil(scene.topItem(at: CanvasPoint(x: scene.bounds.right + 1, y: 0)))
            }
        }
    }

    func testMapsAtTheEdgeOfWhatNumbersCanHold() {
        var doc = MindmapOperations.createMindmap(id: "rand", title: "Rand", now: now)
        doc = MindmapOperations.addChild(in: doc, parentId: "root", text: "weit weg", now: now, idGenerator: { "a" })!.document
        for far in [1e18, 1e300, 1.7e308] {
            doc.nodes["a"]?.position = CanvasPoint(x: far, y: -far)
            let scene = CanvasScene(document: doc)
            XCTAssertEqual(scene.topItem(at: CanvasPoint(x: 1, y: 1)), scene.index(of: "root"))
            XCTAssertEqual(scene.items(in: CanvasRect(left: -10, top: -10, right: 10, bottom: 10)), [1])
        }
        doc.nodes = [:]
        let empty = CanvasScene(document: doc)
        XCTAssertTrue(empty.items.isEmpty)
        XCTAssertNil(empty.topItem(at: .zero))
        XCTAssertEqual(empty.items(in: CanvasRect(left: -1, top: -1, right: 1, bottom: 1)), [])
    }

    func testOnlyNotesAndDatesDoNotShowOnTheCanvas() throws {
        let base = SyntheticMindmapGenerator.generate(nodeCount: 100).document
        let id = try XCTUnwrap(base.nodes[base.rootId]?.childIds.first)
        func changed(_ change: (inout MindmapNode) -> Void) -> MindmapDocument {
            var result = base
            change(&result.nodes[id]!)
            return result
        }
        XCTAssertEqual(base.canvasChange(since: base), .none)
        XCTAssertEqual(changed { $0.note = "Neu" }.canvasChange(since: base), .invisible)
        XCTAssertEqual(changed { $0.note = "Neu" }.canvasChange(since: changed { $0.note = nil }), .invisible)
        XCTAssertEqual(changed { $0.updatedAt = "2030-01-01T00:00:00.000Z"; $0.createdAt = "2030-01-01T00:00:00.000Z" }.canvasChange(since: base), .invisible)

        let image = NodeAttachment(id: "a", type: .image, filename: "a.png", mimeType: "image/png", createdAt: "")
        let changes: [(inout MindmapNode) -> Void] = [
            { $0.text += "!"; $0.note = "Neu" }, { $0.color = $0.color == .red ? .blue : .red },
            { $0.task = $0.task == nil ? NodeTask(checked: true) : nil },
            { $0.collapsed.toggle() }, { $0.position.x += 1 }, { $0.size.width += 1 }, { $0.childIds.reverse(); $0.childIds.append("x") },
            { $0.attachments.append(image) },
            { $0.paperlessLinks.append(PaperlessLink(documentId: 1, title: "T")) }
        ]
        for (index, change) in changes.enumerated() {
            XCTAssertEqual(changed(change).canvasChange(since: base), .visible, "change \(index)")
        }
        XCTAssertEqual(MindmapOperations.addChild(in: base, parentId: id, text: "Neu")!.document.canvasChange(since: base), .visible)
        XCTAssertEqual(base.canvasChange(since: MindmapOperations.addChild(in: base, parentId: id, text: "Neu")!.document), .visible)
        var other = base
        other.id = "andere"
        XCTAssertEqual(other.canvasChange(since: base), .visible)
        other = base
        other.crossLinks.removeAll()
        XCTAssertEqual(other.canvasChange(since: base), base.crossLinks.isEmpty ? .none : .visible)
    }

    /// In two passes: whether anything is different, and then whether it can be seen.
    private func inTwoPasses(_ new: MindmapDocument, _ old: MindmapDocument) -> CanvasChange {
        let isChanged = new.id != old.id || new.rootId != old.rootId || new.crossLinks != old.crossLinks || new.nodes != old.nodes
        guard isChanged else { return .none }
        func visible(_ map: MindmapDocument) -> [String: MindmapNode] {
            map.nodes.mapValues { node in
                var node = node
                (node.note, node.createdAt, node.updatedAt) = (nil, "", "")
                return node
            }
        }
        let isVisible = new.id != old.id || new.rootId != old.rootId || new.crossLinks != old.crossLinks || visible(new) != visible(old)
        return isVisible ? .visible : .invisible
    }

    func testOnePassFindsTheSameAsTwo() throws {
        let base = SyntheticMindmapGenerator.generate(nodeCount: 60).document
        // Equal, but not the same table in memory
        let copy = try JSONDecoder().decode(MindmapDocument.self, from: JSONEncoder().encode(base))
        let ids = base.nodes.keys.sorted()
        func node(_ change: @escaping (inout MindmapNode) -> Void) -> (inout MindmapDocument, String) -> Void {
            return { map, id in
                guard var node = map.nodes[id] else { return }
                change(&node)
                map.nodes[id] = node
            }
        }
        func map(_ change: @escaping (inout MindmapDocument) -> Void) -> (inout MindmapDocument, String) -> Void {
            return { map, _ in change(&map) }
        }
        let edits: [(inout MindmapDocument, String) -> Void] = [
            map { _ in }, node { $0.note = "Neu" }, node { $0.updatedAt = "2030" }, node { $0.text += "!" },
            node { $0.position.y += 1 }, map { $0.revision += 1 }, map { $0.title += "!" },
            map { $0.layout.horizontalGap += 1 }, map { $0.crossLinks.reverse() },
            { (map: inout MindmapDocument, id: String) in map.rootId = id },
            { (map: inout MindmapDocument, id: String) in map.nodes[id] = nil },
            { (map: inout MindmapDocument, id: String) in
                map.nodes["neu"] = map.nodes[id]
                map.nodes[id] = nil
            }
        ]
        var found: Set<CanvasChange> = []
        for (number, start) in [base, copy].enumerated() {
            for (index, first) in edits.enumerated() {
                for (offset, second) in edits.enumerated() {
                    var map = start
                    first(&map, ids[(index * 7 + 3) % ids.count])
                    second(&map, ids[(offset * 11 + 5) % ids.count])
                    let change = map.canvasChange(since: base)
                    XCTAssertEqual(change, inTwoPasses(map, base), "map \(number), edits \(index) and \(offset)")
                    found.insert(change)
                }
            }
        }
        XCTAssertEqual(found.count, 3)
    }
}
