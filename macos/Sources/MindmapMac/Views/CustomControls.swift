import AppKit
import MindmapCore
import QuartzCore

// MARK: - OverlayScrollView (matches paperless-mac/Views/OverlayScrollView.swift)

/// Keeps slim overlay scrollers even when a mouse is connected so scrollbars never steal content width.
final class OverlayScrollView: NSScrollView {
    /// Called once the clip view has its new size, so frame-based documents can follow it.
    /// (`layout()` of an outer view runs before the scroll view is resized.)
    var onResize: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        super.scrollerStyle = .overlay
        drawsBackground = false
        borderType = .noBorder
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var scrollerStyle: NSScroller.Style {
        get { return .overlay }
        set { super.scrollerStyle = .overlay }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { onResize?() }
    }
}

/// Flipped container for scroll view documents so content starts cleanly at the top edge.
final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - CustomButton (pure NSView, zero NSButtonCell Aqua artifacts!)

final class CustomButton: NSView {
    enum Style {
        case glassSubtle
        case glassAccent
        case glassDanger
        case pillNeutral
        case pillPrimary
        case pillDanger
        case rowItem
    }

    var style: Style {
        didSet {
            if style != oldValue { applyColors() }
        }
    }

    var isEnabled: Bool = true {
        didSet {
            guard isEnabled != oldValue else { return }
            alphaValue = isEnabled ? 1.0 : 0.38
            setAccessibilityEnabled(isEnabled)
            applyColors()
        }
    }

    var isActive: Bool = false {
        didSet {
            if isActive != oldValue {
                setAccessibilityValue(NSNumber(value: isActive ? 1 : 0))
                applyColors()
            }
        }
    }

    override var toolTip: String? {
        didSet {
            if toolTip != oldValue { applyTooltipAccessibility(toolTip) }
        }
    }

    var cornerRadius: CGFloat = 15 {
        didSet {
            layer?.cornerRadius = cornerRadius
            needsLayout = true
        }
    }

    var horizontalPadding: CGFloat = 12 {
        didSet {
            guard horizontalPadding != oldValue else { return }
            contentSizeChanged()
            needsLayout = true
        }
    }

