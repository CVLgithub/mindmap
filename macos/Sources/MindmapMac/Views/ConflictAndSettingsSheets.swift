import AppKit
import MindmapCore

// MARK: - Mini Preview Canvas for Conflict Dialog

final class MindmapMiniPreviewView: NSView {
    private let document: MindmapDocument
    private let highlightedAdded: Set<String>
    private let highlightedChanged: Set<String>

    init(document: MindmapDocument, added: Set<String>, changed: Set<String>) {
        self.document = document
        self.highlightedAdded = added
        self.highlightedChanged = changed
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let palette = MindmapTheme.palette(for: effectiveAppearance)

        ctx.setFillColor(palette.canvas.cgColor)
        ctx.fill(bounds)

        let box = LayoutEngine.boundingBox(of: document)
        let pad: CGFloat = 14
        let availW = max(20, bounds.width - pad * 2)
        let availH = max(20, bounds.height - pad * 2)
        let scale = min(availW / max(80, CGFloat(box.width)), availH / max(50, CGFloat(box.height)))
        let originX = bounds.midX - CGFloat(box.midX) * scale
        let originY = bounds.midY - CGFloat(box.midY) * scale

        let visible = MindmapOperations.visibleNodeIds(in: document)
        var rects: [String: CGRect] = [:]
        for id in visible {
            if let node = document.nodes[id] {
                let r = LayoutEngine.nodeRect(for: node)
                rects[id] = CGRect(
                    x: originX + CGFloat(r.left) * scale,
                    y: originY + CGFloat(r.top) * scale,
                    width: max(8, CGFloat(r.width) * scale),
                    height: max(5, CGFloat(r.height) * scale)
                )
            }
        }

        ctx.setLineWidth(max(0.8, 1.4 * scale))
        ctx.setLineCap(.round)
        for id in visible {
            guard let node = document.nodes[id],
                  let pid = node.parentId,
                  let pr = rects[pid],
                  let cr = rects[id] else { continue }
            let color = MindmapOperations.effectiveColor(in: document, for: id) ?? .slate
            let tokens = MindmapTheme.branchTokens(for: color, appearance: effectiveAppearance)
            ctx.setStrokeColor(tokens.line.cgColor)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: pr.midX, y: pr.midY))
            ctx.addLine(to: CGPoint(x: cr.midX, y: cr.midY))
            ctx.strokePath()
        }

        for id in visible {
            guard let rect = rects[id] else { continue }
            let radius = min(4, rect.height / 2)
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            let fill = (id == document.rootId) ? palette.nodeRootBg : palette.surface
            ctx.addPath(path)
            ctx.setFillColor(fill.cgColor)
            ctx.fillPath()

            if highlightedAdded.contains(id) {
                ctx.addPath(path)
                ctx.setStrokeColor(palette.success.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokePath()
            } else if highlightedChanged.contains(id) {
                ctx.addPath(path)
                ctx.setStrokeColor(palette.nodeSelectedRing.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokePath()
            } else {
                ctx.addPath(path)
                ctx.setStrokeColor(palette.borderMedium.cgColor)
                ctx.setLineWidth(0.7)
                ctx.strokePath()
            }
        }
    }
}

// MARK: - Conflict Dialog Sheet (CustomDialogPanel + CustomButton pills, ZERO Aqua!)

final class ConflictSheetController: NSWindowController {
    private static let size = NSSize(width: 740, height: 486)

    private let state: AppState
    private let onClose: () -> Void

