import AppKit
import MindmapCore

/// A design color in the forms CoreGraphics and AppKit need, created once.
struct ResolvedColor {
    let value: RGBAColor
    let cg: CGColor
    let ns: NSColor

    init(_ value: RGBAColor) {
        self.value = value
        cg = CGColor(
            srgbRed: CGFloat(value.red), green: CGFloat(value.green), blue: CGFloat(value.blue), alpha: CGFloat(value.alpha)
        )
        ns = value.nsColor
    }
}

/// All colors of the canvas for one appearance, so that drawing a node creates none.
final class CanvasTheme {
    struct Branch {
        let text: ResolvedColor
        let fill: ResolvedColor
        let border: ResolvedColor
        let line: ResolvedColor
        /// Line of a completed branch.
        let lineDone: ResolvedColor
    }

    static let light = CanvasTheme(isDark: false)
    static let dark = CanvasTheme(isDark: true)

    static func theme(for appearance: NSAppearance?) -> CanvasTheme {
        MindmapTheme.isDark(appearance) ? dark : light
    }

    let isDark: Bool
    let canvas, dot, dotMajor: ResolvedColor
    let surface, surfaceSubtle, pill: ResolvedColor
    let rootBg, rootText, nodeBg, nodeBorder, nodeText, nodeTextDone: ResolvedColor
    let selectedRing, selectedBg, dropBg, dropBorder: ResolvedColor
    let link, linkLabelBg, linkLabelText: ResolvedColor
    let borderSubtle, borderMedium, borderControl: ResolvedColor
    let text, textSecondary, accentText, accentSoft: ResolvedColor
    let success, successCheckmark, successSoft, successText, danger, dangerSoft: ResolvedColor
    let pillDoneRootBg, pillDoneRootText: ResolvedColor
    /// Box behind a formula on its own line, in normal nodes and in the root.
    let formulaBox, formulaBoxRoot: ResolvedColor
    let rootChip: ResolvedColor
    let shadow: ResolvedColor
    let shadowOffset, shadowBlur: CGFloat
    private let branches: [Branch]

    private init(isDark: Bool) {
        self.isDark = isDark
        let p = MindmapPalette.palette(isDark: isDark)
        canvas = ResolvedColor(p.canvas)
        dot = ResolvedColor(p.canvasDot)
        dotMajor = ResolvedColor(p.canvasDotMajor)
        surface = ResolvedColor(p.surface)
        surfaceSubtle = ResolvedColor(p.surfaceSubtle)
        pill = ResolvedColor(p.pill)
        rootBg = ResolvedColor(p.nodeRootBg)
        rootText = ResolvedColor(p.nodeRootText)
        nodeBg = ResolvedColor(p.nodeBg)
        nodeBorder = ResolvedColor(p.nodeBorder)
        nodeText = ResolvedColor(p.nodeText)
        nodeTextDone = ResolvedColor(p.nodeTextDone)
        selectedRing = ResolvedColor(p.nodeSelectedRing)
        selectedBg = ResolvedColor(p.nodeSelectedBg)
        dropBg = ResolvedColor(p.nodeDropBg)
        dropBorder = ResolvedColor(p.nodeDropBorder)
        link = ResolvedColor(p.link)
        linkLabelBg = ResolvedColor(p.linkLabelBg)
        linkLabelText = ResolvedColor(p.linkLabelText)
        borderSubtle = ResolvedColor(p.borderSubtle)
        borderMedium = ResolvedColor(p.borderMedium)
        borderControl = ResolvedColor(p.borderControl)
        text = ResolvedColor(p.text)
        textSecondary = ResolvedColor(p.textSecondary)
        accentText = ResolvedColor(p.accentText)
        accentSoft = ResolvedColor(p.accentSoft)
        success = ResolvedColor(p.success)
        successCheckmark = ResolvedColor(p.successCheckmark)
        successSoft = ResolvedColor(p.successSoft)
        successText = ResolvedColor(p.successText)
        danger = ResolvedColor(p.danger)
        dangerSoft = ResolvedColor(p.dangerSoft)
        pillDoneRootBg = ResolvedColor(p.pillDoneRootBg)
        pillDoneRootText = ResolvedColor(p.pillDoneRootText)
        formulaBox = ResolvedColor(p.surfaceSubtle.withAlpha(0.7))
        formulaBoxRoot = ResolvedColor(.white(0.10))
        rootChip = ResolvedColor(.white(0.14))
        shadow = ResolvedColor(.black(isDark ? 0.35 : 0.08))
        shadowOffset = isDark ? 2 : 1.5
        shadowBlur = isDark ? 8 : 5
        branches = NodeColorId.allCases.map { color in
            let t = BranchColorTokens.tokens(for: color, isDark: isDark)
            return Branch(
                text: ResolvedColor(t.text),
                fill: ResolvedColor(t.fill),
                border: ResolvedColor(t.border),
                line: ResolvedColor(t.line),
                lineDone: ResolvedColor(t.line.withAlpha(isDark ? 0.70 : 0.85))
            )
        }
    }

    func branch(_ color: NodeColorId) -> Branch {
        let index: Int
        switch color {
        case .blue: index = 0
        case .teal: index = 1
        case .green: index = 2
        case .amber: index = 3
        case .orange: index = 4
        case .red: index = 5
        case .purple: index = 6
        case .slate: index = 7
        }
        return branches[index]
    }
}