    var fixedSize: NSSize? {
        didSet {
            guard fixedSize != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    var onClick: (() -> Void)?
    weak var target: AnyObject?
    var action: Selector?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var hasIcon = false
    private(set) var shownIcon: VectorIcon?
    private var titleText = ""
    private var titleWidth: CGFloat?
    private var iconSize: CGFloat = 15
    private var isHovered = false
    private var isPressed = false
    private var isKeyboardFocused = false
    private var trackingArea: NSTrackingArea?

    init(
        icon: VectorIcon? = nil,
        iconSize: CGFloat = 15,
        title: String? = nil,
        tooltip: String? = nil,
        style: Style = .glassSubtle,
        cornerRadius: CGFloat = 15,
        onClick: (() -> Void)? = nil
    ) {
        self.style = style
        self.iconSize = iconSize
        self.cornerRadius = cornerRadius
        self.onClick = onClick
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false

        iconView.imageScaling = .scaleNone
        iconView.isHidden = true
        addSubview(iconView)

        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.alignment = .center
        titleLabel.isSelectable = false
        titleLabel.isHidden = true
        addSubview(titleLabel)

        if let icon = icon {
            setIcon(icon, size: iconSize)
        }
        if let title = title {
            setTitle(title)
        }
        if let tooltip = tooltip {
            toolTip = tooltip
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityEnabled(isEnabled)
        if let tooltip = tooltip {
            applyTooltipAccessibility(tooltip)
        } else {
            setAccessibilityLabel(title ?? icon?.rawValue ?? "Schaltfläche")
        }
        applyColors()
    }

    private func applyTooltipAccessibility(_ tooltip: String?) {
        guard let tooltip = tooltip, !tooltip.isEmpty else { return }
        let parts = MindmapOperations.splitTooltip(tooltip)
        setAccessibilityLabel(parts.label)
        setAccessibilityHelp(parts.shortcut)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled && NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { isEnabled && NSApp.isFullKeyboardAccessEnabled }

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
        if isEnabled && event.keyCode == 49 { // Space activates focused button (S6-05)
            triggerAction()
            return
        }
        super.keyDown(with: event)
    }

    /// Labels and icons are plain subviews; without this they would swallow the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        triggerAction()
        return true
    }

    /// AppKit sends no `mouseExited` to a view that disappears below the pointer.
    override func viewDidHide() {
        super.viewDidHide()
        isHovered = false
        isPressed = false
        applyColors()
    }

    func setIcon(_ icon: VectorIcon?, size: CGFloat? = nil) {
        // Bars are updated on every click and every arrow key, nearly always with the same icons.
        guard icon != shownIcon || (size ?? iconSize) != iconSize else { return }
        shownIcon = icon
        let isSameSize = hasIcon == (icon != nil) && (size ?? iconSize) == iconSize
        if let size = size { iconSize = size }
        if let icon = icon {
            iconView.image = VectorIcons.image(icon, size: iconSize)
            iconView.isHidden = false
            hasIcon = true
        } else {
            iconView.image = nil
            iconView.isHidden = true
            hasIcon = false
        }
        if !isSameSize { contentSizeChanged() }
        needsLayout = true
        applyColors()
    }

    func setTitle(_ title: String, weight: NSFont.Weight? = nil, monospacedDigits: Bool = false) {
        let fontWeight = weight ?? defaultFontWeight()
        let fontSize: CGFloat = (style == .pillPrimary || style == .pillNeutral || style == .pillDanger) ? 13 : 12
        let font = monospacedDigits
            ? NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: fontWeight)
            : NSFont.systemFont(ofSize: fontSize, weight: fontWeight)
        guard title != titleText || font != titleLabel.font else { return }
        titleText = title
        titleWidth = nil
        titleLabel.font = font
        titleLabel.stringValue = title
        titleLabel.isHidden = title.isEmpty
        if toolTip == nil && !title.isEmpty {
            setAccessibilityLabel(title)
        }
        contentSizeChanged()
        needsLayout = true
        applyColors()
    }

    private func defaultFontWeight() -> NSFont.Weight {
        switch style {
        case .glassAccent, .pillPrimary, .pillDanger: return .semibold
        case .glassSubtle, .glassDanger, .pillNeutral, .rowItem: return .medium
        }
    }

    /// With a fixed size, neither text nor icon can move anything around the button.
    private func contentSizeChanged() {
        if fixedSize == nil { invalidateIntrinsicContentSize() }
    }

    private func measuredTitleWidth() -> CGFloat {
        guard !titleText.isEmpty else { return 0 }
        if let known = titleWidth { return known }
        let font = titleLabel.font ?? NSFont.systemFont(ofSize: 12.5, weight: defaultFontWeight())
        // +6 pt buffer accounts for NSTextFieldCell's internal 2 pt horizontal margins so labels never truncate with "…"
        let width = ceil((titleText as NSString).size(withAttributes: [.font: font]).width) + 6
        titleWidth = width
        return width
    }

    override var intrinsicContentSize: NSSize {
        if let fixed = fixedSize { return fixed }
        let hasText = !titleText.isEmpty
        let height: CGFloat
        switch style {
        case .pillPrimary, .pillNeutral, .pillDanger: height = 34
        case .rowItem: height = 30
        case .glassSubtle, .glassAccent, .glassDanger: height = 30
        }

        if hasIcon && hasText {
            let textW = measuredTitleWidth()
            return NSSize(width: horizontalPadding * 2 + iconSize + 6 + textW, height: height)
        } else if hasIcon {
            return NSSize(width: height, height: height)
        } else {
            let textW = measuredTitleWidth()
            return NSSize(width: max(36, textW + horizontalPadding * 2), height: height)
        }
    }

    override func layout() {
        super.layout()
        letOverflow()
        let hasText = !titleText.isEmpty
        let w = bounds.width
        let h = bounds.height

        if hasIcon && hasText {
            let textSize = titleLabel.intrinsicContentSize
            let textW = min(measuredTitleWidth(), max(10, w - horizontalPadding * 2 - iconSize - 6))
            let textH = ceil(textSize.height)
            if style == .rowItem {
                let startX = horizontalPadding
                iconView.frame = NSRect(x: startX, y: floor((h - iconSize) / 2), width: iconSize, height: iconSize)
                titleLabel.alignment = .left
                titleLabel.frame = NSRect(
                    x: startX + iconSize + 8,
                    y: floor((h - textH) / 2),
                    width: max(10, w - (startX + iconSize + 8) - horizontalPadding + 2),
                    height: textH
                )
            } else {
                let totalW = iconSize + 6 + textW
                let startX = max(4, floor((w - totalW) / 2))
                iconView.frame = NSRect(x: startX, y: floor((h - iconSize) / 2), width: iconSize, height: iconSize)
                titleLabel.alignment = .left
                titleLabel.frame = NSRect(x: startX + iconSize + 6, y: floor((h - textH) / 2), width: min(textW + 2, max(10, w - (startX + iconSize + 6) - 2)), height: textH)
            }
        } else if hasIcon {
            iconView.frame = NSRect(
                x: floor((w - iconSize) / 2),
                y: floor((h - iconSize) / 2),
                width: iconSize,
                height: iconSize
            )
        } else if hasText {
            let textSize = titleLabel.intrinsicContentSize
            let textH = ceil(textSize.height)
            titleLabel.alignment = (style == .rowItem) ? .left : .center
            let padX = max(2, horizontalPadding - 2)
            titleLabel.frame = NSRect(
                x: padX,
                y: floor((h - textH) / 2),
                width: max(8, w - padX * 2),
                height: textH
            )
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingArea { removeTrackingArea(area) }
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
        guard isEnabled else { return }
        isHovered = true
        applyColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        applyColors()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        applyColors()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        if inside != isPressed {
            isPressed = inside
            applyColors()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let shouldFire = isPressed && bounds.contains(pt)
        isPressed = false
        applyColors()
        if shouldFire {
            triggerAction()
        }
    }

    func triggerAction() {
        if let onClick = onClick {
            onClick()
        } else if let action = action {
            NSApp.sendAction(action, to: target, from: self)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        var bg = RGBAColor(0x000000, 0)
        var border: RGBAColor? = nil
        var fg = palette.textOnGlass

        switch style {
        case .glassSubtle, .rowItem:
            if isPressed || isActive {
                bg = palette.glassBtnActive
            } else if isHovered {
                bg = palette.glassBtnHover
            }
            fg = palette.textOnGlass

        case .glassDanger:
            if isPressed || isActive {
                bg = palette.glassBtnActive
            } else if isHovered {
                bg = palette.glassBtnHover
            }
            fg = palette.danger

        case .glassAccent:
            if isPressed {
                bg = palette.accentHover
            } else if isHovered {
                bg = palette.accentHover
            } else {
                bg = palette.accent
            }
            fg = palette.textOnAccent

        case .pillNeutral:
            if isPressed {
                bg = palette.pillHover
            } else if isHovered {
                bg = palette.pillHover
            } else {
                bg = palette.pill
            }
            border = palette.borderSubtle
            fg = palette.text

        case .pillPrimary:
            bg = (isPressed || isHovered) ? palette.accentHover : palette.accent
            fg = palette.textOnAccent

        case .pillDanger:
            bg = (isPressed || isHovered) ? palette.danger.withAlpha(0.86) : palette.danger
            fg = palette.textOnAccent
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = bg.cgColor
        if isKeyboardFocused {
            layer?.borderWidth = 2
            layer?.borderColor = palette.accentText.cgColor
        } else if let border = border {
            layer?.borderWidth = 1
            layer?.borderColor = border.cgColor
        } else {
            layer?.borderWidth = 0
        }
        CATransaction.commit()

        iconView.contentTintColor = fg.nsColor
        titleLabel.textColor = fg.nsColor
    }
}

// MARK: - CustomToggleSwitch (38x22 Pill Switch, replaces NSButton(checkboxWithTitle:))

final class CustomToggleSwitch: NSView {
    var isOn: Bool = false {
        didSet {
            if isOn != oldValue {
                updateAppearance(animated: true)
            }
        }
    }

    var isEnabled: Bool = true {
        didSet {
            guard isEnabled != oldValue else { return }
            alphaValue = isEnabled ? 1.0 : 0.38
            setAccessibilityEnabled(isEnabled)
        }
    }

    var onToggle: ((Bool) -> Void)?

    private let trackLayer = CALayer()
    private let knobLayer = CALayer()
    private let labelField = NSTextField(labelWithString: "")
    private var isKeyboardFocused = false

    private static let trackWidth: CGFloat = 38
    private static let trackHeight: CGFloat = 22
    private static let knobDiameter: CGFloat = 18

    init(title: String, isOn: Bool = false, onToggle: ((Bool) -> Void)? = nil) {
        self.isOn = isOn
        self.onToggle = onToggle
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = false

        trackLayer.stopImplicitAnimations()
        trackLayer.cornerRadius = Self.trackHeight / 2
        layer?.addSublayer(trackLayer)

        knobLayer.stopImplicitAnimations()
        knobLayer.cornerRadius = Self.knobDiameter / 2
        knobLayer.backgroundColor = NSColor.white.cgColor
        knobLayer.shadowColor = NSColor.black.cgColor
        knobLayer.shadowOpacity = 0.22
        knobLayer.shadowRadius = 2.0
        knobLayer.shadowOffset = CGSize(width: 0, height: -1)
        trackLayer.addSublayer(knobLayer)

        labelField.stringValue = title
        labelField.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        labelField.lineBreakMode = .byTruncatingTail
        labelField.isSelectable = false
        addSubview(labelField)

        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(title)
        updateAppearance(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { isEnabled && NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { isEnabled && NSApp.isFullKeyboardAccessEnabled }

    override func becomeFirstResponder() -> Bool {
        isKeyboardFocused = true
        updateAppearance(animated: false)
        return true
    }

    override func resignFirstResponder() -> Bool {
        isKeyboardFocused = false
        updateAppearance(animated: false)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if isEnabled && event.keyCode == 49 { // Space toggles switch (S6-05)
            toggle()
            return
        }
        super.keyDown(with: event)
    }

    /// Labels and icons are plain subviews; without this they would swallow the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        toggle()
        return true
    }

    override var intrinsicContentSize: NSSize {
        let textW = ceil(labelField.intrinsicContentSize.width)
        return NSSize(width: Self.trackWidth + 10 + textW, height: 24)
    }

    override func layout() {
        super.layout()
        letOverflow()
        let trackY = floor((bounds.height - Self.trackHeight) / 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = CGRect(x: 0, y: trackY, width: Self.trackWidth, height: Self.trackHeight)
        positionKnob()
        CATransaction.commit()

        let textH = ceil(labelField.intrinsicContentSize.height)
        labelField.frame = NSRect(
            x: Self.trackWidth + 10,
            y: floor((bounds.height - textH) / 2),
            width: max(20, bounds.width - Self.trackWidth - 10),
            height: textH
        )
    }

    private var didPressInside = false

    override func mouseDown(with event: NSEvent) {
        didPressInside = isEnabled
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard isEnabled, pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        toggle()
    }

    private func toggle() {
        isOn.toggle()
        onToggle?(isOn)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance(animated: false)
    }

    private func positionKnob() {
        let inset: CGFloat = 2
        let x = isOn ? (Self.trackWidth - Self.knobDiameter - inset) : inset
        knobLayer.frame = CGRect(x: x, y: inset, width: Self.knobDiameter, height: Self.knobDiameter)
    }

    private func updateAppearance(animated: Bool) {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        labelField.textColor = palette.textOnGlass.nsColor
        setAccessibilityValue(isOn ? 1 : 0)

        let bg = isOn ? palette.success : palette.borderControl.withAlpha(0.55)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || GlassEnvironment.isMotionReduced)
        CATransaction.setAnimationDuration(0.16)
        trackLayer.backgroundColor = bg.cgColor
        trackLayer.borderWidth = isKeyboardFocused ? 2.0 : 0
        trackLayer.borderColor = isKeyboardFocused ? palette.accentText.cgColor : nil
        positionKnob()
        CATransaction.commit()
    }
}

// MARK: - PaddedTextFieldBox (32 pt rounded field with focus ring, replaces raw NSTextField)

final class PaddedTextFieldBox: NSView, NSTextFieldDelegate {
    let textField = NSTextField()
    private let iconView = NSImageView()
    private let hasSearchIcon: Bool
    private var isFocused = false

    var onChange: ((String) -> Void)?
    var onCommit: ((String) -> Void)?
    /// Return key while typing, for dialogs whose default action is Return.
    var onReturn: (() -> Void)?
    /// Escape key while typing; without a handler the dialog closes as usual.
    var onEscape: (() -> Void)?
    /// Tab / Shift+Tab while typing (used in OutlineView for indent/outdent).
    var onTab: ((_ isShift: Bool) -> Void)?
    /// Arrow Up / Down while typing (used in search sheets for keyboard list navigation).
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?

    var stringValue: String {
        get { textField.stringValue }
        set { textField.stringValue = newValue }
    }

    var placeholderString: String? {
        get { textField.placeholderString }
        set { textField.placeholderString = newValue }
    }

    var isEnabled: Bool {
        get { textField.isEnabled }
        set {
            textField.isEnabled = newValue
            alphaValue = newValue ? 1.0 : 0.55
        }
    }

    var isOnGlass: Bool = false {
        didSet { applyColors() }
    }

    init(placeholder: String = "", showSearchIcon: Bool = false, isOnGlass: Bool = false) {
        self.hasSearchIcon = showSearchIcon
        self.isOnGlass = isOnGlass
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0

        if showSearchIcon {
            iconView.image = VectorIcons.image(.search, size: 13)
            iconView.imageScaling = .scaleNone
            addSubview(iconView)
        }

        textField.placeholderString = placeholder
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = NSFont.systemFont(ofSize: 13)
        textField.lineBreakMode = .byTruncatingTail
        textField.usesSingleLineMode = true
        textField.cell?.allowsUndo = true
        textField.delegate = self
        addSubview(textField)

        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 32)
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let fieldH: CGFloat = 18
        let fieldY = floor((h - fieldH) / 2)
        if hasSearchIcon {
            iconView.frame = NSRect(x: 10, y: floor((h - 13) / 2), width: 13, height: 13)
            textField.frame = NSRect(x: 28, y: fieldY, width: max(20, bounds.width - 38), height: fieldH)
        } else {
            textField.frame = NSRect(x: 10, y: fieldY, width: max(20, bounds.width - 20), height: fieldH)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled {
            window?.makeFirstResponder(textField)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let bg = isOnGlass ? palette.glassBtn : palette.surface
        layer?.backgroundColor = bg.cgColor
        layer?.borderWidth = isFocused ? 1.8 : 1.0
        layer?.borderColor = (isFocused ? palette.nodeSelectedRing : palette.borderSubtle).cgColor
        textField.textColor = (isOnGlass ? palette.textOnGlass : palette.text).nsColor
        iconView.contentTintColor = (isOnGlass ? palette.textOnGlassSecondary : palette.textSecondary).nsColor
    }

    /// Drops the running edit without `onCommit`, e.g. when the edited object has changed.
    func cancelEditing() {
        guard textField.currentEditor() != nil else { return }
        _ = textField.abortEditing()
        isFocused = false
        applyColors()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if let onReturn = onReturn, commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onReturn()
            return true
        }
        if let onEscape = onEscape, commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onEscape()
            return true
        }
        if let onTab = onTab, commandSelector == #selector(NSResponder.insertTab(_:)) {
            onTab(false)
            return true
        }
        if let onTab = onTab, commandSelector == #selector(NSResponder.insertBacktab(_:)) {
            onTab(true)
            return true
        }
        if let onMoveUp = onMoveUp, commandSelector == #selector(NSResponder.moveUp(_:)) {
            onMoveUp()
            return true
        }
        if let onMoveDown = onMoveDown, commandSelector == #selector(NSResponder.moveDown(_:)) {
            onMoveDown()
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
        // All fields of a window share one undo manager. The next one starts from scratch.
        window?.undoManager?.removeAllActions()
        onCommit?(textField.stringValue)
    }
}

// MARK: - ColorSwatchView (22 pt round branch color swatch, zero NSButton)

final class ColorSwatchView: NSView {
    let colorId: NodeColorId?
    var isSelected: Bool = false {
        didSet {
            if isSelected != oldValue { needsDisplay = true }
        }
    }
    var isEnabled: Bool = true {
        didSet {
            guard isEnabled != oldValue else { return }
            alphaValue = isEnabled ? 1.0 : 0.38
            setAccessibilityEnabled(isEnabled)
        }
    }
    var onSelect: ((NodeColorId?) -> Void)?

    init(colorId: NodeColorId?, onSelect: ((NodeColorId?) -> Void)? = nil) {
        self.colorId = colorId
        self.onSelect = onSelect
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        wantsLayer = true
        toolTip = colorId?.displayName ?? "Keine Farbe"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(colorId?.displayName ?? "Keine Farbe")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onSelect?(colorId)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let circleRect = bounds.insetBy(dx: 3, dy: 3)

        if let c = colorId {
            let tokens = MindmapTheme.branchTokens(for: c, appearance: effectiveAppearance)
            ctx.setFillColor(tokens.line.cgColor)
            ctx.fillEllipse(in: circleRect)
        } else {
            ctx.setFillColor(palette.surface.cgColor)
            ctx.fillEllipse(in: circleRect)
            ctx.setStrokeColor(palette.borderMedium.cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: circleRect)
            // Subtle diagonal line indicating "no color"
            ctx.setStrokeColor(palette.textSecondary.cgColor)
            ctx.setLineWidth(1.1)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: circleRect.minX + 3, y: circleRect.minY + 3))
            ctx.addLine(to: CGPoint(x: circleRect.maxX - 3, y: circleRect.maxY - 3))
            ctx.strokePath()
        }

        if isSelected {
            ctx.setStrokeColor(palette.nodeSelectedRing.cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: bounds.insetBy(dx: 1, dy: 1))
        }
    }

    private var didPressInside = false

    override func mouseDown(with event: NSEvent) {
        didPressInside = isEnabled
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = didPressInside
        didPressInside = false
        guard isEnabled, pressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect?(colorId)
        }
    }
}

