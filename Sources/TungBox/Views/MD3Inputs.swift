import AppKit
import Foundation

// MARK: - MD3 Text Field

final class MD3TextFieldCell: NSTextFieldCell {
    var textInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var newRect = super.drawingRect(forBounds: rect)
        newRect.origin.x += textInsets.left
        newRect.origin.y += textInsets.top
        newRect.size.width -= (textInsets.left + textInsets.right)
        newRect.size.height -= (textInsets.top + textInsets.bottom)
        return newRect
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

        NotificationCenter.default.addObserver(self, selector: #selector(textFocusDidChange), name: NSControl.textDidBeginEditingNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(textFocusDidChange), name: NSControl.textDidEndEditingNotification, object: self)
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
        self.layer?.cornerRadius = 8
        if !isEnabled {
            self.layer?.borderWidth = 1.0
            self.layer?.borderColor = MD3.onSurface.withAlphaComponent(0.12).cgColor
            self.layer?.backgroundColor = MD3.onSurface.withAlphaComponent(0.04).cgColor
            self.textColor = MD3.onSurface.withAlphaComponent(0.38)
            return
        }
        let borderColor: NSColor
        if isFocused {
            borderColor = MD3.primary
        } else if isHovered {
            borderColor = MD3.onSurface.withAlphaComponent(0.75)
        } else {
            borderColor = MD3.outline.withAlphaComponent(0.65)
        }
        self.layer?.borderWidth = isFocused ? 2.0 : 1.0
        self.layer?.borderColor = borderColor.cgColor
        self.layer?.backgroundColor = (MD3.isDark ? MD3.surfaceContainerLow : MD3.surface).cgColor
        self.textColor = MD3.onSurface
    }

