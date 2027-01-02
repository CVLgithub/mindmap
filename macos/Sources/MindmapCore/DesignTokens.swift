#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A color in plain sRGB numbers so its contrast can be tested without AppKit.
public struct RGBAColor: Equatable, Hashable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(_ hex: UInt32, _ alpha: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    public static func white(_ alpha: Double) -> RGBAColor { RGBAColor(0xFFFFFF, alpha) }
    public static func black(_ alpha: Double) -> RGBAColor { RGBAColor(0x000000, alpha) }

    public func withAlpha(_ newAlpha: Double) -> RGBAColor {
        RGBAColor(red: red, green: green, blue: blue, alpha: newAlpha)
    }

    public func over(_ ground: RGBAColor) -> RGBAColor {
        let sum = alpha + ground.alpha * (1 - alpha)
        guard sum > 0 else { return ground }
        func mix(_ top: Double, _ bottom: Double) -> Double {
            (top * alpha + bottom * ground.alpha * (1 - alpha)) / sum
        }
        return RGBAColor(
            red: mix(red, ground.red),
            green: mix(green, ground.green),
            blue: mix(blue, ground.blue),
            alpha: sum
        )
    }

    /// Relative luminance according to WCAG 2.x.
    public var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public func contrast(to other: RGBAColor) -> Double {
        let dark = min(luminance, other.luminance)
        let light = max(luminance, other.luminance)
        return (light + 0.05) / (dark + 0.05)
    }
}

// MARK: - Glass Tokens (DESIGN.md section 7 & GLASS-DESIGN.md)

public enum GlassMode: CaseIterable, Hashable {
    case glass
    case solid
    case highContrast

    public var isTranslucent: Bool { self == .glass }

    public static func resolve(isWanted: Bool, reducesTransparency: Bool, increasesContrast: Bool) -> GlassMode {
        if increasesContrast { return .highContrast }
        return isWanted && !reducesTransparency ? .glass : .solid
    }
}

public enum GlassKind: CaseIterable, Hashable {
    case bar
    case panel
    case sheet

    /// Tint laid over system NSVisualEffectView material (DESIGN.md section 7.2).
    public func tint(isDark: Bool) -> RGBAColor {
        switch self {
        case .bar: return isDark ? RGBAColor(0x1C1C20, 0.66) : RGBAColor(0xFFFFFF, 0.56)
        case .panel: return isDark ? RGBAColor(0x1B1B1F, 0.68) : RGBAColor(0xF4F4F8, 0.62)
        case .sheet: return isDark ? RGBAColor(0x202024, 0.76) : RGBAColor(0xFAFAFC, 0.74)
        }
    }

    /// Solid fallback when transparency is reduced or Glass is turned off (⌥⌘G).
    public func solid(isDark: Bool) -> RGBAColor {
        switch self {
        case .bar: return isDark ? RGBAColor(0x26262B) : RGBAColor(0xFCFCFE)
        case .panel: return isDark ? RGBAColor(0x222226) : RGBAColor(0xF2F2F5)
        case .sheet: return isDark ? RGBAColor(0x1C1C1F) : RGBAColor(0xFEFEFE)
        }
    }

    public func ground(isDark: Bool, mode: GlassMode) -> RGBAColor {
        mode.isTranslucent ? tint(isDark: isDark) : solid(isDark: isDark)
    }
}

public struct GlassEdgeStyle: Equatable {
    public struct Stop: Equatable {
        public let location: Double
        public let color: RGBAColor
    }

    public static let rimWidth: CGFloat = 1
    public static let glowWidth: CGFloat = 4
    public static let hairlineWidth: CGFloat = 0.5

    public let top: RGBAColor
    public let side: RGBAColor
    public let bottom: RGBAColor
    public let glow: RGBAColor
    public let hairline: RGBAColor

