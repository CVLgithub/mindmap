import AppKit
import MindmapCore
import QuartzCore

// MARK: - 9-Slice Cached Glass Edge (rim, inner glow, hairline, two-part shadow)

final class GlassEdge {
    private struct Look: Hashable {
        let radius: CGFloat
        let capsuleHeight: CGFloat
        let height: CGFloat
        let shadow: GlassShadow
        let mode: GlassMode
        let isDark: Bool
        let isTinted: Bool
        let scale: CGFloat
    }

    private static var pictures: [Look: CGImage] = [:]

    let layer = CALayer()
    private var look: Look?
    private var bounds: CGRect = .null

    init(on host: CALayer?) {
        layer.stopImplicitAnimations()
        layer.anchorPoint = .zero
        layer.zPosition = 2
        host?.addSublayer(layer)
    }

    func update(
        bounds: CGRect,
        radius: CGFloat,
        shadow: GlassShadow,
        mode: GlassMode,
        isDark: Bool,
        isTinted: Bool = false,
        scale: CGFloat
    ) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let clampedRadius = min(radius, bounds.width / 2, bounds.height / 2)
        let isCapsule = GlassEdgeStyle.isCapsule(radius: clampedRadius, height: bounds.height)
        let next = Look(
            radius: clampedRadius,
            capsuleHeight: isCapsule ? bounds.height : 0,
            height: isCapsule ? bounds.height : min(bounds.height, 100),
            shadow: shadow,
            mode: mode,
            isDark: isDark,
            isTinted: isTinted,
            scale: max(1, scale)
        )
        guard next != look || bounds != self.bounds else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if next != look {
            let slice = GlassEdgeSlice.compute(radius: next.radius, height: next.height, shadow: shadow, scale: next.scale)
            layer.contents = Self.picture(of: next, slice)
            layer.contentsScale = next.scale
            layer.contentsCenter = slice.center
            look = next
        }
        self.bounds = bounds
        layer.frame = bounds.insetBy(dx: -shadow.margin, dy: -shadow.margin)
        CATransaction.commit()
    }

    private static func picture(of look: Look, _ slice: GlassEdgeSlice) -> CGImage? {
        if let known = pictures[look] { return known }
        guard let picture = draw(look, slice) else { return nil }
        if pictures.count > 80 { pictures.removeAll() }
        pictures[look] = picture
        return picture
    }

    private static func draw(_ look: Look, _ slice: GlassEdgeSlice) -> CGImage? {
        let scale = look.scale
        let pixelW = max(1, Int((slice.size.width * scale).rounded()))
        let pixelH = max(1, Int((slice.size.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: pixelW,
                  height: pixelH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        context.scaleBy(x: scale, y: scale)
        let style = GlassEdgeStyle.edge(isDark: look.isDark, mode: look.mode, isTinted: look.isTinted)
        let all = CGRect(origin: .zero, size: slice.size)

        func outline(_ inset: CGFloat) -> CGPath {
            let rect = slice.shape.insetBy(dx: inset, dy: inset)
            let r = max(0, min(look.radius - inset, rect.width / 2, rect.height / 2))
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        }

        let aside = 2 * slice.size.width + 100
        func shadow(of path: CGPath, offset: CGFloat, blur: CGFloat, color: RGBAColor) {
            context.saveGState()
            context.setShadow(
                offset: CGSize(width: -aside * scale, height: -offset * scale),
                blur: blur * scale,
                color: color.cgColor
            )
            context.translateBy(x: aside, y: 0)
            context.setFillColor(RGBAColor.black(1).cgColor)
            context.addPath(path)
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }

        let shape = outline(0)

        // Outer shadow + hairline
        context.saveGState()
        context.addRect(all)
        context.addPath(shape)
        context.clip(using: .evenOdd)
        for part in [look.shadow.depth, look.shadow.contact] {
            shadow(of: shape, offset: part.offset, blur: part.blur, color: .black(part.opacity(isDark: look.isDark)))
        }
        context.addPath(outline(-GlassEdgeStyle.hairlineWidth))
        context.setFillColor(style.hairline.cgColor)
        context.fillPath()
        context.restoreGState()

        // Inner light glow
        if style.glow.alpha > 0 {
            let inner = outline(GlassEdgeStyle.rimWidth)
            context.saveGState()
            context.addPath(inner)
            context.clip()
            let surroundings = CGMutablePath()
            surroundings.addRect(all.insetBy(dx: -20, dy: -20))
            surroundings.addPath(inner)
            shadow(of: surroundings, offset: 0, blur: GlassEdgeStyle.glowWidth, color: style.glow)
            context.restoreGState()
        }

        // Top-to-bottom specular rim
        context.saveGState()
        context.addPath(shape)
        context.addPath(outline(GlassEdgeStyle.rimWidth))
        context.clip(using: .evenOdd)
        let height = slice.shape.height
        let stops = style.stops(height: height, reach: GlassEdgeStyle.reach(radius: look.radius, height: height))
        if let gradient = CGGradient(
            colorsSpace: space,
            colors: stops.map { $0.color.cgColor } as CFArray,
            locations: stops.map { CGFloat($0.location) }
        ) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: slice.shape.maxY),
                end: CGPoint(x: 0, y: slice.shape.minY),
                options: []
            )
        }
        context.restoreGState()

        return context.makeImage()
    }
}

