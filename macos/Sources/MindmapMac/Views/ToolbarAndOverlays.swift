import AppKit
import MindmapCore

// MARK: - Save Status Indicator (Shape + Color + Neutral Text on Glass, ZERO NSButton!)

final class SaveStatusIndicatorView: NSView {
    private static let dotSize: CGFloat = 9
    private static let gap: CGFloat = 6

    private let dotView = StatusShapeView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var widthConstraint: NSLayoutConstraint?
    /// Only for states that need a decision.
    var onClick: (() -> Void)?

    private var currentStatus: SaveStatus = .demo
    private var isClickable = false

    /// Without enough room only the dot stays, the text is in the tooltip.
    var showsText = true {
        didSet {
            guard showsText != oldValue else { return }
            statusLabel.isHidden = !showsText
            updateWidth()
        }
    }

    /// Always the width of the longest text, so that nothing moves when the status changes.
    private(set) var textWidth: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        dotView.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(dotView)
        addSubview(statusLabel)

        let width = widthAnchor.constraint(equalToConstant: Self.dotSize)
        widthConstraint = width
        NSLayoutConstraint.activate([
            width,
            dotView.leadingAnchor.constraint(equalTo: leadingAnchor),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: Self.dotSize),
            dotView.heightAnchor.constraint(equalToConstant: Self.dotSize),

            statusLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: Self.gap),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityElement(true)
        applyStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func update(status: SaveStatus) {
        guard status != currentStatus else { return }
        currentStatus = status
        applyStatus()
    }

    override var mouseDownCanMoveWindow: Bool { !isClickable }

    /// Labels and icons are plain subviews; without this they would swallow the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    private var didPressInside = false

    /// The capsule moves the window. Taking the click here makes sure that `mouseUp` arrives.
    override func mouseDown(with event: NSEvent) {
        if !isClickable {
            didPressInside = false
            super.mouseDown(with: event)
        } else {
            didPressInside = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard isClickable, pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isClickable else { return false }
        onClick?()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStatus()
    }

    private func applyStatus() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let title: String
        let hint: String

        switch currentStatus {
        case .demo:
            title = "Demo, wird nicht gespeichert"
            hint = "Demo-Mindmaps gibt es nur, solange die App läuft."
            isClickable = false
            dotView.kind = .halfCircle(palette.warn)
            textWidth = Self.width(of: [title])

        case .server(let status, let savedAt, let error):
            title = status.label
            hint = status.hint(savedAt: savedAt, error: error)
            isClickable = status.needsDecision
            switch status {
            case .saved: dotView.kind = .filledCircle(palette.success)
            case .saving: dotView.kind = .ring(palette.accent)
            case .disconnected, .offline, .retrying: dotView.kind = .halfCircle(palette.warn)
            case .unsecured, .failed, .deleted, .conflict: dotView.kind = .triangle(palette.danger)
            }
            textWidth = Self.longestServerText
        }

        // Neutral text on glass (DESIGN.md §2.2: never colored text on glass)
        statusLabel.stringValue = title
        statusLabel.font = Self.font(clickable: isClickable)
        statusLabel.textColor = (isClickable ? palette.textOnGlass : palette.textOnGlassSecondary).nsColor
        toolTip = showsText ? hint : "\(title). \(hint)"
        setAccessibilityRole(isClickable ? .button : .staticText)
        setAccessibilityLabel("\(title). \(hint)")
        updateWidth()
    }

    private func updateWidth() {
        widthConstraint?.constant = showsText ? textWidth : Self.dotSize
    }

    private static func font(clickable: Bool) -> NSFont {
        return NSFont.systemFont(ofSize: 12, weight: clickable ? .semibold : .medium)
    }

    private static let longestServerText = width(of: MapSaveStatus.allCases.map { $0.label })