    public static func edge(isDark: Bool, mode: GlassMode, isTinted: Bool = false) -> GlassEdgeStyle {
        if isTinted, mode == .glass {
            let soft = edge(isDark: true, mode: mode)
            return GlassEdgeStyle(
                top: soft.top, side: soft.side, bottom: soft.bottom, glow: soft.glow,
                hairline: edge(isDark: isDark, mode: mode).hairline
            )
        }
        switch mode {
        case .glass:
            return isDark
                ? GlassEdgeStyle(top: .white(0.42), side: .white(0.10), bottom: .white(0.20), glow: .white(0.07), hairline: .black(0.55))
                : GlassEdgeStyle(top: .white(1.0), side: .white(0.42), bottom: .white(0.62), glow: .white(0.55), hairline: .black(0.14))
        case .solid:
            return plain(isDark ? .white(0.10) : .black(0.10))
        case .highContrast:
            return plain(isDark ? .white(0.70) : .black(0.62))
        }
    }

    private static func plain(_ line: RGBAColor) -> GlassEdgeStyle {
        GlassEdgeStyle(top: line, side: line, bottom: line, glow: .black(0), hairline: .black(0))
    }

    public func stops(height: CGFloat, reach: CGFloat) -> [Stop] {
        let part = height > 0 ? min(0.5, max(0, Double(reach / height))) : 0.5
        return [
            Stop(location: 0, color: top),
            Stop(location: part, color: side),
            Stop(location: 1 - part, color: side),
            Stop(location: 1, color: bottom)
        ]
    }

    public static func reach(radius: CGFloat, height: CGFloat) -> CGFloat {
        isCapsule(radius: radius, height: height) ? 0.46 * height : 22
    }

    public static func isCapsule(radius: CGFloat, height: CGFloat) -> Bool {
        height > 0 && 2 * radius >= height - 1
    }
}

public struct GlassShadow: Hashable {
    public struct Part: Hashable {
        public let offset: CGFloat
        public let blur: CGFloat
        public let lightOpacity: Double
        public let darkOpacity: Double

        public func opacity(isDark: Bool) -> Double { isDark ? darkOpacity : lightOpacity }
    }

    public let contact: Part
    public let depth: Part

    public var margin: CGFloat {
        [contact, depth].map { $0.offset + $0.blur }.max().map { ($0 + 2).rounded(.up) } ?? 0
    }

    public static let bar = GlassShadow(
        contact: Part(offset: 0.5, blur: 1.5, lightOpacity: 0.10, darkOpacity: 0.34),
        depth: Part(offset: 3, blur: 8, lightOpacity: 0.12, darkOpacity: 0.34)
    )
    public static let floating = GlassShadow(
        contact: Part(offset: 0.5, blur: 1.5, lightOpacity: 0.10, darkOpacity: 0.36),
        depth: Part(offset: 8, blur: 18, lightOpacity: 0.16, darkOpacity: 0.52)
    )
    public static let panel = GlassShadow(
        contact: Part(offset: 0.5, blur: 1.5, lightOpacity: 0.08, darkOpacity: 0.30),
        depth: Part(offset: 7, blur: 18, lightOpacity: 0.10, darkOpacity: 0.38)
    )
}

public struct GlassEdgeSlice: Equatable {
    public let size: CGSize
    public let shape: CGRect
    public let center: CGRect

    public static func compute(radius: CGFloat, height: CGFloat, shadow: GlassShadow, scale: CGFloat) -> GlassEdgeSlice {
        let pixel = 1 / max(1, scale)
        let margin = shadow.margin
        let corner = max(radius, GlassEdgeStyle.glowWidth + GlassEdgeStyle.rimWidth).rounded(.up)
        let width = 2 * corner + pixel
        let isCapsule = GlassEdgeStyle.isCapsule(radius: radius, height: height)
        let inner = isCapsule ? height : 2 * max(corner, GlassEdgeStyle.reach(radius: radius, height: height)) + pixel
        let size = CGSize(width: width + 2 * margin, height: inner + 2 * margin)
        return GlassEdgeSlice(
            size: size,
            shape: CGRect(x: margin, y: margin, width: width, height: inner),
            center: CGRect(
                x: (size.width - pixel) / 2 / size.width,
                y: (size.height - pixel) / 2 / size.height,
                width: pixel / size.width,
                height: pixel / size.height
            )
        )
    }
}

