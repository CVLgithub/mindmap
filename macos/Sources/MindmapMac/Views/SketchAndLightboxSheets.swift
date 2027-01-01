import AppKit
import MindmapCore

// MARK: - Editable SVG Sketch Model & Codec (100% compatible with apps/web SketchEditorModal)

struct SketchStroke: Equatable {
    let id: String
    let colorHex: String
    let width: CGFloat
    var points: [CGPoint]
}

enum SketchSVGCodec {
    static let canvasWidth: CGFloat = 800
    static let canvasHeight: CGFloat = 520

    static let paletteHexes: [(name: String, hex: String)] = [
        ("Stift", "#1c1c1e"),
        ("Blau", "#2c5fb3"),
        ("Grün", "#276b43"),
        ("Kupfer", "#9a4a19"),
        ("Ziegel", "#ad3338"),
        ("Violett", "#6547b0")
    ]

    static func encodeSVG(strokes: [SketchStroke]) -> String {
        var lines: [String] = [
            "<svg viewBox=\"0 0 \(Int(canvasWidth)) \(Int(canvasHeight))\" width=\"\(Int(canvasWidth))\" height=\"\(Int(canvasHeight))\" xmlns=\"http://www.w3.org/2000/svg\">",
            "  <rect width=\"100%\" height=\"100%\" fill=\"#ffffff\"/>"
        ]

        for stroke in strokes where !stroke.points.isEmpty {
            let ptsAttr = stroke.points.map { String(format: "%.1f,%.1f", $0.x, $0.y) }.joined(separator: " ")
            let d = buildSvgPathData(points: stroke.points)
            lines.append("  <path data-stroke-id=\"\(stroke.id)\" data-color=\"\(stroke.colorHex)\" data-width=\"\(String(format: "%.1f", stroke.width))\" data-points=\"\(ptsAttr)\" d=\"\(d)\" fill=\"none\" stroke=\"\(stroke.colorHex)\" stroke-width=\"\(String(format: "%.1f", stroke.width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>")
        }

        lines.append("</svg>")
        return lines.joined(separator: "\n") + "\n"
    }

    static func decodeSVG(_ svg: String) -> [SketchStroke] {
        guard let data = svg.data(using: .utf8) else { return [] }
        let delegate = SketchSVGParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.strokes
    }

    /// A finished picture in twice the size for Retina displays. Runs in the background: with a drawing block,
    /// all strokes would be drawn on the main queue as soon as the sketch shows up.
    static func renderImage(svg: String, targetSize: NSSize = NSSize(width: 400, height: 260)) -> NSImage? {
        let pixels = CGSize(width: targetSize.width * 2, height: targetSize.height * 2)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(origin: .zero, size: pixels))

        let scale = min(pixels.width / canvasWidth, pixels.height / canvasHeight)
        // Sketches count from the top
        context.translateBy(x: (pixels.width - canvasWidth * scale) / 2, y: (pixels.height + canvasHeight * scale) / 2)
        context.scaleBy(x: scale, y: -scale)
        for stroke in decodeSVG(svg) {
            // At least one point wide in the picture, which has two pixels for a point
            draw(stroke, in: context, color: nsColor(fromHex: stroke.colorHex).cgColor, minWidth: 2 / scale)
        }
        return context.makeImage().map { NSImage(cgImage: $0, size: targetSize) }
    }

    /// Draws a stroke in the coordinates of the sketch.
    static func draw(_ stroke: SketchStroke, in context: CGContext, color: CGColor, minWidth: CGFloat) {
        guard let first = stroke.points.first else { return }
        if stroke.points.count == 1 {
            let r = max(minWidth, stroke.width / 2)
            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
            return
        }
        context.setStrokeColor(color)
        context.setLineWidth(max(minWidth, stroke.width))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()
        context.addLines(between: stroke.points)
        context.strokePath()
    }

    static func nsColor(fromHex hex: String) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
        }
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    private static func buildSvgPathData(points: [CGPoint]) -> String {
        guard let first = points.first else { return "" }
        if points.count == 1 {
            return String(format: "M %.1f %.1f L %.1f %.1f", first.x, first.y, first.x + 0.1, first.y + 0.1)
        }
        var parts = [String(format: "M %.1f %.1f", first.x, first.y)]
        for i in 1..<(points.count - 1) {
            let cur = points[i]
            let next = points[i + 1]
            let midX = (cur.x + next.x) * 0.5
            let midY = (cur.y + next.y) * 0.5
            parts.append(String(format: "Q %.1f %.1f %.1f %.1f", cur.x, cur.y, midX, midY))
        }
        if let last = points.last {
            parts.append(String(format: "L %.1f %.1f", last.x, last.y))
        }
        return parts.joined(separator: " ")
    }
}

