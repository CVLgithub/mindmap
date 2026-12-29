import AppKit
import MindmapCore

// MARK: - Save Status Indicator (Shape + Color + Neutral Text on Glass, ZERO NSButton!)

final class SaveStatusIndicatorView: NSView {
    private let dotView = StatusShapeView()
    private let statusLabel = NSTextField(labelWithString: "Gespeichert")
    var onConflictClick: (() -> Void)?

    private var currentStatus: SaveStatus = .saved(Date())
    private var isClickable = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        dotView.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(dotView)
        addSubview(statusLabel)

        NSLayoutConstraint.activate([
            dotView.leadingAnchor.constraint(equalTo: leadingAnchor),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 9),
            dotView.heightAnchor.constraint(equalToConstant: 9),

            statusLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 6),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        applyStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func update(status: SaveStatus) {
        currentStatus = status
        applyStatus()
    }

    /// Labels and icons are plain subviews; without this they would swallow the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseUp(with event: NSEvent) {
        guard isClickable else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onConflictClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStatus()
    }

    private func applyStatus() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let title: String

        switch currentStatus {
        case .saved(let date):
            title = "Gespeichert"
            isClickable = false
            dotView.kind = .filledCircle(palette.success)
            if let date = date {
                let df = DateFormatter()
                df.locale = Locale(identifier: "de_DE")
                df.dateFormat = "HH:mm"
                toolTip = "Zuletzt gespeichert um \(df.string(from: date))"
            } else {
                toolTip = "Alle Änderungen gespeichert"
            }

        case .saving:
            title = "Speichert…"
            isClickable = false
            dotView.kind = .ring(palette.accent)
            toolTip = "Änderungen werden übertragen"

        case .offlineSaved:
            title = "Offline gespeichert"
            isClickable = false
            dotView.kind = .halfCircle(palette.warn)
            toolTip = "Auf diesem Gerät gesichert. Wird übertragen, sobald der Server erreichbar ist."

        case .conflict:
            title = "Konflikt"
            isClickable = true
            dotView.kind = .triangle(palette.danger)
            toolTip = "Diese Mindmap wurde woanders geändert. Klicken zum Vergleichen."
        }

        // Neutral text on glass (DESIGN.md §2.2: never colored text on glass)
        statusLabel.stringValue = title
        statusLabel.font = NSFont.systemFont(ofSize: 12, weight: isClickable ? .semibold : .medium)
        statusLabel.textColor = (isClickable ? palette.textOnGlass : palette.textOnGlassSecondary).nsColor
    }
}

private final class StatusShapeView: NSView {
    enum Kind {
        case filledCircle(RGBAColor)
        case ring(RGBAColor)
        case halfCircle(RGBAColor)
        case triangle(RGBAColor)
    }

    var kind: Kind = .filledCircle(.white(1)) {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        switch kind {
        case .filledCircle(let color):
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: r)
        case .ring(let color):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: r.insetBy(dx: 0.75, dy: 0.75))
        case .halfCircle(let color):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: r.insetBy(dx: 0.6, dy: 0.6))
            ctx.saveGState()
            ctx.addEllipse(in: r)
            ctx.clip()
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: r.minX, y: r.minY, width: r.width / 2, height: r.height))
            ctx.restoreGState()
        case .triangle(let color):
            ctx.setFillColor(color.cgColor)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: r.midX, y: r.maxY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            ctx.addLine(to: CGPoint(x: r.minX, y: r.minY))
            ctx.closePath()
            ctx.fillPath()
        }
    }
}

// MARK: - Bottom Floating Glass Toolbar (DESIGN.md §7.2, pure CustomButton!)

protocol FloatingToolbarDelegate: AnyObject {
    func toolbarDidZoomOut()
    func toolbarDidResetZoom()
    func toolbarDidZoomIn()
    func toolbarDidFit()
    func toolbarDidResetLayout()
    func toolbarDidAddMainBranch()
    func toolbarDidAddChild()
    func toolbarDidAddSibling()
    func toolbarDidEditNode()
    func toolbarDidToggleTaskChecked()
    func toolbarDidSelectColor(_ color: NodeColorId?)
    func toolbarDidToggleCollapse()
    func toolbarDidStartCrossLink()
    func toolbarDidDeleteNode()
}

final class FloatingToolbarView: NSView {
    weak var delegate: FloatingToolbarDelegate?

    private let glass = GlassSurfaceView(kind: .bar, shadow: .floating, cornerRadius: DesignMetrics.toolbarHeight / 2)
    private let stack = NSStackView()

    private let zoomOutBtn: CustomButton
    private let zoomLabelBtn: CustomButton
    private let zoomInBtn: CustomButton
    private let fitBtn: CustomButton
    private let autoLayoutBtn: CustomButton
    private let divider = NSView()

    private let addBranchBtn: CustomButton

