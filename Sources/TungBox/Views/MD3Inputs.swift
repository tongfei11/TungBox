import AppKit
import Foundation

// MARK: - MD3 Text Field

final class MD3TextFieldCell: NSTextFieldCell {
    var textInsets = NSEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var newRect = super.drawingRect(forBounds: rect)
        newRect.origin.x += textInsets.left
        newRect.origin.y += textInsets.top
        newRect.size.width -= (textInsets.left + textInsets.right)
        newRect.size.height -= (textInsets.top + textInsets.bottom)
        return newRect
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        drawingRect(forBounds: rect)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate anObject: Any?, start selStart: Int, length selLength: Int) {
        let insetRect = drawingRect(forBounds: rect)
        super.select(withFrame: insetRect, in: controlView, editor: textObj, delegate: anObject, start: selStart, length: selLength)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate anObject: Any?, event: NSEvent?) {
        let insetRect = drawingRect(forBounds: rect)
        super.edit(withFrame: insetRect, in: controlView, editor: textObj, delegate: anObject, event: event)
    }
}

final class MD3TextField: NSTextField, MD3Themeable {
    // The custom rounded border occupies the entire frame; drop AppKit's default
    // horizontal alignmentRectInsets (2pt) so borders are never clipped by containers.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override class var cellClass: AnyClass? {
        get { MD3TextFieldCell.self }
        set {}
    }

    convenience init() {
        self.init(frame: .zero)
    }

    convenience init(string: String) {
        self.init(frame: .zero)
        self.stringValue = string
    }

    override var placeholderString: String? {
        didSet {
            updatePlaceholder()
        }
    }

    private func updatePlaceholder() {
        guard let placeholder = placeholderString else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: MD3.onSurfaceVariant.withAlphaComponent(0.6),
            .font: self.font ?? NSFont.systemFont(ofSize: 13)
        ]
        self.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: attrs)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private var isHovered = false {
        didSet { needsDisplay = true }
    }
    private var trackingArea: NSTrackingArea?

    private func setup() {
        self.wantsLayer = true
        self.focusRingType = .none
        self.isBezeled = false
        self.drawsBackground = false
        self.font = .systemFont(ofSize: 13)
        self.usesSingleLineMode = true
        self.cell?.isScrollable = true
        self.cell?.wraps = false

        NotificationCenter.default.addObserver(self, selector: #selector(textFocusDidChange), name: NSControl.textDidBeginEditingNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(textFocusDidChange), name: NSControl.textDidEndEditingNotification, object: self)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            if let editor = currentEditor() as? NSTextView {
                editor.insertionPointColor = MD3.primary
                editor.textColor = MD3.onSurface
            }
            needsDisplay = true
        }
        return accepted
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, !isBlockedByMD3Dialog else { return }
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    @objc private func textFocusDidChange() {
        if let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = MD3.primary
            editor.textColor = MD3.onSurface
        }
        self.needsDisplay = true
    }

    var isFocused: Bool {
        if let window = self.window,
           let currentEditor = self.currentEditor(),
           window.firstResponder == currentEditor {
            return true
        }
        return false
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        self.layer?.cornerRadius = 10
        if !isEnabled {
            self.layer?.borderWidth = 0
            self.layer?.borderColor = NSColor.clear.cgColor
            self.layer?.backgroundColor = MD3.onSurface.withAlphaComponent(0.06).cgColor
            self.textColor = MD3.onSurface.withAlphaComponent(0.38)
            return
        }
        if isFocused {
            self.layer?.borderWidth = 2.0
            self.layer?.borderColor = MD3.primary.cgColor
            self.layer?.backgroundColor = (MD3.isDark ? MD3.surfaceContainer : MD3.surface).cgColor
        } else {
            let baseBg = MD3.surfaceContainerHigh
            let bg = isHovered ? baseBg.applyingMD3StateLayer(tint: MD3.onSurface, opacity: 0.06) : baseBg
            self.layer?.borderWidth = 0
            self.layer?.borderColor = NSColor.clear.cgColor
            self.layer?.backgroundColor = bg.cgColor
        }
        self.textColor = MD3.onSurface
    }

    func themeChanged() {
        updatePlaceholder()
        if let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = MD3.primary
            editor.textColor = MD3.onSurface
        }
        self.needsDisplay = true
    }
}
// MARK: - MD3 Segmented Control

final class MD3PillView: NSView, MD3Themeable {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = MD3.primary.cgColor
        layer?.shadowColor = MD3.primary.cgColor
        layer?.shadowOpacity = MD3.isDark ? 0.30 : 0.22
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -1)
    }

    func themeChanged() {
        self.needsDisplay = true
    }
}

final class MD3SegmentedControl: NSView, MD3Themeable {
    private let stackView = NSStackView()
    private var buttons: [MD3Button] = []
    private let slidingPill = MD3PillView()

    var items: [String] = [] {
        didSet { setupSegments() }
    }

    var selectedSegment: Int = 0 {
        didSet { updateSelection(animated: true) }
    }

    var customFontSize: CGFloat? {
        didSet { buttons.forEach { $0.customFontSize = customFontSize } }
    }

    var selectionInset: CGFloat = 4 {
        didSet { needsLayout = true }
    }

    var target: AnyObject?
    var action: Selector?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.borderWidth = 1

        addSubview(slidingPill)

