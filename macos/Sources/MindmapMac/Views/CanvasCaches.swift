import AppKit
import MindmapCore

/// Prepared texts and images of the canvas. None of them depends on where the map is scrolled to.
final class CanvasCaches {
    /// Pixels of an attached image of 144 x 74 points at 100 % and at 300 %, both on a Retina display.
    static let smallThumbnail = CGSize(width: 288, height: 148)
    static let largeThumbnail = CGSize(width: 864, height: 444)

    /// Nodes that were drawn while their image was not loaded yet.
    var nodesWithoutImage: Set<String> = []

    private var texts: [String: NodeText] = [:]
    private var labels: [CanvasLabel.Key: CanvasLabel] = [:]
    private var dots: DotTile?
    private let thumbnails: NSCache<NSString, Thumbnail> = {
        let cache = NSCache<NSString, Thumbnail>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    /// The same for all canvases: three corner radii in light and dark.
    private static var shadows: [ShadowImage.Key: ShadowImage] = [:]

    /// For another map.
    func removeTexts() {
        texts.removeAll()
        labels.removeAll()
        nodesWithoutImage.removeAll()
    }

    /// For another server.
    func removeImages() {
        thumbnails.removeAllObjects()
        nodesWithoutImage.removeAll()
    }

    /// Memory is getting short. Nodes that still wait for their image go on waiting.
    func releaseMemory() {
        texts.removeAll()
        labels.removeAll()
        thumbnails.removeAllObjects()
    }

    /// Drops the texts of deleted nodes once there are many of them.
    func trim(to scene: CanvasScene) {
        guard texts.count > scene.items.count * 2 + 200 else { return }
        texts = texts.filter { scene.index(of: $0.key) != nil }
    }

    /// The key holds everything the text depends on, colors included, so nothing has to be cleared when the
    /// appearance or the document changes.
    func text(_ key: NodeText.Key, for nodeId: String) -> NodeText {
        if let known = texts[nodeId], known.key == key { return known }
        let text = NodeText(key)
        texts[nodeId] = text
        return text
    }

    func label(_ text: String, style: CanvasLabel.Style, color: ResolvedColor) -> CanvasLabel {
        let key = CanvasLabel.Key(text: text, style: style, color: color.value)
        if let known = labels[key] { return known }
        if labels.count > 4000 { labels.removeAll() }
        let label = CanvasLabel(text, style: style, color: color.ns)
        labels[key] = label
        return label
    }

    func badgeLabel(for item: CanvasScene.Item, theme: CanvasTheme) -> CanvasLabel {
        label("+\(item.hiddenCount)", style: .badge, color: theme.branch(item.color ?? .slate).text)
    }

    func dotTile(step: CGFloat, zoom: CGFloat, scale: CGFloat, theme: CanvasTheme, colorSpace: CGColorSpace?) -> DotTile {
        if let known = dots, known.matches(step: step, scale: scale, isDark: theme.isDark, colorSpace: colorSpace) { return known }
        let tile = DotTile(step: step, zoom: zoom, scale: scale, theme: theme, colorSpace: colorSpace)
        dots = tile
        return tile
    }

    func shadow(theme: CanvasTheme, radius: CGFloat) -> ShadowImage {
        let key = ShadowImage.Key(radius: radius, isDark: theme.isDark)
        if let known = Self.shadows[key] { return known }
        // Only unusually small nodes have other radii than the three regular ones
        if Self.shadows.count > 32 { Self.shadows.removeAll() }
        let image = ShadowImage(theme: theme, radius: radius)
        Self.shadows[key] = image
        return image
    }

    /// A small copy of an attached image. Scaling a photo of many megapixels in every frame is slow.
    /// `image` is only asked for a size that is not there yet. While it has nothing, the other size has to do
    /// and `isFinal` is false.
    func thumbnail(key: String, pixelSize: CGSize, image: () -> NSImage?) -> (image: CGImage?, isFinal: Bool) {
        let entry = thumbnails.object(forKey: key as NSString) ?? Thumbnail()
        let isLarge = pixelSize.width > Self.smallThumbnail.width || pixelSize.height > Self.smallThumbnail.height
        if let known = isLarge ? entry.large : entry.small { return (known, true) }
        guard let source = image() else { return (entry.small ?? entry.large, false) }
        let made = Thumbnail.render(source, maxSize: isLarge ? Self.largeThumbnail : Self.smallThumbnail)
        if isLarge { entry.large = made } else { entry.small = made }
        thumbnails.setObject(entry, forKey: key as NSString, cost: entry.cost)
        return (made, true)
    }
}

private final class Thumbnail {
    var small: CGImage?
    var large: CGImage?
    var cost: Int { [small, large].compactMap { $0 }.reduce(0) { $0 + $1.bytesPerRow * $1.height } }

