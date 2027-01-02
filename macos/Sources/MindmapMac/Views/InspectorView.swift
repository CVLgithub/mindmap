import AppKit
import MindmapCore

protocol InspectorViewDelegate: AnyObject {
    func inspectorDidRenameNode(_ nodeId: String, text: String)
    func inspectorDidChangeOpenNodeText(_ nodeId: String, text: String)
    func inspectorDidEndOpenNodeText()
    func inspectorDidRejectEmptyRename()
    func inspectorDidSetColor(_ nodeId: String, color: NodeColorId?)
    func inspectorDidToggleTask(_ nodeId: String)
    func inspectorDidToggleTaskChecked(_ nodeId: String)
    func inspectorDidToggleCollapse(_ nodeId: String)
    func inspectorDidUpdateNote(_ nodeId: String, note: String)
    /// The note has lost the keyboard.
    func inspectorDidEndNote()
    func inspectorDidRequestAddCrossLink(from nodeId: String)
    func inspectorDidSelectCrossLinkTarget(nodeId: String)
    func inspectorDidUpdateCrossLink(id linkId: String, label: String, color: NodeColorId?)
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
/// Section order (S6-08 / Auftrag 9): Text -> Note -> Color & Tasks -> Formula -> Attachments -> Paperless -> Cross-Links -> Meta.
/// Fixed-height fields stay at the top so nothing jumps when switching nodes; variable-height sections sit below.
final class InspectorView: NSView, NSTextViewDelegate {
    weak var delegate: InspectorViewDelegate?

    private let glass = GlassSurfaceView(kind: .panel, shadow: .panel, cornerRadius: DesignMetrics.radiusPanel)
    private let headerLabel = NSTextField(labelWithString: "Details")
    private let closeButton: CustomButton

    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()

    // 1. Node text (fixed two-line editable field, Enter commits, Shift+Enter inserts newline, S6-08)
    private let textLabel = NSTextField(labelWithString: "Knotentext")
    private let textContainer = NSView()
    private let textScroll = OverlayScrollView()
    private let textView = InspectorNodeTextView()
    private let textUndoManager = UndoManager()

    // 2. Note (directly below text, 160..320 pt tall growing with window height, S6-08)
    private let noteLabel = NSTextField(labelWithString: "Notiz")
    private let noteContainer = NSView()
    private let noteScroll = OverlayScrollView()
    private let noteTextView = NSTextView()
    private let noteUndoManager = UndoManager()

    // 3. Color & Tasks (fixed positions above variable sections)
    private let colorLabel = NSTextField(labelWithString: "Astfarbe")
    private var colorSwatches: [ColorSwatchView] = []
    private let taskToggle = CustomToggleSwitch(title: "Checkbox")
    private let doneToggle = CustomToggleSwitch(title: "Erledigt")
    private let collapseToggle = CustomToggleSwitch(title: "Eingeklappt")

    // 4. Formula (always-reserved preview box + FlippedDocumentView containers so primary row sits on top, S6-08)
    private let formulaLabel = NSTextField(labelWithString: "Formel")
    private let formulaPreviewBox = NSView()
    private let formulaPreviewLabel = NSTextField(wrappingLabelWithString: "")
    private let formulaBarContainer = FlippedDocumentView()
    private var primarySnippetButtons: [CustomButton] = []
    private let greekToggleButton: CustomButton
    private let greekRowContainer = FlippedDocumentView()
    private var greekSnippetButtons: [CustomButton] = []
    private var showGreekPalette = false

    // 5. Attachments
    private let attachmentsLabel = NSTextField(labelWithString: "Anhänge")
    private let addImageButton: CustomButton
    private let addSketchButton: CustomButton
    private var attachmentRowViews: [NSView] = []

    // 6. Paperless-ngx Links
    private let paperlessLabel = NSTextField(labelWithString: "Paperless")
    private let addPaperlessButton: CustomButton
    private var paperlessRowViews: [NSView] = []

