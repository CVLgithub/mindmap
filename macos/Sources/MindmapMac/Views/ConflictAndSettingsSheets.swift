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

        // Branches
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

        // Nodes
        for id in visible {
            guard let rect = rects[id] else { continue }
            let radius = min(4, rect.height / 2)
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            let fill: RGBAColor
            if id == document.rootId {
                fill = palette.nodeRootBg
            } else {
                fill = palette.surface
            }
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

// MARK: - Conflict Dialog Sheet (DESIGN.md §8.2)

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

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 470),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        super.init(window: panel)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)
        content.wantsLayer = true
        content.layer?.backgroundColor = palette.chromeBg.cgColor

        let title = NSTextField(labelWithString: "Zwei Fassungen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        title.textColor = palette.text.nsColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(wrappingLabelWithString: "Diese Mindmap wurde auf einem anderen Gerät geändert, während du hier gearbeitet hast. Wähle, was gelten soll.")
        subtitle.font = NSFont.systemFont(ofSize: 13)
        subtitle.textColor = palette.textSecondary.nsColor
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
        summary.textColor = palette.textSecondary.nsColor
        summary.lineBreakMode = .byTruncatingTail
        summary.translatesAutoresizingMaskIntoConstraints = false

        let laterBtn = NSButton(title: "Später", target: self, action: #selector(actLater))
        laterBtn.keyEquivalent = "\u{1b}"
        laterBtn.translatesAutoresizingMaskIntoConstraints = false

        let useServerBtn = NSButton(title: "Server übernehmen", target: self, action: #selector(actUseServer))
        useServerBtn.translatesAutoresizingMaskIntoConstraints = false

        let keepMineBtn = NSButton(title: "Meine übernehmen", target: self, action: #selector(actKeepMine))
        keepMineBtn.translatesAutoresizingMaskIntoConstraints = false

        let keepBothBtn = NSButton(title: "Beide behalten", target: self, action: #selector(actKeepBoth))
        keepBothBtn.keyEquivalent = "\r"
        keepBothBtn.bezelStyle = .rounded
        keepBothBtn.translatesAutoresizingMaskIntoConstraints = false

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
        title.translatesAutoresizingMaskIntoConstraints = false

        let meta = NSTextField(labelWithString: "Geändert \(MindmapIdentifiers.formatGermanDateTime(doc.updatedAt)) · \(doc.nodes.count) Knoten")
        meta.font = NSFont.systemFont(ofSize: 11.5)
        meta.textColor = palette.textSecondary.nsColor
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

    @objc private func actKeepBoth() { finish(.keepBoth) }
    @objc private func actKeepMine() { finish(.keepMine) }
    @objc private func actUseServer() { finish(.useServer) }
    @objc private func actLater() { finish(nil) }
}

// MARK: - Server Settings Sheet

final class ServerSettingsSheetController: NSWindowController {
    private let state: AppState
    private let urlField = NSTextField()
    private let demoCheckbox = NSButton(checkboxWithTitle: "Lokalen Demo-Modus verwenden (ohne Server)", target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let testButton = NSButton(title: "Verbindung testen", target: nil, action: nil)

    init(state: AppState) {
        self.state = state
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 270),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        super.init(window: panel)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)
        content.wantsLayer = true
        content.layer?.backgroundColor = palette.chromeBg.cgColor

        let title = NSTextField(labelWithString: "Server & Modus")
        title.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        title.textColor = palette.text.nsColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let urlCaption = NSTextField(labelWithString: "Server-Adresse")
        urlCaption.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        urlCaption.textColor = palette.textSecondary.nsColor
        urlCaption.translatesAutoresizingMaskIntoConstraints = false

        urlField.stringValue = state.serverURLString
        urlField.placeholderString = MindmapAPIClient.defaultBaseURLString
        urlField.font = NSFont.systemFont(ofSize: 13)
        urlField.translatesAutoresizingMaskIntoConstraints = false

        demoCheckbox.state = state.isDemoMode ? .on : .off
        demoCheckbox.font = NSFont.systemFont(ofSize: 13)
        demoCheckbox.translatesAutoresizingMaskIntoConstraints = false

        testButton.target = self
        testButton.action = #selector(handleTestConnection)
        testButton.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = palette.textSecondary.nsColor
        statusLabel.stringValue = "HTTPS-Zertifikate werden strikt über den macOS-Schlüsselbund geprüft."
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = NSButton(title: "Abbrechen", target: self, action: #selector(handleCancel))
        cancelBtn.keyEquivalent = "\u{1b}"
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false

        let saveBtn = NSButton(title: "Speichern", target: self, action: #selector(handleSave))
        saveBtn.keyEquivalent = "\r"
        saveBtn.translatesAutoresizingMaskIntoConstraints = false

        for view in [title, urlCaption, urlField, demoCheckbox, testButton, statusLabel, cancelBtn, saveBtn] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            urlCaption.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            urlCaption.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 16),

            urlField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            urlField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            urlField.topAnchor.constraint(equalTo: urlCaption.bottomAnchor, constant: 6),

            demoCheckbox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            demoCheckbox.topAnchor.constraint(equalTo: urlField.bottomAnchor, constant: 14),

            testButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            testButton.topAnchor.constraint(equalTo: demoCheckbox.bottomAnchor, constant: 14),

            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            statusLabel.topAnchor.constraint(equalTo: testButton.bottomAnchor, constant: 8),

            saveBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            saveBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            cancelBtn.trailingAnchor.constraint(equalTo: saveBtn.leadingAnchor, constant: -8),
            cancelBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
    }

    @objc private func handleTestConnection() {
        let candidate = urlField.stringValue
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

    @objc private func handleSave() {
        state.updateConnectionSettings(serverURL: urlField.stringValue, demoMode: demoCheckbox.state == .on)
        closeSheet()
    }

    @objc private func handleCancel() {
        closeSheet()
    }

    private func closeSheet() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
    }
}

// MARK: - Keyboard Shortcuts Sheet (DESIGN.md §6.4)

final class ShortcutsHelpSheetController: NSWindowController {
    init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 390),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        super.init(window: panel)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)
        content.wantsLayer = true
        content.layer?.backgroundColor = palette.chromeBg.cgColor

        let title = NSTextField(labelWithString: "Tastenkürzel")
        title.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        title.textColor = palette.text.nsColor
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

        let closeBtn = NSButton(title: "Schließen", target: self, action: #selector(handleClose))
        closeBtn.keyEquivalent = "\u{1b}"
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        for view in [title, columns, closeBtn] { content.addSubview(view) }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            columns.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            columns.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            columns.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),

            closeBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            closeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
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
            left.textColor = palette.text.nsColor
            left.translatesAutoresizingMaskIntoConstraints = false

            let badge = NSTextField(labelWithString: key)
            badge.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            badge.textColor = palette.textSecondary.nsColor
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

    @objc private func handleClose() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
    }
}
