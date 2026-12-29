import AppKit
import MindmapCore

protocol InspectorViewDelegate: AnyObject {
    func inspectorDidRenameNode(_ nodeId: String, text: String)
    func inspectorDidSetColor(_ nodeId: String, color: NodeColorId?)
    func inspectorDidToggleTask(_ nodeId: String)
    func inspectorDidToggleTaskChecked(_ nodeId: String)
    func inspectorDidToggleCollapse(_ nodeId: String)
    func inspectorDidUpdateNote(_ nodeId: String, note: String)
    /// The note has lost the keyboard.
    func inspectorDidEndNote()
    func inspectorDidRequestAddCrossLink(from nodeId: String)
    func inspectorDidRemoveCrossLink(id linkId: String)
    func inspectorDidRequestAttachImage(to nodeId: String)
    func inspectorDidRequestDrawSketch(to nodeId: String)
    func inspectorDidClickAttachment(nodeId: String, attachment: NodeAttachment)
    func inspectorDidRemoveAttachment(nodeId: String, attachment: NodeAttachment)
    func inspectorDidRequestLinkPaperless(to nodeId: String)
    func inspectorDidOpenPaperlessLink(_ link: PaperlessLink)
    func inspectorDidRemovePaperlessLink(nodeId: String, documentId: Int)
    func inspectorDidClose()
}

/// Optional floating glass inspector panel on the right (300 pt wide, 22 pt radius).
/// Preserves OverlayScrollView.onResize + cancelEditing + classic FlippedDocumentView layout.
/// Includes Etappe 2 (Live Formula Preview + Physics Snippet Bar), Etappe 3 (Attachments), Etappe 4 (Paperless).
final class InspectorView: NSView, NSTextViewDelegate {
    weak var delegate: InspectorViewDelegate?

    private let glass = GlassSurfaceView(kind: .panel, shadow: .panel, cornerRadius: DesignMetrics.radiusPanel)
    private let headerLabel = NSTextField(labelWithString: "Details")
    private let closeButton: CustomButton

    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()

    private let textLabel = NSTextField(labelWithString: "Knotentext")
    private let textBox = PaddedTextFieldBox(placeholder: "Knotentext (Formeln mit $…$)", showSearchIcon: false, isOnGlass: false)

    // Etappe 2: Live Formula Preview & Physics Formula Snippet Bar
    private let formulaPreviewBox = NSView()
    private let formulaPreviewLabel = NSTextField(wrappingLabelWithString: "")
    private let formulaBarContainer = NSView()
    private var primarySnippetButtons: [CustomButton] = []
    private let greekToggleButton: CustomButton
    private let greekRowContainer = NSView()
    private var greekSnippetButtons: [CustomButton] = []
    private var showGreekPalette = false

    private let colorLabel = NSTextField(labelWithString: "Astfarbe")
    private var colorSwatches: [ColorSwatchView] = []

    private let taskToggle = CustomToggleSwitch(title: "Als Aufgabe anzeigen")
    private let doneToggle = CustomToggleSwitch(title: "Erledigt")
    private let collapseToggle = CustomToggleSwitch(title: "Teilbaum eingeklappt")

    // Etappe 3: Attachments (Images & Editable Sketches)
    private let attachmentsLabel = NSTextField(labelWithString: "Anhänge")
    private let addImageButton: CustomButton
    private let addSketchButton: CustomButton
    private var attachmentRowViews: [NSView] = []

    // Etappe 4: Paperless-ngx Links
    private let paperlessLabel = NSTextField(labelWithString: "Paperless")
    private let addPaperlessButton: CustomButton
    private var paperlessRowViews: [NSView] = []

    private let linksLabel = NSTextField(labelWithString: "Querverbindungen")
    private let addLinkButton: CustomButton
    private var linkRowViews: [NSView] = []

    private let noteLabel = NSTextField(labelWithString: "Notiz")
    private let noteContainer = NSView()
    private let noteScroll = OverlayScrollView()
    private let noteTextView = NSTextView()
    private let noteUndoManager = UndoManager()

    private let metaLabel = NSTextField(labelWithString: "")

    private var currentNodeId: String?
    private var currentMapId: String?
    private var isUpdatingUI = false