    private let messageLabel = NSTextField(wrappingLabelWithString: "Diese Mindmap wurde auf einem anderen Gerät geändert, während du hier gearbeitet hast. Wähle, was gelten soll.")
    private let summaryLabel = NSTextField(labelWithString: "")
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
        // The other device may have gone on since the conflict was reported. A failure does not matter
        // here, it is checked again before every action.
        state.refreshConflict { [weak self] result in
            if case .success(true) = result { self?.showNewest(message: "Die andere Fassung wurde inzwischen noch geändert.") }
        }
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(origin: .zero, size: Self.size))
        panel.contentView = surface
        let content = surface.contentView
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let title = NSTextField(labelWithString: "Zwei Fassungen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = palette.textOnGlass.nsColor
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = NSFont.systemFont(ofSize: 13)
        messageLabel.textColor = palette.textOnGlassSecondary.nsColor
        messageLabel.isSelectable = false
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 12
        columns.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        summaryLabel.textColor = palette.textOnGlassSecondary.nsColor
        summaryLabel.lineBreakMode = .byTruncatingTail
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
            // Room for two lines of text, so that nothing moves when a problem takes its place.
            columns.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 54),
            columns.heightAnchor.constraint(equalToConstant: 268),

            summaryLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            summaryLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            summaryLabel.topAnchor.constraint(equalTo: columns.bottomAnchor, constant: 12),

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
        let diff = MindmapOperations.diffDocuments(local: local, server: other)
        let palette = MindmapTheme.palette(for: columns.effectiveAppearance)

        for card in columns.arrangedSubviews { card.removeFromSuperview() }
        for card in [
            makeVersionCard(heading: "Dieses Gerät", doc: local, added: diff.addedIds, changed: diff.changedIds, palette: palette),
            makeVersionCard(heading: "Andere Fassung", doc: other, added: diff.removedIds, changed: diff.changedIds, palette: palette)
        ] {
            columns.addArrangedSubview(card)
            card.heightAnchor.constraint(equalTo: columns.heightAnchor).isActive = true
        }
        summaryLabel.stringValue = diff.previewTitles.isEmpty
            ? diff.summaryText
            : "\(diff.summaryText) — \(diff.previewTitles.joined(separator: " · "))"
    }

    private func showNewest(message: String) {
        // Without a conflict there is nothing to decide any more, e.g. because the map was deleted.
        guard let conflict = state.currentConflict else { return close() }
        show(conflict)
        messageLabel.stringValue = message
        messageLabel.textColor = MindmapTheme.palette(for: messageLabel.effectiveAppearance).textOnGlass.nsColor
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
        added: Set<String>,
        changed: Set<String>,
        palette: MindmapPalette
    ) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        card.layer?.cornerCurve = .continuous
        card.layer?.backgroundColor = palette.surface.cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = palette.borderSubtle.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: heading)
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.textColor = palette.text.nsColor
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        let meta = NSTextField(labelWithString: "Geändert \(MindmapIdentifiers.formatGermanMoment(doc.updatedAt)) · \(doc.nodes.count) Knoten")
        meta.font = NSFont.systemFont(ofSize: 11.5)
        meta.textColor = palette.textSecondary.nsColor
        meta.isSelectable = false
        meta.translatesAutoresizingMaskIntoConstraints = false

        let preview = MindmapMiniPreviewView(document: doc, added: added, changed: changed)
        preview.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(title)
        card.addSubview(meta)
        card.addSubview(preview)

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            title.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            meta.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            meta.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            preview.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            preview.topAnchor.constraint(equalTo: meta.bottomAnchor, constant: 10),
            preview.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        return card
    }
}

// MARK: - Server Settings Sheet (CustomDialogPanel + PaddedTextFieldBox + CustomToggleSwitch + CustomButton)

final class ServerSettingsSheetController: NSWindowController {
    private let state: AppState
    private let urlBox = PaddedTextFieldBox(placeholder: MindmapAPIClient.defaultBaseURLString, showSearchIcon: false, isOnGlass: false)
    private let demoToggle = CustomToggleSwitch(title: "Lokalen Demo-Modus verwenden (ohne Server)")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let testButton: CustomButton
    private let onSave: (_ address: String, _ demoMode: Bool) -> Void
    private let onDismiss: () -> Void

    /// `onSave` runs after the sheet is gone, so that a question can take its place.
    init(state: AppState, onSave: @escaping (_ address: String, _ demoMode: Bool) -> Void, onDismiss: @escaping () -> Void) {
        self.state = state
        self.onSave = onSave
        self.onDismiss = onDismiss
        self.testButton = CustomButton(title: "Verbindung testen", style: .pillNeutral, cornerRadius: 16)

        let panel = CustomDialogPanel(size: NSSize(width: 500, height: 350), title: "Server & Modus")
        super.init(window: panel)

        panel.onConfirm = { [weak self] in self?.handleSave() }
        panel.onCancel = { [weak self] in self?.closeSheet() }
        buildUI(in: panel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 500, height: 350))
        panel.contentView = surface
        let content = surface.contentView
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let title = NSTextField(labelWithString: "Server & Modus")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = palette.textOnGlass.nsColor
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        let urlCaption = NSTextField(labelWithString: "Server-Adresse")
        urlCaption.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        urlCaption.textColor = palette.textOnGlassSecondary.nsColor
        urlCaption.isSelectable = false
        urlCaption.translatesAutoresizingMaskIntoConstraints = false

        urlBox.stringValue = state.serverURLString
        urlBox.onReturn = { [weak self] in self?.handleSave() }
        urlBox.translatesAutoresizingMaskIntoConstraints = false

        demoToggle.isOn = state.isDemoMode
        demoToggle.translatesAutoresizingMaskIntoConstraints = false

        testButton.horizontalPadding = 14
        testButton.translatesAutoresizingMaskIntoConstraints = false
        testButton.onClick = { [weak self] in self?.handleTestConnection() }

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = palette.textOnGlassSecondary.nsColor
        statusLabel.stringValue = state.certificateProblem ?? "HTTPS-Zertifikate werden strikt über den macOS-Schlüsselbund geprüft."
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = CustomButton(title: "Abbrechen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.closeSheet()
        }
        let saveBtn = CustomButton(title: "Speichern", style: .pillPrimary, cornerRadius: 17) { [weak self] in
            self?.handleSave()
        }