    // 7. Cross-Links
    private let linksLabel = NSTextField(labelWithString: "Querverbindungen")
    private let addLinkButton: CustomButton
    private var linkRowViews: [NSView] = []

    private let metaLabel = NSTextField(labelWithString: "")

    private var currentNodeId: String?
    private var currentMapId: String?
    private var currentNodeOriginalText: String = ""
    private var isUpdatingUI = false

    /// What each section was built from. While that stays the same, its rows stay too, together with the
    /// label of a connection that is just being typed.
    private var shownAttachments: AttachmentsContent?
    private var shownPaperless: PaperlessContent?
    private var shownLinks: LinksContent?
    private var shownFormula: String?
    private var shownDates: [String]?
    private var needsSectionLayout = true

    private struct AttachmentsContent: Equatable {
        let nodeId: String?
        var attachments: [NodeAttachment] = []
        var isUploading = false
    }

    private struct PaperlessContent: Equatable {
        let nodeId: String?
        var links: [PaperlessLink] = []
    }

    private struct LinksContent: Equatable {
        let nodeId: String?
        var links: [CrossLink] = []
        /// Texts of the nodes at the other ends.
        var texts: [String] = []
    }

    override init(frame frameRect: NSRect) {
        closeButton = CustomButton(icon: .close, iconSize: 13, tooltip: "Details schließen (⌥⌘I)", style: .glassSubtle, cornerRadius: 12)
        greekToggleButton = CustomButton(title: "αβγ", tooltip: "Griechische Buchstaben anzeigen", style: .glassSubtle, cornerRadius: 7)
        addImageButton = CustomButton(icon: .image, iconSize: 13, title: "Bild", tooltip: "Bild hinzufügen", style: .glassSubtle, cornerRadius: 9)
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

        textView.onCommit = { [weak self] in self?.commitNodeText(endFocus: true) }
        textView.onEscape = { [weak self] in self?.commitNodeText(endFocus: true) }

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
        let muted = MindmapTheme.palette(for: effectiveAppearance).textOnGlassSecondary.nsColor
        for case let label as NSTextField in attachmentRowViews + paperlessRowViews + linkRowViews { label.textColor = muted }
    }