    override init(frame frameRect: NSRect) {
        closeButton = CustomButton(icon: .close, iconSize: 13, tooltip: "Inspektor schließen (⌥⌘I)", style: .glassSubtle, cornerRadius: 12)
        greekToggleButton = CustomButton(title: "αβγ", tooltip: "Griechische Buchstaben anzeigen", style: .glassSubtle, cornerRadius: 7)
        addImageButton = CustomButton(icon: .image, iconSize: 13, title: "Bild", tooltip: "Bild anhängen", style: .glassSubtle, cornerRadius: 9)
        addSketchButton = CustomButton(icon: .sketch, iconSize: 13, title: "Skizze", tooltip: "Skizze zeichnen", style: .glassSubtle, cornerRadius: 9)
        addPaperlessButton = CustomButton(icon: .document, iconSize: 13, title: "Verknüpfen", tooltip: "Paperless-Dokument verknüpfen", style: .glassSubtle, cornerRadius: 9)
        addLinkButton = CustomButton(icon: .crossLink, iconSize: 13, title: "Neu", tooltip: "Querverbindung anlegen (⌘L)", style: .glassSubtle, cornerRadius: 9)
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.masksToBounds = false

        closeButton.fixedSize = NSSize(width: 24, height: 24)
        closeButton.onClick = { [weak self] in self?.delegate?.inspectorDidClose() }

        greekToggleButton.horizontalPadding = 6
        greekToggleButton.onClick = { [weak self] in
            guard let self = self else { return }
            self.showGreekPalette.toggle()
            self.greekToggleButton.isActive = self.showGreekPalette
            self.greekRowContainer.isHidden = !self.showGreekPalette
            self.layoutScrollContent()
        }

        addImageButton.horizontalPadding = 8
        addImageButton.onClick = { [weak self] in
            if let id = self?.currentNodeId { self?.delegate?.inspectorDidRequestAttachImage(to: id) }
        }
        addSketchButton.horizontalPadding = 8
        addSketchButton.onClick = { [weak self] in
            if let id = self?.currentNodeId { self?.delegate?.inspectorDidRequestDrawSketch(to: id) }
        }
        addPaperlessButton.horizontalPadding = 8
        addPaperlessButton.onClick = { [weak self] in
            if let id = self?.currentNodeId { self?.delegate?.inspectorDidRequestLinkPaperless(to: id) }
        }
        addLinkButton.horizontalPadding = 8
        addLinkButton.onClick = { [weak self] in
            if let id = self?.currentNodeId { self?.delegate?.inspectorDidRequestAddCrossLink(from: id) }
        }

        textBox.onChange = { [weak self] text in
            self?.updateFormulaPreview(for: text)
        }
        textBox.onCommit = { [weak self] text in
            guard let self = self, !self.isUpdatingUI, let id = self.currentNodeId else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                self.delegate?.inspectorDidRenameNode(id, text: trimmed)
            }
        }

        taskToggle.onToggle = { [weak self] _ in
            guard let self = self, !self.isUpdatingUI, let id = self.currentNodeId else { return }
            self.delegate?.inspectorDidToggleTask(id)
        }
        doneToggle.onToggle = { [weak self] _ in
            guard let self = self, !self.isUpdatingUI, let id = self.currentNodeId else { return }
            self.delegate?.inspectorDidToggleTaskChecked(id)
        }
        collapseToggle.onToggle = { [weak self] _ in
            guard let self = self, !self.isUpdatingUI, let id = self.currentNodeId else { return }
            self.delegate?.inspectorDidToggleCollapse(id)
        }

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

        // Text typed for another node must never be kept (and later saved) for the new one.
        let nodeChanged = selectedNodeId != currentNodeId || document.id != currentMapId
        currentNodeId = selectedNodeId
        currentMapId = document.id
        if nodeChanged { textBox.cancelEditing() }

