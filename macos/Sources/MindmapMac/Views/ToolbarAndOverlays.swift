import AppKit
import MindmapCore

// MARK: - Save Status Indicator (Shape + Color + Neutral Text on Glass, DESIGN.md §8.1)

final class SaveStatusIndicatorView: NSView {
    private let dotView = StatusShapeView()
    private let statusButton = NSButton(title: "Gespeichert", target: nil, action: nil)
    var onConflictClick: (() -> Void)?

    private var currentStatus: SaveStatus = .saved(Date())

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        dotView.translatesAutoresizingMaskIntoConstraints = false
        statusButton.isBordered = false
        statusButton.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        statusButton.target = self
        statusButton.action = #selector(handleClick)
        statusButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(dotView)
        addSubview(statusButton)

        NSLayoutConstraint.activate([
            dotView.leadingAnchor.constraint(equalTo: leadingAnchor),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 9),
            dotView.heightAnchor.constraint(equalToConstant: 9),

            statusButton.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 6),
            statusButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        applyStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func update(status: SaveStatus) {
        currentStatus = status
        applyStatus()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStatus()
    }

    private func applyStatus() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let title: String
        let clickable: Bool

        switch currentStatus {
        case .saved(let date):
            title = "Gespeichert"
            clickable = false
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
            clickable = false
            dotView.kind = .ring(palette.accent)
            toolTip = "Änderungen werden übertragen"

        case .offlineSaved:
            title = "Offline gespeichert"
            clickable = false
            dotView.kind = .halfCircle(palette.warn)
            toolTip = "Auf diesem Gerät gesichert. Wird übertragen, sobald der Server erreichbar ist."

        case .conflict:
            title = "Konflikt"
            clickable = true
            dotView.kind = .triangle(palette.danger)
            toolTip = "Diese Mindmap wurde woanders geändert. Klicken zum Vergleichen."
        }