    func themeChanged() {
        updatePlaceholder()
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
        layer?.backgroundColor = MD3.secondaryContainer.cgColor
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
        layer?.borderColor = MD3.outlineVariant.withAlphaComponent(0.85).cgColor
        layer?.borderWidth = 1
        layer?.backgroundColor = MD3.surfaceContainerLow.cgColor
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

    var isOn: Bool = false {
        didSet {
            guard oldValue != isOn else { return }
            updateVisuals(animated: true)
        }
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
        let thumbDiameter: CGFloat
        if isPressed && isEnabled {
            thumbDiameter = 24
        } else {
            thumbDiameter = isOn ? 22 : 14
        }
        let centerOffset: CGFloat = isOn ? (52 - 14) : 14
        let targetLeading = centerOffset - thumbDiameter / 2

        let trackColor: NSColor
        let trackBorderColor: NSColor
        let trackBorderWidth: CGFloat
        let thumbColor: NSColor
        let haloColor: NSColor
        let iconTint: NSColor

        if !isEnabled {
            trackColor = isOn ? MD3.onSurface.withAlphaComponent(0.12) : MD3.surfaceContainerHighest.withAlphaComponent(0.12)
            trackBorderColor = isOn ? .clear : MD3.onSurface.withAlphaComponent(0.12)
            trackBorderWidth = isOn ? 0 : 2
            thumbColor = isOn ? MD3.surface : MD3.onSurface.withAlphaComponent(0.38)
            haloColor = .clear
            iconTint = MD3.onSurface.withAlphaComponent(0.38)
        } else if isOn {
            trackColor = MD3.primary
            trackBorderColor = .clear
            trackBorderWidth = 0
            thumbColor = (isHovered || isPressed) ? MD3.primaryContainer : MD3.onPrimary
            haloColor = isPressed ? MD3.primary.withAlphaComponent(0.16) : (isHovered ? MD3.primary.withAlphaComponent(0.10) : .clear)
            iconTint = isHovered ? MD3.onPrimaryContainer : MD3.primary
        } else {
            trackColor = MD3.surfaceContainerHighest
            trackBorderColor = MD3.outline
            trackBorderWidth = 2
            thumbColor = (isHovered || isPressed) ? MD3.onSurfaceVariant : MD3.outline
            haloColor = isPressed ? MD3.onSurface.withAlphaComponent(0.12) : (isHovered ? MD3.onSurface.withAlphaComponent(0.08) : .clear)
            iconTint = .clear
        }

        checkIcon.contentTintColor = iconTint
        track.layer?.borderColor = trackBorderColor.cgColor
        track.layer?.borderWidth = trackBorderWidth
        thumbHalo.layer?.backgroundColor = haloColor.cgColor

        let applyLayout = {
            self.thumbLeadingConstraint?.constant = targetLeading
            self.thumbWidthConstraint?.constant = thumbDiameter
            self.thumbHeightConstraint?.constant = thumbDiameter
            self.thumb.layer?.cornerRadius = thumbDiameter / 2
            self.track.layer?.backgroundColor = trackColor.cgColor
            self.thumb.layer?.backgroundColor = thumbColor.cgColor
            self.checkIcon.alphaValue = self.isOn ? 1.0 : 0.0
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.0, 0.0, 1.0)
                self.thumbLeadingConstraint?.animator().constant = targetLeading
                self.thumbWidthConstraint?.animator().constant = thumbDiameter
                self.thumbHeightConstraint?.animator().constant = thumbDiameter
                self.thumb.layer?.cornerRadius = thumbDiameter / 2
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
// MARK: - MD3 PopUp Button

final class MD3PopUpButton: NSPopUpButton, MD3Themeable {
    private var isHovered = false {
        didSet {
            needsDisplay = true
        }
    }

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
        let titleString = titleOfSelectedItem ?? ""
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13)
        ]
        let titleSize = titleString.size(withAttributes: attrs)
        if isBorderless {
            return NSSize(width: max(40, titleSize.width + 16), height: 24)
        }
        return NSSize(width: max(100, titleSize.width + 48), height: 36)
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

    override func draw(_ dirtyRect: NSRect) {
        if !isBorderless {
            let isHighlighted = cell?.isHighlighted == true
            let inset: CGFloat = isHighlighted ? 1.5 : 1.0
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 8, yRadius: 8)

            let baseFill = MD3.isDark ? MD3.surfaceContainerLow : MD3.surface
            let fill = !isEnabled
                ? MD3.onSurface.withAlphaComponent(0.04)
                : (isHovered ? baseFill.applyingMD3StateLayer(tint: MD3.onSurface, opacity: 0.05) : baseFill)
            fill.setFill()
            path.fill()

            let strokeColor: NSColor
            if !isEnabled {
                strokeColor = MD3.onSurface.withAlphaComponent(0.12)
            } else if isHighlighted {
                strokeColor = MD3.primary
            } else if isHovered {
                strokeColor = MD3.onSurface.withAlphaComponent(0.75)
            } else {
                strokeColor = MD3.outline.withAlphaComponent(0.65)
            }
            let strokeWidth: CGFloat = isHighlighted ? 2.0 : 1.0

            strokeColor.setStroke()
            path.lineWidth = strokeWidth
            path.stroke()
        }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .left

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13),
            .foregroundColor: isEnabled ? MD3.onSurface : MD3.onSurface.withAlphaComponent(0.38),
            .paragraphStyle: paragraphStyle
        ]

        let textX: CGFloat = isBorderless ? 0 : 12
        let textRightMargin: CGFloat = isBorderless ? 16 : 36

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

        // Draw custom chevron arrow
        let isFlipped = self.isFlipped
        let iconCenterX = isBorderless ? bounds.width - 6 : bounds.width - 18
        let iconCenterY = bounds.height / 2

        let pathArrow = NSBezierPath()
        pathArrow.lineWidth = 1.5
        pathArrow.lineCapStyle = .round
        pathArrow.lineJoinStyle = .round

        if isFlipped {
            pathArrow.move(to: NSPoint(x: iconCenterX - 4, y: iconCenterY - 2))
            pathArrow.line(to: NSPoint(x: iconCenterX, y: iconCenterY + 2))
            pathArrow.line(to: NSPoint(x: iconCenterX + 4, y: iconCenterY - 2))
        } else {
            pathArrow.move(to: NSPoint(x: iconCenterX - 4, y: iconCenterY + 2))
            pathArrow.line(to: NSPoint(x: iconCenterX, y: iconCenterY - 2))
            pathArrow.line(to: NSPoint(x: iconCenterX + 4, y: iconCenterY + 2))
        }

        MD3.onSurfaceVariant.setStroke()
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
