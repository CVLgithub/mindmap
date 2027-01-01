import AppKit
import MindmapCore

protocol SidebarViewDelegate: AnyObject {
    func sidebarDidSelectMap(id: String)
    func sidebarDidRequestNewMap()
    func sidebarDidTogglePin(id: String, pinned: Bool)
    func sidebarDidRequestRenameMap(summary: MapSummary)
    func sidebarDidRequestDuplicateMap(id: String)
    func sidebarDidRequestExportMap(summary: MapSummary)
    func sidebarDidRequestDeleteMap(id: String)
    /// The trash is on screen now. It may have changed since it was loaded.
    func sidebarDidOpenTrash()
    func sidebarDidSelectTrashItem(_ item: TrashItem)
    func sidebarDidRequestRestoreTrash(id: String)
    func sidebarDidRequestPermanentDeleteTrash(item: TrashItem)
    func sidebarDidRequestEmptyTrash()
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
    private var openedMapIds: [String] = []
    private var trashItems: [TrashItem] = []
    private var unavailableIds: Set<String> = []
    private var mapsState: ListState = .loaded
    private var trashState: ListState = .loaded
    private var selectedMapId: String = ""
    private var lastScrolledMapId: String = ""
    private var showingTrash = false
    private var searchQuery = ""
    private var modeLabel = "Demo-Modus"
    private var shown: Shown?

    /// Everything the rows show. While it stays the same, they need not be built again.
    private struct Shown: Equatable {
        struct Row: Equatable {
            let id: String
            let title: String
            let nodeCount: Int
            let pinned: Bool
            let color: NodeColorId
        }