// MARK: - GlassSurfaceView (NSVisualEffectView + Tint + Edge + letOverflow)

/// Single floating glass surface following DESIGN.md §7.2 & GLASS-DESIGN.md.
/// Uses one `NSVisualEffectView` (`.withinWindow`, `.active`) with a tint layer and cached 9-slice edge.
final class GlassSurfaceView: NSView {
    private let clipView = NSView()
    private let effectView = NSVisualEffectView()
    private let tintLayer = CALayer()
    private var edge: GlassEdge?
    private var observer: GlassObserver?

    let kind: GlassKind
    let shadowStyle: GlassShadow
    let contentContainer = NSView()

    var cornerRadius: CGFloat {
        didSet {
            guard cornerRadius != oldValue else { return }
            clipView.layer?.cornerRadius = cornerRadius
            needsLayout = true
        }
    }

    init(
        kind: GlassKind,
        shadow: GlassShadow = .panel,
        cornerRadius: CGFloat
    ) {
        self.kind = kind
        self.shadowStyle = shadow
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = false

        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = cornerRadius
        clipView.layer?.cornerCurve = .continuous
        clipView.layer?.masksToBounds = true
        addSubview(clipView)

        switch kind {
        case .bar: effectView.material = .hudWindow
        case .panel: effectView.material = .sidebar
        case .sheet: effectView.material = .popover
        }
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        effectView.wantsLayer = true
        clipView.addSubview(effectView)

        tintLayer.stopImplicitAnimations()
        effectView.layer?.addSublayer(tintLayer)

        contentContainer.wantsLayer = true
        clipView.addSubview(contentContainer)

        edge = GlassEdge(on: layer)
        observer = GlassObserver { [weak self] in self?.applyAppearance() }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    var showsMaterial: Bool { !effectView.isHidden && !isHidden }

    override func layout() {
        super.layout()
        letOverflow()
        clipView.frame = bounds
        effectView.frame = clipView.bounds
        tintLayer.frame = effectView.bounds
        contentContainer.frame = clipView.bounds
        updateEdge()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAppearance()
        needsLayout = true
    }

    private func applyAppearance() {
        let mode = GlassEnvironment.shared.mode
        let isDark = MindmapTheme.isDark(effectiveAppearance)
        let ground = kind.ground(isDark: isDark, mode: mode).cgColor
        effectView.isHidden = !mode.isTranslucent
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintLayer.backgroundColor = ground
        clipView.layer?.backgroundColor = mode.isTranslucent ? nil : ground
        CATransaction.commit()
        updateEdge()
    }

    private func updateEdge() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        edge?.update(
            bounds: bounds,
            radius: cornerRadius,
            shadow: shadowStyle,
            mode: GlassEnvironment.shared.mode,
            isDark: MindmapTheme.isDark(effectiveAppearance),
            scale: window?.backingScaleFactor ?? 2
        )
    }
}

// MARK: - Shared Topbar Backdrop (one NSVisualEffectView masked to all topbar capsules)

/// Shares a single `NSVisualEffectView` across both topbar capsules so the app never exceeds 5 materials.
final class GlassBackdropView: NSView {
    private let effectView = NSVisualEffectView()
    private var observer: GlassObserver?
    private var capsuleRects: [NSRect] = []
    private var cachedSize: NSSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        effectView.material = .hudWindow
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        effectView.wantsLayer = true
        addSubview(effectView)
        observer = GlassObserver { [weak self] in self?.applyAppearance() }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setCapsules(_ rects: [NSRect]) {
        guard rects != capsuleRects || bounds.size != cachedSize else { return }
        capsuleRects = rects
        cachedSize = bounds.size
        updateMask()
    }

    override func layout() {
        super.layout()
        effectView.frame = bounds
        if bounds.size != cachedSize {
            cachedSize = bounds.size
            updateMask()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        let mode = GlassEnvironment.shared.mode
        effectView.isHidden = !mode.isTranslucent
        updateMask()
    }

    private func updateMask() {
        guard !effectView.isHidden, bounds.width > 0, bounds.height > 0 else { return }
        let rects = capsuleRects
        let size = bounds.size
        effectView.maskImage = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            for r in rects where r.width > 0 && r.height > 0 {
                let radius = r.height / 2
                NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            }
            return true
        }
    }
}

/// Topbar capsule that draws its tint and cached 9-slice edge while relying on `GlassBackdropView` for blur.
final class TopbarCapsuleView: NSView {
    private let fillLayer = CALayer()
    private var edge: GlassEdge?
    private var observer: GlassObserver?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        fillLayer.stopImplicitAnimations()
        fillLayer.cornerCurve = .continuous
        layer?.addSublayer(fillLayer)