    static func render(_ image: NSImage, maxSize: CGSize) -> CGImage? {
        let fitted = PixelSize.aspectFit(
            imageWidth: Double(image.size.width),
            imageHeight: Double(image.size.height),
            in: CanvasRect(left: 0, top: 0, right: Double(maxSize.width), bottom: Double(maxSize.height))
        )
        let width = max(1, Int(fitted.width.rounded()))
        let height = max(1, Int(fitted.height.rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        ctx.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

// MARK: - Text

private enum CanvasFonts {
    static let node: [NSFont] = [
        .systemFont(ofSize: 21, weight: .semibold), .systemFont(ofSize: 17, weight: .semibold), .systemFont(ofSize: 16, weight: .regular)
    ]
    static let formula: [NSFont] = node.map { NSFontManager.shared.convert($0, toHaveTrait: .italicFontMask) }

    static let wrapped = paragraph(.byWordWrapping, .left)
    static let wrappedCentered = paragraph(.byWordWrapping, .center)
    static let truncated = paragraph(.byTruncatingTail, .natural)

    private static func paragraph(_ mode: NSLineBreakMode, _ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = mode
        style.alignment = alignment
        return style
    }
}

/// Text of a node with converted formulas and its measured height.
final class NodeText {
    struct Key: Equatable {
        var text: String
        /// 0 for the root, 1 for main branches, 2 for everything below
        var depth: Int
        var color: RGBAColor
        var errorColor: RGBAColor
        var isCentered: Bool
        var width: CGFloat
        var height: CGFloat
    }

    let key: Key
    let attributed: NSAttributedString
    let height: CGFloat
    let hasDisplayMath: Bool
    let hasError: Bool

    init(_ key: Key) {
        self.key = key
        let baseFont = CanvasFonts.node[key.depth]
        let baseFormulaFont = CanvasFonts.formula[key.depth]
        let paragraph = key.isCentered ? CanvasFonts.wrappedCentered : CanvasFonts.wrapped
        let segments = MathSupport.parseMathSegments(key.text)
        let hasMath = segments.contains(where: { $0.isMath })

        func build(font: NSFont, formulaFont: NSFont) -> (NSAttributedString, Bool, Bool) {
            func part(_ string: String, _ font: NSFont, _ color: RGBAColor) -> NSAttributedString {
                NSAttributedString(string: string, attributes: [
                    .font: font, .foregroundColor: color.nsColor, .paragraphStyle: paragraph
                ])
            }
            var hasDisplayMath = false
            var hasError = false
            if hasMath {
                let built = NSMutableAttributedString(string: "")
                for segment in segments {
                    switch segment {
                    case .text(let string):
                        built.append(part(string, font, key.color))
                    case .inlineMath(let latex), .displayMath(let latex):
                        if case .displayMath = segment { hasDisplayMath = true }
                        if MathSupport.validateLatex(latex) == nil {
                            built.append(part(MathSupport.renderMath(latex) ?? segment.raw, formulaFont, key.color))
                        } else {
                            hasError = true
                            built.append(part(segment.raw, formulaFont, key.errorColor))
                        }
                    }
                }
                return (built, hasDisplayMath, hasError)
            }
            return (part(key.text, font, key.color), false, false)
        }

        var (built, hasDisplayMath, hasError) = build(font: baseFont, formulaFont: baseFormulaFont)
        var measured = built.boundingRect(
            with: NSSize(width: key.width, height: key.height + 48),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        // Safety net for unexpectedly narrow boxes (e.g. wide glyphs or foreign-font sizes): step the font
        // down gently instead of silently clipping the last line off the bottom of the node box.
        if ceil(measured.height) > key.height {
            let weight: NSFont.Weight = key.depth <= 1 ? .semibold : .regular
            for scale in [CGFloat(0.92), 0.85, 0.78, 0.70] {
                let size = max(11, (baseFont.pointSize * scale).rounded(.down))
                let smaller = NSFont.systemFont(ofSize: size, weight: weight)
                let smallerFormula = hasMath
                    ? NSFontManager.shared.convert(smaller, toHaveTrait: .italicFontMask)
                    : smaller
                let candidate = build(font: smaller, formulaFont: smallerFormula)
                let candidateRect = candidate.0.boundingRect(
                    with: NSSize(width: key.width, height: key.height + 48),
                    options: [.usesLineFragmentOrigin, .usesFontLeading]
                )
                built = candidate.0
                hasDisplayMath = candidate.1
                hasError = candidate.2
                measured = candidateRect
                if ceil(measured.height) <= key.height { break }
            }
        }

        self.attributed = built
        self.hasDisplayMath = hasDisplayMath
        self.hasError = hasError
        height = min(key.height, ceil(measured.height))
    }
}

/// Short text on one line: pills, badges and chips.
final class CanvasLabel {
    enum Style {
        case pill, badge, link, chip, error, placeholder

        var font: NSFont {
            switch self {
            case .pill: return .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            case .badge: return .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            case .link: return .systemFont(ofSize: 12, weight: .medium)
            case .chip, .placeholder: return .systemFont(ofSize: 11, weight: .medium)
            case .error: return .systemFont(ofSize: 10, weight: .semibold)
            }
        }
    }

    struct Key: Hashable {
        let text: String
        let style: Style
        let color: RGBAColor
    }

    let size: CGSize
    private let attributed: NSAttributedString

    init(_ text: String, style: Style, color: NSColor) {
        var attributes: [NSAttributedString.Key: Any] = [.font: style.font, .foregroundColor: color]
        if case .chip = style { attributes[.paragraphStyle] = CanvasFonts.truncated }
        attributed = NSAttributedString(string: text, attributes: attributes)
        size = attributed.size()
    }

    func draw(in rect: CGRect) { attributed.draw(in: rect) }

    func draw(at point: CGPoint) { draw(in: CGRect(origin: point, size: size)) }

    func draw(centeredIn rect: CGRect) {
        draw(at: CGPoint(x: rect.minX + (rect.width - size.width) / 2, y: rect.minY + (rect.height - size.height) / 2))
    }
}

// MARK: - Images

/// Shadow of a rounded box as an image that is stretched in the middle.
final class ShadowImage {
    struct Key: Hashable {
        let radius: CGFloat
        let isDark: Bool
    }

    /// Two pixels per point are enough at any zoom, a blurred edge has no fine detail.
    private static let density: CGFloat = 2
    /// Space for the shadow around the box.
    private static let outset: CGFloat = 12

    /// Part of the image, from the edge of the shadow to where only straight edges follow.
    private let corner: CGFloat
    /// Rows from top to bottom as on screen, three images each. The middle one lies behind the box.
    private var slices: [CGImage?] = []

    init(theme: CanvasTheme, radius: CGFloat) {
        let density = Self.density
        let outset = Self.outset
        corner = ceil(outset + radius + theme.shadowBlur)
        let middle: CGFloat = 2
        let side = corner * 2 + middle
        let pixels = Int(side * density)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return }

        // The box itself lies outside of the image, only its shadow falls into it.
        // Because `slices` reverses the rows and `ctx.draw` flips each slice on the flipped canvas,
        // a positive offset here places the shadow below the box on screen.
        let distance = side * 2 * density
        ctx.setShadow(
            offset: CGSize(width: distance, height: theme.shadowOffset * density),
            blur: theme.shadowBlur * density,
            color: theme.shadow.cg
        )
        let box = CGRect(
            x: outset * density - distance, y: outset * density,
            width: (side - outset * 2) * density, height: (side - outset * 2) * density
        )
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: radius * density, cornerHeight: radius * density, transform: nil))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fillPath()
        guard let image = ctx.makeImage() else { return }

        // `cropping` counts from the top of the image, which is the bottom on the canvas
        let starts = [0, corner * density, (corner + middle) * density]
        let lengths = [corner * density, middle * density, corner * density]
        for row in [2, 1, 0] {
            for column in 0..<3 {
                slices.append(row == 1 && column == 1 ? nil : image.cropping(to: CGRect(
                    x: starts[column], y: starts[row], width: lengths[column], height: lengths[row]
                )))
            }
        }
    }

    /// False if the box is too small for the image.
    func draw(around rect: CGRect, in ctx: CGContext, alpha: CGFloat) -> Bool {
        let outer = rect.insetBy(dx: -Self.outset, dy: -Self.outset)
        guard slices.count == 9, outer.width >= corner * 2, outer.height >= corner * 2 else { return false }
        let xs = [outer.minX, outer.minX + corner, outer.maxX - corner, outer.maxX]
        let ys = [outer.minY, outer.minY + corner, outer.maxY - corner, outer.maxY]
        ctx.saveGState()
        ctx.setAlpha(alpha)
        // Without smoothing at the seams, neighbouring images neither overlap nor leave a gap
        ctx.setShouldAntialias(false)
        ctx.interpolationQuality = .low
        for row in 0..<3 {
            for column in 0..<3 {
                guard let slice = slices[row * 3 + column] else { continue }
                ctx.draw(slice, in: CGRect(
                    x: xs[column], y: ys[row], width: xs[column + 1] - xs[column], height: ys[row + 1] - ys[row]
                ))
            }
        }
        ctx.restoreGState()
        return true
    }
}

/// Rows of 20 dots. Images of rows instead of whole areas, because nearly everything between the dots is empty
/// and blending it over a large window takes longer than drawing all nodes.
final class DotTile {
    private static let columns = 20

    let step: CGFloat
    let scale: CGFloat
    /// Space around the dots, a whole number of pixels.
    let margin: CGFloat
    let period: CGFloat
    let size: CGSize
    private let row: CGImage?
    /// Every fifth row, in which every fifth dot is larger.
    private let majorRow: CGImage?
    private let isDark: Bool
    private let colorSpace: CGColorSpace?

    init(step: CGFloat, zoom: CGFloat, scale: CGFloat, theme: CanvasTheme, colorSpace: CGColorSpace?) {
        self.step = step
        self.scale = scale
        self.isDark = theme.isDark
        self.colorSpace = colorSpace
        let scale = max(0.01, scale)
        let radius = max(0.85, 0.90 * zoom)
        let majorRadius = zoom >= 0.70 ? max(1.15, 1.25 * zoom) : radius
        let margin = ceil(majorRadius * scale + 1) / scale
        self.margin = margin
        period = step * CGFloat(Self.columns)
        let width = ceil((step * CGFloat(Self.columns - 1) + margin * 2) * scale)
        let height = (margin * 2 * scale).rounded()
        size = CGSize(width: width / scale, height: height / scale)

        // Same color space as the target, so that drawing the image is a plain copy
        let space = colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        func makeRow(hasMajorDots: Bool) -> CGImage? {
            guard let target = space, let ctx = CGContext(
                data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0, space: target,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return nil }
            ctx.scaleBy(x: scale, y: scale)
            for column in 0..<Self.columns {
                let isMajor = hasMajorDots && column % 5 == 0
                let r = isMajor ? majorRadius : radius
                ctx.setFillColor((isMajor ? theme.dotMajor : theme.dot).cg)
                ctx.fillEllipse(in: CGRect(x: margin + CGFloat(column) * step - r, y: margin - r, width: r * 2, height: r * 2))
            }
            return ctx.makeImage()
        }
        row = makeRow(hasMajorDots: false)
        majorRow = zoom >= 0.70 ? makeRow(hasMajorDots: true) : row
    }

    func image(row index: Int) -> CGImage? { index % 5 == 0 ? majorRow : row }

    func matches(step: CGFloat, scale: CGFloat, isDark: Bool, colorSpace: CGColorSpace?) -> Bool {
        self.step == step && self.scale == scale && self.isDark == isDark && self.colorSpace == colorSpace
    }
}

// MARK: - Measurement

/// For `EfficiencyProbe`. Bytes are those of the pixels, texts are only counted.
extension CanvasCaches {
    struct Contents: Encodable {
        let texts: Int
        let textCharacters: Int
        let labels: Int
        let thumbnails: Int
        let thumbnailBytes: Int
        let shadows: Int
        let shadowBytes: Int
        let dotBytes: Int
    }

    func contents(imageKeys: Set<String>) -> Contents {
        let known = imageKeys.compactMap { thumbnails.object(forKey: $0 as NSString) }
        return Contents(
            texts: texts.count,
            textCharacters: texts.values.reduce(0) { $0 + $1.attributed.length },
            labels: labels.count,
            thumbnails: known.count,
            thumbnailBytes: known.reduce(0) { $0 + $1.cost },
            shadows: Self.shadows.count,
            shadowBytes: Self.shadows.values.reduce(0) { $0 + $1.byteCount },
            dotBytes: dots?.byteCount ?? 0
        )
    }
}

private extension ShadowImage {
    /// The slices share the pixels of one picture.
    var byteCount: Int {
        let pixels = Int((corner * 2 + 2) * Self.density)
        return pixels * pixels * 4
    }
}

private extension DotTile {
    var byteCount: Int {
        (row.map { $0.bytesPerRow * $0.height } ?? 0) + (majorRow === row ? 0 : majorRow.map { $0.bytesPerRow * $0.height } ?? 0)
    }
}
