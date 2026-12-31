import AppKit
import MindmapCore
import QuartzCore

private extension CGFloat {
    var roundedToHalf: CGFloat { (self * 2).rounded() / 2 }
}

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
    /// The most recently used last.
    private static var recentLooks: [Look] = []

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
        // Half points: otherwise every step of an animation would get a picture of its own.
        let clampedRadius = min(radius, bounds.width / 2, bounds.height / 2).roundedToHalf
        let height = bounds.height.roundedToHalf
        let isCapsule = GlassEdgeStyle.isCapsule(radius: clampedRadius, height: height)
        let next = Look(
            radius: clampedRadius,
            capsuleHeight: isCapsule ? height : 0,
            height: isCapsule ? height : min(height, 100),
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
        if let known = pictures[look] {
            recentLooks.removeAll { $0 == look }
            recentLooks.append(look)
            return known
        }
        guard let picture = draw(look, slice) else { return nil }
        if recentLooks.count >= 80 { pictures[recentLooks.removeFirst()] = nil }
        pictures[look] = picture
        recentLooks.append(look)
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
/// Uses one `NSVisualEffectView` with a tint layer and cached 9-slice edge.
final class GlassSurfaceView: NSView {
    private let clipView = NSView()
    private let effectView = NSVisualEffectView()
    private let tintLayer = CALayer()
    private let edgeHostLayer = CALayer()
    private var edge: GlassEdge?
    private var observer: GlassObserver?

    let kind: GlassKind
    let blending: NSVisualEffectView.BlendingMode
    let shadowStyle: GlassShadow
    let clipsEdgeToBounds: Bool
    let contentContainer = NSView()

    var cornerRadius: CGFloat {
        didSet {
            guard cornerRadius != oldValue else { return }
            clipView.layer?.cornerRadius = cornerRadius
            if clipsEdgeToBounds { edgeHostLayer.cornerRadius = cornerRadius }
            applyBlending()
            needsLayout = true
        }
    }

    init(
        kind: GlassKind,
        blending: NSVisualEffectView.BlendingMode = .withinWindow,
        shadow: GlassShadow = .panel,
        cornerRadius: CGFloat,
        clipsEdgeToBounds: Bool = false
    ) {
        self.kind = kind
        self.blending = blending
        self.shadowStyle = shadow
        self.cornerRadius = cornerRadius
        self.clipsEdgeToBounds = clipsEdgeToBounds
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
        effectView.wantsLayer = true
        clipView.addSubview(effectView)

        tintLayer.stopImplicitAnimations()
        effectView.layer?.addSublayer(tintLayer)

        contentContainer.wantsLayer = true
        clipView.addSubview(contentContainer)

        // Constraints instead of frames: toolbar and toast get their width from their content, and
        // content never has to fit into a zero-sized container during the first layout pass.
        for (view, host) in [(clipView, self), (effectView, clipView), (contentContainer, clipView)] as [(NSView, NSView)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                view.topAnchor.constraint(equalTo: host.topAnchor),
                view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
            ])
        }

        if clipsEdgeToBounds {
            edgeHostLayer.stopImplicitAnimations()
            edgeHostLayer.cornerRadius = cornerRadius
            edgeHostLayer.cornerCurve = .continuous
            edgeHostLayer.masksToBounds = true
            edgeHostLayer.zPosition = 2
            layer?.addSublayer(edgeHostLayer)
            edge = GlassEdge(on: edgeHostLayer)
        } else {
            edge = GlassEdge(on: layer)
        }

        applyBlending()
        observer = GlassObserver { [weak self] in self?.applyAppearance() }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    var showsMaterial: Bool { !effectView.isHidden && !isHidden }

    override func layout() {
        super.layout()
        if !clipsEdgeToBounds {
            letOverflow()
        }
        tintLayer.frame = bounds
        if clipsEdgeToBounds {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            edgeHostLayer.frame = bounds
            CATransaction.commit()
        }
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

    private func applyBlending() {
        effectView.blendingMode = blending
        effectView.state = (blending == .behindWindow) ? .followsWindowActiveState : .active
        effectView.maskImage = (blending == .behindWindow) ? Self.roundedMask(radius: cornerRadius) : nil
    }

    private static var roundedMasks: [CGFloat: NSImage] = [:]

    private static func roundedMask(radius: CGFloat) -> NSImage {
        if let known = roundedMasks[radius] { return known }
        let side = 2 * radius + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        roundedMasks[radius] = image
        return image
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

// MARK: - Shared Topbar Backdrop (non-flipped, matching window.contentView!)

/// Shares a single `NSVisualEffectView` across both topbar capsules so the app never exceeds 5 materials.
/// Stays non-flipped (`isFlipped == false`) just like `window.contentView` so mask coordinates align 1:1.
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

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setCapsules(_ exactRects: [NSRect]) {
        let rects = exactRects.map {
            NSRect(
                x: $0.minX.roundedToHalf, y: $0.minY.roundedToHalf, width: $0.width.roundedToHalf, height: $0.height.roundedToHalf
            )
        }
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

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateMask()
    }

    /// A finished picture. With a drawing block, AppKit would draw the mask again whenever it needs it.
    private func updateMask() {
        guard !effectView.isHidden, bounds.width > 0, bounds.height > 0 else { return }
        let size = bounds.size
        let scale = window?.backingScaleFactor ?? 2
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        // The context is not flipped, just like this view.
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        context.setFillColor(RGBAColor.black(1).cgColor)
        for rect in capsuleRects where rect.width > 0 && rect.height > 0 {
            let radius = min(rect.width, rect.height) / 2
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        context.fillPath()
        guard let picture = context.makeImage() else { return }
        effectView.maskImage = NSImage(cgImage: picture, size: size)
    }
}

/// Topbar capsule drawing its tint and 9-slice edge while relying on `GlassBackdropView` for blur.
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

/// For `EfficiencyProbe`.
extension GlassEdge {
    static var cachedPictures: (count: Int, bytes: Int) {
        (pictures.count, pictures.values.reduce(0) { $0 + $1.bytesPerRow * $1.height })
    }
}