    func update(document: MindmapDocument, selectedNodeId: String?, isUploadingImage: Bool = false) {
        if !isUpdatingUI, selectedNodeId != currentNodeId, document.id == currentMapId,
           let prevId = currentNodeId, window?.firstResponder === textView {
            let trimmed = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let prevNode = document.nodes[prevId], prevNode.text != trimmed {
                isUpdatingUI = true
                delegate?.inspectorDidEndOpenNodeText()
                delegate?.inspectorDidRenameNode(prevId, text: trimmed)
                isUpdatingUI = false
                if currentNodeId == selectedNodeId && currentMapId == document.id {
                    return
                }
            }
        }
        isUpdatingUI = true
        defer { isUpdatingUI = false }

        let nodeChanged = selectedNodeId != currentNodeId || document.id != currentMapId
        currentNodeId = selectedNodeId
        currentMapId = document.id

        guard let nodeId = selectedNodeId, let node = document.nodes[nodeId] else {
            currentNodeOriginalText = ""
            setNodeText("")
            textView.isEditable = false
            textContainer.alphaValue = 0.55
            updateFormulaPreview(for: "")
            for btn in primarySnippetButtons + greekSnippetButtons + [greekToggleButton] { btn.isEnabled = false }
            taskToggle.isEnabled = false
            taskToggle.isOn = false
            doneToggle.isEnabled = false
            doneToggle.isOn = false
            collapseToggle.isEnabled = false
            collapseToggle.isOn = false
            setNoteText("")
            noteTextView.isEditable = false
            noteContainer.alphaValue = 0.55
            addImageButton.isEnabled = false
            addSketchButton.isEnabled = false
            addPaperlessButton.isEnabled = false
            addLinkButton.isEnabled = false
            metaLabel.stringValue = "Kein Knoten ausgewählt"
            shownDates = nil
            updateSwatchSelection(selected: nil, enabled: false)
            rebuildAttachments(node: nil, isUploading: false)
            rebuildPaperlessLinks(node: nil)
            rebuildLinks(document: document, nodeId: nil)
            if needsSectionLayout { layoutScrollContent() }
            return
        }

        textView.isEditable = true
        textContainer.alphaValue = 1.0
        currentNodeOriginalText = node.text
        if nodeChanged || window?.firstResponder !== textView {
            setNodeText(node.text)
        }
        updateFormulaPreview(for: textView.string)
        for btn in primarySnippetButtons + greekSnippetButtons + [greekToggleButton] { btn.isEnabled = true }

        taskToggle.isEnabled = true
        taskToggle.isOn = (node.task != nil)

        doneToggle.isEnabled = (node.task != nil)
        doneToggle.isOn = (node.task?.checked == true)

        let canCollapse = !node.childIds.isEmpty
        collapseToggle.isEnabled = canCollapse
        collapseToggle.isOn = node.collapsed

        noteTextView.isEditable = true
        noteContainer.alphaValue = 1.0
        if nodeChanged || window?.firstResponder !== noteTextView {
            setNoteText(node.note ?? "")
        }

        addImageButton.isEnabled = true
        addSketchButton.isEnabled = true
        addPaperlessButton.isEnabled = true
        addLinkButton.isEnabled = true
        updateSwatchSelection(selected: node.color, enabled: true)
        rebuildAttachments(node: node, isUploading: isUploadingImage)
        rebuildPaperlessLinks(node: node)
        rebuildLinks(document: document, nodeId: nodeId)

        if shownDates != [node.createdAt, node.updatedAt] {
            shownDates = [node.createdAt, node.updatedAt]
            let created = MindmapIdentifiers.formatGermanDateTime(node.createdAt)
            let updated = MindmapIdentifiers.formatGermanDateTime(node.updatedAt)
            metaLabel.stringValue = "Erstellt: \(created)\nGeändert: \(updated)"
        }
        if needsSectionLayout { layoutScrollContent() }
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
        for lbl in [textLabel, noteLabel, colorLabel, formulaLabel, attachmentsLabel, paperlessLabel, linksLabel] {
            lbl.font = sectionFont
            lbl.isSelectable = false
            docView.addSubview(lbl)
        }

        // Fixed two-line node text field (S6-08 point 5)
        textContainer.wantsLayer = true
        textContainer.layer?.cornerRadius = 10
        textContainer.layer?.cornerCurve = .continuous
        textContainer.layer?.borderWidth = 1

        textScroll.hasVerticalScroller = true
        textScroll.hasHorizontalScroller = false
        textScroll.autoresizingMask = [.width, .height]

        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 6, height: 5)
        textView.drawsBackground = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.delegate = self
        textScroll.documentView = textView
        textContainer.addSubview(textScroll)
        docView.addSubview(textContainer)

        // Note container (S6-08 point 2: 160..320 pt, directly below text)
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

        // Color swatches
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

        // Formula preview box (always visible so nothing jumps, S6-08 point 3)
        formulaPreviewBox.wantsLayer = true
        formulaPreviewBox.layer?.cornerRadius = 8
        formulaPreviewBox.layer?.cornerCurve = .continuous
        formulaPreviewBox.layer?.borderWidth = 1
        formulaPreviewLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        formulaPreviewLabel.lineBreakMode = .byTruncatingTail
        formulaPreviewLabel.maximumNumberOfLines = 1
        formulaPreviewLabel.isSelectable = false
        formulaPreviewBox.addSubview(formulaPreviewLabel)
        docView.addSubview(formulaPreviewBox)

        // Physics snippet chips inside FlippedDocumentView so top row comes first (S6-08 point 4)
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

        docView.addSubview(addImageButton)
        docView.addSubview(addSketchButton)
        docView.addSubview(addPaperlessButton)
        docView.addSubview(addLinkButton)