        let rows: [Row]
        let openedMapIds: [String]
        let mapsState: ListState
        let unavailableIds: Set<String>
        let trash: [TrashItem]
        let trashState: ListState
        let isTrash: Bool
        let selectedMapId: String
        let modeLabel: String
    }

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
        rebuildList(reusesRows: false)
    }

    func update(
        maps: [MapSummary],
        openedMapIds: [String],
        mapsState: ListState,
        unavailableIds: Set<String>,
        trash: [TrashItem],
        trashState: ListState,
        selectedMapId: String,
        modeLabel: String
    ) {
        let selectionChanged = selectedMapId != self.selectedMapId
        let datesMayDiffer = maps != self.maps
        self.maps = maps
        self.openedMapIds = openedMapIds
        self.mapsState = mapsState
        self.unavailableIds = unavailableIds
        self.trashItems = trash
        self.trashState = trashState
        self.selectedMapId = selectedMapId
        self.modeLabel = modeLabel

        let next = Shown(
            rows: maps.map {
                Shown.Row(id: $0.id, title: $0.title, nodeCount: $0.nodeCount, pinned: $0.pinned, color: $0.dotColor)
            },
            openedMapIds: openedMapIds,
            mapsState: mapsState,
            unavailableIds: unavailableIds,
            trash: trash,
            trashState: trashState,
            isTrash: showingTrash,
            selectedMapId: selectedMapId,
            modeLabel: modeLabel
        )
        guard next != shown else {
            if datesMayDiffer { updateDates() }
            return
        }
        shown = next

        let trashTitle = trash.isEmpty ? "Papierkorb" : "Papierkorb · \(trash.count)"
        trashToggleButton.setTitle(showingTrash ? "Zurück zu Mindmaps" : trashTitle)
        trashToggleButton.isActive = showingTrash
        modeButton.setTitle(modeLabel)
        rebuildList(scrollToSelection: selectionChanged && !showingTrash)
    }

    /// Saving changes the date of a map and nothing else that can be seen here.
    private func updateDates() {
        let byId = Dictionary(maps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for case let row as SidebarMapRowView in rowViews {
            if let map = byId[row.mapId] { row.summary = map }
        }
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

    /// Maps that look the same as before keep their row, also at another place.
    private func rebuildList(scrollToSelection: Bool = false, reusesRows: Bool = true) {
        let savedOrigin = listScrollView.contentView.bounds.origin
        let oldRows = rowViews
        var oldMapRows: [String: [SidebarMapRowView]] = [:]
        if reusesRows {
            for case let row as SidebarMapRowView in oldRows.reversed() { oldMapRows[row.mapId, default: []].append(row) }
        }
        rowViews.removeAll(keepingCapacity: true)
        func appendHeader(_ title: String, isFirst: Bool) {
            let known = oldRows.lazy.compactMap { $0 as? SidebarSectionHeaderView }.first { $0.title == title && $0.isFirst == isFirst }
            rowViews.append(known ?? SidebarSectionHeaderView(title: title, isFirst: isFirst))
        }
        /// Also puts the rows into the right order for the keyboard and VoiceOver.
        func showRows() {
            if !rowViews.elementsEqual(oldRows, by: ===) { listDocumentView.subviews = rowViews }
            layoutListDocument()
        }

        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if showingTrash {
            let lower = q.lowercased()
            let filtered = trashItems.filter { lower.isEmpty || $0.title.lowercased().contains(lower) }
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
                        onPreview: { [weak self] in self?.delegate?.sidebarDidSelectTrashItem(item) },
                        onRestore: { [weak self] in self?.delegate?.sidebarDidRequestRestoreTrash(id: item.id) },
                        onDelete: { [weak self] in self?.delegate?.sidebarDidRequestPermanentDeleteTrash(item: item) }
                    )
                    rowViews.append(row)
                }
                if q.isEmpty && !trashItems.isEmpty {
                    let emptyBtn = SidebarEmptyTrashRowView { [weak self] in
                        self?.delegate?.sidebarDidRequestEmptyTrash()
                    }
                    rowViews.append(emptyBtn)
                }
            }
            showRows()
            restoreScrollOrigin(savedOrigin)
            return
        }

        if maps.isEmpty {
            addEmptyRow(
                mapsState,
                empty: "Noch keine Mindmap",
                failed: "Mindmaps konnten nicht geladen werden",
                palette: palette
            )
            showRows()
            return
        }

        var selectedRowToScroll: SidebarMapRowView?

        func appendMapRow(_ map: MapSummary) {
            let isSelected = map.id == selectedMapId
            let isAvailable = !unavailableIds.contains(map.id)
            let row: SidebarMapRowView
            if let known = oldMapRows[map.id]?.popLast(), known.looksTheSame(for: map, isAvailable: isAvailable) {
                row = known
                row.summary = map
            } else {
                row = SidebarMapRowView(
                    summary: map,
                    dotColor: MindmapTheme.branchTokens(for: map.dotColor, appearance: effectiveAppearance).line,
                    isAvailable: isAvailable,
                    onSelect: { [weak self] in self?.delegate?.sidebarDidSelectMap(id: $0.id) },
                    onTogglePin: { [weak self] in self?.delegate?.sidebarDidTogglePin(id: $0.id, pinned: !$0.pinned) },
                    onRename: { [weak self] in self?.delegate?.sidebarDidRequestRenameMap(summary: $0) },
                    onDuplicate: { [weak self] in self?.delegate?.sidebarDidRequestDuplicateMap(id: $0.id) },
                    onExport: { [weak self] in self?.delegate?.sidebarDidRequestExportMap(summary: $0) },
                    onDelete: { [weak self] in self?.delegate?.sidebarDidRequestDeleteMap(id: $0.id) }
                )
            }
            row.isSelected = isSelected
            rowViews.append(row)
            if isSelected && selectedRowToScroll == nil {
                selectedRowToScroll = row
            }
        }

        if !q.isEmpty {
            let hits = MapList.mapsByTitle(maps, query: q)
            if hits.isEmpty {
                addEmptyRow(.loaded, empty: "Keine Treffer", failed: "", palette: palette)
            } else {
                for map in hits { appendMapRow(map) }
            }
        } else {
            let sections = MapList.sections(maps: maps, openedIds: openedMapIds)
            let hasUpperSections = !sections.pinned.isEmpty || !sections.recent.isEmpty
            if !sections.pinned.isEmpty {
                appendHeader("ANGEPINNT", isFirst: true)
                for map in sections.pinned { appendMapRow(map) }
            }
            if !sections.recent.isEmpty {
                appendHeader("ZULETZT", isFirst: sections.pinned.isEmpty)
                for map in sections.recent { appendMapRow(map) }
            }
            if hasUpperSections {
                appendHeader("ALLE", isFirst: false)
            }
            for map in sections.all { appendMapRow(map) }
        }

        showRows()
        if scrollToSelection, !selectedMapId.isEmpty, selectedMapId != lastScrolledMapId, let row = selectedRowToScroll {
            lastScrolledMapId = selectedMapId
            listDocumentView.scrollToVisible(row.frame.insetBy(dx: 0, dy: -6))
        } else {
            restoreScrollOrigin(savedOrigin)
        }
    }

    private func restoreScrollOrigin(_ origin: NSPoint) {
        let maxY = max(0, listDocumentView.frame.height - listScrollView.contentView.bounds.height)
        let clampedY = max(0, min(origin.y, maxY))
        listScrollView.contentView.scroll(to: NSPoint(x: 0, y: clampedY))
        listScrollView.reflectScrolledClipView(listScrollView.contentView)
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
            if let section = row as? SidebarSectionHeaderView {
                rowH = section.preferredHeight
            } else if row is SidebarTrashRowView {
                rowH = 52
            } else if row is SidebarEmptyTrashRowView {
                rowH = 38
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
        if showingTrash { delegate?.sidebarDidOpenTrash() } else { handleToggleTrash() }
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
            openedMapIds: openedMapIds,
            mapsState: mapsState,
            unavailableIds: unavailableIds,
            trash: trashItems,
            trashState: trashState,
            selectedMapId: selectedMapId,
            modeLabel: modeLabel
        )
        if showingTrash { delegate?.sidebarDidOpenTrash() }
    }
}