    private static func width(of texts: [String]) -> CGFloat {
        let widths = texts.map { ($0 as NSString).size(withAttributes: [.font: font(clickable: true)]).width }
        return dotSize + gap + ceil(widths.max() ?? 0) + 4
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
    func toolbarDidSetZoom(_ zoom: CGFloat)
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

    private let childBtn: CustomButton
    private let siblingBtn: CustomButton
    private let editBtn: CustomButton
    private let checkBtn: CustomButton
    private let colorBtn: CustomButton
    private let collapseBtn: CustomButton
    private let linkBtn: CustomButton
    private let deleteBtn: CustomButton

    private var hasSelectedNode = false

    override init(frame frameRect: NSRect) {
        zoomOutBtn = CustomButton(icon: .zoomOut, tooltip: "Verkleinern (⌘−)", style: .glassSubtle, cornerRadius: 15)
        zoomLabelBtn = CustomButton(title: "100 %", tooltip: "Zoomstufe wählen", style: .glassSubtle, cornerRadius: 15)
        zoomInBtn = CustomButton(icon: .zoomIn, tooltip: "Vergrößern (⌘+)", style: .glassSubtle, cornerRadius: 15)
        fitBtn = CustomButton(icon: .fit, tooltip: "Einpassen (⇧1)", style: .glassSubtle, cornerRadius: 15)
        autoLayoutBtn = CustomButton(icon: .autoLayout, tooltip: "Automatisch anordnen (⇧⌘L)", style: .glassSubtle, cornerRadius: 15)

        childBtn = CustomButton(icon: .childNode, tooltip: "Hauptast anlegen", style: .glassSubtle, cornerRadius: 15)
        siblingBtn = CustomButton(icon: .siblingNode, tooltip: "Daneben anlegen (↵)", style: .glassSubtle, cornerRadius: 15)
        editBtn = CustomButton(icon: .edit, tooltip: "Bearbeiten (Leertaste)", style: .glassSubtle, cornerRadius: 15)
        checkBtn = CustomButton(icon: .checkFilled, tooltip: "Als erledigt markieren (⌘↵)", style: .glassSubtle, cornerRadius: 15)
        colorBtn = CustomButton(icon: .palette, tooltip: "Astfarbe wählen (1–8)", style: .glassSubtle, cornerRadius: 15)
        collapseBtn = CustomButton(icon: .collapse, tooltip: "Einklappen / Ausklappen", style: .glassSubtle, cornerRadius: 15)
        linkBtn = CustomButton(icon: .crossLink, tooltip: "Querverbindung anlegen (⌘L)", style: .glassSubtle, cornerRadius: 15)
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

    /// Fixed buttons in fixed order and width (S6-02 / DESIGN.md §7.2):
    /// nothing is ever hidden or shifted when selection changes; unavailable actions are dimmed instead.
    func update(
        zoom: CGFloat,
        selectedNode: MindmapNode?,
        isRoot: Bool,
        hasManualPositions: Bool = false,
        selectedLink: CrossLink? = nil
    ) {
        updateZoom(zoom)
        autoLayoutBtn.isEnabled = hasManualPositions
        autoLayoutBtn.toolTip = hasManualPositions
            ? "Automatisch anordnen (⇧⌘L)"
            : "Bereits automatisch angeordnet"

        let hasNode = (selectedNode != nil)
        hasSelectedNode = hasNode

        childBtn.isEnabled = true
        childBtn.toolTip = hasNode ? "Kind anlegen (Tab)" : "Hauptast anlegen"
        childBtn.setAccessibilityLabel(hasNode ? "Kind anlegen" : "Hauptast anlegen")

        if let node = selectedNode {
            siblingBtn.isEnabled = !isRoot
            editBtn.isEnabled = true
            editBtn.toolTip = "Bearbeiten (Leertaste)"
            editBtn.setAccessibilityLabel("Bearbeiten")
            checkBtn.isEnabled = true
            colorBtn.isEnabled = true
            collapseBtn.isEnabled = !node.childIds.isEmpty
            collapseBtn.setIcon(node.collapsed ? .expand : .collapse)
            checkBtn.setIcon(node.task?.checked == true ? .checkFilled : .checkCircle)
            checkBtn.isActive = (node.task?.checked == true)
            linkBtn.isEnabled = true
            deleteBtn.isEnabled = !isRoot
            deleteBtn.toolTip = "Löschen (⌫)"
            deleteBtn.setAccessibilityLabel("Löschen")
        } else if selectedLink != nil {
            siblingBtn.isEnabled = false
            editBtn.isEnabled = true
            editBtn.toolTip = "Querverbindung beschriften (↵)"
            editBtn.setAccessibilityLabel("Querverbindung beschriften")
            checkBtn.isEnabled = false
            checkBtn.setIcon(.checkCircle)
            checkBtn.isActive = false
            colorBtn.isEnabled = false
            collapseBtn.isEnabled = false
            collapseBtn.setIcon(.collapse)
            linkBtn.isEnabled = false
            deleteBtn.isEnabled = true
            deleteBtn.toolTip = "Querverbindung löschen (⌫)"
            deleteBtn.setAccessibilityLabel("Querverbindung löschen")
        } else {
            siblingBtn.isEnabled = false
            editBtn.isEnabled = false
            editBtn.toolTip = "Bearbeiten (Leertaste)"
            editBtn.setAccessibilityLabel("Bearbeiten")
            checkBtn.isEnabled = false
            checkBtn.setIcon(.checkCircle)
            checkBtn.isActive = false
            colorBtn.isEnabled = false
            collapseBtn.isEnabled = false
            collapseBtn.setIcon(.collapse)
            linkBtn.isEnabled = false
            deleteBtn.isEnabled = false
            deleteBtn.toolTip = "Löschen (⌫)"
            deleteBtn.setAccessibilityLabel("Löschen")
        }
    }

    /// All that changes in every single step of a zoom gesture.
    func updateZoom(_ zoom: CGFloat) {
        zoomLabelBtn.setTitle("\(Int((zoom * 100).rounded())) %", weight: .medium, monospacedDigits: true)
        zoomOutBtn.isEnabled = zoom > DesignMetrics.minZoom + 0.005
        zoomInBtn.isEnabled = zoom < DesignMetrics.maxZoom - 0.005
    }

    private func wireButtons() {
        zoomOutBtn.onClick = { [weak self] in self?.delegate?.toolbarDidZoomOut() }
        zoomLabelBtn.onClick = { [weak self] in self?.openZoomMenu() }
        zoomInBtn.onClick = { [weak self] in self?.delegate?.toolbarDidZoomIn() }
        fitBtn.onClick = { [weak self] in self?.delegate?.toolbarDidFit() }
        autoLayoutBtn.onClick = { [weak self] in self?.delegate?.toolbarDidResetLayout() }
        childBtn.onClick = { [weak self] in
            guard let self = self else { return }
            if self.hasSelectedNode {
                self.delegate?.toolbarDidAddChild()
            } else {
                self.delegate?.toolbarDidAddMainBranch()
            }
        }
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

        zoomLabelBtn.fixedSize = NSSize(width: 58, height: 30)
        zoomLabelBtn.horizontalPadding = 6
        zoomLabelBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            zoomLabelBtn.widthAnchor.constraint(equalToConstant: 58),
            zoomLabelBtn.heightAnchor.constraint(equalToConstant: 30)
        ])

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        stack.detachesHiddenViews = false
        stack.translatesAutoresizingMaskIntoConstraints = false

        let items: [NSView] = [
            zoomOutBtn, zoomLabelBtn, zoomInBtn, fitBtn, autoLayoutBtn, divider,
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

    private func openZoomMenu() {
        let menu = NSMenu(title: "Zoomstufe")
        let levels: [(String, CGFloat)] = [
            ("50 %", 0.5),
            ("75 %", 0.75),
            ("100 %", 1.0),
            ("150 %", 1.5),
            ("200 %", 2.0)
        ]
        for (label, value) in levels {
            let item = NSMenuItem(title: label, action: #selector(actPickZoom(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: Double(value))
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let fit = NSMenuItem(title: "Einpassen", action: #selector(actPickFit), keyEquivalent: "")
        fit.target = self
        menu.addItem(fit)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: zoomLabelBtn.bounds.height + 6), in: zoomLabelBtn)
    }

    @objc private func actPickZoom(_ sender: NSMenuItem) {
        if let num = sender.representedObject as? NSNumber {
            delegate?.toolbarDidSetZoom(CGFloat(num.doubleValue))
        }
    }

    @objc private func actPickFit() {
        delegate?.toolbarDidFit()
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
    struct Message {
        let text: String
        var actionTitle: String?
        var action: (() -> Void)?
        /// False once the action no longer fits, e.g. "Rückgängig" after the next change.
        var isValid: () -> Bool = { true }
    }

    private static let maxWidth: CGFloat = 520
    private static let padding: CGFloat = 16
    private static let gap: CGFloat = 10

    private let glass = GlassSurfaceView(kind: .bar, shadow: .floating, cornerRadius: DesignMetrics.toastHeight / 2)
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let actionButton = CustomButton(title: "", style: .glassSubtle, cornerRadius: 12)
    private var dismissWorkItem: DispatchWorkItem?
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    /// On screen for a few seconds.
    private var current: Message?
    var shownText: String? { current?.text }
    /// Plain messages wait until one with an action had its time.
    private var queue: [Message] = []
    /// Stays until it is answered or no longer true. Other toasts only cover it for a while.
    private(set) var notice: Message?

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
            heightAnchor.constraint(greaterThanOrEqualToConstant: DesignMetrics.toastHeight)
        ])

        messageLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        messageLabel.isSelectable = false
        messageLabel.maximumNumberOfLines = 3
        messageLabel.cell?.truncatesLastVisibleLine = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.horizontalPadding = 10
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        actionButton.onClick = { [weak self] in self?.runAction() }

        let stack = NSStackView(views: [messageLabel, actionButton])
        stack.orientation = .horizontal
        stack.spacing = Self.gap
        stack.alignment = .centerY
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = glass.contentContainer
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Self.padding),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.padding),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 6)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        messageLabel.textColor = MindmapTheme.palette(for: effectiveAppearance).textOnGlass.nsColor
    }

    override func layout() {
        super.layout()
        letOverflow()
    }

    // MARK: - Messages

    func show(message: String, actionTitle: String? = nil, action: (() -> Void)? = nil, isValid: @escaping () -> Bool = { true }) {
        let next = Message(text: message, actionTitle: actionTitle, action: action, isValid: isValid)
        if let shown = current, shown.action != nil, shown.isValid(), action == nil {
            queue.append(next)
            return
        }
        present(next)
    }

    func hide() {
        queue.removeAll()
        showNext()
    }

    func setNotice(_ message: Message?) {
        let changed = notice?.text != message?.text
        notice = message
        if current == nil, changed { showNext() }
    }

    /// Takes away a toast whose action would now do something else.
    func dropOutdated() {
        queue.removeAll { !$0.isValid() }
        if let shown = current, !shown.isValid() { showNext() }
    }

    private func showNext() {
        dismissWorkItem?.cancel()
        current = nil
        if !queue.isEmpty {
            present(queue.removeFirst())
        } else if let notice = notice {
            render(notice)
        } else {
            isHidden = true
        }
    }

    private func present(_ message: Message) {
        current = message
        render(message)
        if let target: Any = window ?? (NSApp as Any?) {
            NSAccessibility.post(
                element: target,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: message.text,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue
                ]
            )
        }
        startCountdown()
    }

    private func startCountdown() {
        dismissWorkItem?.cancel()
        guard let shown = current, !isHovered else { return }
        let work = DispatchWorkItem { [weak self] in self?.showNext() }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (shown.action != nil ? 5 : 4), execute: work)
    }

    private func runAction() {
        let isNotice = current == nil
        guard let shown = current ?? notice else { return }
        if isNotice { notice = nil }
        showNext()
        if shown.isValid() { shown.action?() }
    }

    private func render(_ message: Message) {
        messageLabel.stringValue = message.text
        messageLabel.textColor = MindmapTheme.palette(for: effectiveAppearance).textOnGlass.nsColor

        var room = Self.maxWidth - 2 * Self.padding
        actionButton.isHidden = message.actionTitle == nil
        if let title = message.actionTitle {
            actionButton.setTitle(title, weight: .semibold)
            room -= actionButton.intrinsicContentSize.width + Self.gap
        }
        messageLabel.preferredMaxLayoutWidth = room
        isHidden = false
    }

    // MARK: - Hovering stops the time

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        dismissWorkItem?.cancel()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        startCountdown()
    }

    /// AppKit sends no `mouseExited` to a view that disappears below the pointer.
    override func viewDidHide() {
        super.viewDidHide()
        isHovered = false
    }
}

