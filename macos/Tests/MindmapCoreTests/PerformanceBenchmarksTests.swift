import Foundation
import XCTest
@testable import MindmapCore

final class PerformanceBenchmarksTests: XCTestCase {

    func testSyntheticMindmapGeneratorIsDeterministicAndRealistic() {
        let a = SyntheticMindmapGenerator.generate(nodeCount: 100)
        let b = SyntheticMindmapGenerator.generate(nodeCount: 100)

        XCTAssertEqual(a.nodeCount, 100)
        XCTAssertEqual(a.document, b.document, "Same nodeCount and seed must generate identical maps")
        XCTAssertGreaterThan(a.visibleCount, 60)
        XCTAssertLessThan(a.visibleCount, 100, "Should include at least one collapsed branch")
        XCTAssertGreaterThan(a.collapsedNodeCount, 0)
        XCTAssertGreaterThan(a.mathNodeCount, 0)
        XCTAssertGreaterThan(a.taskNodeCount, 0)
        XCTAssertGreaterThan(a.noteNodeCount, 0)
        XCTAssertGreaterThan(a.crossLinkCount, 0)
        XCTAssertGreaterThanOrEqual(a.maxDepth, 3)

        // Search targets must deterministically hit
        let visibleHits = MindmapOperations.searchNodes(in: a.document, query: a.visibleSearchQuery)
        XCTAssertFalse(visibleHits.isEmpty)
        if let collapsedId = a.collapsedDescendantId {
            let hiddenHits = MindmapOperations.searchNodes(in: a.document, query: a.collapsedSearchQuery)
            XCTAssertTrue(hiddenHits.contains(collapsedId))
            XCTAssertFalse(MindmapOperations.visibleNodeIds(in: a.document).contains(collapsedId))
        } else {
            XCTFail("Expected a collapsed descendant target in 100-node synthetic map")
        }
    }

    func testCoreBenchmarksSmokeRunAndReportSerialization() throws {
        let small = SyntheticMindmapGenerator.generate(nodeCount: 40)
        let results = PerformanceBenchmarks.runCoreBenchmarks(
            bundles: [small],
            fastIterations: 2,
            heavyIterations: 2
        )

        let expectedNames = [
            "layout.computeLayout",
            "ops.addChild",
            "ops.renameNode",
            "ops.setNodeColor",
            "ops.toggleCollapse",
            "ops.duplicateSubtree",
            "ops.navigate50Steps",
            "ops.searchNodes",
            "codec.jsonEncode",
            "codec.jsonDecode",
            "cache.draftSave",
            "cache.draftLoad",
            "cache.mapCacheSave",
            "cache.mapCacheLoad",
            "cache.mapCacheLoadFromDisk",
            "undo.push20Undo20Redo20",
            "undo.document.push20Undo20Redo20",
            "importExport.markdownExport",
            "importExport.markdownImport",
            "importExport.freeplaneExport",
            "importExport.freeplaneImport",
            "math.processAllNodes"
        ]
        let actualNames = Set(results.map { $0.name })
        for name in expectedNames {
            XCTAssertTrue(actualNames.contains(name), "Missing core benchmark: \(name)")
        }

        for r in results {
            XCTAssertGreaterThanOrEqual(r.minMs, 0)
            XCTAssertGreaterThanOrEqual(r.medianMs, r.minMs)
            XCTAssertGreaterThanOrEqual(r.p95Ms, r.medianMs)
            XCTAssertGreaterThanOrEqual(r.maxMs, r.p95Ms)
            XCTAssertEqual(r.samplesMs.count, r.iterations)
        }

        let report = BenchmarkReport(maps: [small.summary], results: results)
        let encoded = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(BenchmarkReport.self, from: encoded)
        XCTAssertEqual(decoded.results.count, results.count)

        let table = PerformanceBenchmarks.formatSummaryTable(report)
        XCTAssertTrue(table.contains("layout.computeLayout"))
        XCTAssertTrue(table.contains("math.processAllNodes"))
    }
}
