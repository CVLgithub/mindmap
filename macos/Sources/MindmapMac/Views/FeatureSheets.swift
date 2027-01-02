import AppKit
import MindmapCore

// MARK: - Shared Keyboard-Navigable Search Result List (S6-05)

final class SearchResultsListView: NSView {
    struct Entry {
        let title: String
        let subtitle: String
        let onActivate: () -> Void
    }

    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()
    private var rowViews: [SheetListRow] = []
    private var entries: [Entry] = []
    private var retryButton: CustomButton?
    private(set) var activeIndex: Int = 0
    /// True once the user moved the highlight with arrow keys since the current list was set (F6-03 / F8-01).
    private(set) var hasManualSelection = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        docView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutRows() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func setEntries(_ newEntries: [Entry]) {
        clear()
        entries = newEntries
        activeIndex = 0
        hasManualSelection = false
        for (idx, item) in entries.enumerated() {
            let row = SheetListRow(title: item.title, subtitle: item.subtitle, isSelected: idx == 0) {
                item.onActivate()
            }
            docView.addSubview(row)
            rowViews.append(row)
        }
        layoutRows()
        if let first = rowViews.first {
            docView.scrollToVisible(first.frame)
        }
    }

    func showErrorRetry(title: String = "Erneut versuchen", onRetry: @escaping () -> Void) {
        clear()
        let btn = CustomButton(title: title, style: .pillNeutral, cornerRadius: 16, onClick: onRetry)
        btn.horizontalPadding = 14
        docView.addSubview(btn)
        retryButton = btn
        layoutRows()
    }

    func clear() {
        for r in rowViews { r.removeFromSuperview() }
        rowViews.removeAll(keepingCapacity: true)
        entries.removeAll(keepingCapacity: true)
        retryButton?.removeFromSuperview()
        retryButton = nil
        activeIndex = 0
        hasManualSelection = false
        layoutRows()
    }

    /// Clears manual arrow-key selection when the user types a new query (F9-04).
    func clearManualSelection() {
        hasManualSelection = false
    }

    func moveSelection(delta: Int) {
        guard !rowViews.isEmpty else { return }
        hasManualSelection = true
        let next = max(0, min(rowViews.count - 1, activeIndex + delta))
        guard next != activeIndex else { return }
        rowViews[activeIndex].setSelected(false)
        activeIndex = next
        rowViews[activeIndex].setSelected(true)
        docView.scrollToVisible(rowViews[activeIndex].frame.insetBy(dx: 0, dy: -6))
    }

    @discardableResult
    func activateSelected() -> Bool {
        guard activeIndex >= 0 && activeIndex < entries.count else { return false }
        entries[activeIndex].onActivate()
        return true
    }

    private func layoutRows() {
        let width = max(200, scrollView.contentView.bounds.width)
        var y: CGFloat = 2
        for row in rowViews {
            row.frame = NSRect(x: 4, y: y, width: width - 8, height: 50)
            y += 55
        }
        if let button = retryButton {
            button.frame = NSRect(x: 4, y: y + 4, width: button.intrinsicContentSize.width, height: 32)
            y += 40
        }
        docView.frame = NSRect(x: 0, y: 0, width: width, height: max(scrollView.contentView.bounds.height, y + 6))
    }
}

// MARK: - Etappe 4: Paperless-ngx Read-Only Search Sheet (CustomDialogPanel, S6-05)

final class PaperlessSearchSheetController: NSWindowController {
    private let state: AppState
    private let onSelect: (PaperlessLink?) -> Void

    private let searchBox = PaddedTextFieldBox(placeholder: "In Paperless-ngx suchen (Titel, Fach, Typ)…", showSearchIcon: true, isOnGlass: false)
    private let statusLabel = NSTextField(wrappingLabelWithString: "Suche wird geladen…")
    private let resultsList = SearchResultsListView()
    private let closeBtn: CustomButton
    private var searchWorkItem: DispatchWorkItem?
    private var searchGeneration = 0
    private var loadedQuery: String?
    private var pendingEnterQuery: String?

