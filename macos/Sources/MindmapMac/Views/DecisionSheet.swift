import AppKit
import MindmapCore

/// Question with more than one way out (DESIGN.md §8.1). Return takes the last choice, so that one must
/// never throw anything away. Esc and the button on the left leave everything as it is.
final class DecisionSheetController: NSWindowController {
    struct Choice {
        let title: String
        var style: CustomButton.Style = .pillNeutral
        /// The dialog stays open until `close()`, so that an attempt that failed can be repeated.
        let run: (DecisionSheetController) -> Void
    }

    private static let size = NSSize(width: 480, height: 196)

    private let messageLabel: NSTextField
    private var buttons: [CustomButton] = []
    private let onClose: () -> Void

    /// `onClose` runs whenever the dialog is gone, `onLater` only if nothing was chosen.
    init(
        title: String,
        message: String,
        laterTitle: String = "Später",
        choices: [Choice],
        onLater: @escaping () -> Void = {},
        onClose: @escaping () -> Void
    ) {
        self.onClose = onClose
        messageLabel = NSTextField(wrappingLabelWithString: message)
        let panel = CustomDialogPanel(size: Self.size, title: title)
        super.init(window: panel)

        let surface = CustomDialogSurface(frame: NSRect(origin: .zero, size: Self.size))
        panel.contentView = surface
        let content = surface.contentView
        let palette = MindmapTheme.palette(for: content.effectiveAppearance)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        titleLabel.textColor = palette.textOnGlass.nsColor
        messageLabel.font = NSFont.systemFont(ofSize: 13)
        messageLabel.textColor = palette.textOnGlassSecondary.nsColor
        for label in [titleLabel, messageLabel] {
            label.isSelectable = false
            label.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(label)
        }

        let later = CustomButton(title: laterTitle, style: .glassSubtle, cornerRadius: 17) { [weak self] in
            self?.close()
            onLater()
        }
        let choiceButtons = choices.map { choice in
            CustomButton(title: choice.title, style: choice.style, cornerRadius: 17) { [weak self] in
                self.map(choice.run)
            }
        }
        buttons = [later] + choiceButtons
        for button in buttons {
            button.horizontalPadding = 14
            button.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(button)
            NSLayoutConstraint.activate([
                button.heightAnchor.constraint(equalToConstant: 34),
                button.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
            ])
        }
        var next = content.trailingAnchor
        var gap: CGFloat = -24
        for button in choiceButtons.reversed() {
            button.trailingAnchor.constraint(equalTo: next, constant: gap).isActive = true
            next = button.leadingAnchor
            gap = -8
        }

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            messageLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            messageLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            messageLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            later.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24)
        ])

        panel.onConfirm = { [weak self] in self?.press(self?.buttons.last) }
        panel.onCancel = { [weak self] in self?.press(self?.buttons.first) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func present(from host: NSWindow) {
        (window as? CustomDialogPanel)?.beginAsSheet(of: host)
    }

    private func press(_ button: CustomButton?) {
        guard let button = button, button.isEnabled else { return }
        button.triggerAction()
    }

    /// Locks the buttons during an attempt. A problem takes the place of the text, so nothing moves.
    func setBusy(_ busy: Bool, problem: String? = nil) {
        buttons.forEach { $0.isEnabled = !busy }
        if let problem = problem {
            messageLabel.stringValue = problem
            messageLabel.textColor = MindmapTheme.palette(for: messageLabel.effectiveAppearance).textOnGlass.nsColor
        }
    }

    override func close() {
        if let win = window, let parent = win.sheetParent {
            parent.endSheet(win)
        } else {
            window?.close()
        }
        onClose()
    }
}
