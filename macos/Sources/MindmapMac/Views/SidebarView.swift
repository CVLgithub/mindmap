import AppKit
import MindmapCore

protocol SidebarViewDelegate: AnyObject {
    func sidebarDidRequestToggleCollapse()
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

/// Paperless-inspired metrics for the sidebar: window buttons, collapse toggle, search icon,
/// map dots/initials, trash icon and settings badge all share one vertical axis (`x = 34 pt`)
/// in the middle of the 68 pt narrow rail so nothing moves horizontally when collapsing.
private enum SidebarMetrics {
    static let inset: CGFloat = 11
    static let axis: CGFloat = DesignMetrics.sidebarCollapsedWidth / 2
    static let rowRadius: CGFloat = DesignMetrics.radiusRow
    static let rowHeight: CGFloat = 36
    static let rowSpacing: CGFloat = 2
    static let iconSize: CGFloat = 18
    static let iconStroke: CGFloat = 1.35
    static let iconField: CGFloat = 28
    static let iconFieldX: CGFloat = 9
    /// Centre of all symbols inside a row (`inset + iconCenterX == axis == 34`).
    static let iconCenterX: CGFloat = iconFieldX + iconField / 2
    /// Text rail inside a row (`inset + textX == 56`, aligned with brand title and footer text).
    static let textX: CGFloat = 45
    static let countInset: CGFloat = 10
    static let dividerTop: CGFloat = 12
    static let dividerRowHeight: CGFloat = 21
    static let collapsedDividerTop: CGFloat = dividerRowHeight - 1
    static let sectionLabelHeight: CGFloat = 21
    static let sectionLabelCenter: CGFloat = 10
    static let footerHeight: CGFloat = 56

    static func rowWidth(isCollapsed: Bool) -> CGFloat {
        (isCollapsed ? DesignMetrics.sidebarCollapsedWidth : DesignMetrics.sidebarWidth) - 2 * inset
    }
}

/// Fades text out before the shrinking sidebar edge reaches it, and back in once the edge passes.
private enum SidebarText {
    /// - Parameter end: Right edge of the text in sidebar coordinates.
    static func show(_ isShown: Bool, _ view: NSView, end: CGFloat, isAnimated: Bool) {
        view.alphaValue = isShown ? 1 : 0
        guard isAnimated, let layer = view.layer else {
            Motion.stopFade(view.layer)
            return
        }
        let narrow = Double(DesignMetrics.sidebarCollapsedWidth)
        let wide = Double(DesignMetrics.sidebarWidth)
        let fade = EdgeFade.compute(
            textEnd: Double(end),
            edgeFrom: isShown ? narrow : wide,
            to: isShown ? wide : narrow,
            with: .shell
        )
        Motion.fade(layer, from: isShown ? 0 : 1, to: isShown ? 1 : 0, delay: fade.delay, duration: fade.duration)
    }
}

/// Floating glass sidebar modeled after `paperless-mac`'s `SidebarViewController`:
/// 232 pt wide when expanded, 68 pt narrow rail when collapsed, with fixed window buttons &
/// collapse toggle on one axis, `SlidingMarker` selection lens, `EdgeFade` text transitions
/// and spring width animation.
final class SidebarView: NSView {
    weak var delegate: SidebarViewDelegate?

    private let glass = GlassSurfaceView(kind: .panel, shadow: .panel, cornerRadius: DesignMetrics.radiusPanel)
    /// Always as wide as the open sidebar (`232 pt`). The narrow rail clips to its left 68 pt so
    /// nothing inside needs to re-wrap or jump during collapse/expand.
    private let content = NSView()

    private let header = WindowDragView()
    private let windowButtons = WindowButtonsView()
    private let toggleButton = SidebarToggleButton()
    private let brandTitleLabel = NSTextField(labelWithString: "Mindmaps")
    private let newButton: CustomButton
    private var headerHeightConstraint: NSLayoutConstraint?
    private var toggleCenterYConstraint: NSLayoutConstraint?

    private let searchField = SidebarSearchField()
    private var searchWidthConstraint: NSLayoutConstraint?

    private let listScrollView = OverlayScrollView()
    private let listDocumentView = FlippedDocumentView()
    private let marker = SlidingMarker(cornerRadius: SidebarMetrics.rowRadius)
    private var rowViews: [NSView] = []

    private let trashButton = SidebarTrashButton()
    private var trashWidthConstraint: NSLayoutConstraint?
    private let footerDivider = NSView()
    private let modeButton = SidebarModeButton()
    private var modeWidthConstraint: NSLayoutConstraint?

    /// False in full screen where the system window buttons take over.
    var showsWindowButtons: Bool = true {
        didSet {
            if showsWindowButtons != oldValue {
                placeHeader()
            }
        }
    }

    private(set) var isCollapsed: Bool = false
    private var collapseTurn = 0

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

    private struct Shown: Equatable {
        struct Row: Equatable {
            let id: String
            let title: String
            let nodeCount: Int
            let pinned: Bool
            let color: NodeColorId
            let initials: String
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
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.masksToBounds = false

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        content.wantsLayer = true
        content.translatesAutoresizingMaskIntoConstraints = false
        glass.contentContainer.addSubview(content)

        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),