    init(state: AppState, onSelect: @escaping (PaperlessLink?) -> Void) {
        self.state = state
        self.onSelect = onSelect
        self.closeBtn = CustomButton(title: "Schließen", style: .pillNeutral, cornerRadius: 17)
        let panel = CustomDialogPanel(size: NSSize(width: 560, height: 440), title: "Paperless-Dokument verknüpfen")
        super.init(window: panel)
        panel.onCancel = { [weak self] in self?.finish(nil) }
        buildUI(in: panel)
        runSearch(query: "")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
        panel.makeFirstResponder(searchBox.textField)
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 560, height: 440))
        panel.contentView = surface
        let content = surface.contentView

        let title = NSTextField(labelWithString: "Paperless-Dokument verknüpfen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = MindmapTheme.textOnGlass
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        searchBox.translatesAutoresizingMaskIntoConstraints = false
        searchBox.onChange = { [weak self] query in
            self?.pendingEnterQuery = nil
            self?.resultsList.clearManualSelection()
            self?.scheduleSearch(query: query)
        }
        searchBox.onMoveUp = { [weak self] in
            self?.pendingEnterQuery = nil
            self?.resultsList.moveSelection(delta: -1)
        }
        searchBox.onMoveDown = { [weak self] in
            self?.pendingEnterQuery = nil
            self?.resultsList.moveSelection(delta: 1)
        }
        searchBox.onReturn = { [weak self] in
            guard let self = self else { return }
            let trimmed = self.searchBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.resultsList.hasManualSelection || self.loadedQuery == trimmed {
                if !self.resultsList.activateSelected() {
                    self.runSearch(query: self.searchBox.stringValue)
                }
                return
            }
            self.pendingEnterQuery = trimmed
            self.runSearch(query: self.searchBox.stringValue)
        }

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = MindmapTheme.textOnGlassSecondary
        statusLabel.yieldToLayout()
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        resultsList.translatesAutoresizingMaskIntoConstraints = false

        closeBtn.onClick = { [weak self] in self?.finish(nil) }
        closeBtn.horizontalPadding = 16
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        searchBox.textField.nextKeyView = closeBtn
        closeBtn.nextKeyView = searchBox.textField

        for view in [title, searchBox, statusLabel, resultsList, closeBtn] { content.addSubview(view) }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),

            searchBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            searchBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            searchBox.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
            searchBox.heightAnchor.constraint(equalToConstant: 32),

            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            statusLabel.topAnchor.constraint(equalTo: searchBox.bottomAnchor, constant: 8),

            resultsList.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            resultsList.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            resultsList.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            resultsList.bottomAnchor.constraint(equalTo: closeBtn.topAnchor, constant: -14),

            closeBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            closeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            closeBtn.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func scheduleSearch(query: String) {
        searchWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.runSearch(query: query)
        }
        searchWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    private func runSearch(query: String) {
        searchWorkItem?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        statusLabel.stringValue = "Suche läuft…"
        searchGeneration += 1
        let generation = searchGeneration
        state.searchPaperless(query: query) { [weak self] response in
            guard let self = self, self.searchGeneration == generation else { return }
            self.renderResults(response, query: trimmed)
        }
    }

    private func renderResults(_ response: PaperlessSearchResponse, query: String) {
        loadedQuery = query
        if !response.reachable {
            pendingEnterQuery = nil
            statusLabel.stringValue = response.error ?? "Paperless ist gerade nicht erreichbar – alle anderen Funktionen laufen normal weiter."
            resultsList.showErrorRetry { [weak self] in
                self?.runSearch(query: self?.searchBox.stringValue ?? "")
            }
            return
        }

        if response.results.isEmpty {
            pendingEnterQuery = nil
            statusLabel.stringValue = "Keine passenden Dokumente gefunden."
            resultsList.clear()
            return
        }

        let count = response.results.count
        let noun = count == 1 ? "Dokument" : "Dokumente"
        statusLabel.stringValue = "\(count) \(noun) gefunden · ↑/↓ wählen, ↵ verknüpfen"
        let entries = response.results.map { item -> SearchResultsListView.Entry in
            var metaParts: [String] = []
            if let corr = item.correspondent, !corr.isEmpty { metaParts.append(corr) }
            if let dt = item.documentType, !dt.isEmpty { metaParts.append(dt) }
            if let created = item.created, !created.isEmpty { metaParts.append(String(created.prefix(10))) }
            return SearchResultsListView.Entry(
                title: item.title,
                subtitle: metaParts.isEmpty ? "Dokument #\(item.documentId)" : metaParts.joined(separator: " · ")
            ) { [weak self] in
                let link = PaperlessLink(
                    documentId: item.documentId,
                    title: item.title,
                    correspondent: item.correspondent,
                    documentType: item.documentType
                )
                self?.finish(link)
            }
        }
        resultsList.setEntries(entries)
        if pendingEnterQuery == query {
            pendingEnterQuery = nil
            _ = resultsList.activateSelected()
        }
    }

    private func finish(_ link: PaperlessLink?) {
        searchWorkItem?.cancel()
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onSelect(link)
    }
}