// MARK: - Sidebar Section Header & Empty Trash Footer

private final class SidebarSectionHeaderView: NSView {
    let title: String
    let isFirst: Bool
    let preferredHeight: CGFloat
    private let label: NSTextField
    private let topInset: CGFloat

    init(title: String, isFirst: Bool) {
        self.title = title
        self.isFirst = isFirst
        self.topInset = isFirst ? 2 : 10
        self.preferredHeight = topInset + 16
        self.label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        label.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        label.isSelectable = false
        addSubview(label)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 10, y: topInset, width: max(20, bounds.width - 20), height: 14)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        label.textColor = palette.textOnGlassSecondary.nsColor
    }
}

private final class SidebarEmptyTrashRowView: NSView {
    private let button: CustomButton

    init(onEmpty: @escaping () -> Void) {
        button = CustomButton(title: "Papierkorb leeren…", style: .pillDanger, cornerRadius: 9, onClick: onEmpty)
        super.init(frame: .zero)
        button.horizontalPadding = 10
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        button.frame = NSRect(x: 4, y: 8, width: max(60, bounds.width - 8), height: 28)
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

private final class SidebarMapRowView: NSView, NSViewToolTipOwner {
    /// Only another one that `looksTheSame`.
    var summary: MapSummary
    private let isAvailable: Bool
    var mapId: String { summary.id }
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            titleLabel.font = Self.titleFont(isSelected: isSelected)
            setAccessibilitySelected(isSelected)
            applyColors()
        }
    }
    private let onSelect: (MapSummary) -> Void
    private let onTogglePin: (MapSummary) -> Void
    private let onRename: (MapSummary) -> Void
    private let onDuplicate: (MapSummary) -> Void
    private let onExport: (MapSummary) -> Void
    private let onDelete: (MapSummary) -> Void
    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private var toolTipSize: NSSize?

    private let dotView = NSView()
    private let titleLabel: NSTextField
    private let countLabel: NSTextField
    /// Only made for rows that were below the pointer.
    private var deleteButton: CustomButton?