// MARK: - 8 Branch Color Tokens (DESIGN.md section 3)

public struct BranchColorTokens: Equatable {
    public let text: RGBAColor
    public let fill: RGBAColor
    public let border: RGBAColor
    public let line: RGBAColor

    public static func tokens(for color: NodeColorId, isDark: Bool) -> BranchColorTokens {
        if isDark {
            switch color {
            case .blue:
                return BranchColorTokens(text: RGBAColor(0x86ADF0), fill: RGBAColor(0x333947), border: RGBAColor(0x4E5F7E), line: RGBAColor(0x6F8FC5))
            case .teal:
                return BranchColorTokens(text: RGBAColor(0x6CC0C9), fill: RGBAColor(0x303C41), border: RGBAColor(0x43676D), line: RGBAColor(0x5B9EA5))
            case .green:
                return BranchColorTokens(text: RGBAColor(0x7CC79A), fill: RGBAColor(0x323D3B), border: RGBAColor(0x4A6A5A), line: RGBAColor(0x67A380))
            case .amber:
                return BranchColorTokens(text: RGBAColor(0xCDB862), fill: RGBAColor(0x3D3A33), border: RGBAColor(0x6C6342), line: RGBAColor(0xA89753))
            case .orange:
                return BranchColorTokens(text: RGBAColor(0xEB9A64), fill: RGBAColor(0x423633), border: RGBAColor(0x795743), line: RGBAColor(0xC07F55))
            case .red:
                return BranchColorTokens(text: RGBAColor(0xF08F91), fill: RGBAColor(0x423539), border: RGBAColor(0x7B5256), line: RGBAColor(0xC47779))
            case .purple:
                return BranchColorTokens(text: RGBAColor(0xB39EF0), fill: RGBAColor(0x3A3747), border: RGBAColor(0x61587E), line: RGBAColor(0x9383C5))
            case .slate:
                return BranchColorTokens(text: RGBAColor(0xA3ADBA), fill: RGBAColor(0x38393F), border: RGBAColor(0x5A5F67), line: RGBAColor(0x878F99))
            }
        } else {
            switch color {
            case .blue:
                return BranchColorTokens(text: RGBAColor(0x2C5FB3), fill: RGBAColor(0xECF1F8), border: RGBAColor(0xAFC2E2), line: RGBAColor(0x5A82C4))
            case .teal:
                return BranchColorTokens(text: RGBAColor(0x1A6A74), fill: RGBAColor(0xEAF2F2), border: RGBAColor(0xA8C6CA), line: RGBAColor(0x4C8B93))
            case .green:
                return BranchColorTokens(text: RGBAColor(0x276B43), fill: RGBAColor(0xECF2EE), border: RGBAColor(0xADC7B8), line: RGBAColor(0x578C6C))
            case .amber:
                return BranchColorTokens(text: RGBAColor(0x6B5D17), fill: RGBAColor(0xF2F0EA), border: RGBAColor(0xC7C1A7), line: RGBAColor(0x8C814A))
            case .orange:
                return BranchColorTokens(text: RGBAColor(0x9A4A19), fill: RGBAColor(0xF6EFEA), border: RGBAColor(0xD9BAA8), line: RGBAColor(0xB0724C))
            case .red:
                return BranchColorTokens(text: RGBAColor(0xAD3338), fill: RGBAColor(0xF8EDED), border: RGBAColor(0xE0B1B3), line: RGBAColor(0xBF6064))
            case .purple:
                return BranchColorTokens(text: RGBAColor(0x6547B0), fill: RGBAColor(0xF1EEF8), border: RGBAColor(0xC4B9E1), line: RGBAColor(0x876FC1))
            case .slate:
                return BranchColorTokens(text: RGBAColor(0x525D6B), fill: RGBAColor(0xEFF0F2), border: RGBAColor(0xBDC1C7), line: RGBAColor(0x78818C))
            }
        }
    }
}