// MARK: - Etappe 5: Global Search Sheet (⌘K, CustomDialogPanel, S6-05)

final class GlobalSearchSheetController: NSWindowController {
    private let state: AppState
    private let onSelectResult: (SearchResultItem?) -> Void

    private let searchBox = PaddedTextFieldBox(placeholder: "In allen Mindmaps suchen…", showSearchIcon: true, isOnGlass: false)
    private let statusLabel = NSTextField(labelWithString: "")
    private let resultsList = SearchResultsListView()
    private let closeBtn: CustomButton
    private var searchWorkItem: DispatchWorkItem?
    private var searchGeneration = 0
    private var loadedQuery: String?
    private var pendingEnterQuery: String?

    init(state: AppState, onSelectResult: @escaping (SearchResultItem?) -> Void) {
        self.state = state
        self.onSelectResult = onSelectResult
        self.closeBtn = CustomButton(title: "Schließen", style: .pillNeutral, cornerRadius: 17)
        let panel = CustomDialogPanel(size: NSSize(width: 600, height: 450), title: "In allen Mindmaps suchen")
        super.init(window: panel)
        panel.onCancel = { [weak self] in self?.finish(nil) }
        buildUI(in: panel)
        showRecentMaps()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
        panel.makeFirstResponder(searchBox.textField)
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 600, height: 450))
        panel.contentView = surface
        let content = surface.contentView

        let title = NSTextField(labelWithString: "In allen Mindmaps suchen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = MindmapTheme.textOnGlass
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        searchBox.translatesAutoresizingMaskIntoConstraints = false
        searchBox.onChange = { [weak self] q in
            self?.pendingEnterQuery = nil
            self?.resultsList.clearManualSelection()
            self?.scheduleSearch(q)
        }
        searchBox.onMoveUp = { [weak self] in
            self?.pendingEnterQuery = nil
            self?.resultsList.moveSelection(delta: -1)
        }
        searchBox.onMoveDown = { [weak self] in
            self?.pendingEnterQuery = nil
            self?.resultsList.moveSelection(delta: 1)
        }
        searchBox.onReturn = { [weak self] in
            guard let self = self else { return }
            let trimmed = self.searchBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.resultsList.hasManualSelection || self.loadedQuery == trimmed {
                if !self.resultsList.activateSelected() {
                    self.runSearch(self.searchBox.stringValue)
                }
                return
            }
            self.pendingEnterQuery = trimmed
            self.runSearch(self.searchBox.stringValue)
        }

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = MindmapTheme.textOnGlassSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.yieldToLayout()
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        resultsList.translatesAutoresizingMaskIntoConstraints = false

        closeBtn.onClick = { [weak self] in self?.finish(nil) }
        closeBtn.horizontalPadding = 16
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        searchBox.textField.nextKeyView = closeBtn
        closeBtn.nextKeyView = searchBox.textField

        for view in [title, searchBox, statusLabel, resultsList, closeBtn] { content.addSubview(view) }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),

            searchBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            searchBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            searchBox.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
            searchBox.heightAnchor.constraint(equalToConstant: 32),

            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            statusLabel.topAnchor.constraint(equalTo: searchBox.bottomAnchor, constant: 8),

            resultsList.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            resultsList.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            resultsList.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            resultsList.bottomAnchor.constraint(equalTo: closeBtn.topAnchor, constant: -14),

            closeBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            closeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            closeBtn.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func scheduleSearch(_ query: String) {
        searchWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runSearch(query) }
        searchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    /// Empty query shows recently changed maps for instant ⌘K switching (S6-05 point 2).
    private func showRecentMaps() {
        loadedQuery = ""
        let recent = Array(state.mapSummaries.prefix(12))
        if recent.isEmpty {
            statusLabel.stringValue = "Suchbegriff eingeben (Titel, Knoten, Notiz, Paperless)"
            resultsList.clear()
            return
        }
        statusLabel.stringValue = "Zuletzt geändert · ↑/↓ wählen, ↵ öffnen"
        let entries = recent.map { map in
            SearchResultsListView.Entry(
                title: map.title,
                subtitle: "Geändert \(MindmapIdentifiers.formatGermanMoment(map.updatedAt)) · \(map.nodeCount) Knoten"
            ) { [weak self] in
                self?.finish(SearchResultItem(
                    mapId: map.id,
                    mapTitle: map.title,
                    nodeId: "root",
                    nodeText: map.title,
                    matchType: "title",
                    breadcrumb: [map.title],
                    snippet: map.title
                ))
            }
        }
        resultsList.setEntries(entries)
        if pendingEnterQuery == "" {
            pendingEnterQuery = nil
            _ = resultsList.activateSelected()
        }
    }

    private func runSearch(_ query: String) {
        searchWorkItem?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration += 1
        let generation = searchGeneration
        if trimmed.isEmpty {
            showRecentMaps()
            return
        }
        statusLabel.stringValue = "Suche läuft…"
        state.searchAllMaps(query: trimmed) { [weak self] result in
            guard let self = self, self.searchGeneration == generation else { return }
            switch result {
            case .success(let hits):
                self.render(results: hits, query: trimmed)
            case .failure(let error):
                self.loadedQuery = trimmed
                self.pendingEnterQuery = nil
                self.statusLabel.stringValue = error.userText("Die Suche hat nicht geklappt.")
                self.resultsList.showErrorRetry { [weak self] in
                    self?.runSearch(self?.searchBox.stringValue ?? "")
                }
            }
        }
    }

    private func render(results: [SearchResultItem], query: String) {
        loadedQuery = query
        if results.isEmpty {
            pendingEnterQuery = nil
            statusLabel.stringValue = "Keine Treffer für „\(query)“."
            resultsList.clear()
            return
        }

        // Title matches before node matches; node text first, map name small below (S6-05 point 2).
        let sorted = results.sorted { a, b in
            let aTitle = (a.matchType == "title")
            let bTitle = (b.matchType == "title")
            if aTitle != bTitle { return aTitle }
            return false
        }

        if sorted.count >= 50 {
            statusLabel.stringValue = "Erste 50 Treffer. Suche genauer eingrenzen."
        } else {
            statusLabel.stringValue = "\(sorted.count) Treffer · ↑/↓ wählen, ↵ öffnen"
        }

        let entries = sorted.map { item -> SearchResultsListView.Entry in
            if item.matchType == "title" {
                return SearchResultsListView.Entry(
                    title: item.mapTitle,
                    subtitle: "Mindmap"
                ) { [weak self] in self?.finish(item) }
            }
            let crumb = item.breadcrumb.dropFirst().joined(separator: " › ")
            let subtitle = crumb.isEmpty ? item.mapTitle : "\(item.mapTitle) · \(crumb)"
            return SearchResultsListView.Entry(
                title: item.nodeText,
                subtitle: subtitle
            ) { [weak self] in self?.finish(item) }
        }
        resultsList.setEntries(entries)
        if pendingEnterQuery == query {
            pendingEnterQuery = nil
            _ = resultsList.activateSelected()
        }
    }

    private func finish(_ item: SearchResultItem?) {
        searchWorkItem?.cancel()
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onSelectResult(item)
    }
}