private final class SketchSVGParserDelegate: NSObject, XMLParserDelegate {
    var strokes: [SketchStroke] = []
    private var counter = 0

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName.lowercased() == "path" else { return }
        guard let rawPts = attributeDict["data-points"], !rawPts.isEmpty else { return }

        var pts: [CGPoint] = []
        for token in rawPts.split(separator: " ") {
            let comps = token.split(separator: ",")
            if comps.count == 2, let x = Double(comps[0]), let y = Double(comps[1]) {
                pts.append(CGPoint(x: x, y: y))
            }
        }
        guard !pts.isEmpty else { return }
        counter += 1
        let id = attributeDict["data-stroke-id"] ?? "s_\(counter)"
        let color = attributeDict["data-color"] ?? attributeDict["stroke"] ?? "#1c1c1e"
        let width = CGFloat(Double(attributeDict["data-width"] ?? attributeDict["stroke-width"] ?? "3") ?? 3.0)
        strokes.append(SketchStroke(id: id, colorHex: color, width: width, points: pts))
    }
}

// MARK: - Interactive CoreGraphics Sketch Canvas

private final class SketchDrawingView: NSView {
    enum Tool { case pen, eraser }

    var tool: Tool = .pen
    var selectedColorHex: String = SketchSVGCodec.paletteHexes[0].hex
    var strokeWidth: CGFloat = 3.0
    var strokes: [SketchStroke] = [] {
        didSet {
            finished = nil
            strokeAreas = nil
            needsDisplay = true
        }
    }
    var onStrokesChanged: (() -> Void)?

    /// Paper, grid and all strokes but the one being drawn.
    private var finished: CGImage?
    /// The part of the sketch each stroke lies in, for the eraser.
    private var strokeAreas: [CGRect]?
    private var colors: [String: CGColor] = [:]
    private var activeStroke: SketchStroke?
    private var hasEraseUndo = false
    private var undoStack: [[SketchStroke]] = []
    private var redoStack: [[SketchStroke]] = []
    /// While the sketch is being saved.
    var isLocked = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.white.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.borderColor = MindmapTheme.palette(for: effectiveAppearance).borderMedium.cgColor
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() { step(from: &undoStack, to: &redoStack) }
    func redo() { step(from: &redoStack, to: &undoStack) }

    private func step(from source: inout [[SketchStroke]], to target: inout [[SketchStroke]]) {
        // A stroke in progress has its undo step already, but is not in `strokes` yet.
        guard !isLocked, activeStroke == nil, let next = source.popLast() else { return }
        target.append(strokes)
        strokes = next
        onStrokesChanged?()
    }

    func clearAll() {
        guard !strokes.isEmpty else { return }
        pushUndo()
        strokes = []
        onStrokesChanged?()
    }

    private func pushUndo() {
        redoStack.removeAll()
        undoStack.append(strokes)
        if undoStack.count > 60 { undoStack.removeFirst() }
    }