        for btn in [cancelBtn, saveBtn] {
            btn.horizontalPadding = 16
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }

        for view in [title, urlCaption, urlBox, demoToggle, testButton, statusLabel, cancelBtn, saveBtn] {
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

            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            statusLabel.topAnchor.constraint(equalTo: testButton.bottomAnchor, constant: 10),

            saveBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            saveBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            cancelBtn.trailingAnchor.constraint(equalTo: saveBtn.leadingAnchor, constant: -8),
            cancelBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
    }

    private func handleTestConnection() {
        let candidate = urlBox.stringValue
        statusLabel.stringValue = "Verbindung wird geprüft…"
        testButton.isEnabled = false
        state.testConnection(urlString: candidate) { [weak self] result in
            guard let self = self else { return }
            self.testButton.isEnabled = true
            switch result {
            case .success(let health):
                self.statusLabel.stringValue = "Verbindung erfolgreich (Formatversion \(health.formatVersion))."
            case .failure(let err):
                self.statusLabel.stringValue = err.localizedDescriptionGerman
            }
        }
    }

    private func handleSave() {
        closeSheet()
        onSave(urlBox.stringValue, demoToggle.isOn)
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
        let panel = CustomDialogPanel(size: NSSize(width: 580, height: 400), title: "Tastenkürzel")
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
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 580, height: 400))
        panel.contentView = surface
        let content = surface.contentView
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let title = NSTextField(labelWithString: "Tastenkürzel")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = palette.textOnGlass.nsColor
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        let leftPairs: [(String, String)] = [
            ("Unterknoten anlegen", "Tab"),
            ("Geschwister danach / davor", "↵ / ⇧↵"),
            ("Knoten bearbeiten", "Leertaste / F2"),
            ("Zeilenumbruch im Knoten", "⇧↵"),
            ("Navigieren", "← → ↑ ↓"),
            ("Erledigt umschalten", "⌘↵"),
            ("Einklappen / Ausklappen", "⌘← / ⌘→"),
            ("Astfarbe setzen", "1–8, 0 = keine")
        ]

        let rightPairs: [(String, String)] = [
            ("Querverbindung ziehen", "⌘L"),
            ("Knoten löschen", "⌫"),
            ("Rückgängig / Wiederholen", "⌘Z / ⇧⌘Z"),
            ("Zoom + / − / 100 %", "⌘+ / ⌘− / ⌘0"),
            ("Einpassen", "⇧1"),
            ("Neue Mindmap / Schnellnotiz", "⌘N / ⇧⌘N"),
            ("Seitenleiste / Inspektor", "⌥⌘S / ⌥⌘I"),
            ("Glas ein-/ausschalten", "⌥⌘G")
        ]

        let col1 = makeColumn(pairs: leftPairs, palette: palette)
        let col2 = makeColumn(pairs: rightPairs, palette: palette)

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

    private func makeColumn(pairs: [(String, String)], palette: MindmapPalette) -> NSStackView {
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
            left.textColor = palette.textOnGlass.nsColor
            left.isSelectable = false
            left.translatesAutoresizingMaskIntoConstraints = false

            let badge = NSTextField(labelWithString: key)
            badge.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            badge.textColor = palette.textOnGlassSecondary.nsColor
            badge.isSelectable = false
            badge.translatesAutoresizingMaskIntoConstraints = false

            row.addSubview(left)
            row.addSubview(badge)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 20),
                left.leadingAnchor.constraint(equalTo: row.leadingAnchor),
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

    init(
        title: String,
        message: String,
        confirmTitle: String,
        cancelTitle: String = "Abbrechen",
        isDestructive: Bool = true,
        onDecision: @escaping (Bool) -> Void
    ) {
        self.onDecision = onDecision
        let panel = CustomDialogPanel(size: NSSize(width: 410, height: 186), title: title)
        super.init(window: panel)

        // Return never confirms anything destructive (DESIGN.md §8.3). It takes the safe way instead.
        panel.onConfirm = { [weak self] in self?.finish(!isDestructive) }
        panel.onCancel = { [weak self] in self?.finish(false) }

        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 410, height: 186))
        panel.contentView = surface
        let content = surface.contentView
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let titleField = NSTextField(labelWithString: title)
        titleField.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        titleField.textColor = palette.textOnGlass.nsColor
        titleField.isSelectable = false
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let msgField = NSTextField(wrappingLabelWithString: message)
        msgField.font = NSFont.systemFont(ofSize: 13)
        msgField.textColor = palette.textOnGlassSecondary.nsColor
        msgField.isSelectable = false
        msgField.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = CustomButton(title: cancelTitle, style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.finish(false)
        }
        let confirmBtn = CustomButton(
            title: confirmTitle,
            style: isDestructive ? .pillDanger : .pillPrimary,
            cornerRadius: 17
        ) { [weak self] in
            self?.finish(true)
        }

        for btn in [cancelBtn, confirmBtn] {
            btn.horizontalPadding = 16
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }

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