// MARK: - Etappe 5: History Sheet ("Verlauf", readable tree diff + "Ast zurückholen", S6-06)

final class HistorySheetController: NSWindowController {
    private let state: AppState
    private let onDismiss: () -> Void

    private let statusLabel = NSTextField(labelWithString: "Verlauf wird geladen…")
    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()
    private let previewContainer = DynamicSurfaceCardView(cornerRadius: 12)
    private let previewHeadLabel = NSTextField(labelWithString: "")
    private let missingCountLabel = NSTextField(labelWithString: "")
    private var previewView: TreePreviewView?
    private let restoreButton: CustomButton
    private let closeButton: CustomButton

    private var versions: [HistoryVersionInfo] = []
    private var selectedVersionId: String?
    /// The version in the preview. Nothing else can be restored.
    private var selectedDocument: MindmapDocument?
    private var listItems: [NSView] = []
    private var rowByVersionId: [String: SheetListRow] = [:]
    private let retryButton = CustomButton(title: "Erneut versuchen", style: .pillNeutral, cornerRadius: 13)

    init(state: AppState, onDismiss: @escaping () -> Void) {
        self.state = state
        self.onDismiss = onDismiss
        self.restoreButton = CustomButton(icon: .restore, iconSize: 13, title: "Diesen Stand wiederherstellen", style: .pillPrimary, cornerRadius: 17)
        self.closeButton = CustomButton(title: "Schließen", style: .pillNeutral, cornerRadius: 17)
        let panel = CustomDialogPanel(size: NSSize(width: 760, height: 500), title: "Verlauf · \(state.currentDocument.title)")
        super.init(window: panel)
        panel.onCancel = { [weak self] in self?.closeSheet() }
        buildUI(in: panel)
        loadVersions()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        guard let panel = window as? CustomDialogPanel else { return }
        panel.beginAsSheet(of: host, completion: nil)
    }