// MARK: - Complete Light & Dark Palette (DESIGN.md section 2.1)

public struct MindmapPalette: Equatable {
    public let canvas: RGBAColor
    public let canvasDot: RGBAColor
    public let canvasDotMajor: RGBAColor
    public let chromeBg: RGBAColor

    public let surface: RGBAColor
    public let surfaceHover: RGBAColor
    public let surfaceSubtle: RGBAColor
    public let pill: RGBAColor
    public let pillHover: RGBAColor

    public let nodeRootBg: RGBAColor
    public let nodeRootText: RGBAColor
    public let nodeBg: RGBAColor
    public let nodeBorder: RGBAColor
    public let nodeText: RGBAColor
    public let nodeTextDone: RGBAColor
    public let nodeSelectedRing: RGBAColor
    public let nodeSelectedBg: RGBAColor
    public let nodeDropBg: RGBAColor
    public let nodeDropBorder: RGBAColor

    public let link: RGBAColor
    public let linkLabelBg: RGBAColor
    public let linkLabelText: RGBAColor

    public let borderSubtle: RGBAColor
    public let borderMedium: RGBAColor
    public let borderStrong: RGBAColor
    public let borderControl: RGBAColor

    public let text: RGBAColor
    public let textSecondary: RGBAColor
    public let textTertiary: RGBAColor
    public let textOnAccent: RGBAColor
    public let textOnGlass: RGBAColor
    public let textOnGlassSecondary: RGBAColor
    /// Accent text & icon on glass lens (matching paperless-mac `GlassInk.accent`, WCAG >= 4.5:1).
    public let accentOnGlass: RGBAColor
    /// Ground of the chosen sidebar entry below `accentOnGlass` (matching paperless-mac `GlassInk.lens`).
    public let glassLens: RGBAColor
    public let glassLensHover: RGBAColor
    /// Ground of a sidebar button or row below the pointer (matching paperless-mac `GlassInk.hover`).
    public let glassHover: RGBAColor

    public let accent: RGBAColor
    public let accentHover: RGBAColor
    public let accentText: RGBAColor
    public let accentSoft: RGBAColor
    public let success: RGBAColor
    public let successCheckmark: RGBAColor
    public let successSoft: RGBAColor
    public let successText: RGBAColor
    /// Opaque done progress pill ("1/1") on the inverted-brightness central root node, light and dark (F6-15).
    public let pillDoneRootBg: RGBAColor
    public let pillDoneRootText: RGBAColor
    public let warn: RGBAColor
    public let warnSoft: RGBAColor
    public let danger: RGBAColor
    public let dangerSoft: RGBAColor
    public let dangerBorder: RGBAColor

    public let glassBtn: RGBAColor
    public let glassBtnHover: RGBAColor
    public let glassBtnActive: RGBAColor
    public let glassDivider: RGBAColor

    public static func palette(isDark: Bool) -> MindmapPalette { isDark ? dark : light }