// MARK: - WindowButtonsView & WindowDragView (matches paperless-mac/Views/WindowButtonsView.swift)

final class WindowButtonsView: NSView {
    static let size = NSSize(width: 52, height: 14)

    private let buttons = TrafficLightDot.Kind.allCases.map { TrafficLightDot(kind: $0) }
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(origin: frameRect.origin, size: Self.size))
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(index) * 20, y: 1, width: 12, height: 12)
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var intrinsicContentSize: NSSize { Self.size }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard let window = window else { return }
        for name in [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didResignMainNotification
        ] {
            center.addObserver(self, selector: #selector(redrawButtons), name: name, object: window)
        }
        redrawButtons()
    }

    override func mouseEntered(with event: NSEvent) {
        buttons.forEach { $0.showsSymbol = true }
    }

    override func mouseExited(with event: NSEvent) {
        buttons.forEach { $0.showsSymbol = false }
    }

    @objc private func redrawButtons() {
        buttons.forEach { $0.needsDisplay = true }
    }
}

private final class TrafficLightDot: NSView {
    enum Kind: CaseIterable {
        case close, minimize, zoom
    }

    var showsSymbol = false {
        didSet { needsDisplay = true }
    }

    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    private let kind: Kind

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        switch kind {
        case .close:
            setAccessibilitySubrole(.closeButton)
            setAccessibilityLabel("Fenster schließen")
        case .minimize:
            setAccessibilitySubrole(.minimizeButton)
            setAccessibilityLabel("Im Dock ablegen")
        case .zoom:
            setAccessibilitySubrole(.fullScreenButton)
            setAccessibilityLabel("Vollbild")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        isPressed = false
        guard inside else { return }
        perform(zoomOnly: event.modifierFlags.contains(.option))
    }

