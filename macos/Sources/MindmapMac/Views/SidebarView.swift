import AppKit
import MindmapCore

protocol SidebarViewDelegate: AnyObject {
    func sidebarDidSelectMap(id: String)
    func sidebarDidRequestNewMap()
    func sidebarDidRequestDeleteMap(id: String)
    func sidebarDidRequestRestoreTrash(id: String)
    func sidebarDidRequestPermanentDeleteTrash(item: TrashItem)
    func sidebarDidRequestSettings()
}

/// Floating glass sidebar (240 pt wide, 22 pt radius) with map list, search, trash view and server/demo badge.
final class SidebarView: NSView, NSTextFieldDelegate {
    weak var delegate: SidebarViewDelegate?

    private let glass = GlassSurfaceView(kind: .panel, shadow: .panel, cornerRadius: DesignMetrics.radiusPanel)
    private let titleLabel = NSTextField(labelWithString: "Mindmaps")
    private let newButton: GlassActionButton
    private let searchField = NSTextField()
    private let listScrollView = NSScrollView()
    private let listStack = NSStackView()
    private let footerDivider = NSView()
    private let trashToggleButton: GlassActionButton
    private let modeButton: GlassActionButton

    private var maps: [MapSummary] = []
    private var trashItems: [TrashItem] = []
    private var selectedMapId: String = ""
    private var showingTrash = false
    private var searchQuery = ""
    private var modeLabel = "Demo-Modus"

    override init(frame frameRect: NSRect) {
        newButton = GlassActionButton(icon: .plus, tooltip: "Neue Mindmap (⌘N)", target: nil, action: nil)
        trashToggleButton = GlassActionButton(icon: .trash, title: "Papierkorb", tooltip: "Papierkorb anzeigen", target: nil, action: nil)
        modeButton = GlassActionButton(icon: .settings, title: "Demo-Modus", tooltip: "Server-Einstellungen (⌘,)", target: nil, action: nil)
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.masksToBounds = false

        newButton.target = self
        newButton.action = #selector(handleNewMap)
        newButton.cornerRadius = 8

        trashToggleButton.target = self
        trashToggleButton.action = #selector(handleToggleTrash)
        trashToggleButton.cornerRadius = 9

        modeButton.target = self
        modeButton.action = #selector(handleOpenSettings)
        modeButton.cornerRadius = 9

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
        trash: [TrashItem],
        selectedMapId: String,
        modeLabel: String
    ) {
        self.maps = maps
        self.trashItems = trash
        self.selectedMapId = selectedMapId
        self.modeLabel = modeLabel

        let trashTitle = trash.isEmpty ? "Papierkorb" : "Papierkorb (\(trash.count))"
        trashToggleButton.setButtonTitle(showingTrash ? "Zurück zu Maps" : trashTitle)
        trashToggleButton.setActive(showingTrash)
        modeButton.setButtonTitle(modeLabel)
        rebuildList()
    }