    public static let light = MindmapPalette(
        canvas: RGBAColor(0xF3F3F6),
        canvasDot: RGBAColor(0x111114, 0.10),
        canvasDotMajor: RGBAColor(0x111114, 0.16),
        chromeBg: RGBAColor(0xF2F2F5),
        surface: RGBAColor(0xFFFFFF),
        surfaceHover: RGBAColor(0xF6F6F9),
        surfaceSubtle: RGBAColor(0xEBEBF0),
        pill: RGBAColor(0xECECF0),
        pillHover: RGBAColor(0xE2E2E8),
        nodeRootBg: RGBAColor(0x1C1C1E),
        nodeRootText: RGBAColor(0xFFFFFF),
        nodeBg: RGBAColor(0xFFFFFF),
        nodeBorder: RGBAColor(0x111114, 0.10),
        nodeText: RGBAColor(0x1C1C1E),
        nodeTextDone: RGBAColor(0x6E6E76),
        nodeSelectedRing: RGBAColor(0x0A6AD6),
        nodeSelectedBg: RGBAColor(0xF1F6FD),
        nodeDropBg: RGBAColor(0x0A6AD6, 0.10),
        nodeDropBorder: RGBAColor(0x0A6AD6),
        link: RGBAColor(0x6E6E76),
        linkLabelBg: RGBAColor(0xFFFFFF),
        linkLabelText: RGBAColor(0x4F4F56),
        borderSubtle: RGBAColor(0x111114, 0.08),
        borderMedium: RGBAColor(0x111114, 0.14),
        borderStrong: RGBAColor(0x111114, 0.22),
        borderControl: RGBAColor(0x8A8A92),
        text: RGBAColor(0x1C1C1E),
        textSecondary: RGBAColor(0x62626A),
        textTertiary: RGBAColor(0x6E6E76),
        textOnAccent: RGBAColor(0xFFFFFF),
        textOnGlass: RGBAColor(0x1C1C1E),
        textOnGlassSecondary: RGBAColor(0x4F4F56),
        accentOnGlass: RGBAColor(0x04489C),
        glassLens: RGBAColor(0xD5E5FA, 0.88),
        glassLensHover: RGBAColor.white(0.45).over(RGBAColor(0xD5E5FA, 0.88)),
        glassHover: RGBAColor.white(0.45),
        accent: RGBAColor(0x0A6AD6),
        accentHover: RGBAColor(0x0A5FC0),
        accentText: RGBAColor(0x0A63C9),
        accentSoft: RGBAColor(0x0A6AD6, 0.12),
        success: RGBAColor(0x16803F),
        successCheckmark: RGBAColor(0xFFFFFF),
        successSoft: RGBAColor(0x16803F, 0.12),
        successText: RGBAColor(0x15703A),
        pillDoneRootBg: RGBAColor(0xE3F0E8),
        pillDoneRootText: RGBAColor(0x15703A),
        warn: RGBAColor(0xB45309),
        warnSoft: RGBAColor(0xF59E0B, 0.16),
        danger: RGBAColor(0xC4302B),
        dangerSoft: RGBAColor(0xC4302B, 0.10),
        dangerBorder: RGBAColor(0xC4302B, 0.24),
        glassBtn: RGBAColor(0x111114, 0.05),
        glassBtnHover: RGBAColor(0x111114, 0.09),
        glassBtnActive: RGBAColor(0x111114, 0.14),
        glassDivider: RGBAColor(0x111114, 0.12)
    )

