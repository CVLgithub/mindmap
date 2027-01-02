import AppKit
import MindmapCore

// MARK: - Readable Indented Tree Preview (History, Conflict & Trash, S6-06)

final class TreePreviewView: NSView {
    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()
    private let previewData: TreePreviewData
    private let onBringBack: ((String) -> Void)?
    private var rowViews: [NSView] = []
    private let moreLabel = NSTextField(labelWithString: "")

    init(
        document: MindmapDocument,
        comparingWith other: MindmapDocument? = nil,
        mode: VersionCompare.PreviewMode = .plain,
        onBringBack: ((String) -> Void)? = nil
    ) {
        self.previewData = VersionCompare.buildTreePreview(for: document, comparingWith: other, mode: mode)
        self.onBringBack = onBringBack
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous

        docView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutRows() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        buildRows()
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    var missingCount: Int {
        previewData.totalMissingCount
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = palette.canvas.cgColor
        moreLabel.textColor = palette.textSecondary.nsColor
    }

    private func buildRows() {
        for row in previewData.rows {
            let rowView = TreePreviewRowView(
                row: row,
                onBringBack: (row.isMissingTop && onBringBack != nil) ? { [weak self] in
                    self?.onBringBack?(row.nodeId)
                } : nil
            )
            docView.addSubview(rowView)
            rowViews.append(rowView)
        }
        if previewData.omittedCount > 0 && !previewData.rows.contains(where: { $0.isGap }) {
            moreLabel.stringValue = "… und \(previewData.omittedCount) weitere Knoten"
            moreLabel.font = NSFont.systemFont(ofSize: 11.5)
            moreLabel.isSelectable = false
            docView.addSubview(moreLabel)
            rowViews.append(moreLabel)
        }
        layoutRows()

        if let firstMissing = previewData.firstMissingRowIndex, firstMissing < rowViews.count {
            let target = rowViews[firstMissing].frame
            DispatchQueue.main.async { [weak self] in
                self?.docView.scrollToVisible(target.insetBy(dx: 0, dy: -8))
            }
        }
    }

    private func layoutRows() {
        let width = max(160, scrollView.contentView.bounds.width)
        var y: CGFloat = 6
        for row in rowViews {
            let h: CGFloat = (row is TreePreviewRowView) ? 26 : 20
            let insetX: CGFloat = (row is TreePreviewRowView) ? 6 : 12
            row.frame = NSRect(x: insetX, y: y, width: width - insetX * 2, height: h)
            y += h + 2
        }
        docView.frame = NSRect(x: 0, y: 0, width: width, height: max(scrollView.contentView.bounds.height, y + 6))
    }
}

private final class TreePreviewRowView: NSView {
    private let row: TreePreviewRow
    private let markerLabel = NSTextField(labelWithString: "")
    private let textLabel = NSTextField(labelWithString: "")
    private let bringBackButton: CustomButton?

    init(row: TreePreviewRow, onBringBack: (() -> Void)?) {
        self.row = row
        if let onBringBack = onBringBack {
            let btn = CustomButton(title: "Ast zurückholen", style: .pillNeutral, cornerRadius: 9, onClick: onBringBack)
            btn.horizontalPadding = 8
            self.bringBackButton = btn
        } else {
            self.bringBackButton = nil
        }
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 6

        markerLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        markerLabel.alignment = .center
        markerLabel.isSelectable = false
        markerLabel.stringValue = row.isGap ? "" : row.markerSymbol

        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.isSelectable = false

        addSubview(markerLabel)
        addSubview(textLabel)
        if let btn = bringBackButton { addSubview(btn) }
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        if row.isGap {
            layer?.backgroundColor = NSColor.clear.cgColor
            textLabel.font = NSFont.systemFont(ofSize: 11.5)
            textLabel.textColor = palette.textSecondary.nsColor
            textLabel.stringValue = row.text
            return
        }
        let fg: NSColor
        switch row.marker {
        case .unchanged:
            fg = palette.text.nsColor
            layer?.backgroundColor = NSColor.clear.cgColor
        case .added:
            fg = palette.successText.nsColor
            markerLabel.textColor = palette.successText.nsColor
            layer?.backgroundColor = palette.successSoft.cgColor
        case .changed:
            fg = palette.accentText.nsColor
            markerLabel.textColor = palette.accentText.nsColor
            layer?.backgroundColor = palette.accentSoft.cgColor
        case .removed:
            fg = palette.danger.nsColor
            markerLabel.textColor = palette.danger.nsColor
            layer?.backgroundColor = palette.dangerSoft.cgColor
        }

        let bullet: String
        if let checked = row.taskChecked {
            bullet = checked ? "✓ " : "○ "
        } else {
            bullet = row.depth == 0 ? "" : "· "
        }
        let font = NSFont.systemFont(ofSize: row.depth == 0 ? 12.5 : 12, weight: row.depth == 0 ? .semibold : .regular)
        if row.marker == .removed {
            textLabel.attributedStringValue = NSAttributedString(string: bullet + row.text, attributes: [
                .font: font, .foregroundColor: fg, .strikethroughStyle: NSUnderlineStyle.single.rawValue
            ])
        } else {
            textLabel.font = font
            textLabel.textColor = fg
            textLabel.stringValue = bullet + row.text
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let indent = CGFloat(min(row.depth, 6)) * 14
        let markerW: CGFloat = 14
        markerLabel.frame = NSRect(x: 4 + indent, y: floor((h - 16) / 2), width: markerW, height: 16)

        var trailingW: CGFloat = 6
        if let btn = bringBackButton {
            let bw = min(130, ceil(btn.intrinsicContentSize.width))
            btn.frame = NSRect(x: w - bw - 4, y: floor((h - 20) / 2), width: bw, height: 20)
            trailingW = bw + 10
        }
        let textX = 4 + indent + markerW + 2
        textLabel.frame = NSRect(x: textX, y: floor((h - 16) / 2), width: max(20, w - textX - trailingW), height: 16)
    }
}

// MARK: - Conflict Dialog Sheet (CustomDialogPanel + Readable TreePreviewView, S6-06)

final class ConflictSheetController: NSWindowController {
    private static let size = NSSize(width: 760, height: 520)