        metaLabel.font = NSFont.systemFont(ofSize: 11)
        metaLabel.maximumNumberOfLines = 2
        metaLabel.isSelectable = false
        docView.addSubview(metaLabel)
    }

    // MARK: - Formula Preview & Snippet Insertion

    private func updateFormulaPreview(for text: String, always: Bool = false) {
        guard always || text != shownFormula else { return }
        shownFormula = text
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        guard text.contains("$") else {
            formulaPreviewBox.layer?.backgroundColor = palette.surface.cgColor
            formulaPreviewBox.layer?.borderColor = palette.borderSubtle.cgColor
            formulaPreviewLabel.textColor = palette.textTertiary.nsColor
            formulaPreviewLabel.stringValue = "Vorschau"
            return
        }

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
            formulaPreviewLabel.stringValue = MathSupport.displayText(for: text)
        }
    }

    private func insertFormulaSnippet(_ snippet: PhysicsFormulaSnippet) {
        guard let nodeId = currentNodeId else { return }
        let current = textView.string
        let ns = current as NSString
        var range = (window?.firstResponder === textView) ? textView.selectedRange() : NSRange(location: ns.length, length: 0)
        range.location = min(range.location, ns.length)
        range.length = min(range.length, ns.length - range.location)

        let insideMath = MathSupport.endsInsideMath(ns.substring(to: range.location))
        let insertion = insideMath ? snippet.latex : "$\(snippet.latex)$"

        let updated: String
        if window?.firstResponder === textView {
            updated = ns.replacingCharacters(in: range, with: insertion)
            textView.insertText(insertion, replacementRange: range)
            let caret = range.location + (insertion as NSString).length - snippet.cursorBackOffset - (insideMath ? 0 : 1)
            textView.setSelectedRange(NSRange(location: max(0, min(caret, (updated as NSString).length)), length: 0))
        } else {
            updated = (current.isEmpty || insideMath) ? current + insertion : "\(current) \(insertion)"
            setNodeText(updated)
        }

        updateFormulaPreview(for: updated)
        delegate?.inspectorDidRenameNode(nodeId, text: updated)
    }

    // MARK: - Section Rebuilders

    private func updateSwatchSelection(selected: NodeColorId?, enabled: Bool) {
        for swatch in colorSwatches {
            swatch.isSelected = (swatch.colorId == selected)
            swatch.isEnabled = enabled
        }
    }

    private func rebuildAttachments(node: MindmapNode?, isUploading: Bool) {
        let content = AttachmentsContent(nodeId: node?.id, attachments: node?.attachments ?? [], isUploading: isUploading)
        guard content != shownAttachments else { return }
        shownAttachments = content
        needsSectionLayout = true
        for v in attachmentRowViews { v.removeFromSuperview() }
        attachmentRowViews.removeAll(keepingCapacity: true)

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        guard let node = node else { return }

        if isUploading {
            let uploading = makeMutedLabel("Lädt hoch…", palette: palette)
            docView.addSubview(uploading)
            attachmentRowViews.append(uploading)
        }

        if node.attachments.isEmpty && !isUploading {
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
        let content = PaperlessContent(nodeId: node?.id, links: node?.paperlessLinks ?? [])
        guard content != shownPaperless else { return }
        shownPaperless = content
        needsSectionLayout = true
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
        let relevant = nodeId == nil ? [] : document.crossLinks.filter { $0.fromId == nodeId || $0.toId == nodeId }
        let content = LinksContent(nodeId: nodeId, links: relevant, texts: relevant.map {
            let otherId = $0.fromId == nodeId ? $0.toId : $0.fromId
            return document.nodes[otherId]?.text ?? otherId
        })
        guard content != shownLinks else { return }
        shownLinks = content
        needsSectionLayout = true
        for view in linkRowViews { view.removeFromSuperview() }
        linkRowViews.removeAll(keepingCapacity: true)

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        guard let nodeId = nodeId else { return }

        if relevant.isEmpty {
            let none = makeMutedLabel("Keine Querverbindungen", palette: palette)
            docView.addSubview(none)
            linkRowViews.append(none)
            return
        }

        for (link, otherText) in zip(relevant, content.texts) {
            let isOutgoing = (link.fromId == nodeId)
            let otherId = isOutgoing ? link.toId : link.fromId
            let arrow = isOutgoing ? "→ " : "← "
            let displayOther = MathSupport.displayText(for: otherText).replacingOccurrences(of: "\n", with: " ")
            let row = InspectorCrossLinkRow(
                arrowPrefix: arrow,
                targetText: displayOther,
                label: link.label,
                onJump: { [weak self] in self?.delegate?.inspectorDidSelectCrossLinkTarget(nodeId: otherId) },
                onSaveLabel: { [weak self] newLabel in
                    self?.delegate?.inspectorDidUpdateCrossLink(id: link.id, label: newLabel, color: link.color)
                },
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

    // MARK: - Classic Frame Layout inside FlippedDocumentView (S6-08)

    private func layoutScrollContent() {
        needsSectionLayout = false
        let width = max(200, scrollView.contentView.bounds.width)
        let visibleH = max(300, scrollView.contentView.bounds.height)
        let pad: CGFloat = 14
        let innerW = width - pad * 2
        var y: CGFloat = 6

        // 1. Node text (fixed 2 lines = 48 pt)
        textLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        let textH: CGFloat = 48
        textContainer.frame = NSRect(x: pad, y: y, width: innerW, height: textH)
        textScroll.frame = textContainer.bounds.insetBy(dx: 2, dy: 2)
        let textSize = textScroll.contentSize
        textView.minSize = NSSize(width: 0, height: textSize.height)
        textView.setFrameSize(NSSize(width: textSize.width, height: max(textSize.height, textView.frame.height)))
        y += textH + 14

        // 2. Note (160..320 pt, grows with window height, never with text length)
        noteLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        let noteH = max(160, min(320, floor(visibleH * 0.34)))
        noteContainer.frame = NSRect(x: pad, y: y, width: innerW, height: noteH)
        noteScroll.frame = noteContainer.bounds.insetBy(dx: 2, dy: 2)
        let noteSize = noteScroll.contentSize
        noteTextView.minSize = NSSize(width: 0, height: noteSize.height)
        noteTextView.setFrameSize(NSSize(width: noteSize.width, height: max(noteSize.height, noteTextView.frame.height)))
        noteTextView.sizeToFit()
        y += noteH + 16

        // 3. Color & Tasks (fixed positions)
        colorLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
        y += 24
        var sx = pad
        for swatch in colorSwatches {
            swatch.frame = NSRect(x: sx, y: y, width: 22, height: 22)
            sx += 28
        }
        y += 34

        taskToggle.frame = NSRect(x: pad, y: y, width: innerW, height: 24)
        y += 30
        doneToggle.frame = NSRect(x: pad + 18, y: y, width: innerW - 18, height: 24)
        y += 30
        collapseToggle.frame = NSRect(x: pad, y: y, width: innerW, height: 24)
        y += 36

        // 4. Formula (always-reserved preview box + snippet chips)
        formulaLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        let previewH: CGFloat = 34
        formulaPreviewBox.frame = NSRect(x: pad, y: y, width: innerW, height: previewH)
        formulaPreviewLabel.frame = NSRect(x: 8, y: 7, width: innerW - 16, height: previewH - 14)
        y += previewH + 8

        let barHeight = layoutChipWrap(buttons: primarySnippetButtons + [greekToggleButton], in: formulaBarContainer, width: innerW)
        formulaBarContainer.frame = NSRect(x: pad, y: y, width: innerW, height: barHeight)
        y += barHeight + 6

        if showGreekPalette {
            let greekH = layoutChipWrap(buttons: greekSnippetButtons, in: greekRowContainer, width: innerW)
            greekRowContainer.frame = NSRect(x: pad, y: y, width: innerW, height: greekH)
            y += greekH + 8
        }
        y += 10

        // 5. Attachments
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

        // 6. Paperless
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

        // 7. Cross-links
        let linkBtnW = ceil(addLinkButton.intrinsicContentSize.width)
        linksLabel.frame = NSRect(x: pad, y: y + 4, width: max(40, innerW - linkBtnW - 6), height: 16)
        addLinkButton.frame = NSRect(x: width - pad - linkBtnW, y: y, width: linkBtnW, height: 26)
        y += 32
        for row in linkRowViews {
            let h: CGFloat = (row is InspectorCrossLinkRow) ? 34 : 18
            row.frame = NSRect(x: pad, y: y, width: innerW, height: h)
            y += h + 4
        }
        y += 14

        metaLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 32)
        y += 40

        docView.frame = NSRect(x: 0, y: 0, width: width, height: max(visibleH, y))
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
        for lbl in [textLabel, noteLabel, colorLabel, formulaLabel, attachmentsLabel, paperlessLabel, linksLabel, metaLabel] {
            lbl.textColor = palette.textOnGlassSecondary.nsColor
        }
        textContainer.layer?.backgroundColor = palette.surface.cgColor
        textContainer.layer?.borderColor = palette.borderSubtle.cgColor
        textView.textColor = palette.text.nsColor
        textView.insertionPointColor = palette.accentText.nsColor
        updateFormulaPreview(for: textView.string, always: true)
        noteContainer.layer?.backgroundColor = palette.surface.cgColor
        noteContainer.layer?.borderColor = palette.borderSubtle.cgColor
        noteTextView.textColor = palette.text.nsColor
        noteTextView.insertionPointColor = palette.accentText.nsColor
        for swatch in colorSwatches { swatch.needsDisplay = true }
    }

    private func setNodeText(_ text: String) {
        textView.breakUndoCoalescing()
        if textView.string != text {
            textView.string = text
            needsSectionLayout = true
        }
        textUndoManager.removeAllActions()
    }

    private func setNoteText(_ text: String) {
        noteTextView.breakUndoCoalescing()
        if noteTextView.string != text {
            noteTextView.string = text
            // The scroll bar needs the new length
            needsSectionLayout = true
        }
        noteUndoManager.removeAllActions()
    }

    private func commitNodeText(endFocus: Bool) {
        guard !isUpdatingUI, let id = currentNodeId else { return }
        delegate?.inspectorDidEndOpenNodeText()
        let trimmed = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            delegate?.inspectorDidRenameNode(id, text: trimmed)
        } else if !currentNodeOriginalText.isEmpty {
            isUpdatingUI = true
            setNodeText(currentNodeOriginalText)
            updateFormulaPreview(for: currentNodeOriginalText)
            isUpdatingUI = false
            delegate?.inspectorDidRejectEmptyRename()
        }
        if endFocus {
            window?.makeFirstResponder(nil)
        }
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        if view === textView { return textUndoManager }
        return noteUndoManager
    }

    func textDidEndEditing(_ notification: Notification) {
        if let tv = notification.object as? NSTextView, tv === textView {
            commitNodeText(endFocus: false)
        } else {
            delegate?.inspectorDidEndNote()
        }
    }

    func textDidChange(_ notification: Notification) {
        guard !isUpdatingUI, let nodeId = currentNodeId else { return }
        if let tv = notification.object as? NSTextView, tv === textView {
            updateFormulaPreview(for: tv.string)
            delegate?.inspectorDidChangeOpenNodeText(nodeId, text: tv.string)
        } else {
            delegate?.inspectorDidUpdateNote(nodeId, note: noteTextView.string)
        }
    }
}

private final class InspectorNodeTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 { // Esc commits (DESIGN.md §6.4)
            onEscape?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if event.modifierFlags.contains(.shift) {
                insertNewline(nil)
            } else {
                onCommit?()
            }
            return
        }
        super.keyDown(with: event)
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

    private var didPressInside = false

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        didPressInside = !removeButton.frame.contains(pt) && bounds.contains(pt)
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard pressed else { return }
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

/// Clickable cross-link row with direction arrow (`→`/`←`), inline label editing and remove button (S6-10).
private final class InspectorCrossLinkRow: NSView {
    private let titleLabel: NSTextField
    private let editBox = PaddedTextFieldBox(placeholder: "Beschriftung…", showSearchIcon: false, isOnGlass: false)
    private let editButton: CustomButton
    private let removeButton: CustomButton
    private let initialLabel: String
    private let onJump: () -> Void
    private let onSaveLabel: (String) -> Void
    private var isEditingLabel = false

    init(
        arrowPrefix: String,
        targetText: String,
        label: String,
        onJump: @escaping () -> Void,
        onSaveLabel: @escaping (String) -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.initialLabel = label
        self.onJump = onJump
        self.onSaveLabel = onSaveLabel
        let suffix = label.isEmpty ? "" : " (\(label))"
        self.titleLabel = NSTextField(labelWithString: "\(arrowPrefix)\(targetText)\(suffix)")
        self.editButton = CustomButton(icon: .edit, iconSize: 11, tooltip: "Beschriftung bearbeiten", style: .glassSubtle, cornerRadius: 8)
        self.removeButton = CustomButton(icon: .close, iconSize: 11, tooltip: "Verbindung entfernen", style: .glassSubtle, cornerRadius: 8, onClick: onRemove)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        titleLabel.font = NSFont.systemFont(ofSize: 12)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false
        toolTip = "Klicken zum Springen zu „\(targetText)“"

        editBox.stringValue = label
        editBox.isHidden = true
        editBox.onReturn = { [weak self] in self?.commitLabel(endFocus: true) }
        editBox.onEscape = { [weak self] in self?.commitLabel(endFocus: true) }
        editBox.onCommit = { [weak self] _ in self?.commitLabel(endFocus: false) }

        editButton.onClick = { [weak self] in self?.beginEditingLabel() }

        addSubview(titleLabel)
        addSubview(editBox)
        addSubview(editButton)
        addSubview(removeButton)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if isEditingLabel { return hit }
        if hit === editButton || hit === removeButton { return hit }
        return self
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
        editButton.frame = NSRect(x: w - 50, y: floor((h - 22) / 2), width: 22, height: 22)
        titleLabel.frame = NSRect(x: 8, y: floor((h - 15) / 2), width: max(20, w - 62), height: 15)
        editBox.frame = NSRect(x: 4, y: floor((h - 26) / 2), width: max(40, w - 34), height: 26)
    }

    private var didPressInside = false

    override func mouseDown(with event: NSEvent) {
        guard !isEditingLabel else { didPressInside = false; return }
        let pt = convert(event.locationInWindow, from: nil)
        didPressInside = !removeButton.frame.contains(pt) && !editButton.frame.contains(pt) && bounds.contains(pt)
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard !isEditingLabel, pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if !removeButton.frame.contains(pt) && !editButton.frame.contains(pt) && bounds.contains(pt) {
            onJump()
        }
    }

    private func beginEditingLabel() {
        guard !isEditingLabel else { return }
        isEditingLabel = true
        titleLabel.isHidden = true
        editButton.isHidden = true
        editBox.isHidden = false
        editBox.stringValue = initialLabel
        window?.makeFirstResponder(editBox.textField)
    }

    private func commitLabel(endFocus: Bool) {
        guard isEditingLabel else { return }
        isEditingLabel = false
        let updated = MindmapOperations.crossLinkLabel(typed: editBox.stringValue, before: initialLabel)
        editBox.isHidden = true
        titleLabel.isHidden = false
        editButton.isHidden = false
        if endFocus { window?.makeFirstResponder(nil) }
        if updated != initialLabel {
            onSaveLabel(updated)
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

/// For `EfficiencyProbe`.
extension InspectorView {
    var noteEditor: NSTextView { noteTextView }
}

#if DEBUG
/// For `PanelSelfCheck`.
extension InspectorView {
    var checkLinkRows: [NSView] { linkRowViews }
}
#endif
