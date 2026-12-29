import AppKit
import MindmapCore

protocol SidebarViewDelegate: AnyObject {
    func sidebarDidSelectMap(id: String)
    func sidebarDidRequestNewMap()
    func sidebarDidRequestDeleteMap(id: String)
    func sidebarDidRequestRestoreTrash(id: String)
    func sidebarDidRequestPermanentDeleteTrash(item: TrashItem)
    func sidebarDidRequestSettings()
    func sidebarDidRequestRetry()
}

/// Floating glass sidebar (240 pt wide, 22 pt radius) with custom window buttons,
/// padded search bar, classic flipped OverlayScrollView list, trash counter and settings footer.
final class SidebarView: NSView {
    weak var delegate: SidebarViewDelegate?

    private let glass = GlassSurfaceView(kind: .panel, shadow: .panel, cornerRadius: DesignMetrics.radiusPanel)
    private let dragStrip = WindowDragView()

    private let titleLabel = NSTextField(labelWithString: "Mindmaps")
    private let newButton: CustomButton
    private let searchBox = PaddedTextFieldBox(placeholder: "Suchen", showSearchIcon: true, isOnGlass: true)

    private let listScrollView = OverlayScrollView()
    private let listDocumentView = FlippedDocumentView()
    private var rowViews: [NSView] = []

    private let footerDivider = NSView()
    private let trashToggleButton: CustomButton
    private let modeButton: CustomButton

    private var maps: [MapSummary] = []
    private var trashItems: [TrashItem] = []
    private var unavailableIds: Set<String> = []
    private var mapsState: ListState = .loaded
    private var trashState: ListState = .loaded
    private var selectedMapId: String = ""
    private var showingTrash = false
    private var searchQuery = ""
    private var modeLabel = "Demo-Modus"

    /// An error must never look like an empty list.
    enum ListState: Equatable {
        case loading
        case failed
        case loaded
    }

    override init(frame frameRect: NSRect) {
        newButton = CustomButton(icon: .plus, iconSize: 14, tooltip: "Neue Mindmap (⌘N)", style: .glassSubtle, cornerRadius: 8)
        trashToggleButton = CustomButton(icon: .trash, iconSize: 14, title: "Papierkorb", tooltip: "Papierkorb anzeigen", style: .rowItem, cornerRadius: 10)
        modeButton = CustomButton(icon: .settings, iconSize: 14, title: "Demo-Modus", tooltip: "Server-Einstellungen (⌘,)", style: .rowItem, cornerRadius: 10)
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.masksToBounds = false

        newButton.fixedSize = NSSize(width: 28, height: 28)
        newButton.onClick = { [weak self] in self?.delegate?.sidebarDidRequestNewMap() }

        trashToggleButton.horizontalPadding = 10
        trashToggleButton.onClick = { [weak self] in self?.handleToggleTrash() }

        modeButton.horizontalPadding = 10
        modeButton.onClick = { [weak self] in self?.delegate?.sidebarDidRequestSettings() }

        searchBox.onChange = { [weak self] query in
            self?.searchQuery = query
            self?.rebuildList()
        }
        searchBox.onReturn = { [weak self] in
            self?.openFirstSearchHit()
        }
        searchBox.onEscape = { [weak self] in
            guard let self = self else { return }
            if !self.searchQuery.isEmpty {
                self.searchQuery = ""
                self.searchBox.stringValue = ""
                self.rebuildList()
            } else {
                self.window?.makeFirstResponder(nil)
            }
        }

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        buildContent()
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
        rebuildList()
    }

    func update(
        maps: [MapSummary],
        mapsState: ListState,
        unavailableIds: Set<String>,
        trash: [TrashItem],
        trashState: ListState,
        selectedMapId: String,
        modeLabel: String
    ) {
        self.maps = maps
        self.mapsState = mapsState
        self.unavailableIds = unavailableIds
        self.trashItems = trash
        self.trashState = trashState
        self.selectedMapId = selectedMapId
        self.modeLabel = modeLabel

        let trashTitle = trash.isEmpty ? "Papierkorb" : "Papierkorb · \(trash.count)"
        trashToggleButton.setTitle(showingTrash ? "Zurück zu Maps" : trashTitle)
        trashToggleButton.isActive = showingTrash
        modeButton.setTitle(modeLabel)
        rebuildList()
    }