    private func viewToCanvas(_ pt: CGPoint) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        return CGPoint(
            x: max(0, min(SketchSVGCodec.canvasWidth, pt.x * SketchSVGCodec.canvasWidth / bounds.width)),
            y: max(0, min(SketchSVGCodec.canvasHeight, pt.y * SketchSVGCodec.canvasHeight / bounds.height))
        )
    }

    private func canvasToView(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: pt.x * bounds.width / SketchSVGCodec.canvasWidth,
            y: pt.y * bounds.height / SketchSVGCodec.canvasHeight
        )
    }

    override func mouseDown(with event: NSEvent) {
        guard !isLocked else { return }
        let pt = viewToCanvas(convert(event.locationInWindow, from: nil))
        switch tool {
        case .pen:
            pushUndo()
            activeStroke = SketchStroke(
                id: "s_\(UUID().uuidString.prefix(8))",
                colorHex: selectedColorHex,
                width: strokeWidth,
                points: [pt]
            )
            needsDisplay = true
        case .eraser:
            hasEraseUndo = false
            eraseAt(pt)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = viewToCanvas(convert(event.locationInWindow, from: nil))
        switch tool {
        case .pen:
            guard var current = activeStroke else { return }
            if let last = current.points.last, hypot(last.x - pt.x, last.y - pt.y) < 1.5 { return }
            let last = current.points.last ?? pt
            current.points.append(pt)
            activeStroke = current
            // The new piece and the round end of the previous one
            let from = canvasToView(last), to = canvasToView(pt)
            let margin = max(2, current.width * bounds.width / SketchSVGCodec.canvasWidth) + 2
            setNeedsDisplay(NSRect(
                x: min(from.x, to.x) - margin, y: min(from.y, to.y) - margin,
                width: abs(from.x - to.x) + 2 * margin, height: abs(from.y - to.y) + 2 * margin
            ))
        case .eraser:
            if !isLocked { eraseAt(pt) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let finished = activeStroke {
            strokes.append(finished)
            activeStroke = nil
            onStrokesChanged?()
        }
    }

    private func eraseAt(_ canvasPt: CGPoint) {
        let radius: CGFloat = 16
        let areas = strokeAreas ?? strokes.map { stroke in
            let xs = stroke.points.map { $0.x }, ys = stroke.points.map { $0.y }
            guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return .null }
            // A little more than the radius, so that rounding never leaves out a stroke
            return CGRect(x: left, y: top, width: right - left, height: bottom - top).insetBy(dx: -radius - 1, dy: -radius - 1)
        }
        strokeAreas = areas
        let remaining = zip(strokes, areas).filter { stroke, area in
            !area.contains(canvasPt) || !stroke.points.contains {
                let dx = $0.x - canvasPt.x, dy = $0.y - canvasPt.y
                return dx * dx + dy * dy <= radius * radius
            }
        }.map { $0.0 }
        if remaining.count != strokes.count {
            // One undo step per eraser drag, even if the first hit comes while dragging.
            if !hasEraseUndo { pushUndo() }
            hasEraseUndo = true
            strokes = remaining
            onStrokesChanged?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        if finished?.width != width || finished?.height != height { finished = drawFinished(width: width, height: height) }
        if let picture = finished {
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(picture, in: bounds)
            ctx.restoreGState()
        }
        if let stroke = activeStroke {
            ctx.saveGState()
            draw(stroke, in: ctx)
            ctx.restoreGState()
        }
    }

    private func drawFinished(width: Int, height: Int) -> CGImage? {
        // A screen can have a profile for gray or CMYK, which a bitmap like this one does not take.
        let own = (window?.colorSpace?.cgColorSpace).flatMap { $0.model == .rgb ? $0 : nil }
        guard let space = own ?? CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        // From the top, just like this view
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(width) / bounds.width, y: -CGFloat(height) / bounds.height)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(bounds)

        // Subtle drawing grid dots
        ctx.setFillColor(RGBAColor(0x111114, 0.07).cgColor)
        let step: CGFloat = 24
        for x in stride(from: step, to: bounds.width, by: step) {
            for y in stride(from: step, to: bounds.height, by: step) {
                ctx.fillEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6))
            }
        }
        for stroke in strokes {
            ctx.saveGState()
            draw(stroke, in: ctx)
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    private func draw(_ stroke: SketchStroke, in ctx: CGContext) {
        let color = colors[stroke.colorHex] ?? SketchSVGCodec.nsColor(fromHex: stroke.colorHex).cgColor
        colors[stroke.colorHex] = color
        let scale = bounds.width / SketchSVGCodec.canvasWidth
        ctx.scaleBy(x: scale, y: bounds.height / SketchSVGCodec.canvasHeight)
        SketchSVGCodec.draw(stroke, in: ctx, color: color, minWidth: 1.2 / scale)
    }
}

// MARK: - SketchSheetController (CustomDialogPanel, ZERO Aqua!)

final class SketchSheetController: NSWindowController {
    /// Leaves 652 x 424 pt for the canvas: the 800:520 ratio of the SVG, so nothing gets distorted.
    private static let panelSize = NSSize(width: 700, height: 584)

    private let drawingView = SketchDrawingView()
    private let penBtn: CustomButton
    private let eraserBtn: CustomButton
    private let undoBtn: CustomButton
    private let clearBtn: CustomButton
    private var widthButtons: [(CGFloat, CustomButton)] = []
    private var colorDots: [(String, NSView)] = []
    private let saveBtn = CustomButton(title: "Skizze speichern", style: .pillPrimary, cornerRadius: 17)
    private let cancelBtn = CustomButton(title: "Abbrechen", style: .pillNeutral, cornerRadius: 17)
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    private var discardQuestion: ConfirmDialogController?
    private var initialStrokes: [SketchStroke] = []
    private var isSaving = false

    /// Hands over the drawing. `completion` gets nil after success, otherwise the reason.
    typealias SaveHandler = (_ svg: String, _ completion: @escaping (String?) -> Void) -> Void
    private let onSave: SaveHandler
    private let onClose: () -> Void

    var hasChanges: Bool { drawingView.strokes != initialStrokes }

    init(initialSVG: String? = nil, onSave: @escaping SaveHandler, onClose: @escaping () -> Void) {
        self.onSave = onSave
        self.onClose = onClose
        penBtn = CustomButton(icon: .edit, iconSize: 13, title: "Stift", style: .pillNeutral, cornerRadius: 14)
        eraserBtn = CustomButton(icon: .eraser, iconSize: 13, title: "Radierer", style: .pillNeutral, cornerRadius: 14)
        undoBtn = CustomButton(icon: .undo, iconSize: 13, tooltip: "Rückgängig (⌘Z)", style: .pillNeutral, cornerRadius: 14)
        clearBtn = CustomButton(title: "Leeren", style: .pillNeutral, cornerRadius: 14)

        let panel = CustomDialogPanel(size: Self.panelSize, title: "Skizze zeichnen")
        super.init(window: panel)

        if let svg = initialSVG {
            drawingView.strokes = SketchSVGCodec.decodeSVG(svg)
            initialStrokes = drawingView.strokes
        }
        // AppKit refuses to quit while a sheet is open. Here the app itself asks about the drawing.
        panel.preventsApplicationTerminationWhenModal = false
        panel.onCancel = { [weak self] in self?.askToClose() }
        panel.onCommandReturn = { [weak self] in self?.save() }
        buildUI(in: panel)
        refreshToolStates()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(origin: .zero, size: Self.panelSize))
        panel.contentView = surface
        let content = surface.contentView

        let title = NSTextField(labelWithString: "Skizze zeichnen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = MindmapTheme.textOnGlass
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        penBtn.horizontalPadding = 10
        penBtn.onClick = { [weak self] in
            self?.drawingView.tool = .pen
            self?.refreshToolStates()
        }
        eraserBtn.horizontalPadding = 10
        eraserBtn.onClick = { [weak self] in
            self?.drawingView.tool = .eraser
            self?.refreshToolStates()
        }
        undoBtn.fixedSize = NSSize(width: 30, height: 28)
        undoBtn.onClick = { [weak self] in
            self?.drawingView.undo()
            self?.refreshToolStates()
        }
        clearBtn.horizontalPadding = 10
        clearBtn.onClick = { [weak self] in
            self?.drawingView.clearAll()
            self?.refreshToolStates()
        }

        // 3 stroke widths
        let widths: [(String, CGFloat)] = [("Dünn", 2.0), ("Mittel", 3.5), ("Dick", 6.0)]
        for (lbl, w) in widths {
            let btn = CustomButton(title: lbl, style: .pillNeutral, cornerRadius: 12)
            btn.horizontalPadding = 8
            btn.onClick = { [weak self] in
                self?.drawingView.strokeWidth = w
                self?.drawingView.tool = .pen
                self?.refreshToolStates()
            }
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 26).isActive = true
            widthButtons.append((w, btn))
        }

        // 6 muted drawing colors
        let colorStack = NSStackView()
        colorStack.orientation = .horizontal
        colorStack.spacing = 6
        colorStack.alignment = .centerY
        for entry in SketchSVGCodec.paletteHexes {
            let dot = SketchColorDot(hex: entry.hex, name: entry.name) { [weak self] hex in
                self?.drawingView.selectedColorHex = hex
                self?.drawingView.tool = .pen
                self?.refreshToolStates()
            }
            colorStack.addArrangedSubview(dot)
            colorDots.append((entry.hex, dot))
        }

        var toolItems: [NSView] = [penBtn, eraserBtn, colorStack]
        for entry in widthButtons { toolItems.append(entry.1) }
        toolItems.append(undoBtn)
        toolItems.append(clearBtn)
        let toolBar = NSStackView(views: toolItems)
        toolBar.orientation = .horizontal
        toolBar.spacing = 8
        toolBar.alignment = .centerY
        toolBar.translatesAutoresizingMaskIntoConstraints = false

        for btn in [penBtn, eraserBtn, undoBtn, clearBtn] {
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }

        drawingView.layer?.borderColor = MindmapTheme.palette(for: panel.effectiveAppearance).borderMedium.cgColor
        drawingView.translatesAutoresizingMaskIntoConstraints = false
        drawingView.onStrokesChanged = { [weak self] in self?.refreshToolStates() }

        cancelBtn.onClick = { [weak self] in self?.askToClose() }
        saveBtn.toolTip = "Skizze speichern (⌘↩)"
        saveBtn.onClick = { [weak self] in self?.save() }
        problemLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        problemLabel.textColor = MindmapTheme.textOnGlass
        problemLabel.yieldToLayout()
        problemLabel.isSelectable = false
        problemLabel.translatesAutoresizingMaskIntoConstraints = false
        for btn in [cancelBtn, saveBtn] {
            btn.horizontalPadding = 16
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }

        // The title changes while saving, but no button may move.
        saveBtn.widthAnchor.constraint(equalToConstant: saveBtn.intrinsicContentSize.width).isActive = true

        for view in [title, toolBar, drawingView, problemLabel, cancelBtn, saveBtn] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),

            toolBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            toolBar.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
            toolBar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),

            drawingView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            drawingView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            drawingView.topAnchor.constraint(equalTo: toolBar.bottomAnchor, constant: 12),
            drawingView.bottomAnchor.constraint(equalTo: saveBtn.topAnchor, constant: -16),

            saveBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            saveBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),

            problemLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            problemLabel.trailingAnchor.constraint(lessThanOrEqualTo: cancelBtn.leadingAnchor, constant: -12),
            problemLabel.centerYAnchor.constraint(equalTo: saveBtn.centerYAnchor),

            cancelBtn.trailingAnchor.constraint(equalTo: saveBtn.leadingAnchor, constant: -8),
            cancelBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18)
        ])
    }

    private func refreshToolStates() {
        penBtn.style = (drawingView.tool == .pen) ? .pillPrimary : .pillNeutral
        eraserBtn.style = (drawingView.tool == .eraser) ? .pillPrimary : .pillNeutral
        undoBtn.isEnabled = drawingView.canUndo && !isSaving
        clearBtn.isEnabled = !drawingView.strokes.isEmpty && !isSaving
        for (w, btn) in widthButtons {
            btn.style = abs(drawingView.strokeWidth - w) < 0.2 ? .pillPrimary : .pillNeutral
        }
        for (hex, dot) in colorDots {
            (dot as? SketchColorDot)?.isSelected = (drawingView.selectedColorHex == hex)
        }
    }

    var canUndo: Bool { drawingView.canUndo && !isSaving }
    var canRedo: Bool { drawingView.canRedo && !isSaving }
    func undo() { drawingView.undo() }
    func redo() { drawingView.redo() }

    /// Esc and "Abbrechen". A drawing is never thrown away without asking.
    func askToClose() {
        guard !isSaving, discardQuestion == nil else { return }
        guard hasChanges, let panel = window else { return close() }
        let question = ConfirmDialogController(
            title: "Skizze verwerfen?",
            message: "Deine Zeichnung ist noch nicht gespeichert.",
            confirmTitle: "Verwerfen",
            cancelTitle: "Weiter zeichnen"
        ) { [weak self] discards in
            self?.discardQuestion = nil
            if discards { self?.close() }
        }
        discardQuestion = question
        question.present(from: panel)
    }

    /// Stays open until the sketch has really arrived.
    private func save() {
        guard !isSaving, discardQuestion == nil else { return }
        setSaving(true, problem: nil)
        onSave(SketchSVGCodec.encodeSVG(strokes: drawingView.strokes)) { [weak self] problem in
            guard let self = self else { return }
            self.setSaving(false, problem: problem)
            if problem == nil { self.close() }
        }
    }

    private func setSaving(_ saving: Bool, problem: String?) {
        isSaving = saving
        drawingView.isLocked = saving
        saveBtn.isEnabled = !saving
        cancelBtn.isEnabled = !saving
        saveBtn.setTitle(saving ? "Speichert…" : (problem == nil ? "Skizze speichern" : "Erneut versuchen"))
        problemLabel.stringValue = problem ?? ""
        refreshToolStates()
    }

    override func close() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onClose()
    }
}