    private func buildContent() {
        let host = glass.contentContainer

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        newButton.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "Suchen"
        searchField.isBordered = false
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = NSFont.systemFont(ofSize: 13)
        searchField.wantsLayer = true
        searchField.layer?.cornerRadius = 10
        searchField.layer?.cornerCurve = .continuous
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let docView = FlippedClipContainer()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(listStack)

        listScrollView.drawsBackground = false
        listScrollView.hasVerticalScroller = true
        listScrollView.autohidesScrollers = true
        listScrollView.borderType = .noBorder
        listScrollView.documentView = docView
        listScrollView.translatesAutoresizingMaskIntoConstraints = false

        footerDivider.wantsLayer = true
        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        trashToggleButton.translatesAutoresizingMaskIntoConstraints = false
        modeButton.translatesAutoresizingMaskIntoConstraints = false

        host.addSubview(titleLabel)
        host.addSubview(newButton)
        host.addSubview(searchField)
        host.addSubview(listScrollView)
        host.addSubview(footerDivider)
        host.addSubview(trashToggleButton)
        host.addSubview(modeButton)

        NSLayoutConstraint.activate([
            // Leave room for traffic lights on top-left
            titleLabel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: host.topAnchor, constant: 38),

            newButton.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
            newButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            newButton.widthAnchor.constraint(equalToConstant: 28),
            newButton.heightAnchor.constraint(equalToConstant: 28),

            searchField.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            searchField.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            searchField.heightAnchor.constraint(equalToConstant: 28),

            listScrollView.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 8),
            listScrollView.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -8),
            listScrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            listScrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -8),

            docView.leadingAnchor.constraint(equalTo: listScrollView.contentView.leadingAnchor),
            docView.topAnchor.constraint(equalTo: listScrollView.contentView.topAnchor),
            docView.widthAnchor.constraint(equalTo: listScrollView.contentView.widthAnchor),
            listStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            listStack.topAnchor.constraint(equalTo: docView.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),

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
        searchField.textColor = palette.textOnGlass.nsColor
        searchField.layer?.backgroundColor = palette.glassBtn.cgColor
        footerDivider.layer?.backgroundColor = palette.glassDivider.cgColor
    }

    private func rebuildList() {
        for sub in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if showingTrash {
            let filtered = trashItems.filter { q.isEmpty || $0.title.lowercased().contains(q) }
            if filtered.isEmpty {
                let empty = NSTextField(labelWithString: "Papierkorb ist leer")
                empty.font = NSFont.systemFont(ofSize: 12)
                empty.textColor = palette.textOnGlassSecondary.nsColor
                listStack.addArrangedSubview(empty)
                return
            }
            for item in filtered {
                let row = makeTrashRow(item: item, palette: palette)
                listStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
            return
        }

        let filtered = maps.filter { q.isEmpty || $0.title.lowercased().contains(q) }
        if filtered.isEmpty {
            let empty = NSTextField(labelWithString: q.isEmpty ? "Noch keine Mindmap" : "Keine Treffer")
            empty.font = NSFont.systemFont(ofSize: 12)
            empty.textColor = palette.textOnGlassSecondary.nsColor
            listStack.addArrangedSubview(empty)
            return
        }

        for (index, map) in filtered.enumerated() {
            let isSelected = map.id == selectedMapId
            let dotColorId = NodeColorId.allCases[index % NodeColorId.allCases.count]
            let row = SidebarMapRowView(
                summary: map,
                dotColor: MindmapTheme.branchTokens(for: dotColorId, appearance: effectiveAppearance).line,
                isSelected: isSelected,
                onSelect: { [weak self] in self?.delegate?.sidebarDidSelectMap(id: map.id) },
                onDelete: { [weak self] in self?.delegate?.sidebarDidRequestDeleteMap(id: map.id) }
            )
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
    }

    private func makeTrashRow(item: TrashItem, palette: MindmapPalette) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = DesignMetrics.radiusRow
        box.layer?.backgroundColor = palette.glassBtn.cgColor
        box.translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(labelWithString: item.title)
        name.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        name.textColor = palette.textOnGlass.nsColor
        name.lineBreakMode = .byTruncatingTail
        name.translatesAutoresizingMaskIntoConstraints = false

        let meta = NSTextField(labelWithString: "\(item.nodeCount) Knoten")
        meta.font = NSFont.systemFont(ofSize: 11)
        meta.textColor = palette.textOnGlassSecondary.nsColor
        meta.translatesAutoresizingMaskIntoConstraints = false

        let restoreBtn = GlassActionButton(icon: .restore, tooltip: "Wiederherstellen", target: self, action: #selector(handleRestore(_:)))
        restoreBtn.identifier = NSUserInterfaceItemIdentifier(item.id)
        restoreBtn.cornerRadius = 8
        restoreBtn.translatesAutoresizingMaskIntoConstraints = false

        let deleteBtn = GlassActionButton(icon: .trash, tooltip: "Endgültig löschen", target: self, action: #selector(handlePermanentDelete(_:)))
        deleteBtn.identifier = NSUserInterfaceItemIdentifier(item.id)
        deleteBtn.cornerRadius = 8
        deleteBtn.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(name)
        box.addSubview(meta)
        box.addSubview(restoreBtn)
        box.addSubview(deleteBtn)

        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: 46),
            name.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            name.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            name.trailingAnchor.constraint(lessThanOrEqualTo: restoreBtn.leadingAnchor, constant: -4),

            meta.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            meta.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),

            deleteBtn.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            deleteBtn.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            deleteBtn.widthAnchor.constraint(equalToConstant: 26),
            deleteBtn.heightAnchor.constraint(equalToConstant: 26),

            restoreBtn.trailingAnchor.constraint(equalTo: deleteBtn.leadingAnchor, constant: -2),
            restoreBtn.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            restoreBtn.widthAnchor.constraint(equalToConstant: 26),
            restoreBtn.heightAnchor.constraint(equalToConstant: 26)
        ])
        return box
    }

    // MARK: - Actions

    @objc private func handleNewMap() {
        delegate?.sidebarDidRequestNewMap()
    }

    @objc private func handleToggleTrash() {
        showingTrash.toggle()
        titleLabel.stringValue = showingTrash ? "Papierkorb" : "Mindmaps"
        update(maps: maps, trash: trashItems, selectedMapId: selectedMapId, modeLabel: modeLabel)
    }

    @objc private func handleOpenSettings() {
        delegate?.sidebarDidRequestSettings()
    }

    @objc private func handleRestore(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        delegate?.sidebarDidRequestRestoreTrash(id: id)
    }

    @objc private func handlePermanentDelete(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let item = trashItems.first(where: { $0.id == id }) else {
            return
        }
        delegate?.sidebarDidRequestPermanentDeleteTrash(item: item)
    }

    func controlTextDidChange(_ obj: Notification) {
        searchQuery = searchField.stringValue
        rebuildList()
    }
}

private final class FlippedClipContainer: NSView {
    override var isFlipped: Bool { true }
}

private final class SidebarMapRowView: NSView {
    private let onSelect: () -> Void
    private let onDelete: () -> Void
    private let isSelected: Bool
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(summary: MapSummary, dotColor: RGBAColor, isSelected: Bool, onSelect: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onDelete = onDelete
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = DesignMetrics.radiusRow
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = dotColor.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: summary.title)
        title.font = NSFont.systemFont(ofSize: 13, weight: isSelected ? .semibold : .regular)
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false

        let count = NSTextField(labelWithString: "\(summary.nodeCount)")
        count.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        count.translatesAutoresizingMaskIntoConstraints = false

        addSubview(dot)
        addSubview(title)
        addSubview(count)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),

            title.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -6),

            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            count.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        title.textColor = palette.textOnGlass.nsColor
        count.textColor = palette.textOnGlassSecondary.nsColor
        applyBackground()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyBackground()
    }

    override func mouseUp(with event: NSEvent) {
        onSelect()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let del = NSMenuItem(title: "In den Papierkorb", action: #selector(handleDelete), keyEquivalent: "")
        del.target = self
        menu.addItem(del)
        return menu
    }

    @objc private func handleDelete() {
        onDelete()
    }

    private func applyBackground() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        if isSelected {
            layer?.backgroundColor = palette.glassBtnActive.cgColor
        } else if isHovered {
            layer?.backgroundColor = palette.glassBtnHover.cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
