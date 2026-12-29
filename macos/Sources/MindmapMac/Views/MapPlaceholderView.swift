import AppKit
import MindmapCore

/// Takes the place of the map while none is open (DESIGN.md §8.4a): loading, a problem, or deleted.
final class MapPlaceholderView: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let button = CustomButton(title: "", style: .pillNeutral, cornerRadius: 17)
    private var showLoading: DispatchWorkItem?
    private var shownText: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true

        label.font = NSFont.systemFont(ofSize: 14)
        label.alignment = .center
        label.isSelectable = false
        label.preferredMaxLayoutWidth = 340
        button.horizontalPadding = 16
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let stack = NSStackView(views: [label, button])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = palette.canvas.cgColor
        label.textColor = palette.textSecondary.nsColor
    }

    func hide() {
        showLoading?.cancel()
        showLoading = nil
        shownText = nil
        isHidden = true
    }

    /// Most maps are there at once, so "Lädt…" only appears after 400 ms.
    func showLoadingText() {
        guard showLoading == nil else { return }
        show(text: "", buttonTitle: nil, action: nil)
        let work = DispatchWorkItem { [weak self] in self?.label.stringValue = "Lädt…" }
        showLoading = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func show(text: String, buttonTitle: String?, action: (() -> Void)?) {
        button.onClick = action
        isHidden = false
        guard text != shownText else { return }
        shownText = text
        showLoading?.cancel()
        showLoading = nil
        label.stringValue = text
        button.isHidden = buttonTitle == nil
        if let title = buttonTitle { button.setTitle(title) }
    }
}