private final class SketchColorDot: NSView {
    let hex: String
    var isSelected: Bool = false {
        didSet { needsDisplay = true }
    }
    private let onPick: (String) -> Void

    init(hex: String, name: String, onPick: @escaping (String) -> Void) {
        self.hex = hex
        self.onPick = onPick
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        toolTip = name
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(name)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let color = SketchSVGCodec.nsColor(fromHex: hex)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: bounds.insetBy(dx: 3, dy: 3))
        if isSelected {
            ctx.setStrokeColor(palette.nodeSelectedRing.cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: bounds.insetBy(dx: 1, dy: 1))
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) { onPick(hex) }
    }

    override func accessibilityPerformPress() -> Bool {
        onPick(hex)
        return true
    }
}

// MARK: - Attachment Lightbox Sheet (CustomDialogPanel, dynamic size, SVG & multi-image nav)

final class AttachmentLightboxSheetController: NSWindowController {
    enum Action {
        case close
        case editSketch(NodeAttachment)
        case remove(NodeAttachment)
    }

    private let attachments: [NodeAttachment]
    private var currentIndex: Int
    private let imageProvider: (NodeAttachment) -> NSImage?
    private let isFailedProvider: (NodeAttachment) -> Bool
    private let browserURLProvider: (NodeAttachment) -> URL?
    private let onAction: (Action) -> Void

