import AppKit
import MindmapCore
import QuartzCore

// MARK: - Appearance Mode

enum AppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Hell"
        case .dark: return "Dunkel"
        }
    }

    var nextMode: AppearanceMode {
        switch self {
        case .system: return .light
        case .light: return .dark
        case .dark: return .system
        }
    }
}

// MARK: - Color Bridging (macOS 10.15 dynamicProvider)

extension RGBAColor {
    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: CGFloat(alpha)
        )
    }

    var cgColor: CGColor {
        nsColor.cgColor
    }
}

enum MindmapTheme {
    static func isDark(_ appearance: NSAppearance?) -> Bool {
        let app = appearance ?? NSApp.effectiveAppearance
        return app.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    static func palette(for appearance: NSAppearance?) -> MindmapPalette {
        MindmapPalette.palette(isDark: isDark(appearance))
    }

    static func branchTokens(for color: NodeColorId, appearance: NSAppearance?) -> BranchColorTokens {
        BranchColorTokens.tokens(for: color, isDark: isDark(appearance))
    }

    static func dynamicColor(
        name: String,
        _ keyPath: KeyPath<MindmapPalette, RGBAColor>
    ) -> NSColor {
        NSColor(name: NSColor.Name(name)) { appearance in
            MindmapPalette.palette(isDark: isDark(appearance))[keyPath: keyPath].nsColor
        }
    }

    static let canvas = dynamicColor(name: "mmCanvas", \.canvas)
    static let surface = dynamicColor(name: "mmSurface", \.surface)
    static let surfaceHover = dynamicColor(name: "mmSurfaceHover", \.surfaceHover)
    static let pill = dynamicColor(name: "mmPill", \.pill)
    static let text = dynamicColor(name: "mmText", \.text)
    static let textSecondary = dynamicColor(name: "mmTextSecondary", \.textSecondary)
    static let textOnGlass = dynamicColor(name: "mmTextOnGlass", \.textOnGlass)
    static let textOnGlassSecondary = dynamicColor(name: "mmTextOnGlassSecondary", \.textOnGlassSecondary)
    static let accent = dynamicColor(name: "mmAccent", \.accent)
    static let accentText = dynamicColor(name: "mmAccentText", \.accentText)
    static let success = dynamicColor(name: "mmSuccess", \.success)
    static let warn = dynamicColor(name: "mmWarn", \.warn)
    static let danger = dynamicColor(name: "mmDanger", \.danger)
    static let borderSubtle = dynamicColor(name: "mmBorderSubtle", \.borderSubtle)
    static let borderMedium = dynamicColor(name: "mmBorderMedium", \.borderMedium)
}

// MARK: - Catalina-safe NSBezierPath -> CGPath Conversion

extension NSBezierPath {
    /// Converts an `NSBezierPath` into a `CGPath` safely on macOS 10.15 Catalina
    /// (since `NSBezierPath.cgPath` was only added in macOS 14).
    func toCGPath() -> CGPath {
        let path = CGMutablePath()
        var points = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<elementCount {
            let kind = element(at: index, associatedPoints: &points)
            switch kind {
            case .moveTo:
                path.move(to: points[0])
            case .lineTo:
                path.addLine(to: points[0])
            case .curveTo:
                path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .closePath:
                path.closeSubpath()
            default:
                // `.quadraticCurveTo` exists only since macOS 14 and is never created here.
                break
            }
        }
        return path
    }
}

// MARK: - Catalina Overflow Helper (matches paperless-mac/Theme/Overflow.swift)

extension NSView {
    /// Lets shadows, light edges and focus rings render outside ancestor bounds on macOS 10.15–13.
    func letOverflow() {
        stopCutting()
        var parent = superview
        for _ in 0..<6 {
            guard let view = parent,
                  view !== window?.contentView,
                  !(view is NSClipView),
                  !(view is NSScrollView) else {
                return
            }
            if view.layer == nil { view.wantsLayer = true }
            guard let layer = view.layer, layer.cornerRadius == 0 else { return }
            view.stopCutting()
            parent = view.superview
        }
    }

    private func stopCutting() {
        if clipsToBounds { clipsToBounds = false }
        if let layer = layer, layer.masksToBounds { layer.masksToBounds = false }
    }
}

// MARK: - CALayer Helpers

extension CALayer {
    private static let noActions: [String: CAAction] = {
        let keys = [
            "bounds", "position", "contents", "contentsCenter", "contentsScale",
            "backgroundColor", "cornerRadius", "hidden", "opacity", "sublayers",
            "onOrderIn", "onOrderOut", "shadowOpacity", "shadowPath"
        ]
        return Dictionary(uniqueKeysWithValues: keys.map { ($0, NSNull() as CAAction) })
    }()

    func stopImplicitAnimations() {
        actions = Self.noActions
    }
}

// MARK: - Glass Environment & Live Accessibility Observation

final class GlassEnvironment: NSObject {
    static let shared = GlassEnvironment()
    static let didChangeNotification = Notification.Name("MindmapGlassModeDidChange")

    private static let glassWantedKey = "de.cvl.mindmap-mac.glassWanted"

    private(set) var mode: GlassMode = .glass
    var isHighContrast: Bool { mode == .highContrast }

    var isWanted: Bool {
        didSet {
            if isWanted != oldValue {
                UserDefaults.standard.set(isWanted, forKey: Self.glassWantedKey)
                update()
            }
        }
    }

    var forcedMode: GlassMode? {
        didSet {
            if forcedMode != oldValue { update() }
        }
    }

    static var isMotionReduced: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private override init() {
        if UserDefaults.standard.object(forKey: Self.glassWantedKey) != nil {
            self.isWanted = UserDefaults.standard.bool(forKey: Self.glassWantedKey)
        } else {
            self.isWanted = true
        }
        super.init()
        mode = computeMode()
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemAccessibilityChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    private func computeMode() -> GlassMode {
        forcedMode ?? GlassMode.resolve(
            isWanted: isWanted,
            reducesTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increasesContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }

    @objc private func systemAccessibilityChanged() {
        update()
    }

    private func update() {
        let next = computeMode()
        guard next != mode else { return }
        mode = next
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

final class GlassObserver {
    private let token: NSObjectProtocol

    init(_ handler: @escaping () -> Void) {
        token = NotificationCenter.default.addObserver(
            forName: GlassEnvironment.didChangeNotification,
            object: nil,
            queue: .main
        ) { _ in handler() }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
