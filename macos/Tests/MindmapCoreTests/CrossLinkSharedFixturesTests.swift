import Foundation
import XCTest
@testable import MindmapCore

final class CrossLinkSharedFixturesTests: XCTestCase {

    private func pointStrictlyInside(_ p: CanvasPoint, _ r: CanvasRect, inset: Double = 1.5) -> Bool {
        p.x > r.left + inset && p.x < r.right - inset && p.y > r.top + inset && p.y < r.bottom - inset
    }

    private func rectsOverlap(_ a: CanvasRect, _ b: CanvasRect) -> Bool {
        a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top
    }

    func testSharedCrossLinkRoutingFixturesMatchWeb() throws {
        let testFile = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtureURL = repoRoot
            .appendingPathComponent("packages")
            .appendingPathComponent("core")
            .appendingPathComponent("test-fixtures")
            .appendingPathComponent("cross-link-routing-cases.json")

        let data = try Data(contentsOf: fixtureURL)
        let rootObj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try XCTUnwrap(rootObj["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 11)

        for entry in cases {
            let name = try XCTUnwrap(entry["name"] as? String)
            let rawNodes = try XCTUnwrap(entry["nodes"] as? [[String: Any]])
            let rawLinks = try XCTUnwrap(entry["links"] as? [[String: Any]])
            let expected = try XCTUnwrap(entry["expect"] as? [String: Any])

            var nodeRects: [String: CanvasRect] = [:]
            for n in rawNodes {
                let id = try XCTUnwrap(n["id"] as? String)
                let left = (n["left"] as? NSNumber)?.doubleValue ?? 0
                let top = (n["top"] as? NSNumber)?.doubleValue ?? 0
                let right = (n["right"] as? NSNumber)?.doubleValue ?? 0
                let bottom = (n["bottom"] as? NSNumber)?.doubleValue ?? 0
                nodeRects[id] = CanvasRect(left: left, top: top, right: right, bottom: bottom)
            }

            let links: [CrossLink] = try rawLinks.map { l in
                CrossLink(
                    id: try XCTUnwrap(l["id"] as? String),
                    fromId: try XCTUnwrap(l["fromId"] as? String),
                    toId: try XCTUnwrap(l["toId"] as? String),
                    label: l["label"] as? String ?? "",
                    color: nil
                )
            }

            var preferred: [String: CrossLinkPreferredSides]? = nil
            if let rawPref = entry["preferredSides"] as? [String: [String: String]] {
                var map: [String: CrossLinkPreferredSides] = [:]
                for (linkId, sides) in rawPref {
                    if let f = sides["fromSide"].flatMap(CrossLinkPortSide.init(rawValue:)),
                       let t = sides["toSide"].flatMap(CrossLinkPortSide.init(rawValue:)) {
                        map[linkId] = CrossLinkPreferredSides(fromSide: f, toSide: t)
                    }
                }
                preferred = map
            }

            let routes = CrossLinkGeometry.computeRoutes(links: links, nodeRects: nodeRects, preferredSides: preferred)
            let byId = Dictionary(uniqueKeysWithValues: routes.map { ($0.id, $0) })

            let expectedRoutes = try XCTUnwrap(expected["routes"] as? [[String: Any]])
            for exp in expectedRoutes {
                let id = try XCTUnwrap(exp["id"] as? String)
                let route = try XCTUnwrap(byId[id], "Missing route \(id) in \(name)")
                let expFromSide = try XCTUnwrap((exp["fromSide"] as? String).flatMap(CrossLinkPortSide.init(rawValue:)))
                let expToSide = try XCTUnwrap((exp["toSide"] as? String).flatMap(CrossLinkPortSide.init(rawValue:)))
                XCTAssertEqual(route.fromSide, expFromSide, "fromSide mismatch in \(name)")
                XCTAssertEqual(route.toSide, expToSide, "toSide mismatch in \(name)")

                if let start = exp["start"] as? [String: NSNumber] {
                    XCTAssertEqual(route.curve.start.x, start["x"]!.doubleValue, accuracy: 1e-3, "start.x in \(name)")
                    XCTAssertEqual(route.curve.start.y, start["y"]!.doubleValue, accuracy: 1e-3, "start.y in \(name)")
                }
                if let end = exp["end"] as? [String: NSNumber] {
                    XCTAssertEqual(route.curve.end.x, end["x"]!.doubleValue, accuracy: 1e-3, "end.x in \(name)")
                    XCTAssertEqual(route.curve.end.y, end["y"]!.doubleValue, accuracy: 1e-3, "end.y in \(name)")
                }

                let tip = route.curve.end
                let wingMidX = (route.arrowLeft.x + route.arrowRight.x) / 2.0
                let wingMidY = (route.arrowLeft.y + route.arrowRight.y) / 2.0
                if exp["arrowPointsDown"] as? Bool == true { XCTAssertGreaterThan(tip.y, wingMidY + 4, name) }
                if exp["arrowPointsUp"] as? Bool == true { XCTAssertLessThan(tip.y, wingMidY - 4, name) }
                if exp["arrowPointsRight"] as? Bool == true { XCTAssertGreaterThan(tip.x, wingMidX + 4, name) }
                if exp["arrowPointsLeft"] as? Bool == true { XCTAssertLessThan(tip.x, wingMidX - 4, name) }

                for step in 0...40 {
                    let p = route.curve.point(at: Double(step) / 40.0)
                    XCTAssertGreaterThanOrEqual(p.x, route.bounds.left, name)
                    XCTAssertLessThanOrEqual(p.x, route.bounds.right, name)
                    XCTAssertGreaterThanOrEqual(p.y, route.bounds.top, name)
                    XCTAssertLessThanOrEqual(p.y, route.bounds.bottom, name)
                }
                if let lr = route.labelRect {
                    XCTAssertGreaterThanOrEqual(lr.left, route.bounds.left, name)
                    XCTAssertLessThanOrEqual(lr.right, route.bounds.right, name)
                    XCTAssertGreaterThanOrEqual(lr.top, route.bounds.top, name)
                    XCTAssertLessThanOrEqual(lr.bottom, route.bounds.bottom, name)
                }

                if exp["neverEntersOwnNodes"] as? Bool == true {
                    let fromR = try XCTUnwrap(nodeRects[route.fromId])
                    let toR = try XCTUnwrap(nodeRects[route.toId])
                    for step in 1..<40 {
                        let p = route.curve.point(at: Double(step) / 40.0)
                        XCTAssertFalse(pointStrictlyInside(p, fromR), "curve entered fromNode in \(name)")
                        XCTAssertFalse(pointStrictlyInside(p, toR), "curve entered toNode in \(name)")
                    }
                }

                if let avoids = exp["avoidsObstacles"] as? [String] {
                    for obsId in avoids {
                        let obsR = try XCTUnwrap(nodeRects[obsId])
                        for step in 0...40 {
                            let p = route.curve.point(at: Double(step) / 40.0)
                            XCTAssertFalse(pointStrictlyInside(p, obsR, inset: 0), "curve hit obstacle \(obsId) in \(name)")
                        }
                    }
                }
            }

            if let distinctStarts = expected["distinctStartPoints"] as? [String] {
                let pts = try distinctStarts.map { try XCTUnwrap(byId[$0]).curve.start }
                for i in 0..<pts.count {
                    for j in (i + 1)..<pts.count {
                        XCTAssertGreaterThan(hypot(pts[i].x - pts[j].x, pts[i].y - pts[j].y), 4, name)
                    }
                }
            }

            if let distinctMids = expected["distinctMidpoints"] as? [String] {
                let pts = try distinctMids.map { try XCTUnwrap(byId[$0]).midpoint }
                for i in 0..<pts.count {
                    for j in (i + 1)..<pts.count {
                        XCTAssertGreaterThan(hypot(pts[i].x - pts[j].x, pts[i].y - pts[j].y), 10, name)
                    }
                }
            }

            if let nonOverlapping = expected["nonOverlappingLabels"] as? [String] {
                let rects = try nonOverlapping.map { try XCTUnwrap(byId[$0]?.labelRect) }
                for i in 0..<rects.count {
                    for j in (i + 1)..<rects.count {
                        XCTAssertFalse(rectsOverlap(rects[i], rects[j]), "labels overlapped in \(name)")
                    }
                }
            }

            if let hitTests = expected["hitTests"] as? [[String: Any]] {
                for ht in hitTests {
                    let ptObj = try XCTUnwrap(ht["point"] as? [String: NSNumber])
                    let pt = CanvasPoint(x: ptObj["x"]!.doubleValue, y: ptObj["y"]!.doubleValue)
                    let zoom = (ht["zoom"] as? NSNumber)?.doubleValue ?? 1.0
                    let expectId = ht["expectId"] as? String
                    let actual = CrossLinkGeometry.hitTest(
                        point: pt,
                        routes: routes,
                        worldTolerance: CrossLinkGeometry.hitTolerancePt / zoom
                    )
                    XCTAssertEqual(actual, expectId, "hitTest mismatch at \(pt) zoom \(zoom) in \(name)")
                }
            }

            if let handleTests = expected["handleTests"] as? [[String: Any]] {
                for h in handleTests {
                    let linkId = try XCTUnwrap(h["linkId"] as? String)
                    let route = try XCTUnwrap(byId[linkId])
                    let ptObj = try XCTUnwrap(h["point"] as? [String: NSNumber])
                    let pt = CanvasPoint(x: ptObj["x"]!.doubleValue, y: ptObj["y"]!.doubleValue)
                    let radius = (h["radius"] as? NSNumber)?.doubleValue ?? 10.0
                    let expectEnd = (h["expectEnd"] as? String).flatMap(CrossLinkEnd.init(rawValue:))
                    let actual = CrossLinkGeometry.hitTestHandle(point: pt, route: route, worldRadius: radius)
                    XCTAssertEqual(actual, expectEnd, "handleTest mismatch in \(name)")
                }
            }
        }
    }

    func testReconnectValidationAndAccessibleCrossLinkLabel() throws {
        var doc = MindmapOperations.createMindmap(id: "m1", title: "Test")
        let a = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Alpha"))
        doc = a.document
        let b = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Beta"))
        doc = b.document
        let c = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Gamma"))
        doc = c.document

        let l1 = try XCTUnwrap(MindmapOperations.addCrossLink(in: doc, fromId: a.newNodeId, toId: b.newNodeId, label: "eins"))
        doc = l1.document
        let l2 = try XCTUnwrap(MindmapOperations.addCrossLink(in: doc, fromId: a.newNodeId, toId: c.newNodeId, label: "zwei"))
        doc = l2.document

        XCTAssertTrue(MindmapOperations.validateCrossLinkReconnect(in: doc, linkId: l1.linkId, end: .to, targetNodeId: b.newNodeId).unchanged)
        XCTAssertTrue(MindmapOperations.validateCrossLinkReconnect(in: doc, linkId: l1.linkId, end: .to, targetNodeId: doc.rootId).ok)

        let selfCheck = MindmapOperations.validateCrossLinkReconnect(in: doc, linkId: l1.linkId, end: .to, targetNodeId: a.newNodeId)
        XCTAssertFalse(selfCheck.ok)
        XCTAssertEqual(selfCheck.reason, .sameNode)

        let dupCheck = MindmapOperations.validateCrossLinkReconnect(in: doc, linkId: l1.linkId, end: .to, targetNodeId: c.newNodeId)
        XCTAssertFalse(dupCheck.ok)
        XCTAssertEqual(dupCheck.reason, .duplicate)
        XCTAssertNil(MindmapOperations.reconnectCrossLink(in: doc, linkId: l1.linkId, end: .to, toNodeId: c.newNodeId))

        let reconnected = try XCTUnwrap(MindmapOperations.reconnectCrossLink(in: doc, linkId: l1.linkId, end: .to, toNodeId: doc.rootId))
        XCTAssertEqual(reconnected.crossLinks.first(where: { $0.id == l1.linkId })?.toId, doc.rootId)

        let linkObj = try XCTUnwrap(doc.crossLinks.first(where: { $0.id == l1.linkId }))
        XCTAssertEqual(
            MindmapOperations.accessibleCrossLinkLabel(in: doc, link: linkObj),
            "Querverbindung von Alpha zu Beta, Beschriftung: eins"
        )

        let scene = CanvasScene(document: doc)
        XCTAssertEqual(scene.crossLinkRoutes.count, 2)
        XCTAssertNotNil(scene.crossLinkRoute(l1.linkId))
        XCTAssertEqual(scene.boundsIncludingCrossLinks, LayoutEngine.boundingBoxIncludingCrossLinks(of: doc))
    }

    func testEnsureMinimumNodeSizesExpandsUndersizedWebMapsWithoutTouchingMetadata() throws {
        var doc = MindmapOperations.createMindmap(id: "web-map", title: "Querverbindungen", now: "2026-12-29T12:00:00.000Z")
        let child = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Rechts (Wirkung)"))
        doc = child.document
        let manual = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Manuell platzierter Knoten"))
        doc = manual.document
        doc.nodes[manual.newNodeId]?.manualPosition = true
        doc.nodes[manual.newNodeId]?.position = CanvasPoint(x: -240, y: 120)

        // Simulate tight sizes saved by packages/core/src/layout.ts (Web estimateNodeSize)
        doc.nodes[doc.rootId]?.size = CanvasSize(width: 196, height: 48)
        doc.nodes[child.newNodeId]?.size = CanvasSize(width: 160, height: 36)
        doc.nodes[manual.newNodeId]?.size = CanvasSize(width: 150, height: 36)
        doc.revision = 7
        let originalUpdatedAt = doc.updatedAt

        let normalized = MindmapOperations.ensureMinimumNodeSizes(in: doc)
        let expectedRoot = LayoutEngine.estimateNodeSize(text: "Querverbindungen", depth: 0)
        let expectedChild = LayoutEngine.estimateNodeSize(text: "Rechts (Wirkung)", depth: 1)

        XCTAssertGreaterThanOrEqual(normalized.nodes[doc.rootId]!.size.width, expectedRoot.width)
        XCTAssertGreaterThanOrEqual(normalized.nodes[doc.rootId]!.size.height, expectedRoot.height)
        XCTAssertGreaterThanOrEqual(normalized.nodes[child.newNodeId]!.size.width, expectedChild.width)
        XCTAssertGreaterThanOrEqual(normalized.nodes[child.newNodeId]!.size.height, expectedChild.height)
        // Manual node keeps its exact position
        XCTAssertEqual(normalized.nodes[manual.newNodeId]?.position, CanvasPoint(x: -240, y: 120))
        // Metadata stays untouched (no phantom dirty revision)
        XCTAssertEqual(normalized.revision, 7)
        XCTAssertEqual(normalized.updatedAt, originalUpdatedAt)

        // Idempotent when sizes are already sufficient (and never shrinks larger custom sizes)
        var wide = normalized
        wide.nodes[child.newNodeId]?.size = CanvasSize(width: 340, height: 80)
        let secondPass = MindmapOperations.ensureMinimumNodeSizes(in: wide)
        XCTAssertEqual(secondPass, wide)

        // Demo showcase map also has full readable node sizes
        let showcase = DemoStore.buildCrossLinksShowcaseMap()
        XCTAssertEqual(MindmapOperations.ensureMinimumNodeSizes(in: showcase), showcase)
    }

    func testEnsureMinimumNodeSizesDoesNotCoverNodesPlacedByHand() throws {
        var doc = MindmapOperations.createMindmap(id: "web-manual", title: "Plan", now: "2026-12-29T12:00:00.000Z")
        func add(_ text: String, at position: CanvasPoint?) throws -> String {
            let added = try XCTUnwrap(MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: text))
            doc = added.document
            doc.nodes[added.newNodeId]?.size = CanvasSize(width: 150, height: 36)
            if let position = position {
                doc.nodes[added.newNodeId]?.manualPosition = true
                doc.nodes[added.newNodeId]?.position = position
            }
            return added.newNodeId
        }
        // Side by side with 10 pt between them, as placed in the Web app
        let left = try add("Erster langer Knotentext", at: CanvasPoint(x: 600, y: 400))
        let right = try add("Zweiter langer Knotentext", at: CanvasPoint(x: 760, y: 400))
        // Far away from everything
        let free = try add("Dritter langer Knotentext", at: CanvasPoint(x: -900, y: -500))
        doc = LayoutEngine.computeLayout(doc)

        let opened = MindmapOperations.ensureMinimumNodeSizes(in: doc)
        func rect(_ id: String) throws -> CanvasRect { LayoutEngine.nodeRect(for: try XCTUnwrap(opened.nodes[id])) }

        XCTAssertFalse(try rect(left).intersects(rect(right)))
        XCTAssertEqual(opened.nodes[left]?.size, CanvasSize(width: 150, height: 36))
        XCTAssertEqual(opened.nodes[left]?.position, CanvasPoint(x: 600, y: 400))
        XCTAssertEqual(opened.nodes[right]?.position, CanvasPoint(x: 760, y: 400))
        XCTAssertGreaterThan(try XCTUnwrap(opened.nodes[free]).size.width, 150)
        XCTAssertEqual(MindmapOperations.ensureMinimumNodeSizes(in: opened), opened)
    }

    func testEnsureMinimumNodeSizesKeepsOverlapsOutOfLargeWebMaps() {
        var doc = PerformanceBenchmarks.webSized(SyntheticMindmapGenerator.generate(nodeCount: 1000).document)
        for (n, id) in doc.nodes.keys.sorted().enumerated() where n % 9 == 0 && id != doc.rootId {
            doc.nodes[id]?.manualPosition = true
        }
        func visiblePairs(_ doc: MindmapDocument) -> Set<String> {
            let ids = MindmapOperations.visibleNodeIds(in: doc).sorted()
            let rects = ids.map { LayoutEngine.nodeRect(for: doc.nodes[$0]!) }
            var pairs: Set<String> = []
            for i in ids.indices {
                for j in ids.indices where j > i && rects[i].intersects(rects[j], tolerance: 0.5) {
                    pairs.insert("\(ids[i])|\(ids[j])")
                }
            }
            return pairs
        }
        let opened = MindmapOperations.ensureMinimumNodeSizes(in: doc)
        XCTAssertTrue(visiblePairs(opened).isSubset(of: visiblePairs(doc)))
        XCTAssertEqual(opened.revision, doc.revision)
        XCTAssertEqual(opened.updatedAt, doc.updatedAt)
    }

    func testLineLengthsCountLineBreaksOfAllSystems() {
        XCTAssertEqual(LayoutEngine.lineLengths(of: "ab\r\ncde\n"), [2, 3, 0])
        XCTAssertEqual(LayoutEngine.lineLengths(of: "äb\r\ncüe\n\nß"), [2, 3, 0, 1])
        XCTAssertEqual(LayoutEngine.lineLengths(of: "Größe"), [5])
    }
}