    override func accessibilityPerformPress() -> Bool {
        perform(zoomOnly: false)
        return true
    }

    private func perform(zoomOnly: Bool) {
        switch kind {
        case .close:
            window?.performClose(nil)
        case .minimize:
            window?.performMiniaturize(nil)
        case .zoom:
            if zoomOnly {
                window?.performZoom(nil)
            } else {
                window?.toggleFullScreen(nil)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.25, dy: 0.25))
        let isActive = window?.isKeyWindow == true || window?.isMainWindow == true || showsSymbol
        let palette = MindmapTheme.palette(for: effectiveAppearance)

        let fill: NSColor
        if isActive {
            switch kind {
            case .close: fill = NSColor(srgbRed: 1.0, green: 0.37, blue: 0.34, alpha: 1)
            case .minimize: fill = NSColor(srgbRed: 1.0, green: 0.74, blue: 0.18, alpha: 1)
            case .zoom: fill = NSColor(srgbRed: 0.16, green: 0.79, blue: 0.26, alpha: 1)
            }
        } else {
            fill = palette.borderStrong.nsColor
        }
        fill.setFill()
        circle.fill()

        if isPressed {
            NSColor(white: 0, alpha: 0.25).setFill()
            circle.fill()
        }

        if showsSymbol {
            drawSymbol()
        }
    }