        guard let nodeId = selectedNodeId, let node = document.nodes[nodeId] else {
            textBox.stringValue = ""
            textBox.isEnabled = false
            updateFormulaPreview(for: "")
            taskToggle.isEnabled = false
            taskToggle.isOn = false
            doneToggle.isEnabled = false
            doneToggle.isOn = false
            collapseToggle.isEnabled = false
            collapseToggle.isOn = false
            setNoteText("")
            noteTextView.isEditable = false
            addImageButton.isEnabled = false
            addSketchButton.isEnabled = false
            addPaperlessButton.isEnabled = false
            addLinkButton.isEnabled = false
            metaLabel.stringValue = "Kein Knoten ausgewählt"
            updateSwatchSelection(selected: nil)
            rebuildAttachments(node: nil)
            rebuildPaperlessLinks(node: nil)
            rebuildLinks(document: document, nodeId: nil)
            layoutScrollContent()
            return
        }

        textBox.isEnabled = true
        if nodeChanged || window?.firstResponder !== textBox.textField.currentEditor() {
            textBox.stringValue = node.text
        }
        updateFormulaPreview(for: textBox.stringValue)

        taskToggle.isEnabled = true
        taskToggle.isOn = (node.task != nil)

        doneToggle.isEnabled = (node.task != nil)
        doneToggle.isOn = (node.task?.checked == true)

        let canCollapse = (nodeId != document.rootId) && !node.childIds.isEmpty
        collapseToggle.isEnabled = canCollapse
        collapseToggle.isOn = node.collapsed

        noteTextView.isEditable = true
        if nodeChanged || window?.firstResponder !== noteTextView {
            setNoteText(node.note ?? "")
        }

        addImageButton.isEnabled = true
        addSketchButton.isEnabled = true
        addPaperlessButton.isEnabled = true
        addLinkButton.isEnabled = true
        updateSwatchSelection(selected: node.color)
        rebuildAttachments(node: node)
        rebuildPaperlessLinks(node: node)
        rebuildLinks(document: document, nodeId: nodeId)

