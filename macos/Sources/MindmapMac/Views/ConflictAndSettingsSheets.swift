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
    private let localDoc: MindmapDocument
    private let details: ConflictDetails
    private let onResolve: (AppState.ConflictResolution?) -> Void

    init(
        localDoc: MindmapDocument,
        details: ConflictDetails,
        onResolve: @escaping (AppState.ConflictResolution?) -> Void
    ) {
        self.localDoc = localDoc
        self.details = details
        self.onResolve = onResolve

        let panel = CustomDialogPanel(size: NSSize(width: 740, height: 486), title: "Zwei Fassungen")
        super.init(window: panel)

        panel.onConfirm = { [weak self] in self?.finish(.keepBoth) }
        panel.onCancel = { [weak self] in self?.finish(nil) }
        buildUI(in: panel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 740, height: 486))
        panel.contentView = surface
        let content = surface.contentView
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let title = NSTextField(labelWithString: "Zwei Fassungen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = palette.textOnGlass.nsColor
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(wrappingLabelWithString: "Diese Mindmap wurde auf einem anderen Gerät geändert, während du hier gearbeitet hast. Wähle, was gelten soll.")
        subtitle.font = NSFont.systemFont(ofSize: 13)
        subtitle.textColor = palette.textOnGlassSecondary.nsColor
        subtitle.isSelectable = false
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        let diff = MindmapOperations.diffDocuments(local: localDoc, server: details.serverMap)

        let localCard = makeVersionCard(
            heading: "Dieses Gerät",
            doc: localDoc,
            added: diff.addedIds,
            changed: diff.changedIds,
            palette: palette
        )
        let serverCard = makeVersionCard(
            heading: "Server-Fassung (Revision \(details.serverRevision))",
            doc: details.serverMap,
            added: diff.removedIds,
            changed: diff.changedIds,
            palette: palette
        )

        let columns = NSStackView(views: [localCard, serverCard])
        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 12
        columns.translatesAutoresizingMaskIntoConstraints = false

        let diffText = diff.previewTitles.isEmpty
            ? diff.summaryText
            : "\(diff.summaryText) — \(diff.previewTitles.joined(separator: " · "))"
        let summary = NSTextField(labelWithString: diffText)
        summary.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        summary.textColor = palette.textOnGlassSecondary.nsColor
        summary.lineBreakMode = .byTruncatingTail
        summary.yieldToLayout()
        summary.isSelectable = false
        summary.translatesAutoresizingMaskIntoConstraints = false

        let laterBtn = CustomButton(title: "Später", style: .glassSubtle, cornerRadius: 17) { [weak self] in
            self?.finish(nil)
        }
        let useServerBtn = CustomButton(title: "Server übernehmen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.finish(.useServer)
        }
        let keepMineBtn = CustomButton(title: "Meine übernehmen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.finish(.keepMine)
        }
        let keepBothBtn = CustomButton(title: "Beide behalten", style: .pillPrimary, cornerRadius: 17) { [weak self] in
            self?.finish(.keepBoth)
        }

        for btn in [laterBtn, useServerBtn, keepMineBtn, keepBothBtn] {
            btn.horizontalPadding = 14
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        }

        for view in [title, subtitle, columns, summary, laterBtn, useServerBtn, keepMineBtn, keepBothBtn] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            subtitle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            subtitle.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),

            columns.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            columns.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            columns.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 16),
            columns.heightAnchor.constraint(equalToConstant: 268),
            localCard.heightAnchor.constraint(equalTo: columns.heightAnchor),
            serverCard.heightAnchor.constraint(equalTo: columns.heightAnchor),

            summary.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            summary.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            summary.topAnchor.constraint(equalTo: columns.bottomAnchor, constant: 12),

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

        let meta = NSTextField(labelWithString: "Geändert \(MindmapIdentifiers.formatGermanDateTime(doc.updatedAt)) · \(doc.nodes.count) Knoten")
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

    private func finish(_ resolution: AppState.ConflictResolution?) {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onResolve(resolution)
    }
}

// MARK: - Server Settings Sheet (CustomDialogPanel + PaddedTextFieldBox + CustomToggleSwitch + CustomButton)

final class ServerSettingsSheetController: NSWindowController {
    private let state: AppState
    private let urlBox = PaddedTextFieldBox(placeholder: MindmapAPIClient.defaultBaseURLString, showSearchIcon: false, isOnGlass: false)
    private let demoToggle = CustomToggleSwitch(title: "Lokalen Demo-Modus verwenden (ohne Server)")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let testButton: CustomButton
    private let updater = AppUpdater.shared
    private let updateCheckToggle = CustomToggleSwitch(title: "Täglich nach Updates suchen")
    private let updateInstallToggle = CustomToggleSwitch(title: "Updates ohne Nachfrage installieren")
    private let updateButton: CustomButton
    private let updateStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let onDismiss: () -> Void