        stackView.orientation = .horizontal
        stackView.spacing = 0
        stackView.distribution = .fillEqually
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackView.topAnchor.constraint(equalTo: topAnchor),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        updateLayer()
    }

    override func layout() {
        stackView.layoutSubtreeIfNeeded()
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        slidingPill.layer?.cornerRadius = max(0, bounds.height / 2 - selectionInset)
        updateSelection(animated: false)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        super.updateLayer()
        layer?.borderColor = NSColor.clear.cgColor
        layer?.borderWidth = 0
        layer?.backgroundColor = MD3.surfaceContainerHigh.cgColor
    }

    private func setupSegments() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons.removeAll()

        for (index, item) in items.enumerated() {
            let button = MD3Button()
            button.title = item
            button.tag = index
            button.target = self
            button.action = #selector(segmentClicked(_:))
            button.style = .segment
            button.customFontSize = customFontSize
            button.state = (index == selectedSegment) ? .on : .off
            stackView.addArrangedSubview(button)
            buttons.append(button)
        }

        updateSelection(animated: false)
    }

    @objc private func segmentClicked(_ sender: MD3Button) {
        selectedSegment = sender.tag
        if let target = target, let action = action {
            NSApplication.shared.sendAction(action, to: target, from: self)
        }
    }

    private func updateSelection(animated: Bool) {
        for button in buttons {
            let isSelected = button.tag == selectedSegment
            button.state = isSelected ? .on : .off
        }

        guard !buttons.isEmpty, selectedSegment < buttons.count else { return }

        let targetButton = buttons[selectedSegment]
        let inset = selectionInset
        let targetFrame = convert(targetButton.bounds, from: targetButton).insetBy(dx: inset, dy: inset)

        if targetFrame.width <= 0 || targetFrame.height <= 0 { return }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.0, 0.0, 1.0)
                slidingPill.animator().frame = targetFrame
            }
        } else {
            slidingPill.frame = targetFrame
        }
    }

    func themeChanged() {
        updateLayer()
        slidingPill.themeChanged()
        for button in buttons {
            button.themeChanged()
        }
    }
}
// MARK: - MD3 Switch
final class MD3Switch: NSControl, MD3Themeable {
    private let track = NSView()
    private let thumbHalo = NSView()
    private let thumb = NSView()
    private let checkIcon = NSImageView()
    private var isHovered = false {
        didSet { updateVisuals(animated: true) }
    }
    private var isPressed = false {
        didSet { updateVisuals(animated: true) }
    }
    private var trackingArea: NSTrackingArea?

    private var suppressNextAnimation = false

    var isOn: Bool = false {
        didSet {
            let animate = !suppressNextAnimation
            suppressNextAnimation = false
            guard oldValue != isOn else { return }
            updateVisuals(animated: animate)
        }
    }

    func setOn(_ on: Bool, animated: Bool) {
        guard isOn != on else { return }
        if !animated {
            suppressNextAnimation = true
        }
        isOn = on
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            updateVisuals(animated: false)
            window?.invalidateCursorRects(for: self)
        }
    }

    private var thumbLeadingConstraint: NSLayoutConstraint?
    private var thumbWidthConstraint: NSLayoutConstraint?
    private var thumbHeightConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = false

        track.wantsLayer = true
        track.layer?.cornerRadius = 14
        track.translatesAutoresizingMaskIntoConstraints = false
        addSubview(track)

        thumbHalo.wantsLayer = true
        thumbHalo.layer?.cornerRadius = 16
        thumbHalo.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumbHalo)

        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 7
        thumb.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumb)

        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        checkIcon.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        checkIcon.imageScaling = .scaleProportionallyDown
        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        thumb.addSubview(checkIcon)

        let widthC = thumb.widthAnchor.constraint(equalToConstant: 14)
        let heightC = thumb.heightAnchor.constraint(equalToConstant: 14)
        let leadingC = thumb.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7)
        thumbWidthConstraint = widthC
        thumbHeightConstraint = heightC
        thumbLeadingConstraint = leadingC

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 52),
            heightAnchor.constraint(equalToConstant: 28),

            track.leadingAnchor.constraint(equalTo: leadingAnchor),
            track.trailingAnchor.constraint(equalTo: trailingAnchor),
            track.topAnchor.constraint(equalTo: topAnchor),
            track.bottomAnchor.constraint(equalTo: bottomAnchor),

            thumb.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthC,
            heightC,
            leadingC,

            thumbHalo.centerXAnchor.constraint(equalTo: thumb.centerXAnchor),
            thumbHalo.centerYAnchor.constraint(equalTo: thumb.centerYAnchor),
            thumbHalo.widthAnchor.constraint(equalToConstant: 32),
            thumbHalo.heightAnchor.constraint(equalToConstant: 32),

            checkIcon.centerXAnchor.constraint(equalTo: thumb.centerXAnchor),
            checkIcon.centerYAnchor.constraint(equalTo: thumb.centerYAnchor),
            checkIcon.widthAnchor.constraint(equalToConstant: 11),
            checkIcon.heightAnchor.constraint(equalToConstant: 11)
        ])

        updateVisuals(animated: false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        guard isEnabled, !isBlockedByMD3Dialog else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, !isBlockedByMD3Dialog else { return }
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
    }

    // The track and thumb only draw. Route their complete hit area to the control
    // and handle mouse-up directly, without gesture recognition or event-loop waits.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !isBlockedByMD3Dialog,
              bounds.contains(convert(point, from: superview)) else { return nil }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        isEnabled && !isBlockedByMD3Dialog
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        isPressed = isEnabled && !isBlockedByMD3Dialog
            && bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        defer { isPressed = false }
        guard wasPressed, isEnabled, !isBlockedByMD3Dialog,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        isOn.toggle()
        sendAction(action, to: target)
    }

    private func updateVisuals(animated: Bool) {
        let thumbHeight: CGFloat = isOn ? 22 : 18
        let thumbWidth: CGFloat = (isPressed && isEnabled) ? (isOn ? 26 : 22) : thumbHeight
        let targetLeading: CGFloat = isOn ? (52 - thumbWidth - 3) : 5

        let trackColor: NSColor
        let thumbColor: NSColor
        let haloColor: NSColor
        let iconTint: NSColor

        if !isEnabled {
            trackColor = MD3.onSurface.withAlphaComponent(0.10)
            thumbColor = isOn ? MD3.surface : MD3.onSurface.withAlphaComponent(0.32)
            haloColor = .clear
            iconTint = MD3.onSurface.withAlphaComponent(0.32)
        } else if isOn {
            trackColor = MD3.primary
            thumbColor = (isHovered || isPressed) ? MD3.primaryContainer : MD3.onPrimary
            haloColor = isPressed ? MD3.primary.withAlphaComponent(0.16) : (isHovered ? MD3.primary.withAlphaComponent(0.10) : .clear)
            iconTint = isHovered ? MD3.onPrimaryContainer : MD3.primary
        } else {
            trackColor = MD3.isDark
                ? MD3.surfaceContainerHighest
                : MD3.onSurface.withAlphaComponent(0.13)
            thumbColor = MD3.isDark
                ? MD3.onSurfaceVariant
                : MD3.onSurfaceVariant.withAlphaComponent(isHovered ? 0.92 : 0.78)
            haloColor = isPressed ? MD3.onSurface.withAlphaComponent(0.10) : (isHovered ? MD3.onSurface.withAlphaComponent(0.06) : .clear)
            iconTint = .clear
        }

        checkIcon.contentTintColor = iconTint
        track.layer?.borderWidth = 0
        thumbHalo.layer?.backgroundColor = haloColor.cgColor
        thumb.layer?.shadowColor = NSColor.black.cgColor
        thumb.layer?.shadowOpacity = (isOn && isEnabled) ? 0.16 : 0.08
        thumb.layer?.shadowRadius = 2.5
        thumb.layer?.shadowOffset = CGSize(width: 0, height: -1)

        let applyLayout = {
            self.thumbLeadingConstraint?.constant = targetLeading
            self.thumbWidthConstraint?.constant = thumbWidth
            self.thumbHeightConstraint?.constant = thumbHeight
            self.thumb.layer?.cornerRadius = thumbHeight / 2
            self.track.layer?.backgroundColor = trackColor.cgColor
            self.thumb.layer?.backgroundColor = thumbColor.cgColor
            self.checkIcon.alphaValue = self.isOn ? 1.0 : 0.0
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = MD3Motion.emphasizedDecelerate
                self.thumbLeadingConstraint?.animator().constant = targetLeading
                self.thumbWidthConstraint?.animator().constant = thumbWidth
                self.thumbHeightConstraint?.animator().constant = thumbHeight
                self.thumb.layer?.cornerRadius = thumbHeight / 2
                self.track.animator().layer?.backgroundColor = trackColor.cgColor
                self.thumb.animator().layer?.backgroundColor = thumbColor.cgColor
                self.checkIcon.animator().alphaValue = self.isOn ? 1.0 : 0.0
            }
        } else {
            applyLayout()
        }
    }

    func themeChanged() {
        updateVisuals(animated: false)
    }
}
// MARK: - MD3 Checkbox