            content.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor),
            content.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor),
            content.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: DesignMetrics.sidebarWidth)
        ])

        buildContent()
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private var isAnimated: Bool { !Motion.isReduced && window?.isVisible == true }

    override func layout() {
        super.layout()
        letOverflow()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
        rebuildList(reusesRows: false)
    }

    // MARK: - Collapse / Expand

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        collapseTurn += 1
        let turn = collapseTurn
        let runAnimation = animated && isAnimated

        if collapsed, let editor = window?.firstResponder as? NSView, editor.isDescendant(of: searchField) {
            window?.makeFirstResponder(nil)
        }

        toggleButton.isOpen = !collapsed

        // Header text and "+" button fade cleanly before the moving right edge hits them.
        SidebarText.show(!collapsed, brandTitleLabel, end: brandTitleLabel.frame.maxX, isAnimated: runAnimation)
        brandTitleLabel.setAccessibilityElement(!collapsed)

        let newEnd = newButton.frame.maxX > 0 ? newButton.frame.maxX : DesignMetrics.sidebarWidth - SidebarMetrics.inset
        if !collapsed { newButton.isHidden = false }
        SidebarText.show(!collapsed, newButton, end: newEnd, isAnimated: runAnimation)
        newButton.setAccessibilityElement(!collapsed)
        if collapsed {
            if runAnimation {
                DispatchQueue.main.asyncAfter(deadline: .now() + EdgeFade.longest) { [weak self] in
                    guard let self = self, self.collapseTurn == turn, self.isCollapsed else { return }
                    self.newButton.isHidden = true
                }
            } else {
                newButton.isHidden = true
            }
        }

        let targetRowWidth = SidebarMetrics.rowWidth(isCollapsed: collapsed)
        let formerRowWidth = SidebarMetrics.rowWidth(isCollapsed: !collapsed)

        searchWidthConstraint?.constant = targetRowWidth
        searchField.setCollapsed(collapsed, animated: runAnimation)

        listScrollView.hasVerticalScroller = !collapsed

        let visibleRect = listScrollView.contentView.bounds
        for row in rowViews {
            let animateRow = runAnimation && row.frame.intersects(visibleRect)
            if let mapRow = row as? SidebarMapRowView {
                mapRow.setCollapsed(collapsed, animated: animateRow)
            } else if let trashRow = row as? SidebarTrashRowView {
                trashRow.setCollapsed(collapsed, animated: animateRow)
            } else if let divider = row as? SidebarDividerView {
                divider.setCollapsed(collapsed, animated: animateRow)
            } else if let headerRow = row as? SidebarSectionHeaderView {
                headerRow.setCollapsed(collapsed, animated: animateRow)
            } else {
                SidebarText.show(!collapsed, row, end: DesignMetrics.sidebarWidth - SidebarMetrics.inset, isAnimated: animateRow)
                row.setAccessibilityElement(!collapsed)
            }
        }

        placeMarker(animated: runAnimation, with: .shell)

        trashWidthConstraint?.constant = targetRowWidth
        trashButton.setCollapsed(collapsed, animated: runAnimation)

        modeWidthConstraint?.constant = targetRowWidth
        modeButton.setCollapsed(collapsed, animated: runAnimation)

        if runAnimation {
            content.layoutSubtreeIfNeeded()
            for view in [searchField, trashButton, modeButton] as [NSView] {
                if let layer = view.layer {
                    Motion.spring(layer, "bounds.size.width", from: formerRowWidth, to: targetRowWidth, with: .shell)
                }
            }
        }
    }

    /// Runs the Paperless spring width animation on the glass panel, edge and shadow.
    func animateWidth(from oldWidth: CGFloat) {
        glass.animateWidth(from: oldWidth, with: .shell)
    }

    func focusSearch() {
        searchField.focus()
    }

    // MARK: - Data Updates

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

        let initialsById = computeInitialsById(for: maps)
        let next = Shown(
            rows: maps.map {
                Shown.Row(
                    id: $0.id,
                    title: $0.title,
                    nodeCount: $0.nodeCount,
                    pinned: $0.pinned,
                    color: $0.dotColor,
                    initials: initialsById[$0.id] ?? "?"
                )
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

        trashButton.configure(count: trash.count, showingTrash: showingTrash, isCollapsed: isCollapsed)
        modeButton.configure(label: modeLabel, isCollapsed: isCollapsed)
        rebuildList(scrollToSelection: selectionChanged && !showingTrash, animateMarker: selectionChanged)
    }

    private func computeInitialsById(for maps: [MapSummary]) -> [String: String] {
        let sorted = maps.sorted(by: MapList.alphabetical)
        let labels = MapInitials.labels(for: sorted.map { $0.title })
        var dict: [String: String] = [:]
        dict.reserveCapacity(sorted.count)
        for (index, map) in sorted.enumerated() {
            dict[map.id] = labels[index]
        }
        return dict
    }

    /// Saving changes the date of a map and nothing else that can be seen here.
    private func updateDates() {
        let byId = Dictionary(maps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for case let row as SidebarMapRowView in rowViews {
            if let map = byId[row.mapId] { row.summary = map }
        }
    }

    // MARK: - Layout Setup

    private func buildContent() {
        header.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(header)

        windowButtons.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(windowButtons)

        toggleButton.onClick = { [weak self] in self?.delegate?.sidebarDidRequestToggleCollapse() }
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(toggleButton)

        brandTitleLabel.font = NSFont.systemFont(ofSize: 15, weight: .bold)
        brandTitleLabel.lineBreakMode = .byTruncatingTail
        brandTitleLabel.isSelectable = false
        brandTitleLabel.wantsLayer = true
        brandTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        brandTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(brandTitleLabel)

        newButton.fixedSize = NSSize(width: 28, height: 28)
        newButton.onClick = { [weak self] in
            guard self?.isCollapsed == false else { return }
            self?.delegate?.sidebarDidRequestNewMap()
        }
        newButton.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(newButton)

        let headerH = header.heightAnchor.constraint(equalToConstant: 88)
        let toggleY = toggleButton.centerYAnchor.constraint(equalTo: header.topAnchor, constant: 66)
        headerHeightConstraint = headerH
        toggleCenterYConstraint = toggleY

        searchField.onChange = { [weak self] query in
            self?.searchQuery = query
            self?.rebuildList()
        }
        searchField.onReturn = { [weak self] in
            self?.openFirstSearchHit()
        }
        searchField.onEscape = { [weak self] in
            guard let self = self else { return }
            if !self.searchQuery.isEmpty {
                self.searchQuery = ""
                self.searchField.stringValue = ""
                self.rebuildList()
            } else {
                self.window?.makeFirstResponder(nil)
            }
        }
        searchField.onExpandAndFocus = { [weak self] in
            guard let self = self else { return }
            if self.isCollapsed {
                self.delegate?.sidebarDidRequestToggleCollapse()
            }
            DispatchQueue.main.async { [weak self] in
                self?.searchField.focus()
            }
        }
        searchField.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(searchField)

        listDocumentView.wantsLayer = true
        listDocumentView.autoresizingMask = [.width]
        listScrollView.hasVerticalScroller = true
        listScrollView.hasHorizontalScroller = false
        listScrollView.documentView = listDocumentView
        listScrollView.onResize = { [weak self] in self?.layoutListDocument() }
        listScrollView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(listScrollView)

        trashButton.onClick = { [weak self] in self?.handleToggleTrash() }
        trashButton.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(trashButton)

        footerDivider.wantsLayer = true
        footerDivider.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(footerDivider)

        modeButton.onClick = { [weak self] in self?.delegate?.sidebarDidRequestSettings() }
        modeButton.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(modeButton)

        let rowW = SidebarMetrics.rowWidth(isCollapsed: false)
        let searchW = searchField.widthAnchor.constraint(equalToConstant: rowW)
        let trashW = trashButton.widthAnchor.constraint(equalToConstant: rowW)
        let modeW = modeButton.widthAnchor.constraint(equalToConstant: rowW)
        searchWidthConstraint = searchW
        trashWidthConstraint = trashW
        modeWidthConstraint = modeW

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            headerH,

            windowButtons.centerXAnchor.constraint(equalTo: header.leadingAnchor, constant: SidebarMetrics.axis),
            windowButtons.centerYAnchor.constraint(equalTo: header.topAnchor, constant: DesignMetrics.sidebarHeaderCenter),
            windowButtons.widthAnchor.constraint(equalToConstant: WindowButtonsView.size.width),
            windowButtons.heightAnchor.constraint(equalToConstant: WindowButtonsView.size.height),

            toggleButton.centerXAnchor.constraint(equalTo: header.leadingAnchor, constant: SidebarMetrics.axis),
            toggleY,
            toggleButton.widthAnchor.constraint(equalToConstant: DesignMetrics.sidebarToggleWidth),
            toggleButton.heightAnchor.constraint(equalToConstant: SidebarMetrics.rowHeight),

            brandTitleLabel.leadingAnchor.constraint(
                equalTo: header.leadingAnchor,
                constant: SidebarMetrics.inset + SidebarMetrics.textX
            ),
            brandTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: newButton.leadingAnchor, constant: -6),
            brandTitleLabel.centerYAnchor.constraint(equalTo: toggleButton.centerYAnchor),

            newButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -SidebarMetrics.inset),
            newButton.centerYAnchor.constraint(equalTo: toggleButton.centerYAnchor),
            newButton.widthAnchor.constraint(equalToConstant: 28),
            newButton.heightAnchor.constraint(equalToConstant: 28),

            searchField.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: SidebarMetrics.inset),
            searchW,
            searchField.heightAnchor.constraint(equalToConstant: 32),

            listScrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            listScrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            listScrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            listScrollView.bottomAnchor.constraint(equalTo: trashButton.topAnchor, constant: -6),

            trashButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: SidebarMetrics.inset),
            trashW,
            trashButton.heightAnchor.constraint(equalToConstant: SidebarMetrics.rowHeight),
            trashButton.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -6),

            footerDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -SidebarMetrics.footerHeight),
            footerDivider.heightAnchor.constraint(equalToConstant: 1),

            modeButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: SidebarMetrics.inset),
            modeW,
            modeButton.heightAnchor.constraint(equalToConstant: SidebarModeButton.height),
            modeButton.centerYAnchor.constraint(
                equalTo: content.bottomAnchor,
                constant: -SidebarMetrics.footerHeight / 2
            )
        ])

        placeHeader()
    }

    /// Identical in wide and narrow modes: toggle stays below the pointer and the list stays put.
    private func placeHeader() {
        windowButtons.isHidden = !showsWindowButtons
        headerHeightConstraint?.constant = showsWindowButtons ? 88 : 54
        toggleCenterYConstraint?.constant = showsWindowButtons ? 66 : DesignMetrics.sidebarHeaderCenter
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        brandTitleLabel.textColor = palette.textOnGlass.nsColor
        footerDivider.layer?.backgroundColor = palette.borderSubtle.cgColor
        marker.layer.backgroundColor = palette.glassLens.cgColor
        searchField.applyColors()
        toggleButton.applyColors()
        trashButton.applyColors()
        modeButton.applyColors()
    }

    // MARK: - List Building & Layout

    /// Maps that look the same as before keep their row view, also at another place.
    private func rebuildList(scrollToSelection: Bool = false, reusesRows: Bool = true, animateMarker: Bool = false) {
        let savedOrigin = listScrollView.contentView.bounds.origin
        let oldRows = rowViews
        var oldMapRows: [String: [SidebarMapRowView]] = [:]
        if reusesRows {
            for case let row as SidebarMapRowView in oldRows.reversed() {
                oldMapRows[row.mapId, default: []].append(row)
            }
        }
        rowViews.removeAll(keepingCapacity: true)

        func appendSection(_ title: String, isFirst: Bool) {
            if !isFirst {
                let knownDivider = oldRows.lazy
                    .compactMap { $0 as? SidebarDividerView }
                    .first { $0.aboveTitle == title }
                let divider = knownDivider ?? SidebarDividerView(aboveTitle: title, isCollapsed: isCollapsed)
                divider.setCollapsed(isCollapsed, animated: false)
                rowViews.append(divider)
            }
            let known = oldRows.lazy
                .compactMap { $0 as? SidebarSectionHeaderView }
                .first { $0.title == title }
            let headerRow = known ?? SidebarSectionHeaderView(title: title)
            headerRow.setCollapsed(isCollapsed, animated: false)
            rowViews.append(headerRow)
        }

        func showRows() {
            if !rowViews.elementsEqual(oldRows, by: ===) {
                listDocumentView.subviews = rowViews
            }
            layoutListDocument()
            placeMarker(animated: animateMarker && isAnimated, with: .marker)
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
                let trashLabels = MapInitials.labels(for: filtered.map { $0.title })
                for (index, item) in filtered.enumerated() {
                    let row = SidebarTrashRowView(
                        item: item,
                        initials: trashLabels[index],
                        isCollapsed: isCollapsed,
                        onPreview: { [weak self] in self?.delegate?.sidebarDidSelectTrashItem(item) },
                        onRestore: { [weak self] in self?.delegate?.sidebarDidRequestRestoreTrash(id: item.id) },
                        onDelete: { [weak self] in self?.delegate?.sidebarDidRequestPermanentDeleteTrash(item: item) },
                        onArrowMove: { [weak self] rowView, step in self?.moveKeyboardFocus(from: rowView, step: step) }
                    )
                    rowViews.append(row)
                }
                if q.isEmpty && !trashItems.isEmpty {
                    let emptyBtn = SidebarEmptyTrashRowView { [weak self] in
                        self?.delegate?.sidebarDidRequestEmptyTrash()
                    }
                    emptyBtn.alphaValue = isCollapsed ? 0 : 1
                    emptyBtn.setAccessibilityElement(!isCollapsed)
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

        let initialsById = computeInitialsById(for: maps)
        var selectedRowToScroll: SidebarMapRowView?

        func appendMapRow(_ map: MapSummary) {
            let isSelected = (map.id == selectedMapId) && (selectedRowToScroll == nil)
            let isAvailable = !unavailableIds.contains(map.id)
            let initials = initialsById[map.id] ?? "?"
            let row: SidebarMapRowView
            if let known = oldMapRows[map.id]?.popLast(),
               known.looksTheSame(for: map, isAvailable: isAvailable, initials: initials) {
                row = known
                row.summary = map
            } else {
                row = SidebarMapRowView(
                    summary: map,
                    dotColor: MindmapTheme.branchTokens(for: map.dotColor, appearance: effectiveAppearance).line,
                    initials: initials,
                    isAvailable: isAvailable,
                    isCollapsed: isCollapsed,
                    onSelect: { [weak self] in self?.delegate?.sidebarDidSelectMap(id: $0.id) },
                    onTogglePin: { [weak self] in self?.delegate?.sidebarDidTogglePin(id: $0.id, pinned: !$0.pinned) },
                    onRename: { [weak self] in self?.delegate?.sidebarDidRequestRenameMap(summary: $0) },
                    onDuplicate: { [weak self] in self?.delegate?.sidebarDidRequestDuplicateMap(id: $0.id) },
                    onExport: { [weak self] in self?.delegate?.sidebarDidRequestExportMap(summary: $0) },
                    onDelete: { [weak self] in self?.delegate?.sidebarDidRequestDeleteMap(id: $0.id) },
                    onArrowMove: { [weak self] rowView, step in self?.moveKeyboardFocus(from: rowView, step: step) }
                )
            }
            row.setCollapsed(isCollapsed, animated: false)
            row.isSelected = isSelected
            rowViews.append(row)
            if isSelected {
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
                appendSection("Angepinnt", isFirst: true)
                for map in sections.pinned { appendMapRow(map) }
            }
            if !sections.recent.isEmpty {
                appendSection("Zuletzt", isFirst: sections.pinned.isEmpty)
                for map in sections.recent { appendMapRow(map) }
            }
            if hasUpperSections {
                appendSection("Alle", isFirst: false)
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

    private func placeMarker(animated: Bool, with spring: Spring) {
        guard !showingTrash,
              let selectedRow = rowViews.first(where: { ($0 as? SidebarMapRowView)?.isSelected == true }) else {
            marker.move(to: nil, in: listDocumentView.layer, animated: false)
            return
        }
        let targetFrame = NSRect(
            x: SidebarMetrics.inset,
            y: selectedRow.frame.minY,
            width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed),
            height: selectedRow.frame.height
        )
        marker.move(to: targetFrame, in: listDocumentView.layer, animated: animated, with: spring)
    }

    private func moveKeyboardFocus(from row: NSView, step: Int) {
        let focusable = rowViews.filter { $0 is SidebarMapRowView || $0 is SidebarTrashRowView }
        guard let idx = focusable.firstIndex(where: { $0 === row }) else { return }
        let nextIdx = idx + step
        guard focusable.indices.contains(nextIdx) else { return }
        let target = focusable[nextIdx]
        listDocumentView.scrollToVisible(target.frame.insetBy(dx: 0, dy: -6))
        window?.makeFirstResponder(target)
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
        row.wantsLayer = true
        row.alphaValue = isCollapsed ? 0 : 1
        row.setAccessibilityElement(!isCollapsed)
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
        let width = max(DesignMetrics.sidebarWidth, listScrollView.contentView.bounds.width)
        let rowWidth = SidebarMetrics.rowWidth(isCollapsed: false)
        var y: CGFloat = 2
        let spacing = SidebarMetrics.rowSpacing

        for row in rowViews {
            let rowH: CGFloat
            let x: CGFloat
            let w: CGFloat
            if row is SidebarDividerView {
                rowH = SidebarMetrics.dividerRowHeight
                x = SidebarMetrics.inset
                w = rowWidth
            } else if row is SidebarSectionHeaderView {
                rowH = SidebarMetrics.sectionLabelHeight
                x = SidebarMetrics.inset
                w = rowWidth
            } else if row is SidebarTrashRowView {
                rowH = 52
                x = SidebarMetrics.inset
                w = rowWidth
            } else if row is SidebarEmptyTrashRowView {
                rowH = 38
                x = SidebarMetrics.inset
                w = rowWidth
            } else if row is SidebarMapRowView {
                rowH = SidebarMetrics.rowHeight
                x = SidebarMetrics.inset
                w = rowWidth
            } else if row is SidebarProblemView {
                rowH = SidebarProblemView.height
                x = SidebarMetrics.inset
                w = rowWidth
            } else {
                rowH = 26
                x = SidebarMetrics.inset + SidebarMetrics.countInset
                w = rowWidth - SidebarMetrics.countInset * 2
            }
            row.frame = NSRect(x: x, y: y, width: w, height: rowH)
            y += rowH + spacing
        }

        let minHeight = listScrollView.contentView.bounds.height
        listDocumentView.frame = NSRect(x: 0, y: 0, width: width, height: max(minHeight, y + 4))
    }

    func showTrash() {
        if showingTrash {
            delegate?.sidebarDidOpenTrash()
        } else {
            handleToggleTrash()
        }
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
        if isCollapsed && !showingTrash {
            delegate?.sidebarDidRequestToggleCollapse()
        }
        showingTrash.toggle()
        brandTitleLabel.stringValue = showingTrash ? "Papierkorb" : "Mindmaps"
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

// MARK: - Sidebar Toggle Button (Paperless `SidebarToggleButton` style: 46x36 on window-button axis)

private final class SidebarToggleButton: NSView {
    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private var isKeyboardFocused = false

    var onClick: (() -> Void)?

    var isOpen: Bool = true {
        didSet {
            if isOpen != oldValue {
                updateIcon()
                setAccessibilityValue(NSNumber(value: isOpen ? 1 : 0))
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = SidebarMetrics.rowRadius
        layer?.cornerCurve = .continuous

        iconView.imageScaling = .scaleNone
        addSubview(iconView)

        toolTip = "Seitenleiste ein-/ausblenden (⌥⌘S)"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Seitenleiste ein-/ausblenden")
        setAccessibilityHelp("⌥⌘S")
        setAccessibilityValue(NSNumber(value: 1))

        updateIcon()
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func layout() {
        super.layout()
        letOverflow()
        let size = SidebarMetrics.iconSize
        iconView.frame = NSRect(
            x: floor((bounds.width - size) / 2),
            y: floor((bounds.height - size) / 2),
            width: size,
            height: size
        )
    }

    override func becomeFirstResponder() -> Bool {
        isKeyboardFocused = true
        applyColors()
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        applyColors()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            onClick?()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        setPressed(false)
        applyColors()
    }

    override func mouseDown(with event: NSEvent) {
        setPressed(true)
        applyColors()
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        if inside != isPressed {
            setPressed(inside)
            applyColors()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let shouldFire = isPressed && bounds.contains(pt)
        setPressed(false)
        applyColors()
        if shouldFire {
            onClick?()
        }
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        guard let layer = layer, !Motion.isReduced else { return }
        let pose = Motion.pose(of: self, scale: SpringPose.pressedScale(width: bounds.width))
        if pressed {
            Motion.spring(layer, from: .atRest, to: pose, stays: true, with: .marker)
        } else {
            Motion.spring(layer, from: pose, with: .marker)
        }
    }

    private func updateIcon() {
        iconView.image = VectorIcons.image(
            .sidebar,
            size: SidebarMetrics.iconSize,
            stroke: SidebarMetrics.iconStroke,
            isActive: isOpen
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = isHovered ? palette.glassHover.cgColor : NSColor.clear.cgColor
        if isKeyboardFocused {
            layer?.borderWidth = 2
            layer?.borderColor = palette.accentText.cgColor
        } else {
            layer?.borderWidth = 0
        }
        CATransaction.commit()
        iconView.contentTintColor = (isHovered ? palette.textOnGlass : palette.textOnGlassSecondary).nsColor
    }
}

// MARK: - Sidebar Search Field (aligned to axis = 34; shrinks to 46x32 icon button when collapsed)

private final class SidebarSearchField: NSView, NSTextFieldDelegate {
    private let iconView = NSImageView()
    let textField = NSTextField()
    private var trackingArea: NSTrackingArea?
    private var isCollapsed = false
    private var isFocused = false
    private var isHovered = false
    private var didPressInside = false

    var onChange: ((String) -> Void)?
    var onReturn: (() -> Void)?
    var onEscape: (() -> Void)?
    var onExpandAndFocus: (() -> Void)?

    var stringValue: String {
        get { textField.stringValue }
        set { textField.stringValue = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = SidebarMetrics.rowRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1

        iconView.image = VectorIcons.image(.search, size: 14, stroke: SidebarMetrics.iconStroke)
        iconView.imageScaling = .scaleNone
        addSubview(iconView)

        textField.placeholderString = "Suchen"
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = NSFont.systemFont(ofSize: 13)
        textField.lineBreakMode = .byTruncatingTail
        textField.usesSingleLineMode = true
        textField.wantsLayer = true
        textField.cell?.allowsUndo = true
        textField.delegate = self
        textField.setAccessibilityLabel("Mindmaps durchsuchen")
        addSubview(textField)

        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { isCollapsed && NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { isCollapsed && NSApp.isFullKeyboardAccessEnabled }

    func focus() {
        window?.makeFirstResponder(textField)
    }

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        textField.isEnabled = !collapsed
        textField.setAccessibilityElement(!collapsed)
        setAccessibilityElement(collapsed)
        if collapsed {
            setAccessibilityRole(.button)
            setAccessibilityLabel("Mindmaps suchen")
            toolTip = "Mindmaps suchen"
        } else {
            toolTip = nil
        }
        let end = SidebarMetrics.inset + textField.frame.maxX
        SidebarText.show(!collapsed, textField, end: end, isAnimated: animated)
        applyColors()
        needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool {
        guard isCollapsed else { return false }
        onExpandAndFocus?()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if isCollapsed && (event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76) {
            onExpandAndFocus?()
            return
        }
        super.keyDown(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let iconSize: CGFloat = 14
        iconView.frame = NSRect(
            x: floor(SidebarMetrics.iconCenterX - iconSize / 2),
            y: floor((h - iconSize) / 2),
            width: iconSize,
            height: iconSize
        )
        let fieldH: CGFloat = 18
        let fullW = SidebarMetrics.rowWidth(isCollapsed: false)
        textField.frame = NSRect(
            x: SidebarMetrics.textX,
            y: floor((h - fieldH) / 2),
            width: max(20, fullW - SidebarMetrics.textX - 10),
            height: fieldH
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        return isCollapsed ? self : super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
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

    override func mouseDown(with event: NSEvent) {
        if isCollapsed {
            didPressInside = true
        } else {
            window?.makeFirstResponder(textField)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard isCollapsed, pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onExpandAndFocus?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isCollapsed {
            layer?.backgroundColor = isHovered ? palette.glassHover.cgColor : NSColor.clear.cgColor
            layer?.borderWidth = 0
        } else {
            layer?.backgroundColor = palette.glassBtn.cgColor
            layer?.borderWidth = isFocused ? 1.8 : 1.0
            layer?.borderColor = (isFocused ? palette.nodeSelectedRing : palette.borderSubtle).cgColor
        }
        CATransaction.commit()
        textField.textColor = palette.textOnGlass.nsColor
        iconView.contentTintColor = (isCollapsed && isHovered ? palette.textOnGlass : palette.textOnGlassSecondary).nsColor
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onReturn?()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onEscape?()
            return true
        }
        return false
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        isFocused = true
        applyColors()
    }

    func controlTextDidChange(_ obj: Notification) {
        onChange?(textField.stringValue)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        isFocused = false
        applyColors()
        window?.undoManager?.removeAllActions()
    }
}

// MARK: - Sidebar Divider & Section Header (Paperless style)

private final class SidebarDividerView: NSView {
    let aboveTitle: String
    private let line = NSView()
    private var isCollapsed: Bool

    init(aboveTitle: String, isCollapsed: Bool) {
        self.aboveTitle = aboveTitle
        self.isCollapsed = isCollapsed
        super.init(frame: .zero)
        wantsLayer = true
        line.wantsLayer = true
        addSubview(line)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var isFlipped: Bool { true }

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        let oldFrame = line.frame
        isCollapsed = collapsed
        placeLine()
        guard animated, !Motion.isReduced, let layer = line.layer else { return }
        Motion.springFrame(layer, from: oldFrame, to: line.frame, with: .shell)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeLine()
    }

    private func placeLine() {
        line.frame = NSRect(
            x: 0,
            y: isCollapsed ? SidebarMetrics.collapsedDividerTop : SidebarMetrics.dividerTop,
            width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed),
            height: 1
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        line.layer?.backgroundColor = MindmapTheme.palette(for: effectiveAppearance).borderSubtle.cgColor
    }
}

private final class SidebarSectionHeaderView: NSView {
    let title: String
    private let label: NSTextField
    private var isCollapsed = false

    init(title: String) {
        self.title = title
        self.label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        wantsLayer = true
        label.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.isSelectable = false
        label.wantsLayer = true
        addSubview(label)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var isFlipped: Bool { true }

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        let end = SidebarMetrics.inset + (label.frame.maxX > 0 ? label.frame.maxX : 120)
        SidebarText.show(!collapsed, label, end: end, isAnimated: animated)
        label.setAccessibilityElement(!collapsed)
    }

    override func layout() {
        super.layout()
        let h: CGFloat = 14
        label.frame = NSRect(
            x: SidebarMetrics.countInset,
            y: floor(SidebarMetrics.sectionLabelCenter - h / 2),
            width: max(20, bounds.width - SidebarMetrics.countInset * 2),
            height: h
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        label.textColor = MindmapTheme.palette(for: effectiveAppearance).textOnGlassSecondary.nsColor
    }
}

// MARK: - Initials Tile for Collapsed Rail (Paperless `SidebarInitialsView` + Branch Color Dot)

private final class SidebarInitialsView: NSView {
    static let size = NSSize(width: 26, height: 22)
    private static let font = NSFont.systemFont(ofSize: 11, weight: .semibold)

    private let label = NSTextField(labelWithString: "")
    private let colorDot = NSView()
    private var dotColor: RGBAColor

    var isActive: Bool = false {
        didSet { if isActive != oldValue { applyColors() } }
    }

    init(initials: String, dotColor: RGBAColor) {
        self.dotColor = dotColor
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.masksToBounds = false

        label.font = Self.font
        label.alignment = .center
        label.stringValue = initials
        label.isSelectable = false
        addSubview(label)

        colorDot.wantsLayer = true
        colorDot.layer?.cornerRadius = 3
        colorDot.layer?.borderWidth = 1
        addSubview(colorDot)

        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var isFlipped: Bool { true }

    func update(initials: String, dotColor: RGBAColor) {
        if label.stringValue != initials { label.stringValue = initials }
        self.dotColor = dotColor
        applyColors()
    }

    override func layout() {
        super.layout()
        let h: CGFloat = 14
        label.frame = NSRect(x: 0, y: floor((bounds.height - h) / 2), width: bounds.width, height: h)
        colorDot.frame = NSRect(x: bounds.width - 5, y: -2, width: 6, height: 6)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let isDark = MindmapTheme.isDark(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = isActive ? NSColor.clear.cgColor : palette.surfaceSubtle.cgColor
        layer?.borderColor = (isActive ? palette.accentOnGlass.withAlpha(0.5) : palette.borderSubtle).cgColor
        colorDot.layer?.backgroundColor = dotColor.cgColor
        let panelBase = GlassKind.panel.solid(isDark: isDark)
        let dotHalo = isActive ? palette.glassLens.over(panelBase) : panelBase
        colorDot.layer?.borderColor = dotHalo.cgColor
        CATransaction.commit()
        label.textColor = (isActive ? palette.accentOnGlass : palette.textOnGlassSecondary).nsColor
    }
}

// MARK: - Sidebar Empty Trash & Problem Rows

private final class SidebarEmptyTrashRowView: NSView {
    private let button: CustomButton

    init(onEmpty: @escaping () -> Void) {
        button = CustomButton(title: "Papierkorb leeren…", style: .pillDanger, cornerRadius: 9, onClick: onEmpty)
        super.init(frame: .zero)
        wantsLayer = true
        button.horizontalPadding = 10
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        button.frame = NSRect(x: 0, y: 6, width: max(60, bounds.width), height: 28)
    }
}

private final class SidebarProblemView: NSView {
    static let height: CGFloat = 78

    private let label: NSTextField
    private let button: CustomButton

    init(text: String, color: NSColor, onRetry: @escaping () -> Void) {
        label = NSTextField(wrappingLabelWithString: text)
        button = CustomButton(title: "Erneut versuchen", style: .glassSubtle, cornerRadius: 13, onClick: onRetry)
        super.init(frame: .zero)
        wantsLayer = true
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
        label.frame = NSRect(x: SidebarMetrics.countInset, y: 4, width: max(20, bounds.width - SidebarMetrics.countInset * 2), height: 34)
        button.frame = NSRect(x: 0, y: 44, width: min(bounds.width, button.intrinsicContentSize.width), height: 26)
    }
}

// MARK: - Sidebar Map Row (Paperless row metrics, sliding marker selection, collapsed initials tile)

private final class SidebarMapRowView: NSView, NSViewToolTipOwner {
    private static let regularFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let activeFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    var summary: MapSummary
    private let isAvailable: Bool
    private let dotColor: RGBAColor
    private let initials: String
    var mapId: String { summary.id }

    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            titleLabel.font = isSelected ? Self.activeFont : Self.regularFont
            initialsView?.isActive = isSelected
            setAccessibilitySelected(isSelected)
            applyColors()
        }
    }

    private var isCollapsed: Bool
    private var isHovered = false
    private var isKeyboardFocused = false
    private var trackingArea: NSTrackingArea?
    private var toolTipSize: NSSize?
    private var didPressInside = false

    private let onSelect: (MapSummary) -> Void
    private let onTogglePin: (MapSummary) -> Void
    private let onRename: (MapSummary) -> Void
    private let onDuplicate: (MapSummary) -> Void
    private let onExport: (MapSummary) -> Void
    private let onDelete: (MapSummary) -> Void
    private let onArrowMove: (NSView, Int) -> Void

    /// Hover ground, only as wide as the currently visible sidebar.
    private let bgView = NSView()
    private let dotView = NSView()
    private var initialsView: SidebarInitialsView?
    private let titleLabel: NSTextField
    private let countLabel: NSTextField
    private var deleteButton: CustomButton?

    init(
        summary: MapSummary,
        dotColor: RGBAColor,
        initials: String,
        isAvailable: Bool,
        isCollapsed: Bool,
        onSelect: @escaping (MapSummary) -> Void,
        onTogglePin: @escaping (MapSummary) -> Void,
        onRename: @escaping (MapSummary) -> Void,
        onDuplicate: @escaping (MapSummary) -> Void,
        onExport: @escaping (MapSummary) -> Void,
        onDelete: @escaping (MapSummary) -> Void,
        onArrowMove: @escaping (NSView, Int) -> Void
    ) {
        self.summary = summary
        self.dotColor = dotColor
        self.initials = initials
        self.isAvailable = isAvailable
        self.isCollapsed = isCollapsed
        self.onSelect = onSelect
        self.onTogglePin = onTogglePin
        self.onRename = onRename
        self.onDuplicate = onDuplicate
        self.onExport = onExport
        self.onDelete = onDelete
        self.onArrowMove = onArrowMove
        self.titleLabel = NSTextField(labelWithString: summary.title)
        self.countLabel = NSTextField(labelWithString: "\(summary.nodeCount)")
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = false

        bgView.wantsLayer = true
        bgView.layer?.cornerRadius = SidebarMetrics.rowRadius
        bgView.layer?.cornerCurve = .continuous
        addSubview(bgView)

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4.5
        dotView.layer?.backgroundColor = dotColor.cgColor
        addSubview(dotView)

        titleLabel.font = Self.regularFont
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.allowsExpansionToolTips = true
        titleLabel.isSelectable = false
        titleLabel.wantsLayer = true
        addSubview(titleLabel)

        countLabel.font = Self.countFont
        countLabel.alignment = .right
        countLabel.isSelectable = false
        countLabel.wantsLayer = true
        addSubview(countLabel)

        if !isAvailable {
            for view in [dotView, titleLabel, countLabel] { view.alphaValue = 0.45 }
        }

        if isCollapsed {
            ensureInitialsView()
            dotView.isHidden = true
            titleLabel.alphaValue = 0
            countLabel.alphaValue = 0
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        let statusSuffix = isAvailable ? "" : ", offline nicht verfügbar"
        let pinSuffix = summary.pinned ? ", angepinnt" : ""
        setAccessibilityLabel("\(summary.title), \(summary.nodeCount) Knoten\(pinSuffix)\(statusSuffix)")
        setAccessibilitySelected(false)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func ensureInitialsView() {
        guard initialsView == nil else { return }
        let view = SidebarInitialsView(initials: initials, dotColor: dotColor)
        view.isActive = isSelected
        if !isAvailable { view.alphaValue = 0.45 }
        addSubview(view)
        initialsView = view
    }

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed

        if collapsed {
            ensureInitialsView()
            if isHovered { setHovered(false) }
            deleteButton?.isHidden = true
        }
        dotView.isHidden = collapsed
        initialsView?.isHidden = !collapsed

        let textAlpha: CGFloat = isAvailable ? 1 : 0.45
        if animated {
            let titleEnd = SidebarMetrics.inset + titleLabel.frame.maxX
            let countEnd = SidebarMetrics.inset + countLabel.frame.maxX
            SidebarText.show(!collapsed, titleLabel, end: titleEnd, isAnimated: true)
            SidebarText.show(!collapsed, countLabel, end: countEnd, isAnimated: true)
            if !collapsed && !isAvailable {
                titleLabel.alphaValue = textAlpha
                countLabel.alphaValue = textAlpha
            }
            if collapsed, let badge = initialsView {
                Motion.fadeIn(badge)
                if !isAvailable { badge.alphaValue = textAlpha }
            } else if !collapsed {
                Motion.fadeIn(dotView)
                if !isAvailable { dotView.alphaValue = textAlpha }
            }
        } else {
            Motion.stopFade(titleLabel.layer)
            Motion.stopFade(countLabel.layer)
            titleLabel.alphaValue = collapsed ? 0 : textAlpha
            countLabel.alphaValue = collapsed ? 0 : textAlpha
        }

        needsLayout = true
        updateTrackingAreas()
        applyColors()
    }

    func looksTheSame(for map: MapSummary, isAvailable: Bool, initials: String) -> Bool {
        map.id == summary.id
            && map.title == summary.title
            && map.nodeCount == summary.nodeCount
            && map.pinned == summary.pinned
            && map.dotColor == summary.dotColor
            && isAvailable == self.isAvailable
            && initials == self.initials
    }

    /// Symbol centre in this row's coordinates, for self-checks verifying axis stability.
    var symbolFrame: NSRect {
        if isCollapsed, let view = initialsView { return view.frame }
        return dotView.frame
    }

    private var hint: String {
        guard isAvailable else { return "\(summary.title)\nOffline nicht verfügbar" }
        let modified = MindmapIdentifiers.formatGermanMoment(summary.updatedAt)
        let base = isCollapsed ? "\(summary.title) · \(summary.nodeCount) Knoten" : summary.title
        return modified.isEmpty ? base : "\(base)\nGeändert: \(modified)"
    }

    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String { hint }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func becomeFirstResponder() -> Bool {
        isKeyboardFocused = true
        applyColors()
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        applyColors()
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49, 36, 76:
            onSelect(summary)
        case 125:
            onArrowMove(self, 1)
        case 126:
            onArrowMove(self, -1)
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityHelp() -> String? { hint }

    override func accessibilityPerformPress() -> Bool {
        onSelect(summary)
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions: [NSAccessibilityCustomAction] = []
        if !MapList.isQuickNotes(summary) {
            actions.append(NSAccessibilityCustomAction(name: summary.pinned ? "Nicht mehr anpinnen" : "Anpinnen") { [weak self] in
                guard let self = self else { return false }
                self.onTogglePin(self.summary)
                return true
            })
        }
        actions.append(NSAccessibilityCustomAction(name: "In den Papierkorb") { [weak self] in
            guard let self = self else { return false }
            self.onDelete(self.summary)
            return true
        })
        return actions
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let activeRect = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: bounds.height)
        guard activeRect.contains(local) else { return nil }
        guard let hit = super.hitTest(point) else { return nil }
        return (!isCollapsed && hit === deleteButton) ? hit : self
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let visibleW = SidebarMetrics.rowWidth(isCollapsed: isCollapsed)

        bgView.frame = NSRect(x: 0, y: 0, width: visibleW, height: h)

        let dotSize: CGFloat = 9
        dotView.frame = NSRect(
            x: floor(SidebarMetrics.iconCenterX - dotSize / 2),
            y: floor((h - dotSize) / 2),
            width: dotSize,
            height: dotSize
        )

        initialsView?.frame = NSRect(
            x: floor(SidebarMetrics.iconCenterX - SidebarInitialsView.size.width / 2),
            y: floor((h - SidebarInitialsView.size.height) / 2),
            width: SidebarInitialsView.size.width,
            height: SidebarInitialsView.size.height
        )

        let tipSize = NSSize(width: visibleW, height: h)
        if tipSize != toolTipSize {
            toolTipSize = tipSize
            removeAllToolTips()
            addToolTip(NSRect(origin: .zero, size: tipSize), owner: self, userData: nil)
        }

        deleteButton?.frame = NSRect(x: w - 28, y: floor((h - 22) / 2), width: 22, height: 22)

        let countTextWidth = ceil((countLabel.stringValue as NSString).size(withAttributes: [.font: Self.countFont]).width) + 2
        let countW = max(14, min(36, countTextWidth))
        countLabel.frame = NSRect(
            x: w - SidebarMetrics.countInset - countW,
            y: floor((h - 15) / 2),
            width: countW,
            height: 15
        )

        let trailingReserved: CGFloat = (isHovered && !isCollapsed)
            ? 32
            : (SidebarMetrics.countInset + countW + 6)
        let titleH: CGFloat = 17
        titleLabel.frame = NSRect(
            x: SidebarMetrics.textX,
            y: floor((h - titleH) / 2),
            width: max(20, w - SidebarMetrics.textX - trailingReserved),
            height: titleH
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let trackRect = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: bounds.height)
        let isInside = isPointerInside(in: trackRect)
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow]
        if isInside { options.insert(.assumeInside) }
        let area = NSTrackingArea(rect: trackRect, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        setHovered(isInside)
    }

    private func isPointerInside(in rect: NSRect) -> Bool {
        guard let window = window, window.isKeyWindow else { return false }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return rect.contains(pointer) && visibleRect.contains(pointer)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        let showDelete = hovered && !isCollapsed
        if showDelete && deleteButton == nil {
            let button = CustomButton(icon: .trash, iconSize: 12, tooltip: "In den Papierkorb", style: .glassSubtle, cornerRadius: 7)
            button.onClick = { [weak self] in
                guard let self = self else { return }
                self.onDelete(self.summary)
            }
            addSubview(button)
            deleteButton = button
        }
        deleteButton?.isHidden = !showDelete
        countLabel.isHidden = showDelete
        applyColors()
        needsLayout = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !isCollapsed, let button = deleteButton, !button.isHidden, button.frame.contains(pt) {
            didPressInside = false
            return
        }
        let activeRect = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: bounds.height)
        didPressInside = activeRect.contains(pt)
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if !isCollapsed, let button = deleteButton, !button.isHidden, button.frame.contains(pt) { return }
        let activeRect = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: bounds.height)
        if activeRect.contains(pt) { onSelect(summary) }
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
        titleLabel.textColor = (isSelected ? palette.accentOnGlass : palette.textOnGlass).nsColor
        countLabel.textColor = (isSelected ? palette.accentOnGlass : palette.textOnGlassSecondary).nsColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Selected ground is drawn by `SlidingMarker` below all rows.
        bgView.layer?.backgroundColor = isHovered ? palette.glassHover.cgColor : NSColor.clear.cgColor
        if isKeyboardFocused {
            bgView.layer?.borderWidth = 2
            bgView.layer?.borderColor = palette.accentText.cgColor
        } else {
            bgView.layer?.borderWidth = 0
        }
        CATransaction.commit()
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
    private let onArrowMove: (NSView, Int) -> Void
    private let bgView = NSView()
    private var initialsView: SidebarInitialsView?
    private let initials: String
    private let nameLabel: NSTextField
    private let metaLabel: NSTextField
    private let restoreButton: CustomButton
    private let deleteButton: CustomButton
    private var isCollapsed: Bool
    private var isHovered = false
    private var isKeyboardFocused = false
    private var trackingArea: NSTrackingArea?
    private var didPressInside = false

    init(
        item: TrashItem,
        initials: String,
        isCollapsed: Bool,
        onPreview: @escaping () -> Void,
        onRestore: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onArrowMove: @escaping (NSView, Int) -> Void
    ) {
        self.initials = initials
        self.isCollapsed = isCollapsed
        self.onPreview = onPreview
        self.onArrowMove = onArrowMove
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
        bgView.wantsLayer = true
        bgView.layer?.cornerRadius = SidebarMetrics.rowRadius
        bgView.layer?.cornerCurve = .continuous
        addSubview(bgView)

        nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isSelectable = false
        nameLabel.wantsLayer = true

        metaLabel.font = NSFont.systemFont(ofSize: 10.5)
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.isSelectable = false
        metaLabel.wantsLayer = true

        let fullDate = SidebarDateFormat.shortDateTime(item.deletedAt)
        toolTip = fullDate.isEmpty
            ? "\(item.title) · \(item.nodeCount) Knoten\nKlicken für Vorschau"
            : "\(item.title)\nGelöscht am \(fullDate) · \(item.nodeCount) Knoten\nKlicken für Vorschau"

        addSubview(nameLabel)
        addSubview(metaLabel)
        addSubview(restoreButton)
        addSubview(deleteButton)

        if isCollapsed {
            ensureInitialsView()
            for view in [nameLabel, metaLabel, restoreButton, deleteButton] as [NSView] { view.alphaValue = 0 }
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(item.title), \(metaText)")
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func ensureInitialsView() {
        guard initialsView == nil else { return }
        let color = MindmapTheme.palette(for: effectiveAppearance).textOnGlassSecondary
        let view = SidebarInitialsView(initials: initials, dotColor: color)
        addSubview(view)
        initialsView = view
    }

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        if collapsed { ensureInitialsView() }
        initialsView?.isHidden = !collapsed
        for view in [nameLabel, metaLabel, restoreButton, deleteButton] as [NSView] {
            SidebarText.show(!collapsed, view, end: SidebarMetrics.inset + view.frame.maxX, isAnimated: animated)
        }
        if collapsed, animated, let badge = initialsView { Motion.fadeIn(badge) }
        needsLayout = true
        updateTrackingAreas()
        applyColors()
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func becomeFirstResponder() -> Bool {
        isKeyboardFocused = true
        applyColors()
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        applyColors()
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49, 36, 76: onPreview()
        case 125: onArrowMove(self, 1)
        case 126: onArrowMove(self, -1)
        default: super.keyDown(with: event)
        }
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

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let activeRect = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: bounds.height)
        guard activeRect.contains(local) else { return nil }
        guard let hit = super.hitTest(point) else { return nil }
        if !isCollapsed && (hit === restoreButton || hit === deleteButton) { return hit }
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
        bgView.frame = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: h)
        initialsView?.frame = NSRect(
            x: floor(SidebarMetrics.iconCenterX - SidebarInitialsView.size.width / 2),
            y: floor((h - SidebarInitialsView.size.height) / 2),
            width: SidebarInitialsView.size.width,
            height: SidebarInitialsView.size.height
        )
        deleteButton.frame = NSRect(x: w - 30, y: floor((h - 24) / 2), width: 24, height: 24)
        restoreButton.frame = NSRect(x: w - 58, y: floor((h - 24) / 2), width: 24, height: 24)
        let textW = max(20, w - 72)
        nameLabel.frame = NSRect(x: 10, y: 8, width: textW, height: 16)
        metaLabel.frame = NSRect(x: 10, y: 27, width: textW, height: 14)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let rect = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: bounds.height)
        let area = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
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

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let activeRect = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: bounds.height)
        didPressInside = activeRect.contains(pt)
            && (isCollapsed || (!restoreButton.frame.contains(pt) && !deleteButton.frame.contains(pt)))
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if !isCollapsed && (restoreButton.frame.contains(pt) || deleteButton.frame.contains(pt)) { return }
        let activeRect = NSRect(x: 0, y: 0, width: SidebarMetrics.rowWidth(isCollapsed: isCollapsed), height: bounds.height)
        if activeRect.contains(pt) { onPreview() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgView.layer?.backgroundColor = (isHovered ? palette.glassHover : palette.glassBtn).cgColor
        if isKeyboardFocused {
            bgView.layer?.borderWidth = 2
            bgView.layer?.borderColor = palette.accentText.cgColor
        } else {
            bgView.layer?.borderWidth = 0
        }
        CATransaction.commit()
        nameLabel.textColor = palette.textOnGlass.nsColor
        metaLabel.textColor = palette.textOnGlassSecondary.nsColor
    }
}

// MARK: - Sidebar Trash Button (Paperless nav row style, pinned above footer)

private final class SidebarTrashButton: NSView {
    private static let badgeSize: CGFloat = 6
    private static let regularFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let activeFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    var onClick: (() -> Void)?

    private let iconView = NSImageView()
    private let badgeDot = NSView()
    private let titleLabel = NSTextField(labelWithString: "Papierkorb")
    private let countLabel = NSTextField(labelWithString: "")

    private var count: Int = 0
    private var showingTrash: Bool = false
    private var isCollapsed: Bool = false
    private var isHovered = false
    private var isKeyboardFocused = false
    private var trackingArea: NSTrackingArea?
    private var didPressInside = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = SidebarMetrics.rowRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        iconView.imageScaling = .scaleNone
        addSubview(iconView)

        badgeDot.wantsLayer = true
        badgeDot.layer?.cornerRadius = Self.badgeSize / 2
        badgeDot.isHidden = true
        addSubview(badgeDot)

        titleLabel.font = Self.regularFont
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false
        titleLabel.wantsLayer = true
        addSubview(titleLabel)

        countLabel.font = Self.countFont
        countLabel.alignment = .right
        countLabel.isSelectable = false
        countLabel.wantsLayer = true
        countLabel.isHidden = true
        addSubview(countLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateIcon()
        configure(count: 0, showingTrash: false, isCollapsed: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    func configure(count: Int, showingTrash: Bool, isCollapsed: Bool) {
        let activeChanged = showingTrash != self.showingTrash
        self.count = count
        self.showingTrash = showingTrash
        self.isCollapsed = isCollapsed

        titleLabel.stringValue = showingTrash ? "Zurück zu Mindmaps" : "Papierkorb"
        titleLabel.font = showingTrash ? Self.activeFont : Self.regularFont
        countLabel.stringValue = count > 0 ? "\(count)" : ""
        countLabel.isHidden = showingTrash || count == 0
        badgeDot.isHidden = showingTrash || count == 0
        badgeDot.alphaValue = isCollapsed ? 1 : 0

        if activeChanged { updateIcon() }

        let tip: String
        if showingTrash {
            tip = "Zurück zu Mindmaps"
        } else if count > 0 {
            tip = "Papierkorb (\(count))"
        } else {
            tip = "Papierkorb anzeigen"
        }
        toolTip = tip
        setAccessibilityLabel(showingTrash ? "Zurück zu Mindmaps" : (count > 0 ? "Papierkorb, \(count)" : "Papierkorb"))
        setAccessibilitySelected(showingTrash)
        applyColors()
        needsLayout = true
    }

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        let origin = SidebarMetrics.inset
        SidebarText.show(!collapsed, titleLabel, end: origin + titleLabel.frame.maxX, isAnimated: animated)
        SidebarText.show(!collapsed, countLabel, end: origin + countLabel.frame.maxX, isAnimated: animated)
        badgeDot.alphaValue = collapsed ? 1 : 0
        if animated, !badgeDot.isHidden, let dotLayer = badgeDot.layer {
            Motion.fade(dotLayer, from: collapsed ? 0 : 1, to: collapsed ? 1 : 0)
        }
    }

    private func updateIcon() {
        iconView.image = VectorIcons.image(
            .trash,
            size: SidebarMetrics.iconSize,
            stroke: SidebarMetrics.iconStroke,
            isActive: showingTrash
        )
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let fullW = SidebarMetrics.rowWidth(isCollapsed: false)
        let size = SidebarMetrics.iconSize
        iconView.frame = NSRect(
            x: floor(SidebarMetrics.iconCenterX - size / 2),
            y: floor((h - size) / 2),
            width: size,
            height: size
        )
        badgeDot.frame = NSRect(
            x: floor(SidebarMetrics.iconCenterX + 8 - Self.badgeSize / 2),
            y: floor(h / 2 + 8 - Self.badgeSize / 2),
            width: Self.badgeSize,
            height: Self.badgeSize
        )
        let countW: CGFloat = 28
        countLabel.frame = NSRect(
            x: fullW - SidebarMetrics.countInset - countW,
            y: floor((h - 15) / 2),
            width: countW,
            height: 15
        )
        let titleH: CGFloat = 17
        let rightLimit = countLabel.isHidden ? (fullW - SidebarMetrics.countInset) : (countLabel.frame.minX - 6)
        titleLabel.frame = NSRect(
            x: SidebarMetrics.textX,
            y: floor((h - titleH) / 2),
            width: max(20, rightLimit - SidebarMetrics.textX),
            height: titleH
        )
    }

    override func becomeFirstResponder() -> Bool {
        isKeyboardFocused = true
        applyColors()
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        applyColors()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            onClick?()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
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

    override func mouseDown(with event: NSEvent) {
        didPressInside = true
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard pressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if showingTrash {
            layer?.backgroundColor = (isHovered ? palette.glassLensHover : palette.glassLens).cgColor
        } else {
            layer?.backgroundColor = isHovered ? palette.glassHover.cgColor : NSColor.clear.cgColor
        }
        if isKeyboardFocused {
            layer?.borderWidth = 2
            layer?.borderColor = palette.accentText.cgColor
        } else {
            layer?.borderWidth = 0
        }
        badgeDot.layer?.backgroundColor = palette.accent.cgColor
        CATransaction.commit()
        titleLabel.textColor = (showingTrash ? palette.accentOnGlass : palette.textOnGlass).nsColor
        iconView.contentTintColor = (showingTrash ? palette.accentOnGlass : palette.textOnGlassSecondary).nsColor
        countLabel.textColor = (showingTrash ? palette.accentOnGlass : palette.textOnGlassSecondary).nsColor
    }
}

// MARK: - Sidebar Mode / Settings Footer Button (modeled on paperless-mac `SidebarUserButton`)

private final class SidebarModeButton: NSView {
    static let height: CGFloat = 40
    private static let badgeSize: CGFloat = 28
    private static let iconSize: CGFloat = 15

    var onClick: (() -> Void)?

    private let badge = NSView()
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "Demo-Modus")

    private var labelText: String = "Demo-Modus"
    private var isCollapsed: Bool = false
    private var isHovered = false
    private var isKeyboardFocused = false
    private var trackingArea: NSTrackingArea?
    private var didPressInside = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = SidebarMetrics.rowRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        badge.wantsLayer = true
        badge.layer?.cornerRadius = Self.badgeSize / 2
        badge.layer?.borderWidth = 1
        addSubview(badge)

        iconView.image = VectorIcons.image(.settings, size: Self.iconSize, stroke: SidebarMetrics.iconStroke)
        iconView.imageScaling = .scaleNone
        badge.addSubview(iconView)

        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isSelectable = false
        nameLabel.wantsLayer = true
        addSubview(nameLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("⌘,")
        configure(label: "Demo-Modus", isCollapsed: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    func configure(label: String, isCollapsed: Bool) {
        self.labelText = label
        self.isCollapsed = isCollapsed
        if nameLabel.stringValue != label { nameLabel.stringValue = label }
        toolTip = "Server-Einstellungen (⌘,)\n\(label)"
        setAccessibilityLabel("Server-Einstellungen, \(label)")
        applyColors()
    }

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        let end = SidebarMetrics.inset + nameLabel.frame.maxX
        SidebarText.show(!collapsed, nameLabel, end: end, isAnimated: animated)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let fullW = SidebarMetrics.rowWidth(isCollapsed: false)
        badge.frame = NSRect(
            x: floor(SidebarMetrics.iconCenterX - Self.badgeSize / 2),
            y: floor((h - Self.badgeSize) / 2),
            width: Self.badgeSize,
            height: Self.badgeSize
        )
        iconView.frame = NSRect(
            x: floor((Self.badgeSize - Self.iconSize) / 2),
            y: floor((Self.badgeSize - Self.iconSize) / 2),
            width: Self.iconSize,
            height: Self.iconSize
        )
        let nameH: CGFloat = 17
        nameLabel.frame = NSRect(
            x: SidebarMetrics.textX,
            y: floor((h - nameH) / 2),
            width: max(20, fullW - SidebarMetrics.textX - 10),
            height: nameH
        )
    }

    override func becomeFirstResponder() -> Bool {
        isKeyboardFocused = true
        applyColors()
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        applyColors()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            onClick?()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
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

    override func mouseDown(with event: NSEvent) {
        didPressInside = true
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard pressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = isHovered ? palette.glassHover.cgColor : NSColor.clear.cgColor
        if isKeyboardFocused {
            layer?.borderWidth = 2
            layer?.borderColor = palette.accentText.cgColor
        } else {
            layer?.borderWidth = 0
        }
        badge.layer?.backgroundColor = palette.surfaceSubtle.cgColor
        badge.layer?.borderColor = palette.borderSubtle.cgColor
        CATransaction.commit()
        iconView.contentTintColor = palette.textOnGlassSecondary.nsColor
        nameLabel.textColor = palette.textOnGlass.nsColor
    }
}

#if DEBUG
/// For `PanelSelfCheck` and `ImageSelfCheck`.
extension SidebarView {
    var checkRows: [NSView] { rowViews }
    var checkLabels: [String] {
        listDocumentView.subviews.map { "\($0.accessibilityLabel() ?? "-") \($0.isAccessibilitySelected()) \($0.accessibilityHelp() ?? "-")" }
    }
    var checkToggleButton: NSView { toggleButton }
    var checkWindowButtons: NSView { windowButtons }
    var checkGlassSurface: GlassSurfaceView { glass }
    var checkSymbolFramesInWindow: [String: NSRect] {
        var result: [String: NSRect] = [:]
        for case let row as SidebarMapRowView in rowViews where result[row.mapId] == nil {
            result[row.mapId] = row.convert(row.symbolFrame, to: nil)
        }
        return result
    }
}
#endif