    private static let panelSize = NSSize(width: 500, height: 450)

    private static let updateDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    init(state: AppState, onDismiss: @escaping () -> Void) {
        self.state = state
        self.onDismiss = onDismiss
        self.testButton = CustomButton(title: "Verbindung testen", style: .pillNeutral, cornerRadius: 16)
        self.updateButton = CustomButton(title: "Jetzt suchen", style: .pillNeutral, cornerRadius: 16)

        let panel = CustomDialogPanel(size: Self.panelSize, title: "Server & Modus")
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
        let surface = CustomDialogSurface(frame: NSRect(origin: .zero, size: Self.panelSize))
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
        statusLabel.stringValue = "HTTPS-Zertifikate werden strikt über den macOS-Schlüsselbund geprüft."
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let updatesCaption = NSTextField(labelWithString: "Updates")
        updatesCaption.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        updatesCaption.textColor = palette.textOnGlassSecondary.nsColor
        updatesCaption.isSelectable = false
        updatesCaption.translatesAutoresizingMaskIntoConstraints = false

        configureUpdateControls(palette: palette)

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

        for view in [
            title, urlCaption, urlBox, demoToggle, testButton, statusLabel,
            updatesCaption, updateCheckToggle, updateInstallToggle, updateButton, updateStatusLabel,
            cancelBtn, saveBtn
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

            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            statusLabel.topAnchor.constraint(equalTo: testButton.bottomAnchor, constant: 10),

            updatesCaption.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            updatesCaption.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 18),

            updateCheckToggle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            updateCheckToggle.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            updateCheckToggle.topAnchor.constraint(equalTo: updatesCaption.bottomAnchor, constant: 8),
            updateCheckToggle.heightAnchor.constraint(equalToConstant: 24),

            updateInstallToggle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            updateInstallToggle.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            updateInstallToggle.topAnchor.constraint(equalTo: updateCheckToggle.bottomAnchor, constant: 10),
            updateInstallToggle.heightAnchor.constraint(equalToConstant: 24),

            updateButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            updateButton.topAnchor.constraint(equalTo: updateInstallToggle.bottomAnchor, constant: 14),
            updateButton.heightAnchor.constraint(equalToConstant: 32),

            updateStatusLabel.leadingAnchor.constraint(equalTo: updateButton.trailingAnchor, constant: 12),
            updateStatusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            updateStatusLabel.centerYAnchor.constraint(equalTo: updateButton.centerYAnchor),

            saveBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            saveBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            cancelBtn.trailingAnchor.constraint(equalTo: saveBtn.leadingAnchor, constant: -8),
            cancelBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
    }

    // MARK: Updates

    private func configureUpdateControls(palette: MindmapPalette) {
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
        updateStatusLabel.textColor = palette.textOnGlassSecondary.nsColor
        updateStatusLabel.isSelectable = false
        updateStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        refreshUpdateControls()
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
        state.updateConnectionSettings(serverURL: urlBox.stringValue, demoMode: demoToggle.isOn)
        if updater.isAvailable {
            updater.checksByItself = updateCheckToggle.isOn
            if updateCheckToggle.isOn { updater.installsByItself = updateInstallToggle.isOn }
        }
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

// MARK: - Keyboard Shortcuts Sheet (CustomDialogPanel + CustomButton)

final class ShortcutsHelpSheetController: NSWindowController {
    private let onDismiss: () -> Void

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        let panel = CustomDialogPanel(size: NSSize(width: 600, height: 440), title: "Tastenkürzel")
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
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 600, height: 440))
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
            ("Reihenfolge ändern", "⌥↑ / ⌥↓"),
            ("Frei verschieben / ohne Kinder", "Ziehen / ⌥"),
            ("Erledigt umschalten", "⌘↵"),
            ("Einklappen / Ausklappen", "⌘← / ⌘→"),
            ("Astfarbe setzen", "1–8, 0 = keine")
        ]

        let rightPairs: [(String, String)] = [
            ("Querverbindung ziehen", "⌘L"),
            ("Automatisch anordnen", "⇧⌘L"),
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
        isDestructive: Bool = true,
        onDecision: @escaping (Bool) -> Void
    ) {
        self.onDecision = onDecision
        let panel = CustomDialogPanel(size: NSSize(width: 410, height: 186), title: title)
        super.init(window: panel)

        // Never bind Return to a destructive confirmation (DESIGN.md §8.3).
        panel.onConfirm = isDestructive ? nil : { [weak self] in self?.finish(true) }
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

        let cancelBtn = CustomButton(title: "Abbrechen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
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