final class MD3Checkbox: NSControl, MD3Themeable {
    var accentColor: NSColor? { didSet { updateColors() } }
    var title: String = "" {
        didSet {
            labelField.stringValue = title
            invalidateIntrinsicContentSize()
        }
    }

    var isChecked: Bool = false {
        didSet {
            updateColors()
        }
    }

    override var isEnabled: Bool {
        didSet {
            updateColors()
        }
    }

    private let stateLayerView = NSView()
    private let boxView = NSView()
    private let checkIcon = NSImageView()
    private let labelField = NSTextField(labelWithString: "")

    private var isHovered = false {
        didSet {
            updateColors()
        }
    }

    private var isPressed = false {
        didSet {
            updateColors()
        }
    }

    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        translatesAutoresizingMaskIntoConstraints = false
        setup()
    }

    override var intrinsicContentSize: NSSize {
        if title.isEmpty {
            return NSSize(width: 20, height: 24)
        }
        let labelSize = labelField.intrinsicContentSize
        return NSSize(width: 18 + 8 + labelSize.width, height: 24)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea {
            removeTrackingArea(old)
        }
        let opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        let newArea = NSTrackingArea(rect: bounds, options: opts, owner: self, userInfo: nil)
        addTrackingArea(newArea)
        trackingArea = newArea
    }

    override func resetCursorRects() {
        guard isEnabled, !isBlockedByMD3Dialog else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isBlockedByMD3Dialog else { return }

        guard isEnabled else { return }
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = false
        isPressed = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        isChecked.toggle()
        if isChecked {
            MD3Motion.animatePopIn(checkIcon, fromScale: 0.3)
        }
        sendAction(action, to: target)
        isPressed = false
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = false

        stateLayerView.wantsLayer = true
        stateLayerView.layer?.cornerRadius = 14
        stateLayerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stateLayerView)

        boxView.wantsLayer = true
        boxView.layer?.cornerRadius = 3
        boxView.layer?.borderWidth = 2
        boxView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(boxView)

        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        checkIcon.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        checkIcon.imageScaling = .scaleProportionallyDown
        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        boxView.addSubview(checkIcon)

        labelField.font = .systemFont(ofSize: 13)
        labelField.lineBreakMode = .byTruncatingTail
        labelField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labelField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labelField)

        NSLayoutConstraint.activate([
            boxView.leadingAnchor.constraint(equalTo: leadingAnchor),
            boxView.centerYAnchor.constraint(equalTo: centerYAnchor),
            boxView.widthAnchor.constraint(equalToConstant: 18),
            boxView.heightAnchor.constraint(equalToConstant: 18),

            stateLayerView.centerXAnchor.constraint(equalTo: boxView.centerXAnchor),
            stateLayerView.centerYAnchor.constraint(equalTo: boxView.centerYAnchor),
            stateLayerView.widthAnchor.constraint(equalToConstant: 28),
            stateLayerView.heightAnchor.constraint(equalToConstant: 28),

            checkIcon.centerXAnchor.constraint(equalTo: boxView.centerXAnchor),
            checkIcon.centerYAnchor.constraint(equalTo: boxView.centerYAnchor),
            checkIcon.widthAnchor.constraint(equalToConstant: 12),
            checkIcon.heightAnchor.constraint(equalToConstant: 12),

            labelField.leadingAnchor.constraint(equalTo: boxView.trailingAnchor, constant: 8),
            labelField.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

            heightAnchor.constraint(equalToConstant: 24)
        ])

        updateColors()
    }

    func updateColors() {
        if isEnabled {
            alphaValue = 1.0
            let activeColor = accentColor ?? MD3.primary
            if isChecked {
                boxView.layer?.backgroundColor = activeColor.cgColor
                boxView.layer?.borderColor = activeColor.cgColor
                checkIcon.isHidden = false
                checkIcon.contentTintColor = accentColor == nil ? MD3.onPrimary : (MD3.isDark ? .black : .white)
                stateLayerView.layer?.backgroundColor = isPressed
                    ? activeColor.withAlphaComponent(0.14).cgColor
                    : (isHovered ? activeColor.withAlphaComponent(0.10).cgColor : NSColor.clear.cgColor)
            } else {
                boxView.layer?.backgroundColor = NSColor.clear.cgColor
                boxView.layer?.borderColor = (accentColor ?? (isHovered ? MD3.onSurface : MD3.onSurfaceVariant)).cgColor
                checkIcon.isHidden = true
                stateLayerView.layer?.backgroundColor = isPressed
                    ? MD3.onSurface.withAlphaComponent(0.12).cgColor
                    : (isHovered ? MD3.onSurface.withAlphaComponent(0.08).cgColor : NSColor.clear.cgColor)
            }
            labelField.textColor = accentColor ?? MD3.onSurface
        } else {
            alphaValue = 0.38
            stateLayerView.layer?.backgroundColor = NSColor.clear.cgColor
            if isChecked {
                boxView.layer?.backgroundColor = MD3.onSurface.withAlphaComponent(0.12).cgColor
                boxView.layer?.borderColor = NSColor.clear.cgColor
                checkIcon.isHidden = false
                checkIcon.contentTintColor = MD3.onSurface.withAlphaComponent(0.38)
            } else {
                boxView.layer?.backgroundColor = NSColor.clear.cgColor
                boxView.layer?.borderColor = MD3.onSurface.withAlphaComponent(0.12).cgColor
                checkIcon.isHidden = true
            }
            labelField.textColor = MD3.onSurface.withAlphaComponent(0.38)
        }
    }

    func themeChanged() {
        updateColors()
    }

    var state: NSControl.StateValue {
        get {
            isChecked ? .on : .off
        }
        set {
            isChecked = (newValue == .on)
        }
    }

    convenience init(checkboxWithTitle title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.labelField.stringValue = title
        self.target = target
        self.action = action
        invalidateIntrinsicContentSize()
    }
}
// MARK: - MD3 Custom Dropdown Menu

