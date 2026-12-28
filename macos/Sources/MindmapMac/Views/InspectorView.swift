import AppKit
import MindmapCore

protocol InspectorViewDelegate: AnyObject {
    func inspectorDidRenameNode(_ nodeId: String, text: String)
    func inspectorDidSetColor(_ nodeId: String, color: NodeColorId?)
    func inspectorDidToggleTask(_ nodeId: String)
    func inspectorDidToggleTaskChecked(_ nodeId: String)
    func inspectorDidToggleCollapse(_ nodeId: String)
    func inspectorDidUpdateNote(_ nodeId: String, note: String)
    func inspectorDidRequestAddCrossLink(from nodeId: String)
    func inspectorDidRemoveCrossLink(id linkId: String)
    func inspectorDidClose()
}

/// Optional floating glass inspector panel on the right (300 pt wide, 22 pt radius).
final class InspectorView: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    weak var delegate: InspectorViewDelegate?

    private let glass = GlassSurfaceView(kind: .panel, shadow: .panel, cornerRadius: DesignMetrics.radiusPanel)
    private let headerLabel = NSTextField(labelWithString: "Details")
    private let closeButton: GlassActionButton

    private let textLabel = NSTextField(labelWithString: "Knotentext")
    private let textField = NSTextField()

    private let colorLabel = NSTextField(labelWithString: "Astfarbe")
    private let colorStack = NSStackView()
    private var colorSwatches: [(NodeColorId?, NSButton)] = []

    private let taskCheckbox = NSButton(checkboxWithTitle: "Als Aufgabe anzeigen", target: nil, action: nil)
    private let doneCheckbox = NSButton(checkboxWithTitle: "Erledigt", target: nil, action: nil)
    private let collapseCheckbox = NSButton(checkboxWithTitle: "Teilbaum eingeklappt", target: nil, action: nil)

    private let linksLabel = NSTextField(labelWithString: "Querverbindungen")
    private let addLinkButton: GlassActionButton
    private let linksStack = NSStackView()

    private let noteLabel = NSTextField(labelWithString: "Notiz")
    private let noteScroll = NSScrollView()
    private let noteTextView = NSTextView()

    private let metaLabel = NSTextField(labelWithString: "")

    private var currentNodeId: String?
    private var isUpdatingUI = false

    override init(frame frameRect: NSRect) {
        closeButton = GlassActionButton(icon: .close, tooltip: "Inspektor schließen (⌥⌘I)", target: nil, action: nil)
        addLinkButton = GlassActionButton(icon: .crossLink, title: "Verbinden", tooltip: "Querverbindung anlegen (⌘L)", target: nil, action: nil)
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.masksToBounds = false

        closeButton.target = self
        closeButton.action = #selector(handleClose)
        closeButton.cornerRadius = 12

        addLinkButton.target = self
        addLinkButton.action = #selector(handleAddLink)
        addLinkButton.cornerRadius = 9

        taskCheckbox.target = self
        taskCheckbox.action = #selector(handleToggleTask)

        doneCheckbox.target = self
        doneCheckbox.action = #selector(handleToggleDone)

        collapseCheckbox.target = self
        collapseCheckbox.action = #selector(handleToggleCollapse)

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        buildUI()
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        letOverflow()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func update(document: MindmapDocument, selectedNodeId: String?) {
        isUpdatingUI = true
        defer { isUpdatingUI = false }

        currentNodeId = selectedNodeId
        guard let nodeId = selectedNodeId, let node = document.nodes[nodeId] else {
            textField.stringValue = ""
            textField.isEnabled = false
            taskCheckbox.isEnabled = false
            doneCheckbox.isEnabled = false
            collapseCheckbox.isEnabled = false
            noteTextView.string = ""
            noteTextView.isEditable = false
            addLinkButton.isEnabled = false
            metaLabel.stringValue = "Kein Knoten ausgewählt"
            rebuildLinks(document: document, nodeId: nil)
            updateSwatchSelection(selected: nil)
            return
        }

        textField.isEnabled = true
        if window?.firstResponder !== textField.currentEditor() {
            textField.stringValue = node.text
        }

        taskCheckbox.isEnabled = true
        taskCheckbox.state = (node.task != nil) ? .on : .off

        doneCheckbox.isEnabled = (node.task != nil)
        doneCheckbox.state = (node.task?.checked == true) ? .on : .off

        let canCollapse = (nodeId != document.rootId) && !node.childIds.isEmpty
        collapseCheckbox.isEnabled = canCollapse
        collapseCheckbox.state = node.collapsed ? .on : .off

        noteTextView.isEditable = true
        if window?.firstResponder !== noteTextView {
            noteTextView.string = node.note ?? ""
        }

        addLinkButton.isEnabled = true
        updateSwatchSelection(selected: node.color)
        rebuildLinks(document: document, nodeId: nodeId)

        let created = MindmapIdentifiers.formatGermanDateTime(node.createdAt)
        let updated = MindmapIdentifiers.formatGermanDateTime(node.updatedAt)
        metaLabel.stringValue = "Erstellt: \(created)\nGeändert: \(updated)"
    }

    private func buildUI() {
        let host = glass.contentContainer

        headerLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        let sectionFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        for lbl in [textLabel, colorLabel, linksLabel, noteLabel] {
            lbl.font = sectionFont
            lbl.translatesAutoresizingMaskIntoConstraints = false
        }

        textField.isBezeled = false
        textField.isBordered = false
        textField.drawsBackground = true
        textField.focusRingType = .none
        textField.font = NSFont.systemFont(ofSize: 13)
        textField.wantsLayer = true
        textField.layer?.cornerRadius = 8
        textField.delegate = self
        textField.translatesAutoresizingMaskIntoConstraints = false

        colorStack.orientation = .horizontal
        colorStack.spacing = 6
        colorStack.alignment = .centerY
        colorStack.translatesAutoresizingMaskIntoConstraints = false
        buildColorSwatches()

        for cb in [taskCheckbox, doneCheckbox, collapseCheckbox] {
            cb.font = NSFont.systemFont(ofSize: 13)
            cb.translatesAutoresizingMaskIntoConstraints = false
        }

        addLinkButton.translatesAutoresizingMaskIntoConstraints = false

        linksStack.orientation = .vertical
        linksStack.alignment = .leading
        linksStack.spacing = 4
        linksStack.translatesAutoresizingMaskIntoConstraints = false

        noteScroll.hasVerticalScroller = true
        noteScroll.autohidesScrollers = true
        noteScroll.borderType = .noBorder
        noteScroll.wantsLayer = true
        noteScroll.layer?.cornerRadius = 10
        noteScroll.layer?.cornerCurve = .continuous
        noteScroll.translatesAutoresizingMaskIntoConstraints = false

        noteTextView.isRichText = false
        noteTextView.isVerticallyResizable = true
        noteTextView.isHorizontallyResizable = false
        noteTextView.autoresizingMask = [.width]
        noteTextView.textContainer?.widthTracksTextView = true
        noteTextView.font = NSFont.systemFont(ofSize: 13)
        noteTextView.textContainerInset = NSSize(width: 6, height: 6)
        noteTextView.delegate = self
        noteScroll.documentView = noteTextView

        metaLabel.font = NSFont.systemFont(ofSize: 11)
        metaLabel.maximumNumberOfLines = 2
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        for view in [
            headerLabel, closeButton, textLabel, textField, colorLabel, colorStack,
            taskCheckbox, doneCheckbox, collapseCheckbox, linksLabel, addLinkButton,
            linksStack, noteLabel, noteScroll, metaLabel
        ] {
            host.addSubview(view)
        }

        NSLayoutConstraint.activate([
            headerLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            headerLabel.topAnchor.constraint(equalTo: host.topAnchor, constant: 14),

            closeButton.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),

            textLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            textLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 14),

            textField.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            textField.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -14),
            textField.topAnchor.constraint(equalTo: textLabel.bottomAnchor, constant: 6),
            textField.heightAnchor.constraint(equalToConstant: 28),

            colorLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            colorLabel.topAnchor.constraint(equalTo: textField.bottomAnchor, constant: 14),

            colorStack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            colorStack.topAnchor.constraint(equalTo: colorLabel.bottomAnchor, constant: 8),

            taskCheckbox.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            taskCheckbox.topAnchor.constraint(equalTo: colorStack.bottomAnchor, constant: 14),

            doneCheckbox.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 32),
            doneCheckbox.topAnchor.constraint(equalTo: taskCheckbox.bottomAnchor, constant: 6),

            collapseCheckbox.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            collapseCheckbox.topAnchor.constraint(equalTo: doneCheckbox.bottomAnchor, constant: 8),

            linksLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            linksLabel.topAnchor.constraint(equalTo: collapseCheckbox.bottomAnchor, constant: 16),

            addLinkButton.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -14),
            addLinkButton.centerYAnchor.constraint(equalTo: linksLabel.centerYAnchor),
            addLinkButton.heightAnchor.constraint(equalToConstant: 26),

            linksStack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            linksStack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -14),
            linksStack.topAnchor.constraint(equalTo: linksLabel.bottomAnchor, constant: 8),

            noteLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            noteLabel.topAnchor.constraint(equalTo: linksStack.bottomAnchor, constant: 14),

            noteScroll.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            noteScroll.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -14),
            noteScroll.topAnchor.constraint(equalTo: noteLabel.bottomAnchor, constant: 6),
            noteScroll.bottomAnchor.constraint(equalTo: metaLabel.topAnchor, constant: -12),
            noteScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),

            metaLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            metaLabel.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -14),
            metaLabel.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -14)
        ])
    }

    private func buildColorSwatches() {
        colorSwatches.removeAll()
        let options: [NodeColorId?] = NodeColorId.allCases.map { $0 as NodeColorId? } + [nil]
        for (idx, colorOpt) in options.enumerated() {
            let btn = NSButton(title: "", target: self, action: #selector(handleSwatchClick(_:)))
            btn.isBordered = false
            btn.tag = idx
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 11
            btn.toolTip = colorOpt?.displayName ?? "Keine Farbe"
            btn.setAccessibilityLabel(colorOpt?.displayName ?? "Keine Farbe")
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 22),
                btn.heightAnchor.constraint(equalToConstant: 22)
            ])
            colorStack.addArrangedSubview(btn)
            colorSwatches.append((colorOpt, btn))
        }
    }

    private func updateSwatchSelection(selected: NodeColorId?) {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        for (colorOpt, btn) in colorSwatches {
            if let c = colorOpt {
                btn.layer?.backgroundColor = MindmapTheme.branchTokens(for: c, appearance: effectiveAppearance).line.cgColor
            } else {
                btn.layer?.backgroundColor = palette.surface.cgColor
            }
            let isSelected = (colorOpt == selected)
            btn.layer?.borderWidth = isSelected ? 2.5 : 1.0
            btn.layer?.borderColor = isSelected ? palette.nodeSelectedRing.cgColor : palette.borderMedium.cgColor
        }
    }

    private func rebuildLinks(document: MindmapDocument, nodeId: String?) {
        for sub in linksStack.arrangedSubviews {
            linksStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        guard let nodeId = nodeId else { return }

        let relevant = document.crossLinks.filter { $0.fromId == nodeId || $0.toId == nodeId }
        if relevant.isEmpty {
            let none = NSTextField(labelWithString: "Keine Querverbindungen")
            none.font = NSFont.systemFont(ofSize: 12)
            none.textColor = palette.textOnGlassSecondary.nsColor
            linksStack.addArrangedSubview(none)
            return
        }

        for link in relevant {
            let otherId = (link.fromId == nodeId) ? link.toId : link.fromId
            let otherText = document.nodes[otherId]?.text ?? otherId
            let labelSuffix = link.label.isEmpty ? "" : " (\(link.label))"

            let row = NSView()
            row.wantsLayer = true
            row.layer?.cornerRadius = 8
            row.layer?.backgroundColor = palette.glassBtn.cgColor
            row.translatesAutoresizingMaskIntoConstraints = false

            let lbl = NSTextField(labelWithString: "→ \(otherText)\(labelSuffix)")
            lbl.font = NSFont.systemFont(ofSize: 12)
            lbl.textColor = palette.textOnGlass.nsColor
            lbl.lineBreakMode = .byTruncatingTail
            lbl.translatesAutoresizingMaskIntoConstraints = false

            let removeBtn = GlassActionButton(icon: .close, tooltip: "Verbindung entfernen", target: self, action: #selector(handleRemoveLink(_:)))
            removeBtn.identifier = NSUserInterfaceItemIdentifier(link.id)
            removeBtn.cornerRadius = 8
            removeBtn.translatesAutoresizingMaskIntoConstraints = false

            row.addSubview(lbl)
            row.addSubview(removeBtn)

            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 28),
                lbl.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
                lbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                lbl.trailingAnchor.constraint(lessThanOrEqualTo: removeBtn.leadingAnchor, constant: -4),
                removeBtn.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -4),
                removeBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                removeBtn.widthAnchor.constraint(equalToConstant: 22),
                removeBtn.heightAnchor.constraint(equalToConstant: 22)
            ])
            linksStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: linksStack.widthAnchor).isActive = true
        }
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        headerLabel.textColor = palette.textOnGlass.nsColor
        for lbl in [textLabel, colorLabel, linksLabel, noteLabel, metaLabel] {
            lbl.textColor = palette.textOnGlassSecondary.nsColor
        }
        textField.backgroundColor = palette.surface.nsColor
        textField.textColor = palette.text.nsColor
        textField.layer?.borderWidth = 1
        textField.layer?.borderColor = palette.borderSubtle.cgColor

        noteScroll.backgroundColor = palette.surface.nsColor
        noteScroll.layer?.borderWidth = 1
        noteScroll.layer?.borderColor = palette.borderSubtle.cgColor
        noteTextView.backgroundColor = palette.surface.nsColor
        noteTextView.textColor = palette.text.nsColor
        noteTextView.insertionPointColor = palette.accentText.nsColor
    }

    // MARK: - Actions

    @objc private func handleClose() {
        delegate?.inspectorDidClose()
    }

    @objc private func handleSwatchClick(_ sender: NSButton) {
        guard let nodeId = currentNodeId, sender.tag >= 0, sender.tag < colorSwatches.count else { return }
        delegate?.inspectorDidSetColor(nodeId, color: colorSwatches[sender.tag].0)
    }

    @objc private func handleToggleTask() {
        guard !isUpdatingUI, let nodeId = currentNodeId else { return }
        delegate?.inspectorDidToggleTask(nodeId)
    }

    @objc private func handleToggleDone() {
        guard !isUpdatingUI, let nodeId = currentNodeId else { return }
        delegate?.inspectorDidToggleTaskChecked(nodeId)
    }

    @objc private func handleToggleCollapse() {
        guard !isUpdatingUI, let nodeId = currentNodeId else { return }
        delegate?.inspectorDidToggleCollapse(nodeId)
    }

    @objc private func handleAddLink() {
        guard let nodeId = currentNodeId else { return }
        delegate?.inspectorDidRequestAddCrossLink(from: nodeId)
    }

    @objc private func handleRemoveLink(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        delegate?.inspectorDidRemoveCrossLink(id: id)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !isUpdatingUI, let nodeId = currentNodeId else { return }
        let trimmed = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            delegate?.inspectorDidRenameNode(nodeId, text: trimmed)
        }
    }

    func textDidChange(_ notification: Notification) {
        guard !isUpdatingUI, let nodeId = currentNodeId else { return }
        delegate?.inspectorDidUpdateNote(nodeId, note: noteTextView.string)
    }
}