        edge = GlassEdge(on: layer)
        observer = GlassObserver { [weak self] in self?.applyAppearance() }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        letOverflow()
        let radius = bounds.height / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.frame = bounds
        fillLayer.cornerRadius = radius
        CATransaction.commit()
        edge?.update(
            bounds: bounds,
            radius: radius,
            shadow: .bar,
            mode: GlassEnvironment.shared.mode,
            isDark: MindmapTheme.isDark(effectiveAppearance),
            scale: window?.backingScaleFactor ?? 2
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        let mode = GlassEnvironment.shared.mode
        let isDark = MindmapTheme.isDark(effectiveAppearance)
        let ground = GlassKind.bar.ground(isDark: isDark, mode: mode).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.backgroundColor = ground
        CATransaction.commit()
        needsLayout = true
    }
}

// MARK: - Tinted Button on Glass (NEVER glass on glass!)

/// Button sitting on a glass surface. Uses subtle tint (`--mm-glass-btn-*`), never its own NSVisualEffectView.
final class GlassActionButton: NSButton {
    enum Style {
        case subtle
        case primaryAccent
        case dangerAccent
    }

    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private let iconView = NSImageView()
    private let labelField = NSTextField(labelWithString: "")
    private var buttonStyle: Style = .subtle
    private var isSelectedState: Bool = false

    var cornerRadius: CGFloat = 15 {
        didSet {
            layer?.cornerRadius = cornerRadius
        }
    }

    init(
        icon: VectorIcon? = nil,
        title: String? = nil,
        tooltip: String? = nil,
        style: Style = .subtle,
        target: AnyObject?,
        action: Selector?
    ) {
        self.buttonStyle = style
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.isBordered = false
        self.title = ""
        self.focusRingType = .none
        self.toolTip = tooltip
        self.wantsLayer = true
        self.layer?.cornerRadius = cornerRadius
        self.layer?.cornerCurve = .continuous

        if let icon = icon {
            iconView.image = VectorIcons.image(icon, size: 15)
            iconView.imageScaling = .scaleNone
            iconView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(iconView)
        }

        if let title = title, !title.isEmpty {
            labelField.stringValue = title
            labelField.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            labelField.lineBreakMode = .byTruncatingTail
            labelField.translatesAutoresizingMaskIntoConstraints = false
            addSubview(labelField)
        }

        setupConstraints(hasIcon: icon != nil, hasTitle: title?.isEmpty == false)
        if let tip = tooltip {
            setAccessibilityLabel(tip)
        } else if let title = title {
            setAccessibilityLabel(title)
        }
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func setIcon(_ icon: VectorIcon, size: CGFloat = 15) {
        iconView.image = VectorIcons.image(icon, size: size)
        applyColors()
    }

    func setButtonTitle(_ title: String) {
        labelField.stringValue = title
        applyColors()
    }

    func setActive(_ active: Bool) {
        isSelectedState = active
        applyColors()
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.42
            applyColors()
        }
    }

    private func setupConstraints(hasIcon: Bool, hasTitle: Bool) {
        if hasIcon && hasTitle {
            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                labelField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
                labelField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                labelField.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        } else if hasIcon {
            NSLayoutConstraint.activate([
                iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        } else if hasTitle {
            NSLayoutConstraint.activate([
                labelField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                labelField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                labelField.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        // Explicit bounds tracking area (never .inVisibleRect with letOverflow).
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled else { return }
        isHovered = true
        applyColors()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        switch buttonStyle {
        case .subtle:
            let bg: RGBAColor
            if isSelectedState {
                bg = palette.glassBtnActive
            } else if isHovered {
                bg = palette.glassBtnHover
            } else {
                bg = RGBAColor(0x000000, 0)
            }
            layer?.backgroundColor = bg.cgColor
            let fg = palette.textOnGlass.nsColor
            iconView.contentTintColor = fg
            labelField.textColor = fg

        case .primaryAccent:
            layer?.backgroundColor = (isHovered ? palette.accentHover : palette.accent).cgColor
            let fg = palette.textOnAccent.nsColor
            iconView.contentTintColor = fg
            labelField.textColor = fg

        case .dangerAccent:
            layer?.backgroundColor = (isHovered ? palette.danger.withAlpha(0.88) : palette.danger).cgColor
            let fg = palette.textOnAccent.nsColor
            iconView.contentTintColor = fg
            labelField.textColor = fg
        }
    }
}

// MARK: - Glass Count Verification Helper (max 5 NSVisualEffectView simultaneously)

enum GlassBudgetCheck {
    static func countVisibleMaterials(in view: NSView) -> Int {
        guard !view.isHidden, view.alphaValue > 0.01 else { return 0 }
        var total = 0
        if view is NSVisualEffectView {
            total += 1
        }
        for sub in view.subviews {
            total += countVisibleMaterials(in: sub)
        }
        return total
    }
}