    private func drawSymbol() {
        let color = NSColor(white: 0, alpha: 0.55)
        color.setStroke()
        color.setFill()
        let path = NSBezierPath()
        path.lineWidth = 1.2
        path.lineCapStyle = .round
        switch kind {
        case .close:
            path.move(to: NSPoint(x: 4, y: 4)); path.line(to: NSPoint(x: 8, y: 8))
            path.move(to: NSPoint(x: 4, y: 8)); path.line(to: NSPoint(x: 8, y: 4))
            path.stroke()
        case .minimize:
            path.move(to: NSPoint(x: 3.2, y: 6)); path.line(to: NSPoint(x: 8.8, y: 6))
            path.stroke()
        case .zoom:
            path.move(to: NSPoint(x: 3.4, y: 4.6)); path.line(to: NSPoint(x: 3.4, y: 8.6))
            path.line(to: NSPoint(x: 7.4, y: 8.6)); path.close()
            path.move(to: NSPoint(x: 8.6, y: 7.4)); path.line(to: NSPoint(x: 8.6, y: 3.4))
            path.line(to: NSPoint(x: 4.6, y: 3.4)); path.close()
            path.fill()
        }
    }
}

extension NSView {
    /// Long texts and big images give way to the given size. With the default priority (750) their
    /// intrinsic size beats the window size (500) and AppKit enlarges the whole sheet.
    func yieldToLayout() {
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            if self is NSTextField && axis == .vertical { continue }
            setContentCompressionResistancePriority(.defaultLow, for: axis)
            setContentHuggingPriority(.defaultLow, for: axis)
        }
    }
}