    private let state: AppState
    private let onClose: () -> Void

    private let messageLabel = NSTextField(wrappingLabelWithString: "Diese Mindmap wurde auf einem anderen Gerät geändert, während du hier gearbeitet hast. Wähle, was gelten soll.")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let columns = NSStackView()
    private var buttons: [CustomButton] = []
    private var shownConflict: MapConflict?

    init(state: AppState, conflict: MapConflict, onClose: @escaping () -> Void) {
        self.state = state
        self.onClose = onClose

        let panel = CustomDialogPanel(size: Self.size, title: "Zwei Fassungen")
        super.init(window: panel)

        panel.onConfirm = { [weak self] in self?.choose(.keepBoth) }
        panel.onCancel = { [weak self] in self?.later() }
        buildUI(in: panel)
        show(conflict)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
        state.refreshConflict { [weak self] result in
            if case .success(true) = result { self?.showNewest(message: "Die andere Fassung wurde inzwischen noch geändert.") }
        }
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(origin: .zero, size: Self.size))
        panel.contentView = surface
        let content = surface.contentView

        let title = NSTextField(labelWithString: "Zwei Fassungen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = MindmapTheme.textOnGlass
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = NSFont.systemFont(ofSize: 13)
        messageLabel.textColor = MindmapTheme.textOnGlassSecondary
        messageLabel.isSelectable = false
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 12
        columns.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        summaryLabel.textColor = MindmapTheme.textOnGlassSecondary
        summaryLabel.maximumNumberOfLines = 2
        summaryLabel.cell?.truncatesLastVisibleLine = true
        summaryLabel.yieldToLayout()
        summaryLabel.isSelectable = false
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        let laterBtn = CustomButton(title: "Später", style: .glassSubtle, cornerRadius: 17) { [weak self] in
            self?.later()
        }
        let useServerBtn = CustomButton(title: "Andere übernehmen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.choose(.useServer)
        }
        let keepMineBtn = CustomButton(title: "Diese behalten", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.choose(.keepMine)
        }
        let keepBothBtn = CustomButton(title: "Beide behalten", style: .pillPrimary, cornerRadius: 17) { [weak self] in
            self?.choose(.keepBoth)
        }
        buttons = [laterBtn, useServerBtn, keepMineBtn, keepBothBtn]

        for idx in buttons.indices {
            buttons[idx].nextKeyView = buttons[(idx + 1) % buttons.count]
        }

        for btn in buttons {
            btn.horizontalPadding = 14
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }
        for view in [title, messageLabel, columns, summaryLabel] { content.addSubview(view) }
        for button in buttons { content.addSubview(button) }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            messageLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            messageLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            messageLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),

            columns.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            columns.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            columns.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 54),
            columns.heightAnchor.constraint(equalToConstant: 290),

            summaryLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            summaryLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            summaryLabel.topAnchor.constraint(equalTo: columns.bottomAnchor, constant: 10),

            laterBtn.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            laterBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            keepBothBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            keepBothBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            keepMineBtn.trailingAnchor.constraint(equalTo: keepBothBtn.leadingAnchor, constant: -8),
            keepMineBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            useServerBtn.trailingAnchor.constraint(equalTo: keepMineBtn.leadingAnchor, constant: -8),
            useServerBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
    }

    private func show(_ conflict: MapConflict) {
        guard conflict != shownConflict else { return }
        shownConflict = conflict
        let local = conflict.localDocument
        let other = conflict.details.serverMap
        let cmp = VersionCompare.compare(here: local, there: other)
        let palette = MindmapTheme.palette(for: columns.effectiveAppearance)

        let localTime = MindmapIdentifiers.formatGermanMoment(local.updatedAt)
        let otherTime = MindmapIdentifiers.formatGermanMoment(other.updatedAt)

        for card in columns.arrangedSubviews { card.removeFromSuperview() }
        for card in [
            makeVersionCard(heading: "Dieses Gerät, \(localTime)", doc: local, other: other, palette: palette),
            makeVersionCard(heading: "Andere Fassung, \(otherTime)", doc: other, other: local, palette: palette)
        ] {
            columns.addArrangedSubview(card)
            card.heightAnchor.constraint(equalTo: columns.heightAnchor).isActive = true
        }
        summaryLabel.stringValue = cmp.summary
    }