@MainActor
private final class MD3DropdownOptionRow: NSView {
    let itemIndex: Int
    let isItemEnabled: Bool
    var isSelectedOption: Bool = false { didSet { updateVisuals() } }
    var isHighlightedOption: Bool = false { didSet { updateVisuals() } }
    var onSelect: ((Int) -> Void)?
    var onHoverChange: ((Int) -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let checkIcon = NSImageView()
    private var trackingArea: NSTrackingArea?
    private let hasAttributedTitle: Bool
    private let hasLeadingIcon: Bool
    private let attributedTintColor: NSColor?

    init(index: Int, item: NSMenuItem, font: NSFont, selected: Bool) {
        self.itemIndex = index
        self.isItemEnabled = item.isEnabled
        self.isSelectedOption = selected
        self.hasAttributedTitle = (item.attributedTitle?.length ?? 0) > 0
        self.hasLeadingIcon = (item.image != nil)
        if let attr = item.attributedTitle, attr.length > 0 {
            self.attributedTintColor = attr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        } else {
            self.attributedTintColor = nil
        }
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 11

        iconView.image = item.image
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.isHidden = !hasLeadingIcon
        addSubview(iconView)

        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        titleLabel.isBezeled = false
        titleLabel.drawsBackground = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        if let attributed = item.attributedTitle, attributed.length > 0 {
            titleLabel.attributedStringValue = attributed
        } else {
            titleLabel.stringValue = item.title
            titleLabel.font = NSFont.systemFont(ofSize: font.pointSize, weight: selected ? .semibold : .medium)
        }
        addSubview(titleLabel)

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        checkIcon.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)
        checkIcon.imageScaling = .scaleProportionallyDown
        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(checkIcon)

        var constraints: [NSLayoutConstraint] = [
            heightAnchor.constraint(equalToConstant: 34),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: checkIcon.leadingAnchor, constant: -8),

            checkIcon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            checkIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkIcon.widthAnchor.constraint(equalToConstant: 14),
            checkIcon.heightAnchor.constraint(equalToConstant: 14)
        ]
        if hasLeadingIcon {
            constraints.append(contentsOf: [
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 14),
                iconView.heightAnchor.constraint(equalToConstant: 14),
                titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8)
            ])
        } else {
            constraints.append(titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12))
        }
        NSLayoutConstraint.activate(constraints)

        updateVisuals()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea { removeTrackingArea(old) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        if isItemEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isItemEnabled else { return }
        onHoverChange?(itemIndex)
    }

    override func mouseUp(with event: NSEvent) {
        guard isItemEnabled else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onSelect?(itemIndex)
        }
    }

    func updateVisuals() {
        checkIcon.isHidden = !isSelectedOption
        if !isItemEnabled {
            layer?.backgroundColor = NSColor.clear.cgColor
            if !hasAttributedTitle {
                titleLabel.textColor = MD3.onSurface.withAlphaComponent(0.38)
            }
            iconView.contentTintColor = MD3.onSurface.withAlphaComponent(0.38)
            alphaValue = 0.5
            return
        }
        alphaValue = 1.0
        var bg: NSColor = isSelectedOption ? MD3.secondaryContainer : .clear
        let fg: NSColor = isSelectedOption ? MD3.onSecondaryContainer : MD3.onSurface
        let hoverTint = attributedTintColor ?? (isSelectedOption ? MD3.onSecondaryContainer : MD3.onSurface)
        if isHighlightedOption {
            bg = bg.applyingMD3StateLayer(tint: hoverTint, opacity: 0.08)
        }
        layer?.backgroundColor = bg.cgColor
        if !hasAttributedTitle {
            titleLabel.textColor = fg
        }
        iconView.contentTintColor = attributedTintColor ?? fg
        checkIcon.contentTintColor = MD3.onSecondaryContainer
    }
}

