import AppKit
import MindmapCore

// MARK: - Etappe 4: Paperless-ngx Read-Only Search Sheet (CustomDialogPanel)

final class PaperlessSearchSheetController: NSWindowController {
    private let state: AppState
    private let onSelect: (PaperlessLink?) -> Void

    private let searchBox = PaddedTextFieldBox(placeholder: "In Paperless-ngx suchen (Titel, Fach, Typ)…", showSearchIcon: true, isOnGlass: false)
    private let statusLabel = NSTextField(wrappingLabelWithString: "Suche wird geladen…")
    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()
    private var rowViews: [NSView] = []
    private var searchWorkItem: DispatchWorkItem?
    private var searchGeneration = 0

    init(state: AppState, onSelect: @escaping (PaperlessLink?) -> Void) {
        self.state = state
        self.onSelect = onSelect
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
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let title = NSTextField(labelWithString: "Paperless-Dokument verknüpfen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = palette.textOnGlass.nsColor
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        searchBox.translatesAutoresizingMaskIntoConstraints = false
        searchBox.onChange = { [weak self] query in
            self?.scheduleSearch(query: query)
        }
        searchBox.onReturn = { [weak self] in
            self?.runSearch(query: self?.searchBox.stringValue ?? "")
        }

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = palette.textOnGlassSecondary.nsColor
        statusLabel.yieldToLayout()
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        docView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutRows() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = CustomButton(title: "Schließen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.finish(nil)
        }
        closeBtn.horizontalPadding = 16
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        for view in [title, searchBox, statusLabel, scrollView, closeBtn] { content.addSubview(view) }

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

            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scrollView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            scrollView.bottomAnchor.constraint(equalTo: closeBtn.topAnchor, constant: -14),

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
        statusLabel.stringValue = "Suche läuft…"
        searchGeneration += 1
        let generation = searchGeneration
        state.searchPaperless(query: query) { [weak self] response in
            // Answers may overtake each other; only the latest search counts.
            guard let self = self, self.searchGeneration == generation else { return }
            self.renderResults(response)
        }
    }

    private func renderResults(_ response: PaperlessSearchResponse) {
        for v in rowViews { v.removeFromSuperview() }
        rowViews.removeAll(keepingCapacity: true)

        if !response.reachable {
            statusLabel.stringValue = response.error ?? "Paperless ist gerade nicht erreichbar – alle anderen Funktionen laufen normal weiter."
            layoutRows()
            return
        }

        if response.results.isEmpty {
            statusLabel.stringValue = "Keine passenden Dokumente gefunden."
            layoutRows()
            return
        }

        statusLabel.stringValue = "\(response.results.count) Dokument(e) gefunden · Klick zum Verknüpfen"
        for item in response.results {
            var metaParts: [String] = []
            if let corr = item.correspondent, !corr.isEmpty { metaParts.append(corr) }
            if let dt = item.documentType, !dt.isEmpty { metaParts.append(dt) }
            if let created = item.created, !created.isEmpty { metaParts.append(String(created.prefix(10))) }
            let row = SheetListRow(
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
            docView.addSubview(row)
            rowViews.append(row)
        }
        layoutRows()
    }

    private func layoutRows() {
        let width = max(200, scrollView.contentView.bounds.width)
        var y: CGFloat = 2
        for row in rowViews {
            row.frame = NSRect(x: 4, y: y, width: width - 8, height: 50)
            y += 55
        }
        docView.frame = NSRect(x: 0, y: 0, width: width, height: max(scrollView.contentView.bounds.height, y + 6))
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

// MARK: - Etappe 5: Global Search Sheet (⌘K, CustomDialogPanel)

final class GlobalSearchSheetController: NSWindowController {
    private let state: AppState
    private let onSelectResult: (SearchResultItem?) -> Void

    private let searchBox = PaddedTextFieldBox(placeholder: "Alle Mindmaps durchsuchen…", showSearchIcon: true, isOnGlass: false)
    private let statusLabel = NSTextField(labelWithString: "Suchbegriff eingeben (Titel, Knoten, Notiz, Paperless)")
    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()
    private var rowViews: [NSView] = []
    private var searchWorkItem: DispatchWorkItem?
    private var searchGeneration = 0
    /// Only after an error.
    private var retryButton: CustomButton?

    init(state: AppState, onSelectResult: @escaping (SearchResultItem?) -> Void) {
        self.state = state
        self.onSelectResult = onSelectResult
        let panel = CustomDialogPanel(size: NSSize(width: 600, height: 450), title: "Globale Suche")
        super.init(window: panel)
        panel.onCancel = { [weak self] in self?.finish(nil) }
        buildUI(in: panel)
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
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let title = NSTextField(labelWithString: "Alle Mindmaps durchsuchen")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = palette.textOnGlass.nsColor
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        searchBox.translatesAutoresizingMaskIntoConstraints = false
        searchBox.onChange = { [weak self] q in self?.scheduleSearch(q) }
        searchBox.onReturn = { [weak self] in self?.runSearch(self?.searchBox.stringValue ?? "") }

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = palette.textOnGlassSecondary.nsColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.yieldToLayout()
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        docView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutRows() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = CustomButton(title: "Schließen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.finish(nil)
        }
        closeBtn.horizontalPadding = 16
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        for view in [title, searchBox, statusLabel, scrollView, closeBtn] { content.addSubview(view) }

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

            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scrollView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            scrollView.bottomAnchor.constraint(equalTo: closeBtn.topAnchor, constant: -14),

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

    private func runSearch(_ query: String) {
        searchWorkItem?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration += 1
        let generation = searchGeneration
        if trimmed.isEmpty {
            render(results: [], emptyHint: "Suchbegriff eingeben (Titel, Knoten, Notiz, Paperless)")
            return
        }
        statusLabel.stringValue = "Suche läuft…"
        state.searchAllMaps(query: trimmed) { [weak self] result in
            guard let self = self, self.searchGeneration == generation else { return }
            switch result {
            case .success(let hits): self.render(results: hits, emptyHint: "Keine Treffer für „\(trimmed)“.")
            case .failure(let error): self.showProblem(error.userText("Die Suche hat nicht geklappt."))
            }
        }
    }

    /// Never looks like "Keine Treffer".
    private func showProblem(_ text: String) {
        render(results: [], emptyHint: text)
        let button = CustomButton(title: "Erneut versuchen", style: .pillNeutral, cornerRadius: 16) { [weak self] in
            self?.runSearch(self?.searchBox.stringValue ?? "")
        }
        docView.addSubview(button)
        retryButton = button
        layoutRows()
    }

    private func render(results: [SearchResultItem], emptyHint: String) {
        for v in rowViews { v.removeFromSuperview() }
        rowViews.removeAll(keepingCapacity: true)
        retryButton?.removeFromSuperview()
        retryButton = nil

        if results.isEmpty {
            statusLabel.stringValue = emptyHint
            layoutRows()
            return
        }

        statusLabel.stringValue = "\(results.count) Treffer"
        for item in results {
            let pathText = item.breadcrumb.isEmpty ? item.mapTitle : item.breadcrumb.joined(separator: " › ")
            let row = SheetListRow(title: "\(item.mapTitle) — \(item.nodeText)", subtitle: pathText) { [weak self] in
                self?.finish(item)
            }
            docView.addSubview(row)
            rowViews.append(row)
        }
        layoutRows()
    }

    private func layoutRows() {
        let width = max(200, scrollView.contentView.bounds.width)
        var y: CGFloat = 2
        for row in rowViews {
            row.frame = NSRect(x: 4, y: y, width: width - 8, height: 50)
            y += 55
        }
        if let button = retryButton {
            button.frame = NSRect(x: 4, y: y, width: button.intrinsicContentSize.width, height: 32)
        }
        docView.frame = NSRect(x: 0, y: 0, width: width, height: max(scrollView.contentView.bounds.height, y + 6))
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

// MARK: - Etappe 5: History Sheet ("Ältere Stände", CustomDialogPanel)

final class HistorySheetController: NSWindowController {
    private let state: AppState
    private let onDismiss: () -> Void

    private let statusLabel = NSTextField(labelWithString: "Ältere Stände werden geladen…")
    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()
    private let previewContainer = NSView()
    private var previewView: MindmapMiniPreviewView?
    private let restoreButton: CustomButton

    private var versions: [HistoryVersionInfo] = []
    private var selectedVersionId: String?
    /// The version in the preview. Nothing else can be restored.
    private var selectedDocument: MindmapDocument?
    private var rowViews: [SheetListRow] = []
    private let retryButton = CustomButton(title: "Erneut versuchen", style: .pillNeutral, cornerRadius: 13)

    init(state: AppState, onDismiss: @escaping () -> Void) {
        self.state = state
        self.onDismiss = onDismiss
        self.restoreButton = CustomButton(icon: .restore, iconSize: 13, title: "Diesen Stand wiederherstellen", style: .pillPrimary, cornerRadius: 17)
        let panel = CustomDialogPanel(size: NSSize(width: 700, height: 460), title: "Ältere Stände")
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
        let surface = CustomDialogSurface(frame: NSRect(x: 0, y: 0, width: 700, height: 460))
        panel.contentView = surface
        let content = surface.contentView
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let title = NSTextField(labelWithString: "Ältere Stände")
        title.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        title.textColor = palette.textOnGlass.nsColor
        title.isSelectable = false
        title.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = palette.textOnGlassSecondary.nsColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.yieldToLayout()
        statusLabel.isSelectable = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        docView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutRows() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        previewContainer.wantsLayer = true
        previewContainer.layer?.cornerRadius = 12
        previewContainer.layer?.backgroundColor = palette.surface.cgColor
        previewContainer.layer?.borderWidth = 1
        previewContainer.layer?.borderColor = palette.borderSubtle.cgColor
        previewContainer.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = CustomButton(title: "Schließen", style: .pillNeutral, cornerRadius: 17) { [weak self] in
            self?.closeSheet()
        }
        closeBtn.horizontalPadding = 16
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        restoreButton.horizontalPadding = 16
        restoreButton.isEnabled = false
        restoreButton.translatesAutoresizingMaskIntoConstraints = false
        restoreButton.onClick = { [weak self] in self?.handleRestore() }

        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false

        for view in [title, statusLabel, retryButton, scrollView, previewContainer, closeBtn, restoreButton] {
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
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
            scrollView.widthAnchor.constraint(equalToConstant: 260),

            previewContainer.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: 14),
            previewContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            previewContainer.topAnchor.constraint(equalTo: scrollView.topAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),

            restoreButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            restoreButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            restoreButton.heightAnchor.constraint(equalToConstant: 34),

            closeBtn.trailingAnchor.constraint(equalTo: restoreButton.leadingAnchor, constant: -8),
            closeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            closeBtn.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func loadVersions() {
        statusLabel.stringValue = "Ältere Stände werden geladen…"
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
                    self.selectVersion(first.versionId)
                } else {
                    self.statusLabel.stringValue = "Für diese Mindmap sind noch keine älteren Stände gespeichert."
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
        for r in rowViews { r.removeFromSuperview() }
        rowViews.removeAll(keepingCapacity: true)

        if !versions.isEmpty {
            statusLabel.stringValue = "\(versions.count) gespeicherte Revision(en) (maximal die letzten 20 Stände)"
        }
        for ver in versions {
            let formattedDate = MindmapIdentifiers.formatGermanDateTime(ver.savedAt)
            let row = SheetListRow(
                title: "Revision \(ver.revision) · \(ver.nodeCount) Knoten",
                subtitle: formattedDate,
                isSelected: ver.versionId == selectedVersionId
            ) { [weak self] in
                self?.selectVersion(ver.versionId)
            }
            docView.addSubview(row)
            rowViews.append(row)
        }
        layoutRows()
    }

    private func selectVersion(_ versionId: String) {
        selectedVersionId = versionId
        selectedDocument = nil
        restoreButton.isEnabled = false
        retryButton.isHidden = true
        previewView?.removeFromSuperview()
        rebuildRows()

        state.fetchHistoryVersion(versionId: versionId) { [weak self] result in
            guard let self = self, self.selectedVersionId == versionId else { return }
            let doc: MindmapDocument
            switch result {
            case .success(let version): doc = version
            case .failure(let error):
                self.showProblem(error.userText("Dieser Stand konnte nicht geladen werden.")) { $0.selectVersion(versionId) }
                return
            }
            self.selectedDocument = doc
            self.restoreButton.isEnabled = true
            let preview = MindmapMiniPreviewView(document: doc, added: [], changed: [])
            preview.translatesAutoresizingMaskIntoConstraints = false
            self.previewContainer.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: self.previewContainer.leadingAnchor, constant: 10),
                preview.trailingAnchor.constraint(equalTo: self.previewContainer.trailingAnchor, constant: -10),
                preview.topAnchor.constraint(equalTo: self.previewContainer.topAnchor, constant: 10),
                preview.bottomAnchor.constraint(equalTo: self.previewContainer.bottomAnchor, constant: -10)
            ])
            self.previewView = preview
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
        for row in rowViews {
            row.frame = NSRect(x: 4, y: y, width: width - 8, height: 48)
            y += 53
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
        applyColors()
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