    init(
        summary: MapSummary,
        dotColor: RGBAColor,
        isAvailable: Bool,
        onSelect: @escaping (MapSummary) -> Void,
        onTogglePin: @escaping (MapSummary) -> Void,
        onRename: @escaping (MapSummary) -> Void,
        onDuplicate: @escaping (MapSummary) -> Void,
        onExport: @escaping (MapSummary) -> Void,
        onDelete: @escaping (MapSummary) -> Void
    ) {
        self.summary = summary
        self.isAvailable = isAvailable
        self.onSelect = onSelect
        self.onTogglePin = onTogglePin
        self.onRename = onRename
        self.onDuplicate = onDuplicate
        self.onExport = onExport
        self.onDelete = onDelete
        self.titleLabel = NSTextField(labelWithString: summary.title)
        self.countLabel = NSTextField(labelWithString: "\(summary.nodeCount)")
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = DesignMetrics.radiusRow
        layer?.cornerCurve = .continuous

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        dotView.layer?.backgroundColor = dotColor.cgColor

        titleLabel.font = Self.titleFont(isSelected: false)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false

        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.alignment = .right
        countLabel.isSelectable = false

        addSubview(dotView)
        addSubview(titleLabel)
        addSubview(countLabel)

        if !isAvailable {
            for view in [dotView, titleLabel, countLabel] { view.alphaValue = 0.45 }
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        let statusSuffix = isAvailable ? "" : ", offline nicht verfügbar"
        let pinSuffix = summary.pinned ? ", angepinnt" : ""
        setAccessibilityLabel("\(summary.title), \(summary.nodeCount) Knoten\(pinSuffix)\(statusSuffix)")
        setAccessibilitySelected(false)
        applyColors()
    }

    private static func titleFont(isSelected: Bool) -> NSFont {
        NSFont.systemFont(ofSize: 13, weight: isSelected ? .semibold : .regular)
    }

    /// True if a row for this map would differ in nothing but the selection and the date.
    func looksTheSame(for map: MapSummary, isAvailable: Bool) -> Bool {
        map.id == summary.id && map.title == summary.title && map.nodeCount == summary.nodeCount
            && map.pinned == summary.pinned && map.dotColor == summary.dotColor && isAvailable == self.isAvailable
    }

    /// Written only when the pointer rests on the row, because the date takes time.
    private var hint: String {
        guard isAvailable else { return "\(summary.title)\nOffline nicht verfügbar" }
        let modified = MindmapIdentifiers.formatGermanMoment(summary.updatedAt)
        return modified.isEmpty ? summary.title : "\(summary.title)\nGeändert: \(modified)"
    }

    func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String { hint }

    override func accessibilityHelp() -> String? { hint }

    override func accessibilityPerformPress() -> Bool {
        onSelect(summary)
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [
            NSAccessibilityCustomAction(name: "In den Papierkorb") { [weak self] in
                guard let self = self else { return false }
                self.onDelete(self.summary)
                return true
            }
        ]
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

        if bounds.size != toolTipSize {
            toolTipSize = bounds.size
            removeAllToolTips()
            addToolTip(bounds, owner: self, userData: nil)
        }

        let trailingWidth: CGFloat = isHovered ? 28 : 30
        deleteButton?.frame = NSRect(x: w - 28, y: floor((h - 22) / 2), width: 22, height: 22)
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
        // A row can move away from the pointer or below it without any movement of the mouse.
        let isInside = isPointerInside
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow]
        if isInside { options.insert(.assumeInside) }
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        setHovered(isInside)
    }

    private var isPointerInside: Bool {
        guard let window = window, window.isKeyWindow else { return false }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(pointer) && visibleRect.contains(pointer)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        if hovered && deleteButton == nil {
            let button = CustomButton(icon: .trash, iconSize: 12, tooltip: "In den Papierkorb", style: .glassSubtle, cornerRadius: 7)
            button.onClick = { [weak self] in
                guard let self = self else { return }
                self.onDelete(self.summary)
            }
            addSubview(button)
            deleteButton = button
        }
        deleteButton?.isHidden = !hovered
        countLabel.isHidden = hovered
        applyColors()
        needsLayout = true
    }