@MainActor
final class MD3DropdownMenuController {
    private weak var anchorView: NSView?
    private let panel: NSPanel
    private var optionRows: [MD3DropdownOptionRow] = []
    private var highlightedIndex: Int?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var isClosed = false
    private let onSelect: (Int) -> Void
    private let onDismiss: () -> Void

    convenience init(
        anchor: NSView,
        items: [NSMenuItem],
        selectedIndex: Int,
        font: NSFont,
        alignTrailing: Bool = false,
        minWidth: CGFloat = 0,
        onSelect: @escaping (Int) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.init(
            anchor: anchor,
            screenPoint: nil,
            parentWindow: anchor.window,
            items: items,
            selectedIndex: selectedIndex,
            font: font,
            alignTrailing: alignTrailing,
            minWidth: minWidth,
            onSelect: onSelect,
            onDismiss: onDismiss
        )
    }

    convenience init(
        screenPoint: NSPoint,
        parentWindow: NSWindow,
        items: [NSMenuItem],
        font: NSFont = .systemFont(ofSize: 13),
        minWidth: CGFloat = 148,
        onSelect: @escaping (Int) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.init(
            anchor: nil,
            screenPoint: screenPoint,
            parentWindow: parentWindow,
            items: items,
            selectedIndex: -1,
            font: font,
            alignTrailing: false,
            minWidth: minWidth,
            onSelect: onSelect,
            onDismiss: onDismiss
        )
    }