    private let childBtn: CustomButton
    private let siblingBtn: CustomButton
    private let editBtn: CustomButton
    private let checkBtn: CustomButton
    private let colorBtn: CustomButton
    private let collapseBtn: CustomButton
    private let linkBtn: CustomButton
    private let deleteBtn: CustomButton

    override init(frame frameRect: NSRect) {
        zoomOutBtn = CustomButton(icon: .zoomOut, tooltip: "Verkleinern (⌘−)", style: .glassSubtle, cornerRadius: 15)
        zoomLabelBtn = CustomButton(title: "100 %", tooltip: "Auf 100 % zurücksetzen (⌘0)", style: .glassSubtle, cornerRadius: 15)
        zoomInBtn = CustomButton(icon: .zoomIn, tooltip: "Vergrößern (⌘+)", style: .glassSubtle, cornerRadius: 15)
        fitBtn = CustomButton(icon: .fit, tooltip: "Einpassen (⇧1)", style: .glassSubtle, cornerRadius: 15)
        autoLayoutBtn = CustomButton(icon: .autoLayout, tooltip: "Automatisch anordnen (⇧⌘L)", style: .glassSubtle, cornerRadius: 15)

        addBranchBtn = CustomButton(icon: .plus, iconSize: 13, title: "Ast", tooltip: "Neuen Hauptast anlegen", style: .glassSubtle, cornerRadius: 15)

        childBtn = CustomButton(icon: .childNode, tooltip: "Unterknoten (Tab)", style: .glassSubtle, cornerRadius: 15)
        siblingBtn = CustomButton(icon: .siblingNode, tooltip: "Geschwister (↵)", style: .glassSubtle, cornerRadius: 15)
        editBtn = CustomButton(icon: .edit, tooltip: "Bearbeiten (Leertaste)", style: .glassSubtle, cornerRadius: 15)
        checkBtn = CustomButton(icon: .checkFilled, tooltip: "Abhaken (⌘↵)", style: .glassSubtle, cornerRadius: 15)
        colorBtn = CustomButton(icon: .palette, tooltip: "Astfarbe wählen (1–8)", style: .glassSubtle, cornerRadius: 15)
        collapseBtn = CustomButton(icon: .collapse, tooltip: "Einklappen / Ausklappen", style: .glassSubtle, cornerRadius: 15)
        linkBtn = CustomButton(icon: .crossLink, tooltip: "Querverbindung (⌘L)", style: .glassSubtle, cornerRadius: 15)
        deleteBtn = CustomButton(icon: .trash, tooltip: "Löschen (⌫)", style: .glassSubtle, cornerRadius: 15)

        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        wireButtons()
        buildLayout()
        update(zoom: 1.0, selectedNode: nil, isRoot: false, hasManualPositions: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        letOverflow()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        divider.layer?.backgroundColor = MindmapTheme.palette(for: effectiveAppearance).glassDivider.cgColor
    }

    func update(zoom: CGFloat, selectedNode: MindmapNode?, isRoot: Bool, hasManualPositions: Bool = false) {
        let percent = Int((zoom * 100).rounded())
        zoomLabelBtn.setTitle("\(percent) %", weight: .medium, monospacedDigits: true)
        autoLayoutBtn.isEnabled = hasManualPositions
        autoLayoutBtn.toolTip = hasManualPositions
            ? "Automatisch anordnen (⇧⌘L)"
            : "Bereits automatisch angeordnet"

        let hasNode = (selectedNode != nil)
        addBranchBtn.isHidden = hasNode

        for btn in [childBtn, siblingBtn, editBtn, checkBtn, colorBtn, collapseBtn, linkBtn, deleteBtn] {
            btn.isHidden = !hasNode
        }

        if let node = selectedNode {
            siblingBtn.isEnabled = !isRoot
            deleteBtn.isEnabled = !isRoot
            collapseBtn.isEnabled = !isRoot && !node.childIds.isEmpty
            collapseBtn.setIcon(node.collapsed ? .expand : .collapse)
            checkBtn.setIcon(node.task?.checked == true ? .checkFilled : .checkCircle)
            checkBtn.isActive = (node.task?.checked == true)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func wireButtons() {
        zoomOutBtn.onClick = { [weak self] in self?.delegate?.toolbarDidZoomOut() }
        zoomLabelBtn.onClick = { [weak self] in self?.delegate?.toolbarDidResetZoom() }
        zoomInBtn.onClick = { [weak self] in self?.delegate?.toolbarDidZoomIn() }
        fitBtn.onClick = { [weak self] in self?.delegate?.toolbarDidFit() }
        autoLayoutBtn.onClick = { [weak self] in self?.delegate?.toolbarDidResetLayout() }
        addBranchBtn.onClick = { [weak self] in self?.delegate?.toolbarDidAddMainBranch() }
        childBtn.onClick = { [weak self] in self?.delegate?.toolbarDidAddChild() }
        siblingBtn.onClick = { [weak self] in self?.delegate?.toolbarDidAddSibling() }
        editBtn.onClick = { [weak self] in self?.delegate?.toolbarDidEditNode() }
        checkBtn.onClick = { [weak self] in self?.delegate?.toolbarDidToggleTaskChecked() }
        colorBtn.onClick = { [weak self] in self?.openColorMenu() }
        collapseBtn.onClick = { [weak self] in self?.delegate?.toolbarDidToggleCollapse() }
        linkBtn.onClick = { [weak self] in self?.delegate?.toolbarDidStartCrossLink() }
        deleteBtn.onClick = { [weak self] in self?.delegate?.toolbarDidDeleteNode() }
    }

    private func buildLayout() {
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: DesignMetrics.toolbarHeight)
        ])

        divider.wantsLayer = true
        divider.layer?.backgroundColor = MindmapTheme.palette(for: effectiveAppearance).glassDivider.cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 20)
        ])

        let iconButtons = [zoomOutBtn, zoomInBtn, fitBtn, autoLayoutBtn, childBtn, siblingBtn, editBtn, checkBtn, colorBtn, collapseBtn, linkBtn, deleteBtn]
        for btn in iconButtons {
            btn.fixedSize = NSSize(width: 30, height: 30)
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 30),
                btn.heightAnchor.constraint(equalToConstant: 30)
            ])
        }

        zoomLabelBtn.fixedSize = nil
        zoomLabelBtn.horizontalPadding = 8
        zoomLabelBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            zoomLabelBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 58),
            zoomLabelBtn.heightAnchor.constraint(equalToConstant: 30)
        ])

        addBranchBtn.fixedSize = nil
        addBranchBtn.horizontalPadding = 10
        addBranchBtn.translatesAutoresizingMaskIntoConstraints = false
        addBranchBtn.heightAnchor.constraint(equalToConstant: 30).isActive = true

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false

        let items: [NSView] = [
            zoomOutBtn, zoomLabelBtn, zoomInBtn, fitBtn, autoLayoutBtn, divider,
            addBranchBtn,
            childBtn, siblingBtn, editBtn, checkBtn, colorBtn, collapseBtn, linkBtn, deleteBtn
        ]
        for item in items {
            stack.addArrangedSubview(item)
        }

        glass.contentContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: glass.contentContainer.centerYAnchor)
        ])
    }

    private func openColorMenu() {
        let menu = NSMenu(title: "Astfarbe")
        for c in NodeColorId.allCases {
            let item = NSMenuItem(title: c.displayName, action: #selector(actPickColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c as NodeColorId?
            let dot = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
                MindmapTheme.branchTokens(for: c, appearance: self.effectiveAppearance).line.nsColor.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
            item.image = dot
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let clear = NSMenuItem(title: "Keine Farbe", action: #selector(actPickColor(_:)), keyEquivalent: "")
        clear.target = self
        clear.representedObject = nil as NodeColorId?
        menu.addItem(clear)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: colorBtn.bounds.height + 6), in: colorBtn)
    }

    @objc private func actPickColor(_ sender: NSMenuItem) {
        let color = sender.representedObject as? NodeColorId
        delegate?.toolbarDidSelectColor(color)
    }
}