// MARK: - In-Map Search Bar (⌘F, opaque surface to keep NSVisualEffectView budget <= 5, S5-09)

final class InMapSearchBarView: NSView {
    let searchBox = PaddedTextFieldBox(placeholder: "In dieser Mindmap suchen…", showSearchIcon: true, isOnGlass: false)
    private let countLabel = NSTextField(labelWithString: "")
    private let prevBtn = CustomButton(title: "‹", tooltip: "Vorheriges Ergebnis (⇧⌘G)", style: .glassSubtle, cornerRadius: 8)
    private let nextBtn = CustomButton(title: "›", tooltip: "Nächstes Ergebnis (⌘G)", style: .glassSubtle, cornerRadius: 8)
    private let closeBtn = CustomButton(icon: .close, iconSize: 11, tooltip: "Suche schließen (Esc)", style: .glassSubtle, cornerRadius: 8)

    var onQueryChange: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onClose: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        isHidden = true

        searchBox.onChange = { [weak self] q in self?.onQueryChange?(q) }
        searchBox.onReturn = { [weak self] in
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                self?.onPrevious?()
            } else {
                self?.onNext?()
            }
        }
        searchBox.onEscape = { [weak self] in self?.onClose?() }
        searchBox.translatesAutoresizingMaskIntoConstraints = false

        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        countLabel.alignment = .right
        countLabel.isSelectable = false
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        prevBtn.fixedSize = NSSize(width: 24, height: 24)
        prevBtn.onClick = { [weak self] in self?.onPrevious?() }
        prevBtn.translatesAutoresizingMaskIntoConstraints = false

        nextBtn.fixedSize = NSSize(width: 24, height: 24)
        nextBtn.onClick = { [weak self] in self?.onNext?() }
        nextBtn.translatesAutoresizingMaskIntoConstraints = false

        closeBtn.fixedSize = NSSize(width: 24, height: 24)
        closeBtn.onClick = { [weak self] in self?.onClose?() }
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        for view in [searchBox, countLabel, prevBtn, nextBtn, closeBtn] {
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 42),
            widthAnchor.constraint(equalToConstant: 340),

            searchBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            searchBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchBox.heightAnchor.constraint(equalToConstant: 30),

            countLabel.leadingAnchor.constraint(equalTo: searchBox.trailingAnchor, constant: 8),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 54),

            prevBtn.leadingAnchor.constraint(equalTo: countLabel.trailingAnchor, constant: 6),
            prevBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            prevBtn.widthAnchor.constraint(equalToConstant: 24),
            prevBtn.heightAnchor.constraint(equalToConstant: 24),

            nextBtn.leadingAnchor.constraint(equalTo: prevBtn.trailingAnchor, constant: 2),
            nextBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            nextBtn.widthAnchor.constraint(equalToConstant: 24),
            nextBtn.heightAnchor.constraint(equalToConstant: 24),

            closeBtn.leadingAnchor.constraint(equalTo: nextBtn.trailingAnchor, constant: 2),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 24),
            closeBtn.heightAnchor.constraint(equalToConstant: 24)
        ])

        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func updateCount(currentIndex: Int, total: Int, hasQuery: Bool) {
        if !hasQuery {
            countLabel.stringValue = ""
        } else if total == 0 {
            countLabel.stringValue = "0 Treffer"
        } else {
            countLabel.stringValue = "\(currentIndex + 1) von \(total)"
        }
        prevBtn.isEnabled = total > 0
        nextBtn.isEnabled = total > 0
    }

    func focusField() {
        window?.makeFirstResponder(searchBox.textField)
        searchBox.textField.currentEditor()?.selectAll(nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let isDark = MindmapTheme.isDark(effectiveAppearance)
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = GlassKind.bar.solid(isDark: isDark).cgColor
        layer?.borderColor = palette.borderMedium.cgColor
        layer?.shadowColor = NSColor.black.cgColor
        countLabel.textColor = palette.textSecondary.nsColor
        searchBox.applyColors()
    }
}