    private func buildContent() {
        let host = glass.contentContainer

        dragStrip.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.isSelectable = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        newButton.translatesAutoresizingMaskIntoConstraints = false
        searchBox.translatesAutoresizingMaskIntoConstraints = false

        listDocumentView.autoresizingMask = [.width]
        listScrollView.hasVerticalScroller = true
        listScrollView.hasHorizontalScroller = false
        listScrollView.documentView = listDocumentView
        listScrollView.onResize = { [weak self] in self?.layoutListDocument() }
        listScrollView.translatesAutoresizingMaskIntoConstraints = false

        footerDivider.wantsLayer = true
        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        trashToggleButton.translatesAutoresizingMaskIntoConstraints = false
        modeButton.translatesAutoresizingMaskIntoConstraints = false

        for view in [dragStrip, titleLabel, newButton, searchBox, listScrollView, footerDivider, trashToggleButton, modeButton] {
            host.addSubview(view)
        }

        NSLayoutConstraint.activate([
            dragStrip.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            dragStrip.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            dragStrip.topAnchor.constraint(equalTo: host.topAnchor),
            dragStrip.heightAnchor.constraint(equalToConstant: 42),

            // Fixed top clearance for the window-level traffic lights and sidebar toggle button
            titleLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: host.topAnchor, constant: 46),

            newButton.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
            newButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            newButton.widthAnchor.constraint(equalToConstant: 28),
            newButton.heightAnchor.constraint(equalToConstant: 28),

            searchBox.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 12),
            searchBox.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            searchBox.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            searchBox.heightAnchor.constraint(equalToConstant: 32),

            listScrollView.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 8),
            listScrollView.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -8),
            listScrollView.topAnchor.constraint(equalTo: searchBox.bottomAnchor, constant: 10),
            listScrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -8),

            footerDivider.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 12),
            footerDivider.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            footerDivider.heightAnchor.constraint(equalToConstant: 1),
            footerDivider.bottomAnchor.constraint(equalTo: trashToggleButton.topAnchor, constant: -8),

            trashToggleButton.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 10),
            trashToggleButton.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
            trashToggleButton.heightAnchor.constraint(equalToConstant: 30),
            trashToggleButton.bottomAnchor.constraint(equalTo: modeButton.topAnchor, constant: -4),

            modeButton.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 10),
            modeButton.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
            modeButton.heightAnchor.constraint(equalToConstant: 30),
            modeButton.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -10)
        ])
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        titleLabel.textColor = palette.textOnGlass.nsColor
        footerDivider.layer?.backgroundColor = palette.glassDivider.cgColor
        searchBox.applyColors()
    }

    private func rebuildList() {
        for sub in rowViews { sub.removeFromSuperview() }
        rowViews.removeAll(keepingCapacity: true)

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if showingTrash {
            let filtered = trashItems.filter { q.isEmpty || $0.title.lowercased().contains(q) }
            if filtered.isEmpty {
                addEmptyRow(
                    trashItems.isEmpty ? trashState : .loaded,
                    empty: q.isEmpty ? "Papierkorb ist leer" : "Keine Treffer",
                    failed: "Papierkorb konnte nicht geladen werden",
                    palette: palette
                )
            } else {
                for item in filtered {
                    let row = SidebarTrashRowView(
                        item: item,
                        onRestore: { [weak self] in self?.delegate?.sidebarDidRequestRestoreTrash(id: item.id) },
                        onDelete: { [weak self] in self?.delegate?.sidebarDidRequestPermanentDeleteTrash(item: item) }
                    )
                    listDocumentView.addSubview(row)
                    rowViews.append(row)
                }
            }
            layoutListDocument()
            return
        }

        let filtered = maps.filter { q.isEmpty || $0.title.lowercased().contains(q) }
        if filtered.isEmpty {
            addEmptyRow(
                maps.isEmpty ? mapsState : .loaded,
                empty: q.isEmpty ? "Noch keine Mindmap" : "Keine Treffer",
                failed: "Mindmaps konnten nicht geladen werden",
                palette: palette
            )
        } else {
            for (index, map) in filtered.enumerated() {
                let isSelected = map.id == selectedMapId
                let dotColorId = NodeColorId.allCases[index % NodeColorId.allCases.count]
                let row = SidebarMapRowView(
                    summary: map,
                    dotColor: MindmapTheme.branchTokens(for: dotColorId, appearance: effectiveAppearance).line,
                    isSelected: isSelected,
                    isAvailable: !unavailableIds.contains(map.id),
                    onSelect: { [weak self] in self?.delegate?.sidebarDidSelectMap(id: map.id) },
                    onDelete: { [weak self] in self?.delegate?.sidebarDidRequestDeleteMap(id: map.id) }
                )
                listDocumentView.addSubview(row)
                rowViews.append(row)
            }
        }
        layoutListDocument()
    }

    private func addEmptyRow(_ state: ListState, empty: String, failed: String, palette: MindmapPalette) {
        let row: NSView
        switch state {
        case .loaded: row = makeEmptyLabel(empty, palette: palette)
        case .loading: row = makeEmptyLabel("Lädt…", palette: palette)
        case .failed:
            row = SidebarProblemView(text: failed, color: palette.textOnGlassSecondary.nsColor) { [weak self] in
                self?.delegate?.sidebarDidRequestRetry()
            }
        }
        listDocumentView.addSubview(row)
        rowViews.append(row)
    }

    private func makeEmptyLabel(_ text: String, palette: MindmapPalette) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 12)
        label.textColor = palette.textOnGlassSecondary.nsColor
        label.isSelectable = false
        return label
    }

    /// Classic frame-based layout inside `FlippedDocumentView` (100% reliable on Catalina).
    private func layoutListDocument() {
        let width = max(120, listScrollView.contentView.bounds.width)
        var y: CGFloat = 2
        let spacing: CGFloat = 3

        for row in rowViews {
            let rowH: CGFloat
            if row is SidebarTrashRowView {
                rowH = 48
            } else if row is SidebarMapRowView {
                rowH = 34
            } else if row is SidebarProblemView {
                rowH = SidebarProblemView.height
            } else {
                rowH = 26
            }
            let insetX: CGFloat = (row is NSTextField) ? 10 : 0
            row.frame = NSRect(x: insetX, y: y, width: width - insetX * 2, height: rowH)
            y += rowH + spacing
        }

        let minHeight = listScrollView.contentView.bounds.height
        listDocumentView.frame = NSRect(x: 0, y: 0, width: width, height: max(minHeight, y + 4))
    }

    func showTrash() {
        if !showingTrash { handleToggleTrash() }
    }

    private func openFirstSearchHit() {
        guard !showingTrash else { return }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let hits = MapList.mapsByTitle(maps, query: q)
        if let first = hits.first {
            delegate?.sidebarDidSelectMap(id: first.id)
        }
    }

    private func handleToggleTrash() {
        showingTrash.toggle()
        titleLabel.stringValue = showingTrash ? "Papierkorb" : "Mindmaps"
        update(
            maps: maps,
            mapsState: mapsState,
            unavailableIds: unavailableIds,
            trash: trashItems,
            trashState: trashState,
            selectedMapId: selectedMapId,
            modeLabel: modeLabel
        )
    }
}