    private let titleLabel = NSTextField(labelWithString: "")
    private let counterLabel = NSTextField(labelWithString: "")
    private let prevBtn: CustomButton
    private let nextBtn: CustomButton
    private let frameBox = DynamicSurfaceCardView(cornerRadius: 12)
    private let imgView = NSImageView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let openInBrowserBtn: CustomButton
    private let editBtn: CustomButton
    private var observer: NSObjectProtocol?
    /// What `refreshCurrent` has set up. Without an image it is still loading or failed.
    private var shown: (index: Int, image: NSImage?, failed: Bool)?

    private var currentAttachment: NodeAttachment {
        attachments[max(0, min(currentIndex, attachments.count - 1))]
    }

    init(
        attachments: [NodeAttachment],
        initialIndex: Int,
        hostSize: NSSize,
        imageProvider: @escaping (NodeAttachment) -> NSImage?,
        isFailedProvider: @escaping (NodeAttachment) -> Bool = { _ in false },
        browserURLProvider: @escaping (NodeAttachment) -> URL?,
        onAction: @escaping (Action) -> Void
    ) {
        self.attachments = attachments
        self.currentIndex = max(0, min(initialIndex, max(0, attachments.count - 1)))
        self.imageProvider = imageProvider
        self.isFailedProvider = isFailedProvider
        self.browserURLProvider = browserURLProvider
        self.onAction = onAction

        self.prevBtn = CustomButton(title: "◀", tooltip: "Vorheriges Bild (←)", style: .pillNeutral, cornerRadius: 13)
        self.nextBtn = CustomButton(title: "▶", tooltip: "Nächstes Bild (→)", style: .pillNeutral, cornerRadius: 13)
        self.openInBrowserBtn = CustomButton(title: "Im Browser öffnen", style: .pillPrimary, cornerRadius: 16)
        self.editBtn = CustomButton(icon: .sketch, iconSize: 13, title: "Weiterbearbeiten", style: .pillNeutral, cornerRadius: 17)

        let firstAtt = attachments[self.currentIndex]
        let firstImg = imageProvider(firstAtt)
        let panelSize = Self.preferredPanelSize(for: firstImg, attachment: firstAtt, hostSize: hostSize)
        let panel = CustomDialogPanel(size: panelSize, title: firstAtt.alt ?? firstAtt.filename)
        super.init(window: panel)

        panel.onCancel = { [weak self] in self?.finish(.close) }
        panel.onConfirm = { [weak self] in self?.finish(.close) }
        panel.onLeftArrow = { [weak self] in self?.step(by: -1) }
        panel.onRightArrow = { [weak self] in self?.step(by: 1) }

        let surface = CustomDialogSurface(frame: NSRect(origin: .zero, size: panelSize))
        panel.contentView = surface
        let content = surface.contentView

        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = MindmapTheme.textOnGlass
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.yieldToLayout()
        titleLabel.isSelectable = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        counterLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        counterLabel.textColor = MindmapTheme.textOnGlassSecondary
        counterLabel.alignment = .right
        counterLabel.isSelectable = false
        counterLabel.translatesAutoresizingMaskIntoConstraints = false

        prevBtn.fixedSize = NSSize(width: 28, height: 26)
        prevBtn.translatesAutoresizingMaskIntoConstraints = false
        prevBtn.onClick = { [weak self] in self?.step(by: -1) }

        nextBtn.fixedSize = NSSize(width: 28, height: 26)
        nextBtn.translatesAutoresizingMaskIntoConstraints = false
        nextBtn.onClick = { [weak self] in self?.step(by: 1) }

        frameBox.translatesAutoresizingMaskIntoConstraints = false

        // Never enlarge small images beyond 100% (runde-6 kleine Punkte).
        imgView.imageScaling = .scaleProportionallyDown
        imgView.yieldToLayout()
        imgView.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 13)
        statusLabel.textColor = MindmapTheme.textSecondary
        statusLabel.alignment = .center
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        openInBrowserBtn.horizontalPadding = 16
        openInBrowserBtn.translatesAutoresizingMaskIntoConstraints = false
        openInBrowserBtn.onClick = { [weak self] in self?.openCurrentInBrowser() }

