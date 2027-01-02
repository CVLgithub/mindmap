import XCTest
@testable import MindmapCore

final class SpringsAndSidebarTests: XCTestCase {
    func testSpringReachesGoalAndSettles() {
        for spring in [Spring.marker, .appear, .shell] {
            XCTAssertEqual(spring.progress(at: 0), 0, accuracy: 1e-9)
            let half = spring.time(toReach: 0.5)
            XCTAssertGreaterThan(half, 0)
            XCTAssertLessThan(half, spring.settlingTime())
            XCTAssertEqual(spring.progress(at: half), 0.5, accuracy: 0.01)
            XCTAssertEqual(spring.progress(at: spring.settlingTime()), 1.0, accuracy: 0.01)
        }
    }

    func testSpringRunInterruptionPreservesPositionAndVelocity() {
        let forward = SpringRun(from: [232], to: [68], start: 10.0, spring: .shell)
        let midTime = 10.12
        let visible = forward.value(at: midTime)
        XCTAssertLessThan(visible[0], 232)
        XCTAssertGreaterThan(visible[0], 68)

        let reverse = SpringRun.next(after: forward, visible: visible, to: [232], at: midTime, spring: .shell)
        XCTAssertEqual(reverse.from[0], visible[0], accuracy: 1e-6)
        XCTAssertEqual(reverse.to[0], 232, accuracy: 1e-6)
        // Moving left when told to go right -> initial velocity along new direction is negative
        XCTAssertLessThan(reverse.speed, 0)
        // Still settles cleanly at 232
        let settled = reverse.value(at: midTime + reverse.duration)
        XCTAssertEqual(settled[0], 232, accuracy: 0.5)
    }

    func testEdgeFadeClosesBeforeEdgeAndOpensAfterEdge() {
        let wide = Double(DesignMetrics.sidebarWidth)
        let narrow = Double(DesignMetrics.sidebarCollapsedWidth)
        let closeFade = EdgeFade.compute(textEnd: 180, edgeFrom: wide, to: narrow, with: .shell)
        XCTAssertEqual(closeFade.delay, 0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(closeFade.duration, EdgeFade.shortest)
        XCTAssertLessThanOrEqual(closeFade.duration, EdgeFade.longest)

        let openFade = EdgeFade.compute(textEnd: 180, edgeFrom: narrow, to: wide, with: .shell)
        XCTAssertGreaterThan(openFade.delay, 0)
        XCTAssertEqual(openFade.duration, EdgeFade.longest, accuracy: 1e-9)
    }

    func testMapInitialsDistinguishSimilarTitles() {
        let titles = ["Mechanik I", "Mechanik II", "Analysis", "Schnellnotizen", "Steuer 2025", "Steuer 2026"]
        let labels = MapInitials.labels(for: titles)
        XCTAssertEqual(labels.count, titles.count)
        XCTAssertEqual(Set(labels).count, titles.count, "All labels should be distinct: \(labels)")
        XCTAssertEqual(labels[2], "A")
        // "Schnellnotizen" shares first letter "S" with "Steuer 2025"/"Steuer 2026" -> expanded to "Sc"
        XCTAssertEqual(labels[3], "Sc")
        XCTAssertEqual(labels[4], "25")
        XCTAssertEqual(labels[5], "26")
    }

    func testMapInitialsHandlesEmptyAndPunctuation() {
        let labels = MapInitials.labels(for: ["", "   ", "—", "Projekt"])
        XCTAssertEqual(labels, ["?", "?", "?", "P"])
    }

    func testSidebarGlassLensContrastMeetsWCAGAA() {
        for isDark in [false, true] {
            let palette = MindmapPalette.palette(isDark: isDark)
            let panelGround = GlassKind.panel.solid(isDark: isDark)
            let lensOverPanel = palette.glassLens.over(panelGround)
            let contrast = palette.accentOnGlass.contrast(to: lensOverPanel)
            XCTAssertGreaterThanOrEqual(
                contrast,
                4.5,
                "accentOnGlass on glassLens contrast (\(contrast)) too low in \(isDark ? "dark" : "light") mode"
            )
            // Also check over pure black and pure white backdrops through translucent panel glass
            for extreme in [RGBAColor.black(1), RGBAColor.white(1)] {
                let tintedGlass = GlassKind.panel.tint(isDark: isDark).over(extreme)
                let lensOverGlass = palette.glassLens.over(tintedGlass)
                let c = palette.accentOnGlass.contrast(to: lensOverGlass)
                XCTAssertGreaterThanOrEqual(
                    c,
                    4.5,
                    "accentOnGlass contrast (\(c)) too low over \(extreme) in \(isDark ? "dark" : "light") mode"
                )
            }
        }
    }
}