// MARK: - Floating Glass Toast Pill (DESIGN.md §8.4, pure CustomButton!)

final class ToastView: NSView {
    private let glass = GlassSurfaceView(kind: .bar, shadow: .floating, cornerRadius: DesignMetrics.toastHeight / 2)
    private let messageLabel = NSTextField(labelWithString: "")
    private let actionButton = CustomButton(title: "", style: .glassSubtle, cornerRadius: 12)
    private var actionHandler: (() -> Void)?
    private var dismissWorkItem: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        isHidden = true

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: DesignMetrics.toastHeight)
        ])

        messageLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        messageLabel.isSelectable = false
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.horizontalPadding = 10
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        actionButton.onClick = { [weak self] in
            let handler = self?.actionHandler
            self?.hide()
            handler?()
        }

        let stack = NSStackView(views: [messageLabel, actionButton])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false

        glass.contentContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: glass.contentContainer.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        letOverflow()
    }

    func show(message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        dismissWorkItem?.cancel()
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        messageLabel.stringValue = message
        messageLabel.textColor = palette.textOnGlass.nsColor

        if let title = actionTitle, !title.isEmpty {
            actionButton.setTitle(title, weight: .semibold)
            actionButton.isHidden = false
            actionHandler = action
        } else {
            actionButton.isHidden = true
            actionHandler = nil
        }

        isHidden = false
        alphaValue = 1.0

        let duration: TimeInterval = (actionTitle != nil) ? 5.0 : 4.0
        let work = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func hide() {
        dismissWorkItem?.cancel()
        isHidden = true
    }
}