    private init(
        anchor: NSView?,
        screenPoint: NSPoint?,
        parentWindow: NSWindow?,
        items: [NSMenuItem],
        selectedIndex: Int,
        font: NSFont,
        alignTrailing: Bool,
        minWidth: CGFloat,
        onSelect: @escaping (Int) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.anchorView = anchor
        self.onSelect = onSelect
        self.onDismiss = onDismiss

        let shadowPad: CGFloat = 18
        let cardPaddingV: CGFloat = 8
        let cardPaddingH: CGFloat = 8
        let rowHeight: CGFloat = 36
        let rowSpacing: CGFloat = 2
        let maxVisibleRows = 8

        let hasAnyIcon = items.contains { !$0.isSeparatorItem && $0.image != nil }
        let textAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)]
        let maxItemTextWidth = items.reduce(CGFloat(0)) { partial, item in
            if item.isSeparatorItem { return partial }
            let w: CGFloat
            if let attr = item.attributedTitle, attr.length > 0 {
                w = attr.size().width
            } else {
                w = (item.title as NSString).size(withAttributes: textAttrs).width
            }
            return max(partial, ceil(w))
        }
        let horizontalExtra: CGFloat = hasAnyIcon ? 74 : 56
        let anchorWidth = anchor?.bounds.width ?? 0
        let cardWidth = max(max(anchorWidth, minWidth), min(maxItemTextWidth + horizontalExtra, 360))

        let visibleItemsCount = items.filter { !$0.isSeparatorItem }.count
        let separatorCount = items.count - visibleItemsCount
        let contentHeight = CGFloat(visibleItemsCount) * rowHeight
            + CGFloat(separatorCount) * 9
            + CGFloat(max(items.count - 1, 0)) * rowSpacing
        let maxScrollHeight = CGFloat(maxVisibleRows) * rowHeight + CGFloat(maxVisibleRows - 1) * rowSpacing
        let needsScroll = contentHeight > maxScrollHeight
        let scrollHeight = min(contentHeight, maxScrollHeight)
        let cardHeight = scrollHeight + cardPaddingV * 2

        let panelSize = NSSize(width: cardWidth + shadowPad * 2, height: cardHeight + shadowPad * 2)

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        self.panel = panel

        let root = NSView(frame: NSRect(origin: .zero, size: panelSize))
        root.wantsLayer = true
        panel.contentView = root

        let card = NSView()
        card.wantsLayer = true
        card.shadow = NSShadow()
        card.layer?.cornerRadius = 16
        card.layer?.backgroundColor = (MD3.isDark ? MD3.surfaceContainerHigh : MD3.surface).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.borderColor = MD3.outlineVariant.withAlphaComponent(MD3.isDark ? 0.55 : 0.45).cgColor
        card.layer?.shadowColor = NSColor.black.cgColor
        card.layer?.shadowOpacity = MD3.isDark ? 0.45 : 0.18
        card.layer?.shadowRadius = 18
        card.layer?.shadowOffset = CGSize(width: 0, height: -6)
        card.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(card)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = rowSpacing
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false

        for (index, item) in items.enumerated() {
            if item.isSeparatorItem {
                let sepWrap = NSView()
                sepWrap.translatesAutoresizingMaskIntoConstraints = false
                let sep = NSView()
                sep.wantsLayer = true
                sep.layer?.backgroundColor = MD3.outlineVariant.withAlphaComponent(0.55).cgColor
                sep.translatesAutoresizingMaskIntoConstraints = false
                sepWrap.addSubview(sep)
                NSLayoutConstraint.activate([
                    sepWrap.heightAnchor.constraint(equalToConstant: 9),
                    sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: 8),
                    sep.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor, constant: -8),
                    sep.centerYAnchor.constraint(equalTo: sepWrap.centerYAnchor),
                    sep.heightAnchor.constraint(equalToConstant: 1)
                ])
                stack.addArrangedSubview(sepWrap)
                sepWrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                continue
            }

            let row = MD3DropdownOptionRow(index: index, item: item, font: font, selected: index == selectedIndex)
            row.translatesAutoresizingMaskIntoConstraints = false
            row.onSelect = { [weak self] chosen in
                self?.choose(index: chosen)
            }
            row.onHoverChange = { [weak self] hovered in
                self?.setHighlighted(index: hovered)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            optionRows.append(row)
        }

        if needsScroll {
            let docView = FlippedView()
            docView.translatesAutoresizingMaskIntoConstraints = false
            docView.addSubview(stack)
            let scroll = MD3ScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = false
            scroll.documentView = docView
            scroll.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(scroll)

            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: cardPaddingH),
                scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -cardPaddingH),
                scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: cardPaddingV),
                scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -cardPaddingV),

                docView.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
                stack.topAnchor.constraint(equalTo: docView.topAnchor),
                stack.bottomAnchor.constraint(equalTo: docView.bottomAnchor)
            ])
        } else {
            card.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: cardPaddingH),
                stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -cardPaddingH),
                stack.topAnchor.constraint(equalTo: card.topAnchor, constant: cardPaddingV),
                stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -cardPaddingV)
            ])
        }

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: shadowPad),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -shadowPad),
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: shadowPad),
            card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -shadowPad)
        ])

        if let window = parentWindow ?? anchor?.window {
            let screenFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var originX: CGFloat
            var originY: CGFloat

            if let anchor {
                let anchorInWindow = anchor.convert(anchor.bounds, to: nil)
                let anchorOnScreen = window.convertToScreen(anchorInWindow)
                originX = alignTrailing
                    ? (anchorOnScreen.maxX - cardWidth - shadowPad)
                    : (anchorOnScreen.minX - shadowPad)
                let gap: CGFloat = 4
                originY = anchorOnScreen.minY - gap - cardHeight - shadowPad
                if originY < screenFrame.minY + 4 {
                    originY = anchorOnScreen.maxY + gap - shadowPad
                }
            } else if let point = screenPoint {
                originX = point.x - shadowPad
                if originX + cardWidth + shadowPad > screenFrame.maxX - 4 {
                    originX = point.x - cardWidth - shadowPad
                }
                originY = point.y - cardHeight - shadowPad
                if originY < screenFrame.minY + 4 {
                    originY = point.y - shadowPad
                }
            } else {
                originX = screenFrame.midX - panelSize.width / 2
                originY = screenFrame.midY - panelSize.height / 2
            }

            if originX + panelSize.width > screenFrame.maxX - 4 {
                originX = max(screenFrame.minX + 4, screenFrame.maxX - 4 - panelSize.width)
            }
            if originX < screenFrame.minX + 4 {
                originX = screenFrame.minX + 4
            }
            if originY + panelSize.height > screenFrame.maxY - 4 {
                originY = max(screenFrame.minY + 4, screenFrame.maxY - 4 - panelSize.height)
            }

            panel.setFrameOrigin(NSPoint(x: originX, y: originY))
            window.addChildWindow(panel, ordered: .above)
        }

        highlightedIndex = selectedIndex >= 0 ? selectedIndex : nil
        updateRowHighlights()
    }

    func show() {
        panel.alphaValue = 0
        panel.orderFront(nil)
        if let cardLayer = panel.contentView?.subviews.first?.layer {
            MD3Motion.ensureCenteredAnchor(for: cardLayer)
            let scale = CABasicAnimation(keyPath: "transform")
            let t = CATransform3DTranslate(CATransform3DMakeScale(0.96, 0.96, 1), 0, 6, 0)
            scale.fromValue = t
            scale.toValue = CATransform3DIdentity
            scale.duration = 0.18
            scale.timingFunction = MD3Motion.emphasizedDecelerate
            cardLayer.add(scale, forKey: "md3DropdownOpen")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = MD3Motion.emphasizedDecelerate
            panel.animator().alphaValue = 1
        }
        installMonitors()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        removeMonitors()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        onDismiss()
    }

    private func choose(index: Int) {
        guard !isClosed else { return }
        close()
        onSelect(index)
    }

    private func setHighlighted(index: Int) {
        guard highlightedIndex != index else { return }
        highlightedIndex = index
        updateRowHighlights()
    }

    private func updateRowHighlights() {
        for row in optionRows {
            row.isHighlightedOption = (row.itemIndex == highlightedIndex)
        }
    }

    private func moveHighlight(delta: Int) {
        let enabledRows = optionRows.filter(\.isItemEnabled)
        guard !enabledRows.isEmpty else { return }
        if let current = highlightedIndex,
           let pos = enabledRows.firstIndex(where: { $0.itemIndex == current }) {
            let nextPos = (pos + delta + enabledRows.count) % enabledRows.count
            setHighlighted(index: enabledRows[nextPos].itemIndex)
        } else {
            setHighlighted(index: enabledRows[0].itemIndex)
        }
    }

    private func installMonitors() {
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, !self.isClosed else { return event }
            if event.type == .keyDown {
                switch event.keyCode {
                case 53: // Escape
                    self.close()
                    return nil
                case 125: // Down arrow
                    self.moveHighlight(delta: 1)
                    return nil
                case 126: // Up arrow
                    self.moveHighlight(delta: -1)
                    return nil
                case 36, 49: // Return / Space
                    if let idx = self.highlightedIndex {
                        self.choose(index: idx)
                    } else {
                        self.close()
                    }
                    return nil
                default:
                    return event
                }
            }
            if event.window !== self.panel {
                let clickedAnchor: Bool = {
                    guard let anchor = self.anchorView, let win = anchor.window, event.window === win else { return false }
                    let localPt = anchor.convert(event.locationInWindow, from: nil)
                    return anchor.bounds.contains(localPt)
                }()
                self.close()
                return clickedAnchor ? nil : event
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.close()
            }
        }
    }

    private func removeMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }
}

// MARK: - MD3 PopUp Button