    private func showNewest(message: String) {
        guard let conflict = state.currentConflict else { return close() }
        show(conflict)
        messageLabel.stringValue = message
        messageLabel.textColor = MindmapTheme.textOnGlass
    }

    private var isBusy: Bool { !(buttons.first?.isEnabled ?? true) }

    private func later() {
        if !isBusy { close() }
    }

    private func choose(_ resolution: AppState.ConflictResolution) {
        guard !isBusy else { return }
        buttons.forEach { $0.isEnabled = false }
        state.resolveConflict(resolution) { [weak self] problem in
            guard let self = self else { return }
            self.buttons.forEach { $0.isEnabled = true }
            if let problem = problem { self.showNewest(message: problem) } else { self.close() }
        }
    }

    override func close() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onClose()
    }

    private func makeVersionCard(
        heading: String,
        doc: MindmapDocument,
        other: MindmapDocument,
        palette: MindmapPalette
    ) -> NSView {
        let card = DynamicSurfaceCardView(cornerRadius: 14)
        card.layer?.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: heading)
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.textColor = MindmapTheme.text
        title.lineBreakMode = .byTruncatingTail
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        let meta = NSTextField(labelWithString: "\(doc.nodes.count) Knoten · + nur hier · ~ verschieden")
        meta.font = NSFont.systemFont(ofSize: 11)
        meta.textColor = MindmapTheme.textSecondary
        meta.isSelectable = false
        meta.translatesAutoresizingMaskIntoConstraints = false

        let preview = TreePreviewView(document: doc, comparingWith: other, mode: .conflict)
        preview.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(title)
        card.addSubview(meta)
        card.addSubview(preview)

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            title.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            title.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            meta.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            meta.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            meta.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            preview.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            preview.topAnchor.constraint(equalTo: meta.bottomAnchor, constant: 8),
            preview.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
        ])
        return card
    }
}

// MARK: - Server Settings Sheet (S6-04: URL normalization, test-before-save, fixed-height status card)

private final class AppearanceCallbackView: NSView {
    var onAppearanceChange: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

final class ServerSettingsSheetController: NSWindowController {
    private static let panelSize = NSSize(width: 520, height: 526)

    private static let updateDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    private let state: AppState
    private let updater = AppUpdater.shared
    private let urlBox = PaddedTextFieldBox(placeholder: "https://mindmap.example", showSearchIcon: false, isOnGlass: false)
    private let demoToggle = CustomToggleSwitch(title: "Lokalen Demo-Modus verwenden (ohne Server)")
    private let statusCard = AppearanceCallbackView()
    private let statusDot = NSView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let testButton: CustomButton
    private let updateCheckToggle = CustomToggleSwitch(title: "Täglich nach Updates suchen")
    private let updateInstallToggle = CustomToggleSwitch(title: "Updates ohne Nachfrage installieren")
    private let updateButton: CustomButton
    private let updateStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let saveAnywayButton: CustomButton
    private let cancelButton: CustomButton
    private let saveButton: CustomButton
    private let onSave: (_ address: String, _ demoMode: Bool) -> Void
    private let onDismiss: () -> Void

    private var isTesting = false
    private var pendingSaveAddress: String?
    private var statusKind: StatusKind = .info

    private enum StatusKind {
        case info, running, success, error
    }

    /// `onSave` runs after the sheet is gone, so that a question can take its place.
    init(state: AppState, onSave: @escaping (_ address: String, _ demoMode: Bool) -> Void, onDismiss: @escaping () -> Void) {
        self.state = state
        self.onSave = onSave
        self.onDismiss = onDismiss
        self.testButton = CustomButton(title: "Verbindung testen", style: .pillNeutral, cornerRadius: 16)
        self.updateButton = CustomButton(title: "Jetzt suchen", style: .pillNeutral, cornerRadius: 16)
        self.saveAnywayButton = CustomButton(title: "Trotzdem speichern", style: .pillNeutral, cornerRadius: 17)
        self.cancelButton = CustomButton(title: "Abbrechen", style: .pillNeutral, cornerRadius: 17)
        self.saveButton = CustomButton(title: "Speichern", style: .pillPrimary, cornerRadius: 17)

        let panel = CustomDialogPanel(size: Self.panelSize, title: "Server & Modus")
        super.init(window: panel)

        panel.onConfirm = { [weak self] in self?.handleSave() }
        panel.onCancel = { [weak self] in self?.closeSheet() }
        buildUI(in: panel)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleUpdaterDidChange),
            name: AppUpdater.didChange,
            object: updater
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
        panel.makeFirstResponder(urlBox.textField)
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(origin: .zero, size: Self.panelSize))
        panel.contentView = surface
        let content = surface.contentView

        let title = NSTextField(labelWithString: "Server & Modus")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = MindmapTheme.textOnGlass
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        let urlCaption = NSTextField(labelWithString: "Server-Adresse")
        urlCaption.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        urlCaption.textColor = MindmapTheme.textOnGlassSecondary
        urlCaption.isSelectable = false
        urlCaption.translatesAutoresizingMaskIntoConstraints = false