    private func buildUI(in panel: CustomDialogPanel) {
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 760, height: 500))
        panel.contentView = surface
        let content = surface.contentView

        let title = NSTextField(labelWithString: "Verlauf · \(state.currentDocument.title)")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = MindmapTheme.textOnGlass
        title.lineBreakMode = .byTruncatingTail
        title.yieldToLayout()
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = MindmapTheme.textOnGlassSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.yieldToLayout()
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        docView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutRows() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        previewContainer.translatesAutoresizingMaskIntoConstraints = false

        previewHeadLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        previewHeadLabel.textColor = MindmapTheme.text
        previewHeadLabel.isSelectable = false
        previewHeadLabel.translatesAutoresizingMaskIntoConstraints = false

        missingCountLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        missingCountLabel.textColor = MindmapTheme.danger
        missingCountLabel.alignment = .right
        missingCountLabel.isSelectable = false
        missingCountLabel.translatesAutoresizingMaskIntoConstraints = false

        previewContainer.addSubview(previewHeadLabel)
        previewContainer.addSubview(missingCountLabel)

        closeButton.onClick = { [weak self] in self?.closeSheet() }
        closeButton.horizontalPadding = 16
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        restoreButton.horizontalPadding = 16
        restoreButton.isEnabled = false
        restoreButton.translatesAutoresizingMaskIntoConstraints = false
        restoreButton.onClick = { [weak self] in self?.handleRestore() }

        closeButton.nextKeyView = restoreButton
        restoreButton.nextKeyView = closeButton

        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false

        for view in [title, statusLabel, retryButton, scrollView, previewContainer, closeButton, restoreButton] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            title.trailingAnchor.constraint(lessThanOrEqualTo: retryButton.leadingAnchor, constant: -12),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),

            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
            statusLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),

            retryButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            retryButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            retryButton.heightAnchor.constraint(equalToConstant: 26),

            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            scrollView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            scrollView.bottomAnchor.constraint(equalTo: restoreButton.topAnchor, constant: -16),
            scrollView.widthAnchor.constraint(equalToConstant: 265),

            previewContainer.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: 14),
            previewContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            previewContainer.topAnchor.constraint(equalTo: scrollView.topAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),

            previewHeadLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 12),
            previewHeadLabel.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 10),

            missingCountLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -12),
            missingCountLabel.centerYAnchor.constraint(equalTo: previewHeadLabel.centerYAnchor),

            restoreButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            restoreButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            restoreButton.heightAnchor.constraint(equalToConstant: 34),

            closeButton.trailingAnchor.constraint(equalTo: restoreButton.leadingAnchor, constant: -8),
            closeButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            closeButton.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func loadVersions() {
        statusLabel.stringValue = "Verlauf wird geladen…"
        retryButton.isHidden = true
        state.listHistory { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                self.showProblem(error.userText("Der Verlauf konnte nicht geladen werden.")) { $0.loadVersions() }
            case .success(let list):
                self.versions = list
                self.rebuildRows()
                if let first = list.first {
                    self.selectVersion(first)
                } else {
                    self.statusLabel.stringValue = "Noch keine älteren Stände gespeichert."
                }
            }
        }
    }

    private func showProblem(_ text: String, retry: @escaping (HistorySheetController) -> Void) {
        statusLabel.stringValue = text
        retryButton.isHidden = false
        retryButton.onClick = { [weak self] in self.map(retry) }
    }

    private func rebuildRows() {
        for r in listItems { r.removeFromSuperview() }
        listItems.removeAll(keepingCapacity: true)
        rowByVersionId.removeAll()

        let groups = VersionCompare.groupByDay(versions)
        for group in groups {
            let header = NSTextField(labelWithString: group.dayLabel.uppercased())
            header.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
            header.textColor = MindmapTheme.textOnGlassSecondary
            header.isSelectable = false
            docView.addSubview(header)
            listItems.append(header)

            for ver in group.versions {
                let timeText = MindmapIdentifiers.parseISOTimestamp(ver.savedAt).map { MindmapIdentifiers.formatGermanTime($0) } ?? ver.savedAt
                let changes = VersionCompare.changesText(for: ver.changesAfter)
                let subtitle = changes ?? "\(ver.nodeCount) Knoten"
                let titleStr = changes != nil ? "\(timeText) · \(ver.nodeCount) Knoten" : timeText
                let row = SheetListRow(
                    title: titleStr,
                    subtitle: subtitle,
                    isSelected: ver.versionId == selectedVersionId
                ) { [weak self] in
                    self?.selectVersion(ver)
                }
                docView.addSubview(row)
                listItems.append(row)
                rowByVersionId[ver.versionId] = row
            }
        }
        layoutRows()
    }

    private func selectVersion(_ ver: HistoryVersionInfo) {
        if let old = selectedVersionId { rowByVersionId[old]?.setSelected(false) }
        rowByVersionId[ver.versionId]?.setSelected(true)
        selectedVersionId = ver.versionId
        statusLabel.stringValue = "\(versions.count) gespeicherte Stände"
        selectedDocument = nil
        restoreButton.isEnabled = false
        retryButton.isHidden = true
        previewView?.removeFromSuperview()
        previewView = nil
        previewHeadLabel.stringValue = "Stand von \(MindmapIdentifiers.formatGermanMoment(ver.savedAt))"
        missingCountLabel.stringValue = ""

        state.fetchHistoryVersion(versionId: ver.versionId) { [weak self] result in
            guard let self = self, self.selectedVersionId == ver.versionId else { return }
            let doc: MindmapDocument
            switch result {
            case .success(let version): doc = version
            case .failure(let error):
                self.showProblem(error.userText("Dieser Stand konnte nicht geladen werden.")) { $0.selectVersion(ver) }
                return
            }
            self.selectedDocument = doc
            self.restoreButton.isEnabled = true
            let preview = TreePreviewView(
                document: doc,
                comparingWith: self.state.currentDocument,
                mode: .history,
                onBringBack: { [weak self] nodeId in
                    self?.state.restoreBranch(from: doc, nodeId: nodeId)
                    self?.closeSheet()
                }
            )
            preview.translatesAutoresizingMaskIntoConstraints = false
            self.previewContainer.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: self.previewContainer.leadingAnchor, constant: 8),
                preview.trailingAnchor.constraint(equalTo: self.previewContainer.trailingAnchor, constant: -8),
                preview.topAnchor.constraint(equalTo: self.previewHeadLabel.bottomAnchor, constant: 8),
                preview.bottomAnchor.constraint(equalTo: self.previewContainer.bottomAnchor, constant: -8)
            ])
            self.previewView = preview
            let missingCount = preview.missingCount
            self.missingCountLabel.stringValue = missingCount > 0 ? "\(missingCount) fehlen heute" : ""
        }
    }

    private func handleRestore() {
        guard let version = selectedDocument else { return }
        restoreButton.isEnabled = false
        state.restoreVersion(version) { [weak self] problem in
            guard let self = self else { return }
            guard let problem = problem else { return self.closeSheet() }
            self.statusLabel.stringValue = problem
            self.restoreButton.isEnabled = true
        }
    }

    private func layoutRows() {
        let width = max(180, scrollView.contentView.bounds.width)
        var y: CGFloat = 2
        for item in listItems {
            if item is SheetListRow {
                item.frame = NSRect(x: 4, y: y, width: width - 8, height: 48)
                y += 52
            } else {
                y += 4
                item.frame = NSRect(x: 8, y: y, width: width - 16, height: 16)
                y += 20
            }
        }
        docView.frame = NSRect(x: 0, y: 0, width: width, height: max(scrollView.contentView.bounds.height, y + 6))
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

// MARK: - Reusable Clickable Row for Dialog Lists

private final class SheetListRow: NSView {
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let onClick: () -> Void
    private var isSelected: Bool
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(title: String, subtitle: String, isSelected: Bool = false, onClick: @escaping () -> Void) {
        self.titleLabel = NSTextField(labelWithString: title)
        self.subtitleLabel = NSTextField(labelWithString: subtitle)
        self.isSelected = isSelected
        self.onClick = onClick
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false

        subtitleLabel.font = NSFont.systemFont(ofSize: 11.5)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.isSelectable = false

        addSubview(titleLabel)
        addSubview(subtitleLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(subtitle.isEmpty ? title : "\(title), \(subtitle)")
        setAccessibilitySelected(isSelected)
        applyColors()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        titleLabel.frame = NSRect(x: 12, y: 8, width: max(20, w - 24), height: 17)
        subtitleLabel.frame = NSRect(x: 12, y: 27, width: max(20, w - 24), height: 15)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingArea { removeTrackingArea(area) }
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

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) { onClick() }
    }

    func setSelected(_ selected: Bool) {
        guard selected != isSelected else { return }
        isSelected = selected
        setAccessibilitySelected(selected)
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        titleLabel.textColor = palette.text.nsColor
        subtitleLabel.textColor = palette.textSecondary.nsColor
        if isSelected {
            layer?.backgroundColor = palette.nodeSelectedBg.cgColor
            layer?.borderColor = palette.nodeSelectedRing.cgColor
        } else if isHovered {
            layer?.backgroundColor = palette.surfaceHover.cgColor
            layer?.borderColor = palette.borderMedium.cgColor
        } else {
            layer?.backgroundColor = palette.surface.cgColor
            layer?.borderColor = palette.borderSubtle.cgColor
        }
    }
}