        for sub in [imgView, statusLabel, openInBrowserBtn] {
            frameBox.addSubview(sub)
        }

        let removeBtn = CustomButton(icon: .trash, iconSize: 13, title: "Löschen", style: .pillDanger, cornerRadius: 17) { [weak self] in
            guard let self = self else { return }
            self.finish(.remove(self.currentAttachment))
        }
        editBtn.onClick = { [weak self] in
            guard let self = self else { return }
            self.finish(.editSketch(self.currentAttachment))
        }
        let closeBtn = CustomButton(title: "Schließen", style: .pillPrimary, cornerRadius: 17) { [weak self] in
            self?.finish(.close)
        }

        for btn in [removeBtn, editBtn, closeBtn] {
            btn.horizontalPadding = 14
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }

        for view in [titleLabel, prevBtn, counterLabel, nextBtn, frameBox, removeBtn, editBtn, closeBtn] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: prevBtn.leadingAnchor, constant: -10),

            nextBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            nextBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            nextBtn.widthAnchor.constraint(equalToConstant: 28),
            nextBtn.heightAnchor.constraint(equalToConstant: 26),

            counterLabel.trailingAnchor.constraint(equalTo: nextBtn.leadingAnchor, constant: -6),
            counterLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            prevBtn.trailingAnchor.constraint(equalTo: counterLabel.leadingAnchor, constant: -6),
            prevBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            prevBtn.widthAnchor.constraint(equalToConstant: 28),
            prevBtn.heightAnchor.constraint(equalToConstant: 26),

            frameBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            frameBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            frameBox.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            frameBox.bottomAnchor.constraint(equalTo: closeBtn.topAnchor, constant: -16),

            imgView.leadingAnchor.constraint(equalTo: frameBox.leadingAnchor, constant: 12),
            imgView.trailingAnchor.constraint(equalTo: frameBox.trailingAnchor, constant: -12),
            imgView.topAnchor.constraint(equalTo: frameBox.topAnchor, constant: 12),
            imgView.bottomAnchor.constraint(equalTo: frameBox.bottomAnchor, constant: -12),

            statusLabel.leadingAnchor.constraint(equalTo: frameBox.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: frameBox.trailingAnchor, constant: -24),
            statusLabel.centerYAnchor.constraint(equalTo: frameBox.centerYAnchor, constant: -14),

            openInBrowserBtn.centerXAnchor.constraint(equalTo: frameBox.centerXAnchor),
            openInBrowserBtn.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            openInBrowserBtn.heightAnchor.constraint(equalToConstant: 32),

            removeBtn.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            removeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),

            closeBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            closeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),

            editBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -8),
            editBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18)
        ])

        refreshCurrent()

        observer = NotificationCenter.default.addObserver(
            forName: AppState.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshCurrent()
        }
    }

    deinit {
        if let observer = observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private static func preferredPanelSize(
        for image: NSImage?,
        attachment: NodeAttachment,
        hostSize: NSSize
    ) -> NSSize {
        let maxW = max(520, floor(hostSize.width * 0.9))
        let maxH = max(400, floor(hostSize.height * 0.9))
        let rawW = image?.size.width ?? CGFloat(attachment.width ?? 680)
        let rawH = image?.size.height ?? CGFloat(attachment.height ?? 500)
        let desiredW = max(440, min(maxW, rawW + 72))
        let desiredH = max(340, min(maxH, rawH + 128))
        return NSSize(width: desiredW, height: desiredH)
    }

    private func step(by delta: Int) {
        guard attachments.count > 1 else { return }
        currentIndex = (currentIndex + delta + attachments.count) % attachments.count
        refreshCurrent()
    }

    private func refreshCurrent() {
        let att = currentAttachment
        // Every change anywhere in the app asks. Images are always the same object once they are loaded.
        let image = imageProvider(att)
        let failed = image == nil && isFailedProvider(att)
        // First comes a small one. Under memory pressure they may be gone for a moment: the one on screen stays until
        // there is another that is at least as sharp.
        if let shown = shown, shown.index == currentIndex, shown.failed == failed,
           shown.image === image || (shown.image != nil && (image == nil || Self.pixels(of: image) < Self.pixels(of: shown.image))) { return }
        shown = (currentIndex, image, failed)
        let displayName = (att.alt?.isEmpty == false) ? (att.alt ?? att.filename) : att.filename
        titleLabel.stringValue = displayName
        window?.title = displayName

        let multiple = attachments.count > 1
        prevBtn.isHidden = !multiple
        nextBtn.isHidden = !multiple
        counterLabel.isHidden = !multiple
        if multiple {
            counterLabel.stringValue = "\(currentIndex + 1) / \(attachments.count)"
        }

        editBtn.isHidden = (att.type != .sketch)

        let isExternalSVG = (att.type == .image && att.mimeType == "image/svg+xml")
        if isExternalSVG {
            imgView.image = nil
            imgView.isHidden = true
            statusLabel.stringValue = "\(att.filename)\nSVG-Grafiken werden im Browser in voller Schärfe angezeigt."
            statusLabel.isHidden = false
            openInBrowserBtn.isHidden = (browserURLProvider(att) == nil)
            return
        }

        openInBrowserBtn.isHidden = true
        if let image = image {
            imgView.image = image
            imgView.isHidden = false
            statusLabel.isHidden = true
        } else {
            imgView.image = nil
            imgView.isHidden = true
            statusLabel.stringValue = failed ? "Bild konnte nicht geladen werden." : "Bild wird geladen…"
            statusLabel.isHidden = false
        }
    }

    private static func pixels(of image: NSImage?) -> Int {
        image?.representations.map { $0.pixelsWide }.max() ?? 0
    }

    private func openCurrentInBrowser() {
        guard let url = browserURLProvider(currentAttachment) else { return }
        NSWorkspace.shared.open(url)
    }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
    }

    private func finish(_ action: Action) {
        if let observer = observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onAction(action)
    }
}

#if DEBUG
/// For `PanelSelfCheck`.
extension SketchSheetController {
    var checkCanvas: NSView { drawingView }
    var checkStrokes: [SketchStroke] { drawingView.strokes }
    func checkUseEraser() { drawingView.tool = .eraser }
    var checkHasPicture: Bool { drawingView.checkHasPicture }
}

private extension SketchDrawingView {
    var checkHasPicture: Bool { finished != nil }
}

extension AttachmentLightboxSheetController {
    /// Nil while it says that the image is loading.
    var checkImage: NSImage? { imgView.isHidden ? nil : imgView.image }
    var checkIsLoadingShown: Bool { !statusLabel.isHidden }
    func checkStep(by delta: Int) { step(by: delta) }
}
#endif