        urlBox.stringValue = state.serverURLString
        urlBox.onChange = { [weak self] _ in
            self?.saveAnywayButton.isHidden = true
            self?.pendingSaveAddress = nil
        }
        urlBox.onReturn = { [weak self] in self?.handleSave() }
        urlBox.translatesAutoresizingMaskIntoConstraints = false

        demoToggle.isOn = state.isDemoMode
        demoToggle.onToggle = { [weak self] isDemo in
            if isDemo {
                self?.saveAnywayButton.isHidden = true
                self?.pendingSaveAddress = nil
            }
        }
        demoToggle.translatesAutoresizingMaskIntoConstraints = false

        testButton.horizontalPadding = 14
        testButton.translatesAutoresizingMaskIntoConstraints = false
        testButton.onClick = { [weak self] in self?.handleTestConnection() }

        // Opaque fixed-height status card (room for ~5 lines so nothing jumps when testing, S6-04).
        statusCard.wantsLayer = true
        statusCard.layer?.cornerRadius = 10
        statusCard.layer?.cornerCurve = .continuous
        statusCard.layer?.borderWidth = 1
        statusCard.onAppearanceChange = { [weak self] in self?.applyStatusColors() }
        statusCard.translatesAutoresizingMaskIntoConstraints = false

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4.5
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.isSelectable = true
        statusLabel.maximumNumberOfLines = 5
        statusLabel.cell?.truncatesLastVisibleLine = true
        statusLabel.yieldToLayout()
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        statusCard.addSubview(statusDot)
        statusCard.addSubview(statusLabel)

        let updatesCaption = NSTextField(labelWithString: "Updates")
        updatesCaption.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        updatesCaption.textColor = MindmapTheme.textOnGlassSecondary
        updatesCaption.isSelectable = false
        updatesCaption.translatesAutoresizingMaskIntoConstraints = false

        configureUpdateControls()

        saveAnywayButton.isHidden = true
        saveAnywayButton.onClick = { [weak self] in self?.handleSaveAnyway() }
        cancelButton.onClick = { [weak self] in self?.closeSheet() }
        saveButton.onClick = { [weak self] in self?.handleSave() }

        for btn in [saveAnywayButton, cancelButton, saveButton] {
            btn.horizontalPadding = 14
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }

        for view in [
            title, urlCaption, urlBox, demoToggle, testButton, statusCard,
            updatesCaption, updateCheckToggle, updateInstallToggle, updateButton, updateStatusLabel,
            saveAnywayButton, cancelButton, saveButton
        ] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            urlCaption.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            urlCaption.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 16),

            urlBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            urlBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            urlBox.topAnchor.constraint(equalTo: urlCaption.bottomAnchor, constant: 6),
            urlBox.heightAnchor.constraint(equalToConstant: 32),

            demoToggle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            demoToggle.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            demoToggle.topAnchor.constraint(equalTo: urlBox.bottomAnchor, constant: 14),
            demoToggle.heightAnchor.constraint(equalToConstant: 24),

            testButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            testButton.topAnchor.constraint(equalTo: demoToggle.bottomAnchor, constant: 14),
            testButton.heightAnchor.constraint(equalToConstant: 32),

            statusCard.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusCard.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            statusCard.topAnchor.constraint(equalTo: testButton.bottomAnchor, constant: 12),
            statusCard.heightAnchor.constraint(equalToConstant: 96),

            statusDot.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 12),
            statusDot.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: 14),
            statusDot.widthAnchor.constraint(equalToConstant: 9),
            statusDot.heightAnchor.constraint(equalToConstant: 9),

            statusLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 9),
            statusLabel.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -12),
            statusLabel.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: 10),
            statusLabel.bottomAnchor.constraint(lessThanOrEqualTo: statusCard.bottomAnchor, constant: -8),

            updatesCaption.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            updatesCaption.topAnchor.constraint(equalTo: statusCard.bottomAnchor, constant: 16),

            updateCheckToggle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            updateCheckToggle.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            updateCheckToggle.topAnchor.constraint(equalTo: updatesCaption.bottomAnchor, constant: 8),
            updateCheckToggle.heightAnchor.constraint(equalToConstant: 24),

            updateInstallToggle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            updateInstallToggle.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            updateInstallToggle.topAnchor.constraint(equalTo: updateCheckToggle.bottomAnchor, constant: 10),
            updateInstallToggle.heightAnchor.constraint(equalToConstant: 24),

            updateButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            updateButton.topAnchor.constraint(equalTo: updateInstallToggle.bottomAnchor, constant: 12),
            updateButton.heightAnchor.constraint(equalToConstant: 32),

            updateStatusLabel.leadingAnchor.constraint(equalTo: updateButton.trailingAnchor, constant: 12),
            updateStatusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            updateStatusLabel.centerYAnchor.constraint(equalTo: updateButton.centerYAnchor),

            saveAnywayButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            saveAnywayButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            saveButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            saveButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            cancelButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -8),
            cancelButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])

        urlBox.textField.nextKeyView = demoToggle
        demoToggle.nextKeyView = testButton
        testButton.nextKeyView = updateCheckToggle
        updateCheckToggle.nextKeyView = updateInstallToggle
        updateInstallToggle.nextKeyView = updateButton
        updateButton.nextKeyView = cancelButton
        cancelButton.nextKeyView = saveButton
        saveButton.nextKeyView = urlBox.textField

        if let certProblem = state.certificateProblem {
            setStatus(.error, text: certProblem)
        } else {
            setStatus(.info, text: "HTTPS-Zertifikate werden strikt über den macOS-Schlüsselbund geprüft.")
        }
    }

    private func setStatus(_ kind: StatusKind, text: String) {
        statusKind = kind
        statusLabel.stringValue = text
        applyStatusColors()
    }

    private func applyStatusColors() {
        let palette = MindmapTheme.palette(for: statusCard.effectiveAppearance)
        statusCard.layer?.backgroundColor = palette.surface.cgColor
        switch statusKind {
        case .info:
            statusDot.layer?.backgroundColor = palette.borderControl.cgColor
            statusCard.layer?.borderColor = palette.borderSubtle.cgColor
            statusLabel.textColor = palette.textSecondary.nsColor
        case .running:
            statusDot.layer?.backgroundColor = palette.accent.cgColor
            statusCard.layer?.borderColor = palette.borderMedium.cgColor
            statusLabel.textColor = palette.text.nsColor
        case .success:
            statusDot.layer?.backgroundColor = palette.success.cgColor
            statusCard.layer?.borderColor = palette.success.withAlpha(0.35).cgColor
            statusLabel.textColor = palette.text.nsColor
        case .error:
            statusDot.layer?.backgroundColor = palette.danger.cgColor
            statusCard.layer?.borderColor = palette.dangerBorder.cgColor
            statusLabel.textColor = palette.danger.nsColor
        }
    }

    private func normalizeFieldAddress() -> String? {
        switch ServerURLNormalizer.normalize(urlBox.stringValue) {
        case .success(let normalized):
            if urlBox.stringValue != normalized {
                urlBox.stringValue = normalized
            }
            return normalized
        case .failure(let err):
            setStatus(.error, text: err.germanMessage)
            saveAnywayButton.isHidden = true
            pendingSaveAddress = nil
            return nil
        }
    }

    private func setBusy(_ busy: Bool) {
        isTesting = busy
        testButton.isEnabled = !busy
        saveButton.isEnabled = !busy
        saveAnywayButton.isEnabled = !busy
    }

    // MARK: Updates

    private func configureUpdateControls() {
        updateCheckToggle.isOn = updater.checksByItself
        updateInstallToggle.isOn = updater.checksByItself && updater.installsByItself
        updateCheckToggle.onToggle = { [weak self] _ in self?.refreshUpdateControls() }
        for toggle in [updateCheckToggle, updateInstallToggle] {
            toggle.translatesAutoresizingMaskIntoConstraints = false
        }

        updateButton.horizontalPadding = 14
        updateButton.translatesAutoresizingMaskIntoConstraints = false
        updateButton.onClick = { [weak self] in self?.updater.check() }

        updateStatusLabel.font = NSFont.systemFont(ofSize: 12)
        updateStatusLabel.textColor = MindmapTheme.textOnGlassSecondary
        updateStatusLabel.isSelectable = false
        updateStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        refreshUpdateControls()
    }

    @objc private func handleUpdaterDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshUpdateControls()
        }
    }

    private func applyUpdateSettings() {
        guard updater.isAvailable else { return }
        updater.checksByItself = updateCheckToggle.isOn
        if updateCheckToggle.isOn { updater.installsByItself = updateInstallToggle.isOn }
    }

    private func refreshUpdateControls() {
        let isAvailable = updater.isAvailable
        updateCheckToggle.isEnabled = isAvailable
        updateInstallToggle.isEnabled = isAvailable && updateCheckToggle.isOn
        updateButton.isEnabled = isAvailable
        if !isAvailable {
            updateStatusLabel.stringValue = "Hier nicht verfügbar"
        } else if let date = updater.lastCheck {
            updateStatusLabel.stringValue = "Zuletzt gesucht: \(Self.updateDateFormatter.string(from: date))"
        } else {
            updateStatusLabel.stringValue = "Noch nicht gesucht"
        }
    }

    private func handleTestConnection() {
        guard !isTesting, let normalized = normalizeFieldAddress() else { return }
        saveAnywayButton.isHidden = true
        pendingSaveAddress = nil
        setBusy(true)
        setStatus(.running, text: "Verbindung zu \(normalized) wird geprüft…")
        state.testConnection(urlString: normalized) { [weak self] result in
            guard let self = self else { return }
            self.setBusy(false)
            switch result {
            case .success(let check):
                // Turn off Demo mode visibly when a server test succeeds (S6-04 point 3).
                if self.demoToggle.isOn {
                    self.demoToggle.isOn = false
                }
                if let redirected = check.redirectedBaseURL {
                    self.urlBox.stringValue = redirected
                    self.setStatus(.success, text: "Verbindung erfolgreich – Server leitet auf \(redirected) um. Adresse übernommen.")
                } else {
                    self.setStatus(.success, text: "Verbindung erfolgreich (Formatversion \(check.health.formatVersion)).")
                }
            case .failure(let err):
                self.setStatus(.error, text: err.localizedDescriptionGerman)
            }
        }
    }

    private func handleSave() {
        guard !isTesting else { return }
        let wantsDemo = demoToggle.isOn

        if wantsDemo {
            let trimmed = urlBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let addressToKeep: String
            if trimmed.isEmpty {
                addressToKeep = state.serverURLString
            } else if case .success(let norm) = ServerURLNormalizer.normalize(trimmed) {
                addressToKeep = norm
            } else {
                addressToKeep = state.serverURLString
            }
            applyUpdateSettings()
            closeSheet()
            // Close without reload if nothing changed (S6-04 point 5).
            if addressToKeep != state.serverURLString || wantsDemo != state.isDemoMode {
                onSave(addressToKeep, true)
            }
            return
        }

        // Server mode: validate & normalize address; invalid address cannot be saved.
        guard let normalized = normalizeFieldAddress() else { return }

        // No change -> just close without reloading (S6-04 point 5).
        if normalized == state.serverURLString && !state.isDemoMode {
            applyUpdateSettings()
            closeSheet()
            return
        }

        // Test before saving (S6-04 point 2). On failure stay open and offer "Trotzdem speichern".
        setBusy(true)
        setStatus(.running, text: "Verbindung zu \(normalized) wird geprüft…")
        state.testConnection(urlString: normalized) { [weak self] result in
            guard let self = self else { return }
            self.setBusy(false)
            switch result {
            case .success(let check):
                self.applyUpdateSettings()
                self.closeSheet()
                self.onSave(check.redirectedBaseURL ?? normalized, false)
            case .failure(let err):
                self.pendingSaveAddress = normalized
                self.saveAnywayButton.isHidden = false
                self.setStatus(.error, text: err.localizedDescriptionGerman)
            }
        }
    }

    private func handleSaveAnyway() {
        guard !isTesting, let address = pendingSaveAddress ?? normalizeFieldAddress() else { return }
        applyUpdateSettings()
        closeSheet()
        onSave(address, false)
    }

    private func closeSheet() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onDismiss()
    }
}