        let created = MindmapIdentifiers.formatGermanDateTime(node.createdAt)
        let updated = MindmapIdentifiers.formatGermanDateTime(node.updatedAt)
        metaLabel.stringValue = "Erstellt: \(created)\nGeändert: \(updated)"
        layoutScrollContent()
    }

    // MARK: - Build UI

    private func buildUI() {
        let host = glass.contentContainer

        headerLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        headerLabel.isSelectable = false
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        docView.autoresizingMask = [.width]
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutScrollContent() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        host.addSubview(headerLabel)
        host.addSubview(closeButton)
        host.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            headerLabel.topAnchor.constraint(equalTo: host.topAnchor, constant: 14),

            closeButton.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),

            scrollView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 8),
            scrollView.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -8)
        ])

        let sectionFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        for lbl in [textLabel, colorLabel, attachmentsLabel, paperlessLabel, linksLabel, noteLabel] {
            lbl.font = sectionFont
            lbl.isSelectable = false
            docView.addSubview(lbl)
        }

        docView.addSubview(textBox)

        // Etappe 2: Formula preview box
        formulaPreviewBox.wantsLayer = true
        formulaPreviewBox.layer?.cornerRadius = 8
        formulaPreviewBox.layer?.cornerCurve = .continuous
        formulaPreviewBox.layer?.borderWidth = 1
        formulaPreviewBox.isHidden = true
        formulaPreviewLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        formulaPreviewLabel.isSelectable = false
        formulaPreviewBox.addSubview(formulaPreviewLabel)
        docView.addSubview(formulaPreviewBox)

        // Etappe 2: Physics snippet chips
        let coreSnippets = MathSupport.physicsSnippets.filter { $0.group != .greek }.prefix(8)
        for snip in coreSnippets {
            let chip = CustomButton(title: snip.preview, tooltip: "\(snip.label) (\(snip.latex))", style: .glassSubtle, cornerRadius: 7) { [weak self] in
                self?.insertFormulaSnippet(snip)
            }
            chip.horizontalPadding = 5
            formulaBarContainer.addSubview(chip)
            primarySnippetButtons.append(chip)
        }
        formulaBarContainer.addSubview(greekToggleButton)
        docView.addSubview(formulaBarContainer)

        greekRowContainer.isHidden = true
        for snip in MathSupport.physicsSnippets.filter({ $0.group == .greek }) {
            let chip = CustomButton(title: snip.preview, tooltip: "\(snip.label) (\(snip.latex))", style: .glassSubtle, cornerRadius: 7) { [weak self] in
                self?.insertFormulaSnippet(snip)
            }
            chip.horizontalPadding = 5
            greekRowContainer.addSubview(chip)
            greekSnippetButtons.append(chip)
        }
        docView.addSubview(greekRowContainer)

        let options: [NodeColorId?] = NodeColorId.allCases.map { $0 as NodeColorId? } + [nil]
        colorSwatches = options.map { colorOpt in
            let swatch = ColorSwatchView(colorId: colorOpt) { [weak self] chosen in
                guard let self = self, let id = self.currentNodeId else { return }
                self.delegate?.inspectorDidSetColor(id, color: chosen)
            }
            docView.addSubview(swatch)
            return swatch
        }

        docView.addSubview(taskToggle)
        docView.addSubview(doneToggle)
        docView.addSubview(collapseToggle)
        docView.addSubview(addImageButton)
        docView.addSubview(addSketchButton)
        docView.addSubview(addPaperlessButton)
        docView.addSubview(addLinkButton)

        noteContainer.wantsLayer = true
        noteContainer.layer?.cornerRadius = 10
        noteContainer.layer?.cornerCurve = .continuous
        noteContainer.layer?.borderWidth = 1

        noteScroll.hasVerticalScroller = true
        noteScroll.hasHorizontalScroller = false
        noteScroll.autoresizingMask = [.width, .height]

        noteTextView.isRichText = false
        noteTextView.isVerticallyResizable = true
        noteTextView.isHorizontallyResizable = false
        noteTextView.autoresizingMask = [.width]
        noteTextView.textContainer?.widthTracksTextView = true
        noteTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        noteTextView.font = NSFont.systemFont(ofSize: 13)
        noteTextView.textContainerInset = NSSize(width: 6, height: 6)
        noteTextView.drawsBackground = false
        noteTextView.allowsUndo = true
        noteTextView.delegate = self
        noteScroll.documentView = noteTextView
        noteContainer.addSubview(noteScroll)
        docView.addSubview(noteContainer)

        metaLabel.font = NSFont.systemFont(ofSize: 11)
        metaLabel.maximumNumberOfLines = 2
        metaLabel.isSelectable = false
        docView.addSubview(metaLabel)
    }

    // MARK: - Etappe 2: Formula Preview & Snippet Insertion

    private func updateFormulaPreview(for text: String) {
        let shouldShow = text.contains("$")
        let visibilityChanged = formulaPreviewBox.isHidden == shouldShow
        formulaPreviewBox.isHidden = !shouldShow
        guard shouldShow else {
            if visibilityChanged { layoutScrollContent() }
            return
        }

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let segments = MathSupport.parseMathSegments(text)
        let errors = segments.compactMap { seg -> String? in
            guard seg.isMath else { return nil }
            return MathSupport.validateLatex(seg.content)
        }

        if let firstErr = errors.first {
            formulaPreviewBox.layer?.backgroundColor = palette.dangerSoft.cgColor
            formulaPreviewBox.layer?.borderColor = palette.dangerBorder.cgColor
            formulaPreviewLabel.textColor = palette.danger.nsColor
            formulaPreviewLabel.stringValue = "Formelfehler: \(firstErr)"
        } else {
            formulaPreviewBox.layer?.backgroundColor = palette.surface.cgColor
            formulaPreviewBox.layer?.borderColor = palette.borderSubtle.cgColor
            formulaPreviewLabel.textColor = palette.text.nsColor
            formulaPreviewLabel.stringValue = "Vorschau: \(MathSupport.displayText(for: text))"
        }
        if visibilityChanged {
            layoutScrollContent()
        }
    }

    private func insertFormulaSnippet(_ snippet: PhysicsFormulaSnippet) {
        guard let nodeId = currentNodeId else { return }
        let current = textBox.stringValue
        let editor = textBox.textField.currentEditor() as? NSTextView
        let ns = current as NSString
        var range = editor?.selectedRange() ?? NSRange(location: ns.length, length: 0)
        range.location = min(range.location, ns.length)
        range.length = min(range.length, ns.length - range.location)

        // Only the text before the caret decides whether the snippet needs its own `$...$`.
        let insideMath = MathSupport.endsInsideMath(ns.substring(to: range.location))
        let insertion = insideMath ? snippet.latex : "$\(snippet.latex)$"

        let updated: String
        if let editor = editor {
            updated = ns.replacingCharacters(in: range, with: insertion)
            editor.insertText(insertion, replacementRange: range)
            let caret = range.location + (insertion as NSString).length - snippet.cursorBackOffset - (insideMath ? 0 : 1)
            editor.setSelectedRange(NSRange(location: max(0, min(caret, (updated as NSString).length)), length: 0))
        } else {
            updated = (current.isEmpty || insideMath) ? current + insertion : "\(current) \(insertion)"
            textBox.stringValue = updated
        }

        updateFormulaPreview(for: updated)
        delegate?.inspectorDidRenameNode(nodeId, text: updated)
    }

    // MARK: - Section Rebuilders

    private func updateSwatchSelection(selected: NodeColorId?) {
        for swatch in colorSwatches {
            swatch.isSelected = (swatch.colorId == selected)
        }
    }

    private func rebuildAttachments(node: MindmapNode?) {
        for v in attachmentRowViews { v.removeFromSuperview() }
        attachmentRowViews.removeAll(keepingCapacity: true)

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        guard let node = node else { return }
        if node.attachments.isEmpty {
            let none = makeMutedLabel("Keine Bilder oder Skizzen", palette: palette)
            docView.addSubview(none)
            attachmentRowViews.append(none)
            return
        }

        for att in node.attachments {
            let label = (att.type == .sketch ? "Skizze: " : "Bild: ") + (att.alt?.isEmpty == false ? (att.alt ?? att.filename) : att.filename)
            let row = InspectorItemRow(
                title: label,
                onClick: { [weak self] in self?.delegate?.inspectorDidClickAttachment(nodeId: node.id, attachment: att) },
                onRemove: { [weak self] in self?.delegate?.inspectorDidRemoveAttachment(nodeId: node.id, attachment: att) }
            )
            docView.addSubview(row)
            attachmentRowViews.append(row)
        }
    }

    private func rebuildPaperlessLinks(node: MindmapNode?) {
        for v in paperlessRowViews { v.removeFromSuperview() }
        paperlessRowViews.removeAll(keepingCapacity: true)

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        guard let node = node else { return }
        if node.paperlessLinks.isEmpty {
            let none = makeMutedLabel("Keine Paperless-Dokumente", palette: palette)
            docView.addSubview(none)
            paperlessRowViews.append(none)
            return
        }

        for link in node.paperlessLinks {
            let meta = [link.correspondent, link.documentType].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let label = meta.isEmpty ? link.title : "\(link.title) (\(meta))"
            let row = InspectorItemRow(
                title: label,
                onClick: { [weak self] in self?.delegate?.inspectorDidOpenPaperlessLink(link) },
                onRemove: { [weak self] in self?.delegate?.inspectorDidRemovePaperlessLink(nodeId: node.id, documentId: link.documentId) }
            )
            docView.addSubview(row)
            paperlessRowViews.append(row)
        }
    }

    private func rebuildLinks(document: MindmapDocument, nodeId: String?) {
        for view in linkRowViews { view.removeFromSuperview() }
        linkRowViews.removeAll(keepingCapacity: true)

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        guard let nodeId = nodeId else { return }

        let relevant = document.crossLinks.filter { $0.fromId == nodeId || $0.toId == nodeId }
        if relevant.isEmpty {
            let none = makeMutedLabel("Keine Querverbindungen", palette: palette)
            docView.addSubview(none)
            linkRowViews.append(none)
            return
        }

        for link in relevant {
            let otherId = (link.fromId == nodeId) ? link.toId : link.fromId
            let otherText = document.nodes[otherId]?.text ?? otherId
            let labelSuffix = link.label.isEmpty ? "" : " (\(link.label))"
            let row = InspectorItemRow(
                title: "→ \(MathSupport.displayText(for: otherText))\(labelSuffix)",
                onClick: nil,
                onRemove: { [weak self] in self?.delegate?.inspectorDidRemoveCrossLink(id: link.id) }
            )
            docView.addSubview(row)
            linkRowViews.append(row)
        }
    }

    private func makeMutedLabel(_ text: String, palette: MindmapPalette) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 12)
        lbl.textColor = palette.textOnGlassSecondary.nsColor
        lbl.isSelectable = false
        return lbl
    }

    // MARK: - Classic Frame Layout inside FlippedDocumentView

    private func layoutScrollContent() {
        let width = max(200, scrollView.contentView.bounds.width)
        let pad: CGFloat = 14
        let innerW = width - pad * 2
        var y: CGFloat = 6

        textLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        textBox.frame = NSRect(x: pad, y: y, width: innerW, height: 32)
        y += 38

        if !formulaPreviewBox.isHidden {
            let previewH: CGFloat = 34
            formulaPreviewBox.frame = NSRect(x: pad, y: y, width: innerW, height: previewH)
            formulaPreviewLabel.frame = NSRect(x: 8, y: 7, width: innerW - 16, height: previewH - 14)
            y += previewH + 8
        }

        // Formula snippet buttons wrapped into rows
        let barHeight = layoutChipWrap(buttons: primarySnippetButtons + [greekToggleButton], in: formulaBarContainer, width: innerW)
        formulaBarContainer.frame = NSRect(x: pad, y: y, width: innerW, height: barHeight)
        y += barHeight + 6

        if showGreekPalette {
            let greekH = layoutChipWrap(buttons: greekSnippetButtons, in: greekRowContainer, width: innerW)
            greekRowContainer.frame = NSRect(x: pad, y: y, width: innerW, height: greekH)
            y += greekH + 8
        }

        y += 8
        colorLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
        y += 24
        var sx = pad
        for swatch in colorSwatches {
            swatch.frame = NSRect(x: sx, y: y, width: 22, height: 22)
            sx += 28
        }
        y += 36

        taskToggle.frame = NSRect(x: pad, y: y, width: innerW, height: 24)
        y += 30
        doneToggle.frame = NSRect(x: pad + 18, y: y, width: innerW - 18, height: 24)
        y += 30
        collapseToggle.frame = NSRect(x: pad, y: y, width: innerW, height: 24)
        y += 36

        // Etappe 3: Attachments (size buttons from their intrinsicContentSize so text never truncates)
        let sketchW = ceil(addSketchButton.intrinsicContentSize.width)
        let imageW = ceil(addImageButton.intrinsicContentSize.width)
        let attButtonsW = imageW + 6 + sketchW
        attachmentsLabel.frame = NSRect(x: pad, y: y + 4, width: max(40, innerW - attButtonsW - 6), height: 16)
        addSketchButton.frame = NSRect(x: width - pad - sketchW, y: y, width: sketchW, height: 26)
        addImageButton.frame = NSRect(x: width - pad - sketchW - 6 - imageW, y: y, width: imageW, height: 26)
        y += 32
        for row in attachmentRowViews {
            let h: CGFloat = (row is InspectorItemRow) ? 30 : 18
            row.frame = NSRect(x: pad, y: y, width: innerW, height: h)
            y += h + 4
        }
        y += 10

        // Etappe 4: Paperless
        let paperlessBtnW = ceil(addPaperlessButton.intrinsicContentSize.width)
        paperlessLabel.frame = NSRect(x: pad, y: y + 4, width: max(40, innerW - paperlessBtnW - 6), height: 16)
        addPaperlessButton.frame = NSRect(x: width - pad - paperlessBtnW, y: y, width: paperlessBtnW, height: 26)
        y += 32
        for row in paperlessRowViews {
            let h: CGFloat = (row is InspectorItemRow) ? 30 : 18
            row.frame = NSRect(x: pad, y: y, width: innerW, height: h)
            y += h + 4
        }
        y += 10

        // Cross-links
        let linkBtnW = ceil(addLinkButton.intrinsicContentSize.width)
        linksLabel.frame = NSRect(x: pad, y: y + 4, width: max(40, innerW - linkBtnW - 6), height: 16)
        addLinkButton.frame = NSRect(x: width - pad - linkBtnW, y: y, width: linkBtnW, height: 26)
        y += 32
        for row in linkRowViews {
            let h: CGFloat = (row is InspectorItemRow) ? 30 : 18
            row.frame = NSRect(x: pad, y: y, width: innerW, height: h)
            y += h + 4
        }
        y += 12

        // Note
        noteLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        let noteH: CGFloat = 104
        noteContainer.frame = NSRect(x: pad, y: y, width: innerW, height: noteH)
        noteScroll.frame = noteContainer.bounds.insetBy(dx: 2, dy: 2)
        let noteSize = noteScroll.contentSize
        noteTextView.minSize = NSSize(width: 0, height: noteSize.height)
        noteTextView.setFrameSize(NSSize(width: noteSize.width, height: max(noteSize.height, noteTextView.frame.height)))
        noteTextView.sizeToFit()
        y += noteH + 14

        metaLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 32)
        y += 40

        let minH = scrollView.contentView.bounds.height
        docView.frame = NSRect(x: 0, y: 0, width: width, height: max(minH, y))
    }

    private func layoutChipWrap(buttons: [CustomButton], in container: NSView, width: CGFloat) -> CGFloat {
        var cx: CGFloat = 0
        var cy: CGFloat = 0
        let chipH: CGFloat = 24
        let gap: CGFloat = 4

        for btn in buttons {
            let chipW = max(28, min(56, ceil(btn.intrinsicContentSize.width)))
            if cx > 0 && cx + chipW > width {
                cx = 0
                cy += chipH + gap
            }
            btn.frame = NSRect(x: cx, y: cy, width: chipW, height: chipH)
            cx += chipW + gap
        }
        return cy + chipH
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        headerLabel.textColor = palette.textOnGlass.nsColor
        for lbl in [textLabel, colorLabel, attachmentsLabel, paperlessLabel, linksLabel, noteLabel, metaLabel] {
            lbl.textColor = palette.textOnGlassSecondary.nsColor
        }
        textBox.applyColors()
        updateFormulaPreview(for: textBox.stringValue)
        noteContainer.layer?.backgroundColor = palette.surface.cgColor
        noteContainer.layer?.borderColor = palette.borderSubtle.cgColor
        noteTextView.textColor = palette.text.nsColor
        noteTextView.insertionPointColor = palette.accentText.nsColor
        for swatch in colorSwatches { swatch.needsDisplay = true }
    }

    /// Text from outside starts a new text history. Old steps would hit the wrong places in it.
    private func setNoteText(_ text: String) {
        noteTextView.breakUndoCoalescing()
        noteTextView.string = text
        noteUndoManager.removeAllActions()
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        return noteUndoManager
    }

    func textDidEndEditing(_ notification: Notification) {
        delegate?.inspectorDidEndNote()
    }

    func textDidChange(_ notification: Notification) {
        guard !isUpdatingUI, let nodeId = currentNodeId else { return }
        delegate?.inspectorDidUpdateNote(nodeId, note: noteTextView.string)
    }
}

private final class InspectorItemRow: NSView {
    private let titleLabel: NSTextField
    private let removeButton: CustomButton
    private let onClick: (() -> Void)?

    init(title: String, onClick: (() -> Void)?, onRemove: @escaping () -> Void) {
        self.titleLabel = NSTextField(labelWithString: title)
        self.removeButton = CustomButton(icon: .close, iconSize: 11, tooltip: "Entfernen", style: .glassSubtle, cornerRadius: 8, onClick: onRemove)
        self.onClick = onClick
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        titleLabel.font = NSFont.systemFont(ofSize: 12)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false

        addSubview(titleLabel)
        addSubview(removeButton)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === removeButton ? hit : self
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        removeButton.frame = NSRect(x: w - 26, y: floor((h - 22) / 2), width: 22, height: 22)
        titleLabel.frame = NSRect(x: 8, y: floor((h - 15) / 2), width: max(20, w - 40), height: 15)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !removeButton.frame.contains(pt) && bounds.contains(pt) {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = palette.glassBtn.cgColor
        titleLabel.textColor = palette.textOnGlass.nsColor
    }
}