    private var didPressInside = false

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let button = deleteButton, !button.isHidden, button.frame.contains(pt) {
            didPressInside = false
            return
        }
        didPressInside = bounds.contains(pt)
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if let button = deleteButton, !button.isHidden, button.frame.contains(pt) { return }
        if bounds.contains(pt) { onSelect(summary) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "Öffnen", action: #selector(handleMenuOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        if !MapList.isQuickNotes(summary) {
            let pinTitle = summary.pinned ? "Nicht mehr anpinnen" : "Anpinnen"
            let pinItem = NSMenuItem(title: pinTitle, action: #selector(handleMenuPin), keyEquivalent: "")
            pinItem.target = self
            menu.addItem(pinItem)
        }

        let renameItem = NSMenuItem(title: "Umbenennen…", action: #selector(handleMenuRename), keyEquivalent: "")
        renameItem.target = self
        menu.addItem(renameItem)

        let dupItem = NSMenuItem(title: "Duplizieren", action: #selector(handleMenuDuplicate), keyEquivalent: "")
        dupItem.target = self
        menu.addItem(dupItem)

        let exportItem = NSMenuItem(title: "Exportieren…", action: #selector(handleMenuExport), keyEquivalent: "")
        exportItem.target = self
        menu.addItem(exportItem)

        menu.addItem(.separator())

        let del = NSMenuItem(title: "In den Papierkorb", action: #selector(handleMenuDelete), keyEquivalent: "")
        del.target = self
        menu.addItem(del)
        return menu
    }

    @objc private func handleMenuOpen() { onSelect(summary) }
    @objc private func handleMenuPin() { onTogglePin(summary) }
    @objc private func handleMenuRename() { onRename(summary) }
    @objc private func handleMenuDuplicate() { onDuplicate(summary) }
    @objc private func handleMenuExport() { onExport(summary) }
    @objc private func handleMenuDelete() { onDelete(summary) }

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

private enum SidebarDateFormat {
    static func shortDateTime(_ iso: String) -> String {
        guard let date = MindmapIdentifiers.parseISOTimestamp(iso) else { return "" }
        return MindmapIdentifiers.dateFormatter("dd.MM.yyyy, HH:mm").string(from: date)
    }

    static func shortDate(_ iso: String) -> String {
        guard let date = MindmapIdentifiers.parseISOTimestamp(iso) else { return "" }
        return MindmapIdentifiers.dateFormatter("dd.MM.").string(from: date)
    }
}

private final class SidebarTrashRowView: NSView {
    private let onPreview: () -> Void
    private let nameLabel: NSTextField
    private let metaLabel: NSTextField
    private let restoreButton: CustomButton
    private let deleteButton: CustomButton
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(
        item: TrashItem,
        onPreview: @escaping () -> Void,
        onRestore: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.onPreview = onPreview
        nameLabel = NSTextField(labelWithString: item.title)
        let deletedShort = SidebarDateFormat.shortDate(item.deletedAt)
        let metaText = deletedShort.isEmpty
            ? "\(item.nodeCount) Knoten"
            : "Gelöscht am \(deletedShort) · \(item.nodeCount) Knoten"
        metaLabel = NSTextField(labelWithString: metaText)
        restoreButton = CustomButton(icon: .restore, iconSize: 13, tooltip: "Wiederherstellen", style: .glassSubtle, cornerRadius: 8, onClick: onRestore)
        deleteButton = CustomButton(icon: .trash, iconSize: 13, tooltip: "Endgültig löschen", style: .glassSubtle, cornerRadius: 8, onClick: onDelete)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = DesignMetrics.radiusRow
        layer?.cornerCurve = .continuous

        nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isSelectable = false

        metaLabel.font = NSFont.systemFont(ofSize: 10.5)
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.isSelectable = false

        let fullDate = SidebarDateFormat.shortDateTime(item.deletedAt)
        toolTip = fullDate.isEmpty
            ? "\(item.title) · \(item.nodeCount) Knoten\nKlicken für Vorschau"
            : "\(item.title)\nGelöscht am \(fullDate) · \(item.nodeCount) Knoten\nKlicken für Vorschau"

        addSubview(nameLabel)
        addSubview(metaLabel)
        addSubview(restoreButton)
        addSubview(deleteButton)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(item.title), \(metaText)")
        applyColors()
    }

    override func accessibilityPerformPress() -> Bool {
        onPreview()
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [
            NSAccessibilityCustomAction(name: "Wiederherstellen") { [weak self] in
                self?.restoreButton.triggerAction()
                return true
            },
            NSAccessibilityCustomAction(name: "Endgültig löschen") { [weak self] in
                self?.deleteButton.triggerAction()
                return true
            }
        ]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === restoreButton || hit === deleteButton { return hit }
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
        deleteButton.frame = NSRect(x: w - 30, y: floor((h - 24) / 2), width: 24, height: 24)
        restoreButton.frame = NSRect(x: w - 58, y: floor((h - 24) / 2), width: 24, height: 24)
        let textW = max(20, w - 72)
        nameLabel.frame = NSRect(x: 10, y: 8, width: textW, height: 16)
        metaLabel.frame = NSRect(x: 10, y: 27, width: textW, height: 14)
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
        applyColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyColors()
    }

    private var didPressInside = false

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        didPressInside = !restoreButton.frame.contains(pt) && !deleteButton.frame.contains(pt) && bounds.contains(pt)
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if restoreButton.frame.contains(pt) || deleteButton.frame.contains(pt) { return }
        if bounds.contains(pt) {
            onPreview()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = (isHovered ? palette.glassBtnHover : palette.glassBtn).cgColor
        nameLabel.textColor = palette.textOnGlass.nsColor
        metaLabel.textColor = palette.textOnGlassSecondary.nsColor
    }
}

#if DEBUG
/// For `PanelSelfCheck`.
extension SidebarView {
    var checkRows: [NSView] { rowViews }
    var checkLabels: [String] {
        listDocumentView.subviews.map { "\($0.accessibilityLabel() ?? "-") \($0.isAccessibilitySelected()) \($0.accessibilityHelp() ?? "-")" }
    }
}
#endif