// MARK: - Keyboard Shortcuts Sheet (CustomDialogPanel + CustomButton)

final class ShortcutsHelpSheetController: NSWindowController {
    private let onDismiss: () -> Void

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        let panel = CustomDialogPanel(size: NSSize(width: 660, height: 520), title: "Tastenkürzel")
        super.init(window: panel)
        panel.onCancel = { [weak self] in self?.closeSheet() }
        panel.onConfirm = { [weak self] in self?.closeSheet() }
        buildUI(in: panel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 660, height: 520))
        panel.contentView = surface
        let content = surface.contentView

        let title = NSTextField(labelWithString: "Tastenkürzel")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = MindmapTheme.textOnGlass
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        let leftPairs: [(String, String)] = [
            ("Kind anlegen", "Tab"),
            ("Daneben anlegen, darunter / darüber", "↵ / ⇧↵"),
            ("Knoten bearbeiten", "Leertaste / F2"),
            ("Übernehmen / Abwählen", "Esc"),
            ("Zeilenumbruch im Knoten", "⇧↵"),
            ("Navigieren", "← → ↑ ↓"),
            ("Reihenfolge ändern", "⌥↑ / ⌥↓"),
            ("Frei verschieben / ohne Kinder", "Ziehen / ⌥"),
            ("Erledigt umschalten", "⌘↵"),
            ("Einklappen / Ausklappen", "⌘← / ⌘→"),
            ("Astfarbe setzen", "1–8, 0 = keine"),
            ("Kopieren / Duplizieren", "⌘C / ⌘D"),
            ("Bild aus Zwischenablage", "⇧⌘V")
        ]

        let rightPairs: [(String, String)] = [
            ("In dieser Mindmap suchen", "⌘F"),
            ("In allen Mindmaps suchen", "⌘K"),
            ("Querverbindung anlegen", "⌘L"),
            ("Automatisch anordnen", "⇧⌘L"),
            ("Knoten löschen", "⌫"),
            ("Rückgängig / Wiederholen", "⌘Z / ⇧⌘Z"),
            ("Zoom + / − / 100 %", "⌘+ / ⌘− / ⌘0"),
            ("Einpassen", "⇧1 / ⌥⌘0"),
            ("Neue Mindmap / Schnellnotiz", "⌘N / ⇧⌘N"),
            ("Jetzt sichern / Drucken", "⌘S / ⌘P"),
            ("Mindmap / Gliederung", "⌥⌘O"),
            ("Seitenleiste / Details", "⌥⌘S / ⌥⌘I"),
            ("Einstellungen", "⌘,")
        ]

        let col1 = makeColumn(pairs: leftPairs)
        let col2 = makeColumn(pairs: rightPairs)

        let columns = NSStackView(views: [col1, col2])
        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 24
        columns.alignment = .top
        columns.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = CustomButton(title: "Schließen", style: .pillPrimary, cornerRadius: 17) { [weak self] in
            self?.closeSheet()
        }
        closeBtn.horizontalPadding = 16
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        for view in [title, columns, closeBtn] { content.addSubview(view) }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            columns.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            columns.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            columns.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),

            closeBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            closeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            closeBtn.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func makeColumn(pairs: [(String, String)]) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        for (action, key) in pairs {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false

            let left = NSTextField(labelWithString: action)
            left.font = NSFont.systemFont(ofSize: 12.5)
            left.textColor = MindmapTheme.textOnGlass
            left.lineBreakMode = .byTruncatingTail
            left.isSelectable = false
            left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            left.translatesAutoresizingMaskIntoConstraints = false

            let badge = NSTextField(labelWithString: key)
            badge.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            badge.textColor = MindmapTheme.textOnGlassSecondary
            badge.isSelectable = false
            badge.setContentCompressionResistancePriority(.required, for: .horizontal)
            badge.setContentHuggingPriority(.required, for: .horizontal)
            badge.translatesAutoresizingMaskIntoConstraints = false

            row.addSubview(left)
            row.addSubview(badge)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 20),
                left.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                left.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -10),
                left.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                badge.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                badge.centerYAnchor.constraint(equalTo: row.centerYAnchor)
            ])
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func closeSheet() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onDismiss()
    }
}