// MARK: - Compact Opaque Floating Action Bar for Selected Cross-Link (Zero NSVisualEffectView, keeps Glass Budget <= 5)

final class CrossLinkActionBarView: NSView {
    private let labelButton = CustomButton(
        icon: .edit, iconSize: 13, title: "Beschriften",
        tooltip: "Beschriften (↵)", style: .glassSubtle, cornerRadius: 13
    )
    private let divider = NSView()
    private let deleteButton = CustomButton(
        icon: .trash, iconSize: 13, title: "Löschen",
        tooltip: "Löschen (⌫)", style: .glassDanger, cornerRadius: 13
    )

    var onEditLabel: (() -> Void)?
    var onDelete: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 17
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -3)

        labelButton.horizontalPadding = 9
        labelButton.onClick = { [weak self] in self?.onEditLabel?() }
        deleteButton.horizontalPadding = 9
        deleteButton.onClick = { [weak self] in self?.onDelete?() }

        divider.wantsLayer = true
        for view in [labelButton, divider, deleteButton] { addSubview(view) }
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Querverbindung-Aktionen")
        applyColors()
        sizeToFitBar()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        letOverflow()
    }

    func sizeToFitBar() {
        let labelW = ceil(labelButton.intrinsicContentSize.width)
        let deleteW = ceil(deleteButton.intrinsicContentSize.width)
        let h: CGFloat = 34
        let btnH: CGFloat = 26
        let pad: CGFloat = 4
        let gap: CGFloat = 4
        labelButton.frame = NSRect(x: pad, y: (h - btnH) / 2, width: labelW, height: btnH)
        divider.frame = NSRect(x: labelButton.frame.maxX + gap, y: 9, width: 1, height: 16)
        deleteButton.frame = NSRect(x: divider.frame.maxX + gap, y: (h - btnH) / 2, width: deleteW, height: btnH)
        setFrameSize(NSSize(width: deleteButton.frame.maxX + pad, height: h))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let isDark = MindmapTheme.isDark(effectiveAppearance)
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = GlassKind.bar.solid(isDark: isDark).cgColor
        layer?.borderColor = palette.borderMedium.cgColor
        layer?.shadowColor = NSColor.black.cgColor
        divider.layer?.backgroundColor = palette.borderSubtle.cgColor
    }
}