final class MD3PopUpButton: NSPopUpButton, MD3Themeable {
    // The custom filled background occupies the full bounds, unlike AppKit's bezel.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    private var isHovered = false {
        didSet {
            needsDisplay = true
        }
    }

    private var isDropdownOpen = false {
        didSet {
            needsDisplay = true
        }
    }

    private var activeDropdown: MD3DropdownMenuController?
    private var trackingArea: NSTrackingArea?

    convenience init() {
        self.init(frame: .zero, pullsDown: false)
    }

    override init(frame buttonFrame: NSRect, pullsDown flag: Bool) {
        super.init(frame: buttonFrame, pullsDown: flag)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    var isBorderless: Bool = false {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize {
        let titleWidth: CGFloat
        if let attributed = selectedItem?.attributedTitle, attributed.length > 0 {
            titleWidth = ceil(attributed.size().width)
        } else {
            let titleString = titleOfSelectedItem ?? ""
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13)
            ]
            titleWidth = ceil((titleString as NSString).size(withAttributes: attrs).width)
        }
        if isBorderless {
            return NSSize(width: max(48, titleWidth + 24), height: 24)
        }
        return NSSize(width: max(100, titleWidth + 48), height: ConsoleControlLayout.actionHeight)
    }

    override func addItem(withTitle title: String) {
        super.addItem(withTitle: title)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func removeAllItems() {
        super.removeAllItems()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func selectItem(at index: Int) {
        super.selectItem(at: index)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func selectItem(withTitle title: String) {
        super.selectItem(withTitle: title)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private func setup() {
        wantsLayer = true
        isBordered = false
        if let popUpCell = cell as? NSPopUpButtonCell {
            popUpCell.arrowPosition = .noArrow
            popUpCell.isBordered = false
        }
        font = .systemFont(ofSize: 13, weight: .medium)
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea {
            removeTrackingArea(old)
        }
        let opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        let newArea = NSTrackingArea(rect: bounds, options: opts, owner: self, userInfo: nil)
        addTrackingArea(newArea)
        trackingArea = newArea
    }

    override func resetCursorRects() {
        guard isEnabled, !isBlockedByMD3Dialog else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, !isBlockedByMD3Dialog else { return }

        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !isBlockedByMD3Dialog else { return }
        if let existing = activeDropdown {
            existing.close()
            return
        }
        guard window != nil, let menuItems = menu?.items, !menuItems.isEmpty else {
            super.mouseDown(with: event)
            return
        }

        isDropdownOpen = true
        let controller = MD3DropdownMenuController(
            anchor: self,
            items: menuItems,
            selectedIndex: indexOfSelectedItem,
            font: font ?? NSFont.systemFont(ofSize: 13, weight: .medium),
            onSelect: { [weak self] index in
                guard let self else { return }
                self.selectItem(at: index)
                if let action = self.action {
                    NSApp.sendAction(action, to: self.target, from: self)
                }
            },
            onDismiss: { [weak self] in
                self?.activeDropdown = nil
                self?.isDropdownOpen = false
            }
        )
        activeDropdown = controller
        controller.show()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            activeDropdown?.close()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func draw(_ dirtyRect: NSRect) {
        if !isBorderless {
            let isHighlighted = isDropdownOpen || cell?.isHighlighted == true
            let inset: CGFloat = isHighlighted ? 1.0 : 0.0
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 10, yRadius: 10)

            let fill: NSColor
            if !isEnabled {
                fill = MD3.onSurface.withAlphaComponent(0.06)
            } else if isHighlighted {
                fill = MD3.isDark ? MD3.surfaceContainer : MD3.surface
            } else {
                let baseFill = MD3.surfaceContainerHigh
                fill = isHovered ? baseFill.applyingMD3StateLayer(tint: MD3.onSurface, opacity: 0.06) : baseFill
            }
            fill.setFill()
            path.fill()

            if isHighlighted && isEnabled {
                MD3.primary.setStroke()
                path.lineWidth = 2.0
                path.stroke()
            }
        }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .left
        paragraphStyle.lineBreakMode = .byTruncatingTail

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13),
            .foregroundColor: isEnabled ? MD3.onSurface : MD3.onSurface.withAlphaComponent(0.38),
            .paragraphStyle: paragraphStyle
        ]

        let textX: CGFloat = isBorderless ? 0 : 14
        let textRightMargin: CGFloat = isBorderless ? 16 : 38

        // Prefer the selected item's attributed title (the rule-type popup uses it to
        // grey the Chinese half); fall back to the plain title for other popups.
        if let attributed = selectedItem?.attributedTitle, attributed.length > 0 {
            let size = attributed.size()
            let rect = NSRect(
                x: textX,
                y: (bounds.height - size.height) / 2,
                width: max(bounds.width - textRightMargin, 0),
                height: size.height
            )
            attributed.draw(in: rect)
        } else {
            let titleString = titleOfSelectedItem ?? ""
            let titleSize = titleString.size(withAttributes: attrs)
            let titleRect = NSRect(
                x: textX,
                y: (bounds.height - titleSize.height) / 2,
                width: max(bounds.width - textRightMargin, 0),
                height: titleSize.height
            )
            titleString.draw(in: titleRect, withAttributes: attrs)
        }

        // Draw custom chevron arrow (rotates upward when dropdown is open)
        let isFlipped = self.isFlipped
        let pointsUp = isDropdownOpen
        let iconCenterX = isBorderless ? bounds.width - 6 : bounds.width - 18
        let iconCenterY = bounds.height / 2

        let pathArrow = NSBezierPath()
        pathArrow.lineWidth = 1.6
        pathArrow.lineCapStyle = .round
        pathArrow.lineJoinStyle = .round

        let dy: CGFloat = (isFlipped ? 2 : -2) * (pointsUp ? -1 : 1)
        pathArrow.move(to: NSPoint(x: iconCenterX - 4, y: iconCenterY - dy))
        pathArrow.line(to: NSPoint(x: iconCenterX, y: iconCenterY + dy))
        pathArrow.line(to: NSPoint(x: iconCenterX + 4, y: iconCenterY - dy))

        (isDropdownOpen ? MD3.primary : MD3.onSurfaceVariant).setStroke()
        pathArrow.stroke()
    }

    func themeChanged() {
        needsDisplay = true
    }
}
// MARK: - MD3 Radio Button

final class MD3RadioButton: NSControl, MD3Themeable {
    var title: String = "" {
        didSet {
            labelField.stringValue = title
            invalidateIntrinsicContentSize()
        }
    }

    var isSelected: Bool = false {
        didSet {
            updateColors()
        }
    }

    override var isEnabled: Bool {
        didSet {
            updateColors()
        }
    }

    private let stateLayerView = NSView()
    private let radioOuter = NSView()
    private let radioInner = NSView()
    private let labelField = NSTextField(labelWithString: "")

    private var isHovered = false {
        didSet {
            updateColors()
        }
    }

    private var isPressed = false {
        didSet {
            updateColors()
        }
    }

    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        translatesAutoresizingMaskIntoConstraints = false
        setup()
    }

    override var intrinsicContentSize: NSSize {
        let labelSize = labelField.intrinsicContentSize
        return NSSize(width: 20 + 8 + labelSize.width, height: 24)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea {
            removeTrackingArea(old)
        }
        let opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        let newArea = NSTrackingArea(rect: bounds, options: opts, owner: self, userInfo: nil)
        addTrackingArea(newArea)
        trackingArea = newArea
    }

    override func resetCursorRects() {
        guard isEnabled, !isBlockedByMD3Dialog else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isBlockedByMD3Dialog else { return }

        guard isEnabled else { return }
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = false
        isPressed = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        if !isSelected {
            isSelected = true
            MD3Motion.animatePopIn(radioInner, fromScale: 0.25)
            sendAction(action, to: target)
        }
        isPressed = false
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = false

        stateLayerView.wantsLayer = true
        stateLayerView.layer?.cornerRadius = 15
        stateLayerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stateLayerView)

        radioOuter.wantsLayer = true
        radioOuter.layer?.cornerRadius = 10
        radioOuter.layer?.borderWidth = 2
        radioOuter.translatesAutoresizingMaskIntoConstraints = false
        addSubview(radioOuter)

        radioInner.wantsLayer = true
        radioInner.layer?.cornerRadius = 5
        radioInner.translatesAutoresizingMaskIntoConstraints = false
        radioOuter.addSubview(radioInner)

        labelField.font = .systemFont(ofSize: 13, weight: .medium)
        labelField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labelField)

        NSLayoutConstraint.activate([
            radioOuter.leadingAnchor.constraint(equalTo: leadingAnchor),
            radioOuter.centerYAnchor.constraint(equalTo: centerYAnchor),
            radioOuter.widthAnchor.constraint(equalToConstant: 20),
            radioOuter.heightAnchor.constraint(equalToConstant: 20),

            stateLayerView.centerXAnchor.constraint(equalTo: radioOuter.centerXAnchor),
            stateLayerView.centerYAnchor.constraint(equalTo: radioOuter.centerYAnchor),
            stateLayerView.widthAnchor.constraint(equalToConstant: 30),
            stateLayerView.heightAnchor.constraint(equalToConstant: 30),

            radioInner.centerXAnchor.constraint(equalTo: radioOuter.centerXAnchor),
            radioInner.centerYAnchor.constraint(equalTo: radioOuter.centerYAnchor),
            radioInner.widthAnchor.constraint(equalToConstant: 10),
            radioInner.heightAnchor.constraint(equalToConstant: 10),

            labelField.leadingAnchor.constraint(equalTo: radioOuter.trailingAnchor, constant: 8),
            labelField.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

            heightAnchor.constraint(equalToConstant: 24)
        ])

        updateColors()
    }

    func updateColors() {
        if isEnabled {
            alphaValue = 1.0
            if isSelected {
                radioOuter.layer?.borderColor = MD3.primary.cgColor
                radioOuter.layer?.backgroundColor = NSColor.clear.cgColor
                radioInner.layer?.backgroundColor = MD3.primary.cgColor
                radioInner.isHidden = false
                stateLayerView.layer?.backgroundColor = isPressed
                    ? MD3.primary.withAlphaComponent(0.14).cgColor
                    : (isHovered ? MD3.primary.withAlphaComponent(0.10).cgColor : NSColor.clear.cgColor)
            } else {
                radioOuter.layer?.borderColor = (isHovered ? MD3.onSurface : MD3.onSurfaceVariant).cgColor
                radioOuter.layer?.backgroundColor = NSColor.clear.cgColor
                radioInner.layer?.backgroundColor = NSColor.clear.cgColor
                radioInner.isHidden = true
                stateLayerView.layer?.backgroundColor = isPressed
                    ? MD3.onSurface.withAlphaComponent(0.12).cgColor
                    : (isHovered ? MD3.onSurface.withAlphaComponent(0.08).cgColor : NSColor.clear.cgColor)
            }
            labelField.textColor = MD3.onSurface
        } else {
            alphaValue = 0.38
            stateLayerView.layer?.backgroundColor = NSColor.clear.cgColor
            if isSelected {
                radioOuter.layer?.borderColor = MD3.onSurface.withAlphaComponent(0.38).cgColor
                radioInner.layer?.backgroundColor = MD3.onSurface.withAlphaComponent(0.38).cgColor
                radioInner.isHidden = false
            } else {
                radioOuter.layer?.borderColor = MD3.onSurface.withAlphaComponent(0.38).cgColor
                radioInner.isHidden = true
            }
            labelField.textColor = MD3.onSurface.withAlphaComponent(0.38)
        }
    }

    func themeChanged() {
        updateColors()
    }

    var state: NSControl.StateValue {
        get {
            isSelected ? .on : .off
        }
        set {
            isSelected = (newValue == .on)
        }
    }

    convenience init(radioButtonWithTitle title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.labelField.stringValue = title
        self.target = target
        self.action = action
        invalidateIntrinsicContentSize()
    }
}