// MARK: - Destructive Confirm Dialog Sheet (replaces NSAlert, DESIGN.md §8.3)

final class ConfirmDialogController: NSWindowController {
    private let onDecision: (Bool) -> Void
    private let cancelBtn: CustomButton
    private let confirmBtn: CustomButton

    init(
        title: String,
        message: String,
        confirmTitle: String,
        cancelTitle: String = "Abbrechen",
        isDestructive: Bool = true,
        onDecision: @escaping (Bool) -> Void
    ) {
        self.onDecision = onDecision
        self.cancelBtn = CustomButton(title: cancelTitle, style: .pillNeutral, cornerRadius: 17)
        self.confirmBtn = CustomButton(title: confirmTitle, style: isDestructive ? .pillDanger : .pillPrimary, cornerRadius: 17)
        let panel = CustomDialogPanel(size: NSSize(width: 410, height: 186), title: title)
        super.init(window: panel)

        // Return never confirms anything destructive (DESIGN.md §8.3). It takes the safe way instead.
        panel.onConfirm = { [weak self] in self?.finish(!isDestructive) }
        panel.onCancel = { [weak self] in self?.finish(false) }

        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 410, height: 186))
        panel.contentView = surface
        let content = surface.contentView

        let titleField = NSTextField(labelWithString: title)
        titleField.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        titleField.textColor = MindmapTheme.textOnGlass
        titleField.isSelectable = false
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let msgField = NSTextField(wrappingLabelWithString: message)
        msgField.font = NSFont.systemFont(ofSize: 13)
        msgField.textColor = MindmapTheme.textOnGlassSecondary
        msgField.isSelectable = false
        msgField.translatesAutoresizingMaskIntoConstraints = false

        cancelBtn.onClick = { [weak self] in self?.finish(false) }
        confirmBtn.onClick = { [weak self] in self?.finish(true) }

        for btn in [cancelBtn, confirmBtn] {
            btn.horizontalPadding = 16
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }
        cancelBtn.nextKeyView = confirmBtn
        confirmBtn.nextKeyView = cancelBtn

        for view in [titleField, msgField, cancelBtn, confirmBtn] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            titleField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            titleField.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            msgField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            msgField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            msgField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 8),

            confirmBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            confirmBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            cancelBtn.trailingAnchor.constraint(equalTo: confirmBtn.leadingAnchor, constant: -8),
            cancelBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
        if NSApp.isFullKeyboardAccessEnabled {
            panel.makeFirstResponder(cancelBtn)
        }
    }

    private func finish(_ confirmed: Bool) {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onDecision(confirmed)
    }
}

// MARK: - Rename Map Sheet (Sidebar Context Menu, S6-09)

final class RenameMapSheetController: NSWindowController {
    private let nameField: PaddedTextFieldBox
    private let onSave: (String) -> Void
    private let onDismiss: () -> Void

    init(
        currentTitle: String,
        onSave: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.onSave = onSave
        self.onDismiss = onDismiss
        self.nameField = PaddedTextFieldBox(placeholder: "Titel der Mindmap", isOnGlass: true)
        let panel = CustomDialogPanel(size: NSSize(width: 400, height: 176), title: "Mindmap umbenennen")
        super.init(window: panel)

        panel.onCancel = { [weak self] in self?.closeSheet() }
        panel.onConfirm = { [weak self] in self?.submit() }

        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 400, height: 176))
        panel.contentView = surface
        let content = surface.contentView

        let titleLabel = NSTextField(labelWithString: "Mindmap umbenennen")
        titleLabel.font = NSFont.systemFont(ofSize: 16, weight: .bold)
        titleLabel.textColor = MindmapTheme.textOnGlass
        titleLabel.isSelectable = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        nameField.stringValue = currentTitle
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.onReturn = { [weak self] in self?.submit() }
        nameField.onEscape = { [weak self] in self?.closeSheet() }

        let cancelBtn = CustomButton(title: "Abbrechen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.closeSheet()
        }
        let saveBtn = CustomButton(title: "Umbenennen", style: .pillPrimary, cornerRadius: 17) { [weak self] in
            self?.submit()
        }
        for btn in [cancelBtn, saveBtn] {
            btn.horizontalPadding = 16
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }

        for view in [titleLabel, nameField, cancelBtn, saveBtn] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            nameField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            nameField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            nameField.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 14),
            nameField.heightAnchor.constraint(equalToConstant: 34),

            saveBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            saveBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            cancelBtn.trailingAnchor.constraint(equalTo: saveBtn.leadingAnchor, constant: -8),
            cancelBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
        panel.makeFirstResponder(nameField.textField)
        nameField.textField.currentEditor()?.selectAll(nil)
    }

    private func submit() {
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
        closeSheet()
    }

    private func closeSheet() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onDismiss()
    }
}