        // Neutral text on glass (never colored text on glass, DESIGN.md §2.2!)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: clickable ? .semibold : .medium),
            .foregroundColor: (clickable ? palette.textOnGlass : palette.textOnGlassSecondary).nsColor
        ]
        statusButton.attributedTitle = NSAttributedString(string: title, attributes: attrs)
        statusButton.isEnabled = clickable
    }

    @objc private func handleClick() {
        if case .conflict = currentStatus {
            onConflictClick?()
        }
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

// MARK: - Bottom Floating Glass Toolbar (DESIGN.md §7.2)

protocol FloatingToolbarDelegate: AnyObject {
    func toolbarDidZoomOut()
    func toolbarDidResetZoom()
    func toolbarDidZoomIn()
    func toolbarDidFit()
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

    private let zoomOutBtn: GlassActionButton
    private let zoomLabelBtn: GlassActionButton
    private let zoomInBtn: GlassActionButton
    private let fitBtn: GlassActionButton
    private let divider = NSView()

    // No-selection button
    private let addBranchBtn: GlassActionButton

    // Node-selected buttons
    private let childBtn: GlassActionButton
    private let siblingBtn: GlassActionButton
    private let editBtn: GlassActionButton
    private let checkBtn: GlassActionButton
    private let colorBtn: GlassActionButton
    private let collapseBtn: GlassActionButton
    private let linkBtn: GlassActionButton
    private let deleteBtn: GlassActionButton

    override init(frame frameRect: NSRect) {
        zoomOutBtn = GlassActionButton(icon: .zoomOut, tooltip: "Verkleinern (⌘−)", target: nil, action: nil)
        zoomLabelBtn = GlassActionButton(title: "100 %", tooltip: "Auf 100 % zurücksetzen (⌘0)", target: nil, action: nil)
        zoomInBtn = GlassActionButton(icon: .zoomIn, tooltip: "Vergrößern (⌘+)", target: nil, action: nil)
        fitBtn = GlassActionButton(icon: .fit, tooltip: "Einpassen (⇧1)", target: nil, action: nil)

        addBranchBtn = GlassActionButton(icon: .plus, title: "Ast", tooltip: "Neuen Hauptast anlegen", target: nil, action: nil)

        childBtn = GlassActionButton(icon: .childNode, tooltip: "Unterknoten (Tab)", target: nil, action: nil)
        siblingBtn = GlassActionButton(icon: .siblingNode, tooltip: "Geschwister (↵)", target: nil, action: nil)
        editBtn = GlassActionButton(icon: .edit, tooltip: "Bearbeiten (Leertaste)", target: nil, action: nil)
        checkBtn = GlassActionButton(icon: .checkFilled, tooltip: "Abhaken (⌘↵)", target: nil, action: nil)
        colorBtn = GlassActionButton(icon: .palette, tooltip: "Astfarbe wählen (1–8)", target: nil, action: nil)
        collapseBtn = GlassActionButton(icon: .collapse, tooltip: "Einklappen / Ausklappen", target: nil, action: nil)
        linkBtn = GlassActionButton(icon: .crossLink, tooltip: "Querverbindung (⌘L)", target: nil, action: nil)
        deleteBtn = GlassActionButton(icon: .trash, tooltip: "Löschen (⌫)", target: nil, action: nil)

        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        wireButtons()
        buildLayout()
        update(zoom: 1.0, selectedNode: nil, isRoot: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        letOverflow()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        divider.layer?.backgroundColor = palette.glassDivider.cgColor
    }

    func update(zoom: CGFloat, selectedNode: MindmapNode?, isRoot: Bool) {
        let percent = Int((zoom * 100).rounded())
        zoomLabelBtn.setButtonTitle("\(percent) %")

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
            checkBtn.setActive(node.task?.checked == true)
        }
    }

    private func wireButtons() {
        zoomOutBtn.target = self; zoomOutBtn.action = #selector(actZoomOut)
        zoomLabelBtn.target = self; zoomLabelBtn.action = #selector(actZoomReset)
        zoomInBtn.target = self; zoomInBtn.action = #selector(actZoomIn)
        fitBtn.target = self; fitBtn.action = #selector(actFit)
        addBranchBtn.target = self; addBranchBtn.action = #selector(actAddBranch)
        childBtn.target = self; childBtn.action = #selector(actChild)
        siblingBtn.target = self; siblingBtn.action = #selector(actSibling)
        editBtn.target = self; editBtn.action = #selector(actEdit)
        checkBtn.target = self; checkBtn.action = #selector(actCheck)
        colorBtn.target = self; colorBtn.action = #selector(actColorMenu(_:))
        collapseBtn.target = self; collapseBtn.action = #selector(actCollapse)
        linkBtn.target = self; linkBtn.action = #selector(actLink)
        deleteBtn.target = self; deleteBtn.action = #selector(actDelete)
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

        let iconButtons = [zoomOutBtn, zoomInBtn, fitBtn, childBtn, siblingBtn, editBtn, checkBtn, colorBtn, collapseBtn, linkBtn, deleteBtn]
        for btn in iconButtons {
            btn.cornerRadius = 15
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 30),
                btn.heightAnchor.constraint(equalToConstant: 30)
            ])
        }

        zoomLabelBtn.cornerRadius = 15
        zoomLabelBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            zoomLabelBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            zoomLabelBtn.heightAnchor.constraint(equalToConstant: 30)
        ])

        addBranchBtn.cornerRadius = 15
        addBranchBtn.translatesAutoresizingMaskIntoConstraints = false
        addBranchBtn.heightAnchor.constraint(equalToConstant: 30).isActive = true

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false

        let items: [NSView] = [
            zoomOutBtn, zoomLabelBtn, zoomInBtn, fitBtn, divider,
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

    @objc private func actZoomOut() { delegate?.toolbarDidZoomOut() }
    @objc private func actZoomReset() { delegate?.toolbarDidResetZoom() }
    @objc private func actZoomIn() { delegate?.toolbarDidZoomIn() }
    @objc private func actFit() { delegate?.toolbarDidFit() }
    @objc private func actAddBranch() { delegate?.toolbarDidAddMainBranch() }
    @objc private func actChild() { delegate?.toolbarDidAddChild() }
    @objc private func actSibling() { delegate?.toolbarDidAddSibling() }
    @objc private func actEdit() { delegate?.toolbarDidEditNode() }
    @objc private func actCheck() { delegate?.toolbarDidToggleTaskChecked() }
    @objc private func actCollapse() { delegate?.toolbarDidToggleCollapse() }
    @objc private func actLink() { delegate?.toolbarDidStartCrossLink() }
    @objc private func actDelete() { delegate?.toolbarDidDeleteNode() }

    @objc private func actColorMenu(_ sender: NSButton) {
        let menu = NSMenu(title: "Astfarbe")
        for c in NodeColorId.allCases {
            let item = NSMenuItem(title: c.displayName, action: #selector(actPickColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c.rawValue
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
        menu.addItem(clear)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 6), in: sender)
    }

    @objc private func actPickColor(_ sender: NSMenuItem) {
        let color = (sender.representedObject as? String).flatMap { NodeColorId(rawValue: $0) }
        delegate?.toolbarDidSelectColor(color)
    }
}

// MARK: - Floating Glass Toast Pill (DESIGN.md §8.4)

final class ToastView: NSView {
    private let glass = GlassSurfaceView(kind: .bar, shadow: .floating, cornerRadius: DesignMetrics.toastHeight / 2)
    private let messageLabel = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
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
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.isBordered = false
        actionButton.target = self
        actionButton.action = #selector(handleAction)
        actionButton.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [messageLabel, actionButton])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false

        glass.contentContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor, constant: -16),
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
            actionButton.isHidden = false
            actionHandler = action
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: palette.textOnGlass.nsColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
            actionButton.attributedTitle = NSAttributedString(string: title, attributes: attrs)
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

    @objc private func handleAction() {
        let handler = actionHandler
        hide()
        handler?()
    }
}