// MARK: - Sidebar Problem Row

private final class SidebarProblemView: NSView {
    static let height: CGFloat = 78

    private let label: NSTextField
    private let button: CustomButton

    init(text: String, color: NSColor, onRetry: @escaping () -> Void) {
        label = NSTextField(wrappingLabelWithString: text)
        button = CustomButton(title: "Erneut versuchen", style: .glassSubtle, cornerRadius: 13, onClick: onRetry)
        super.init(frame: .zero)
        label.font = NSFont.systemFont(ofSize: 12)
        label.textColor = color
        label.isSelectable = false
        addSubview(label)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 10, y: 4, width: max(20, bounds.width - 20), height: 34)
        button.frame = NSRect(x: 4, y: 44, width: min(bounds.width, button.intrinsicContentSize.width), height: 26)
    }
}

// MARK: - Sidebar Map Row (fixed 28 pt dot column, hover delete icon, clean selection pill)

private final class SidebarMapRowView: NSView {
    private let onSelect: () -> Void
    private let onDelete: () -> Void
    private let isSelected: Bool
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    private let dotView = NSView()
    private let titleLabel: NSTextField
    private let countLabel: NSTextField
    private let deleteButton: CustomButton

    init(
        summary: MapSummary,
        dotColor: RGBAColor,
        isSelected: Bool,
        isAvailable: Bool,
        onSelect: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onDelete = onDelete
        self.titleLabel = NSTextField(labelWithString: summary.title)
        self.countLabel = NSTextField(labelWithString: "\(summary.nodeCount)")
        self.deleteButton = CustomButton(icon: .trash, iconSize: 12, tooltip: "In den Papierkorb", style: .glassSubtle, cornerRadius: 7)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = DesignMetrics.radiusRow
        layer?.cornerCurve = .continuous

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        dotView.layer?.backgroundColor = dotColor.cgColor

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: isSelected ? .semibold : .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false

        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.alignment = .right
        countLabel.isSelectable = false

        deleteButton.isHidden = true
        deleteButton.onClick = onDelete

        addSubview(dotView)
        addSubview(titleLabel)
        addSubview(countLabel)
        addSubview(deleteButton)

        if !isAvailable {
            toolTip = "Offline nicht verfügbar"
            for view in [dotView, titleLabel, countLabel] { view.alphaValue = 0.45 }
        }
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Dot and labels must not swallow the click that selects the row.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === deleteButton ? hit : self
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width

        // Fixed 28 pt dot column so every map title starts at the exact same x coordinate!
        dotView.frame = NSRect(x: 10, y: floor((h - 8) / 2), width: 8, height: 8)

        let trailingWidth: CGFloat = isHovered ? 28 : 30
        deleteButton.frame = NSRect(x: w - 28, y: floor((h - 22) / 2), width: 22, height: 22)
        countLabel.frame = NSRect(x: w - 34, y: floor((h - 14) / 2), width: 24, height: 14)

        let titleX: CGFloat = 28
        let titleH: CGFloat = 17
        titleLabel.frame = NSRect(
            x: titleX,
            y: floor((h - titleH) / 2),
            width: max(20, w - titleX - trailingWidth - 8),
            height: titleH
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        deleteButton.isHidden = false
        countLabel.isHidden = true
        applyColors()
        needsLayout = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        deleteButton.isHidden = true
        countLabel.isHidden = false
        applyColors()
        needsLayout = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !deleteButton.isHidden && deleteButton.frame.contains(pt) {
            return
        }
        if bounds.contains(pt) {
            onSelect()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let del = NSMenuItem(title: "In den Papierkorb", action: #selector(handleMenuDelete), keyEquivalent: "")
        del.target = self
        menu.addItem(del)
        return menu
    }

    @objc private func handleMenuDelete() {
        onDelete()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        titleLabel.textColor = palette.textOnGlass.nsColor
        countLabel.textColor = palette.textOnGlassSecondary.nsColor
        if isSelected {
            layer?.backgroundColor = palette.glassBtnActive.cgColor
        } else if isHovered {
            layer?.backgroundColor = palette.glassBtnHover.cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

// MARK: - Sidebar Trash Row

private final class SidebarTrashRowView: NSView {
    private let nameLabel: NSTextField
    private let metaLabel: NSTextField
    private let restoreButton: CustomButton
    private let deleteButton: CustomButton

    init(item: TrashItem, onRestore: @escaping () -> Void, onDelete: @escaping () -> Void) {
        nameLabel = NSTextField(labelWithString: item.title)
        metaLabel = NSTextField(labelWithString: "\(item.nodeCount) Knoten")
        restoreButton = CustomButton(icon: .restore, iconSize: 13, tooltip: "Wiederherstellen", style: .glassSubtle, cornerRadius: 8, onClick: onRestore)
        deleteButton = CustomButton(icon: .trash, iconSize: 13, tooltip: "Endgültig löschen", style: .glassSubtle, cornerRadius: 8, onClick: onDelete)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = DesignMetrics.radiusRow
        layer?.cornerCurve = .continuous

        nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isSelectable = false

        metaLabel.font = NSFont.systemFont(ofSize: 11)
        metaLabel.isSelectable = false

        addSubview(nameLabel)
        addSubview(metaLabel)
        addSubview(restoreButton)
        addSubview(deleteButton)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        deleteButton.frame = NSRect(x: w - 30, y: floor((h - 24) / 2), width: 24, height: 24)
        restoreButton.frame = NSRect(x: w - 58, y: floor((h - 24) / 2), width: 24, height: 24)
        let textW = max(20, w - 72)
        nameLabel.frame = NSRect(x: 10, y: 7, width: textW, height: 16)
        metaLabel.frame = NSRect(x: 10, y: 25, width: textW, height: 14)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = palette.glassBtn.cgColor
        nameLabel.textColor = palette.textOnGlass.nsColor
        metaLabel.textColor = palette.textOnGlassSecondary.nsColor
    }
}