extension NSWindow {
    func hideSystemButtons(_ isHidden: Bool) {
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(type)?.isHidden = isHidden
        }
    }

    func handleTitleBarMouseDown(_ event: NSEvent) {
        guard event.clickCount == 2 else {
            performDrag(with: event)
            return
        }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": break
        case "Minimize": performMiniaturize(nil)
        default: performZoom(nil)
        }
    }
}

final class WindowDragView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.handleTitleBarMouseDown(event)
    }
}

// MARK: - CustomDialogPanel & Sheet Surface (matches paperless-mac/Views/DialogParts.swift)

/// Borderless, transparent glass dialog panel with Return/Escape handling and `hideSystemGround()`.
final class CustomDialogPanel: NSPanel {
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?
    /// ⌘↩, also while a control inside has the keyboard.
    var onCommandReturn: (() -> Void)?
    /// Left/Right arrows (e.g. Lightbox prev/next image).
    var onLeftArrow: (() -> Void)?
    var onRightArrow: (() -> Void)?

    override var canBecomeKey: Bool { true }

    init(size: NSSize, title: String) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.title = title
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = false
        hidesOnDeactivate = false
        autorecalculatesKeyViewLoop = true
    }

    func beginAsSheet(of host: NSWindow, completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
        host.beginSheet(self, completionHandler: completion)
        hideSystemGround()
    }

    override func becomeKey() {
        super.becomeKey()
        if isSheet { hideSystemGround() }
    }

    private func hideSystemGround() {
        guard let content = contentView, let frame = content.superview else { return }
        let grounds = frame.subviews.filter { $0 !== content && $0 is NSVisualEffectView && !$0.isHidden }
        guard !grounds.isEmpty else { return }
        grounds.forEach { $0.isHidden = true }
        invalidateShadow()
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    /// Asked before the main menu, which has its own command for ⌘↩.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if let action = onCommandReturn, flags == .command, event.keyCode == 36 || event.keyCode == 76 {
            action()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:
            onConfirm?()
        case 53:
            cancelOperation(nil)
        case 123:
            if let onLeftArrow = onLeftArrow { onLeftArrow() } else { super.keyDown(with: event) }
        case 124:
            if let onRightArrow = onRightArrow { onRightArrow() } else { super.keyDown(with: event) }
        default:
            super.keyDown(with: event)
        }
    }
}

/// Opaque card view inside dialogs whose surface and border colors update live on light/dark changes.
final class DynamicSurfaceCardView: NSView {
    init(cornerRadius: CGFloat = 12) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = palette.surface.cgColor
        layer?.borderColor = palette.borderSubtle.cgColor
    }
}

/// Root glass surface for all modal sheets (rounded 24 pt, `.sheet` material, `.behindWindow`).
final class CustomDialogSurface: NSView {
    let glass = GlassSurfaceView(
        kind: .sheet,
        blending: .behindWindow,
        shadow: .floating,
        cornerRadius: DesignMetrics.radiusDialog,
        clipsEdgeToBounds: true
    )

    var contentView: NSView { glass.contentContainer }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}