    public static let dark = MindmapPalette(
        canvas: RGBAColor(0x131315),
        canvasDot: RGBAColor(0xFFFFFF, 0.08),
        canvasDotMajor: RGBAColor(0xFFFFFF, 0.13),
        chromeBg: RGBAColor(0x151517),
        surface: RGBAColor(0x242429),
        surfaceHover: RGBAColor(0x2D2D33),
        surfaceSubtle: RGBAColor(0x313137),
        pill: RGBAColor(0x2A2A2F),
        pillHover: RGBAColor(0x35353C),
        nodeRootBg: RGBAColor(0xECECF0),
        nodeRootText: RGBAColor(0x151517),
        nodeBg: RGBAColor(0x242429),
        nodeBorder: RGBAColor(0xFFFFFF, 0.10),
        nodeText: RGBAColor(0xF5F5F7),
        nodeTextDone: RGBAColor(0x9A9AA2),
        nodeSelectedRing: RGBAColor(0x4C9BFF),
        nodeSelectedBg: RGBAColor(0x262F3D),
        nodeDropBg: RGBAColor(0x4C9BFF, 0.16),
        nodeDropBorder: RGBAColor(0x4C9BFF),
        link: RGBAColor(0x8E8E96),
        linkLabelBg: RGBAColor(0x242429),
        linkLabelText: RGBAColor(0xB4B4BB),
        borderSubtle: RGBAColor(0xFFFFFF, 0.08),
        borderMedium: RGBAColor(0xFFFFFF, 0.14),
        borderStrong: RGBAColor(0xFFFFFF, 0.22),
        borderControl: RGBAColor(0x75757D),
        text: RGBAColor(0xF5F5F7),
        textSecondary: RGBAColor(0xA8A8B0),
        textTertiary: RGBAColor(0x8E8E96),
        textOnAccent: RGBAColor(0xFFFFFF),
        textOnGlass: RGBAColor(0xF5F5F7),
        textOnGlassSecondary: RGBAColor(0xBDBDC4),
        accentOnGlass: RGBAColor(0x8AC2FF),
        glassLens: RGBAColor(0x163B66, 0.88),
        glassLensHover: RGBAColor.white(0.07).over(RGBAColor(0x163B66, 0.88)),
        glassHover: RGBAColor.white(0.07),
        accent: RGBAColor(0x0A6AD6),
        accentHover: RGBAColor(0x1A78E6),
        accentText: RGBAColor(0x4C9BFF),
        accentSoft: RGBAColor(0x4C9BFF, 0.20),
        success: RGBAColor(0x4CC27A),
        successCheckmark: RGBAColor(0x151517),
        successSoft: RGBAColor(0x4CC27A, 0.16),
        successText: RGBAColor(0x4ADE80),
        pillDoneRootBg: RGBAColor(0xE3F0E8),
        pillDoneRootText: RGBAColor(0x15703A),
        warn: RGBAColor(0xFBBF24),
        warnSoft: RGBAColor(0xFBBF24, 0.16),
        danger: RGBAColor(0xFF6B70),
        dangerSoft: RGBAColor(0xFF6B70, 0.14),
        dangerBorder: RGBAColor(0xFF6B70, 0.30),
        glassBtn: RGBAColor(0xFFFFFF, 0.06),
        glassBtnHover: RGBAColor(0xFFFFFF, 0.10),
        glassBtnActive: RGBAColor(0xFFFFFF, 0.16),
        glassDivider: RGBAColor(0xFFFFFF, 0.12)
    )
}

// MARK: - Geometry & Motion Constants (DESIGN.md section 4 & 7)

public enum DesignMetrics {
    public static let sidebarWidth: CGFloat = 232
    public static let sidebarCollapsedWidth: CGFloat = 68
    public static let sidebarToggleWidth: CGFloat = 46
    /// Vertical centre of the sidebar's first header line (window buttons; toggle in full screen), from sidebar top.
    public static let sidebarHeaderCenter: CGFloat = 27
    public static let inspectorWidth: CGFloat = 300
    public static let shellGap: CGFloat = 10
    public static let topbarHeight: CGFloat = 34
    public static let toolbarHeight: CGFloat = 38
    public static let toastHeight: CGFloat = 36

    public static let radiusPanel: CGFloat = 22
    public static let radiusRow: CGFloat = 11
    public static let radiusDialog: CGFloat = 24
    public static let radiusRootNode: CGFloat = 18
    public static let radiusBranchNode: CGFloat = 14
    public static let radiusSubNode: CGFloat = 10

    public static let gridSpacing: CGFloat = 24
    public static let minZoom: CGFloat = 0.25
    public static let maxZoom: CGFloat = 3.0
    /// Below this zoom the canvas leaves out text, check marks, pills, chips and images.
    public static let detailMinZoom: CGFloat = 0.15
    public static let zoomSteps: [CGFloat] = [0.25, 0.50, 0.75, 1.0, 1.25, 1.50, 2.0, 3.0]
}