// MARK: - Trash Preview Sheet (S6-09, reuses TreePreviewView from S6-06)

final class TrashPreviewSheetController: NSWindowController {
    private let item: TrashItem
    private let loadDocument: (@escaping (Result<MindmapDocument, MindmapAPIError>) -> Void) -> Void
    private let onRestore: () -> Void
    private let onDelete: () -> Void
    private let onDismiss: () -> Void

    private let previewContainer = DynamicSurfaceCardView(cornerRadius: 12)
    private let statusLabel = NSTextField(wrappingLabelWithString: "Vorschau wird geladen…")
    private var previewView: TreePreviewView?

    init(
        item: TrashItem,
        loadDocument: @escaping (@escaping (Result<MindmapDocument, MindmapAPIError>) -> Void) -> Void,
        onRestore: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.item = item
        self.loadDocument = loadDocument
        self.onRestore = onRestore
        self.onDelete = onDelete
        self.onDismiss = onDismiss

        let panel = CustomDialogPanel(size: NSSize(width: 560, height: 480), title: item.title)
        super.init(window: panel)

        panel.onCancel = { [weak self] in self?.closeSheet() }

        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 560, height: 480))
        panel.contentView = surface
        let content = surface.contentView

        let titleLabel = NSTextField(labelWithString: item.title)
        titleLabel.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        titleLabel.textColor = MindmapTheme.textOnGlass
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let fmt = MindmapIdentifiers.dateFormatter("dd.MM.yyyy, HH:mm")
        let deletedText: String
        if let date = MindmapIdentifiers.parseISOTimestamp(item.deletedAt) {
            deletedText = "Gelöscht am \(fmt.string(from: date)) · \(item.nodeCount) Knoten"
        } else {
            deletedText = "\(item.nodeCount) Knoten"
        }
        let subtitleLabel = NSTextField(labelWithString: deletedText)
        subtitleLabel.font = NSFont.systemFont(ofSize: 12.5)
        subtitleLabel.textColor = MindmapTheme.textOnGlassSecondary
        subtitleLabel.isSelectable = false
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        previewContainer.layer?.masksToBounds = true
        previewContainer.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 13)
        statusLabel.textColor = MindmapTheme.textOnGlassSecondary
        statusLabel.alignment = .center
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(statusLabel)

        let deleteBtn = CustomButton(title: "Endgültig löschen", style: .pillDanger, cornerRadius: 17) { [weak self] in
            self?.closeSheet()
            self?.onDelete()
        }
        let closeBtn = CustomButton(title: "Schließen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.closeSheet()
        }
        let restoreBtn = CustomButton(title: "Wiederherstellen", style: .pillPrimary, cornerRadius: 17) { [weak self] in
            self?.closeSheet()
            self?.onRestore()
        }
        for btn in [deleteBtn, closeBtn, restoreBtn] {
            btn.horizontalPadding = 16
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }

        for view in [titleLabel, subtitleLabel, previewContainer, deleteBtn, closeBtn, restoreBtn] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            subtitleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            subtitleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),

            previewContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            previewContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            previewContainer.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 14),
            previewContainer.bottomAnchor.constraint(equalTo: restoreBtn.topAnchor, constant: -16),

            statusLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -16),
            statusLabel.centerYAnchor.constraint(equalTo: previewContainer.centerYAnchor),

            deleteBtn.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            deleteBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            restoreBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            restoreBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            closeBtn.trailingAnchor.constraint(equalTo: restoreBtn.leadingAnchor, constant: -8),
            closeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])

        loadPreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
    }

    private func loadPreview() {
        loadDocument { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let doc):
                self.statusLabel.isHidden = true
                self.previewView?.removeFromSuperview()
                let tree = TreePreviewView(document: doc, comparingWith: nil, mode: .plain)
                tree.translatesAutoresizingMaskIntoConstraints = false
                self.previewContainer.addSubview(tree)
                NSLayoutConstraint.activate([
                    tree.leadingAnchor.constraint(equalTo: self.previewContainer.leadingAnchor),
                    tree.trailingAnchor.constraint(equalTo: self.previewContainer.trailingAnchor),
                    tree.topAnchor.constraint(equalTo: self.previewContainer.topAnchor),
                    tree.bottomAnchor.constraint(equalTo: self.previewContainer.bottomAnchor)
                ])
                self.previewView = tree
            case .failure(let error):
                self.statusLabel.isHidden = false
                self.statusLabel.stringValue = error.userText("Vorschau konnte nicht geladen werden.")
            }
        }
    }

    private func closeSheet() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onDismiss()
    }
}
