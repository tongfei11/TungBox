import AppKit
import Foundation

// MARK: - MD3 Instant Hover Tooltip

@MainActor
private final class MD3HoverTooltipPanel {
    private let panel: NSPanel

    init(text: String, anchor: NSView) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = MD3.inverseOnSurface
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        let textSize = (text as NSString).size(withAttributes: [.font: label.font!])
        let bubbleW = ceil(textSize.width) + 18
        let bubbleH: CGFloat = 26
        let shadowPad: CGFloat = 8
        let panelSize = NSSize(width: bubbleW + shadowPad * 2, height: bubbleH + shadowPad * 2)

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        self.panel = panel

        let root = NSView(frame: NSRect(origin: .zero, size: panelSize))
        root.wantsLayer = true
        panel.contentView = root

        let bubble = NSView()
        bubble.wantsLayer = true
        bubble.shadow = NSShadow()
        bubble.layer?.backgroundColor = MD3.inverseSurface.cgColor
        bubble.layer?.cornerRadius = 8
        bubble.layer?.shadowColor = NSColor.black.cgColor
        bubble.layer?.shadowOpacity = MD3.isDark ? 0.36 : 0.18
        bubble.layer?.shadowRadius = 8
        bubble.layer?.shadowOffset = CGSize(width: 0, height: -2)
        bubble.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bubble)
        bubble.addSubview(label)

        NSLayoutConstraint.activate([
            bubble.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: shadowPad),
            bubble.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -shadowPad),
            bubble.topAnchor.constraint(equalTo: root.topAnchor, constant: shadowPad),
            bubble.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -shadowPad),

            label.centerXAnchor.constraint(equalTo: bubble.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: bubble.centerYAnchor)
        ])

        if let window = anchor.window {
            let anchorInWindow = anchor.convert(anchor.bounds, to: nil)
            let anchorOnScreen = window.convertToScreen(anchorInWindow)
            let screenFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

            var originX = anchorOnScreen.midX - panelSize.width / 2
            originX = max(screenFrame.minX + 4, min(originX, screenFrame.maxX - 4 - panelSize.width))

            let gap: CGFloat = 4
            var originY = anchorOnScreen.minY - gap - bubbleH - shadowPad
            if originY < screenFrame.minY + 4 {
                originY = anchorOnScreen.maxY + gap - shadowPad
            }
            panel.setFrameOrigin(NSPoint(x: originX, y: originY))
            window.addChildWindow(panel, ordered: .above)
        }
    }

    func show() {
        panel.alphaValue = 0
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = MD3Motion.emphasizedDecelerate
            panel.animator().alphaValue = 1
        }
    }

    func close() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

// MARK: - MD3 Button Cell
final class MD3ButtonCell: NSButtonCell {
    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        return frame
    }

    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {
        // Do nothing
    }
}

// MARK: - MD3 Button

final class MD3Button: NSButton, MD3Themeable {
    // The custom background occupies the entire frame, unlike AppKit's bezel.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    enum ButtonStyle {
        case filled
        case tonal
        case outlined
        case text
        case textDestructive
        case nav
        case destructive
        case segment
        case icon
        case iconPrimary
        case iconDestructive
    }

    static func makeIconButton(
        symbol: String,
        tooltip: String,
        style: ButtonStyle = .icon,
        size: CGFloat = ConsoleControlLayout.actionHeight,
        target: AnyObject?,
        action: Selector
    ) -> MD3Button {
        let button = MD3Button()
        button.title = ""
        let config = NSImage.SymbolConfiguration(pointSize: 14.5, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(config)
        button.hoverTooltip = tooltip
        button.style = style
        button.target = target
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: size),
            button.heightAnchor.constraint(equalToConstant: size)
        ])
        return button
    }

    var hoverTooltip: String? {
        didSet {
            if hoverTooltip == nil {
                dismissHoverTooltip()
            }
        }
    }

    private var tooltipWorkItem: DispatchWorkItem?
    private var activeTooltipPanel: MD3HoverTooltipPanel?

    var style: ButtonStyle = .tonal {
        didSet {
            setupConstraints()
            updateColors()
        }
    }

    var customFontSize: CGFloat? {
        didSet {
            updateColors()
            invalidateIntrinsicContentSize()
        }
    }

    private let contentStack = NSStackView()
    private let iconView = NSImageView()
    private let labelField = NSTextField(labelWithString: "")
    private var activeConstraints: [NSLayoutConstraint] = []

    override var title: String {
        get { super.title }
        set {
            super.title = newValue
            labelField.stringValue = newValue
            labelField.isHidden = newValue.isEmpty
            setupConstraints()
            updateColors()
            invalidateIntrinsicContentSize()
        }
    }

    override var image: NSImage? {
        get { super.image }
        set {
            super.image = newValue
            if let img = newValue {
                img.isTemplate = true
                iconView.image = img
                iconView.isHidden = false
            } else {
                iconView.image = nil
                iconView.isHidden = true
            }
            setupConstraints()
            updateColors()
            invalidateIntrinsicContentSize()
        }
    }

    override var state: NSControl.StateValue {
        didSet {
            updateColors()
            self.needsDisplay = true
        }
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            updateColors()
            window?.invalidateCursorRects(for: self)
        }
    }

    private var isHovered = false {
        didSet {
            updateColors()
        }
    }
    private var isPressed = false {
        didSet {
            if style != .segment {
                MD3Motion.animatePress(self, pressed: isPressed)
            }
            updateColors()
        }
    }
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        let newCell = MD3ButtonCell()
        if let oldCell = self.cell {
            newCell.title = oldCell.title
            newCell.image = oldCell.image
            newCell.target = oldCell.target
            newCell.action = oldCell.action
            newCell.state = oldCell.state
            newCell.isEnabled = oldCell.isEnabled
        }
        self.cell = newCell

        self.wantsLayer = true
        self.isBordered = false
        self.focusRingType = .none

        contentStack.orientation = .horizontal
        contentStack.spacing = 8
        contentStack.alignment = .centerY
        contentStack.distribution = .fill
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.isHidden = true

        labelField.translatesAutoresizingMaskIntoConstraints = false
        labelField.isEditable = false
        labelField.isSelectable = false
        labelField.drawsBackground = false
        labelField.isBezeled = false
        labelField.alignment = .center
        labelField.textColor = MD3.onSurface

        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(labelField)

        labelField.isHidden = self.title.isEmpty

        setupConstraints()
        updateColors()
    }

    private func setupConstraints() {
        NSLayoutConstraint.deactivate(activeConstraints)
        activeConstraints.removeAll()

        var constraints: [NSLayoutConstraint] = [
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),

            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18)
        ]

        if style == .nav {
            constraints.append(contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16))
            constraints.append(contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16))
        } else if style == .segment {
            constraints.append(contentStack.centerXAnchor.constraint(equalTo: centerXAnchor))
            constraints.append(contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 4))
            constraints.append(contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4))
        } else if title.isEmpty && !iconView.isHidden {
            constraints.append(contentStack.centerXAnchor.constraint(equalTo: centerXAnchor))
        } else {
            constraints.append(contentStack.centerXAnchor.constraint(equalTo: centerXAnchor))
            constraints.append(contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12))
            constraints.append(contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12))
        }

        NSLayoutConstraint.activate(constraints)
        activeConstraints = constraints
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        if bounds.contains(localPoint) {
            return self
        }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        self.trackingArea = area
    }

    override func resetCursorRects() {
        guard isEnabled, !isBlockedByMD3Dialog else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func scheduleHoverTooltip() {
        dismissHoverTooltip()
        guard let text = hoverTooltip, !text.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isHovered, !self.isPressed, !self.isBlockedByMD3Dialog, self.window != nil else { return }
            let panel = MD3HoverTooltipPanel(text: text, anchor: self)
            self.activeTooltipPanel = panel
            panel.show()
        }
        tooltipWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    private func dismissHoverTooltip() {
        tooltipWorkItem?.cancel()
        tooltipWorkItem = nil
        activeTooltipPanel?.close()
        activeTooltipPanel = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            dismissHoverTooltip()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, !isBlockedByMD3Dialog else { return }

        isHovered = true
        scheduleHoverTooltip()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        dismissHoverTooltip()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        dismissHoverTooltip()
        isPressed = true
        super.mouseDown(with: event)
        isPressed = false
    }

    private func getColors() -> (bg: NSColor, textCol: NSColor, borderCol: NSColor, borderWidth: CGFloat) {
        if !isEnabled {
            let disabledText = MD3.onSurface.withAlphaComponent(0.38)
            let disabledContainer = MD3.onSurface.withAlphaComponent(0.12)
            switch style {
            case .filled, .tonal, .destructive, .icon, .iconPrimary, .iconDestructive:
                return (disabledContainer, disabledText, .clear, 0)
            case .outlined:
                return (.clear, disabledText, disabledContainer, 1.0)
            case .text, .textDestructive, .nav, .segment:
                return (.clear, disabledText, .clear, 0)
            }
        }

        var bg = NSColor.clear
        var textCol = MD3.onSurface
        var borderCol = NSColor.clear
        var borderWidth: CGFloat = 0

        switch style {
        case .filled:
            bg = MD3.primary
            textCol = MD3.onPrimary
        case .tonal:
            bg = MD3.secondaryContainer
            textCol = MD3.onSecondaryContainer
        case .outlined:
            bg = NSColor.clear
            textCol = MD3.primary
            borderCol = MD3.outlineVariant
            borderWidth = 1.0
        case .text:
            bg = NSColor.clear
            textCol = MD3.primary
        case .textDestructive:
            bg = NSColor.clear
            textCol = MD3.error
        case .destructive:
            bg = MD3.errorContainer
            textCol = MD3.onErrorContainer
        case .nav:
            let isSelected = self.state == .on
            if isSelected {
                bg = MD3.secondaryContainer
                textCol = MD3.onSecondaryContainer
            } else {
                bg = NSColor.clear
                textCol = MD3.onSurfaceVariant
            }
        case .segment:
            let isSelected = (self.state == .on)
            bg = NSColor.clear
            textCol = isSelected ? MD3.onPrimary : MD3.onSurfaceVariant
        case .icon:
            bg = MD3.isDark ? MD3.surfaceContainerHigh : MD3.surface
            textCol = MD3.onSurface
            if MD3.isDark {
                borderCol = MD3.outlineVariant.withAlphaComponent(0.35)
                borderWidth = 0.8
            }
        case .iconPrimary:
            bg = MD3.primary
            textCol = MD3.onPrimary
        case .iconDestructive:
            bg = MD3.errorContainer
            textCol = MD3.onErrorContainer
        }

        let stateTint: NSColor = {
            switch style {
            case .filled, .iconPrimary: return MD3.onPrimary
            case .outlined, .text: return MD3.primary
            case .textDestructive: return MD3.error
            case .segment: return self.state == .on ? MD3.onPrimary : MD3.onSurface
            case .icon: return MD3.onSurface
            default: return textCol
            }
        }()

        if isPressed {
            bg = bg.applyingMD3StateLayer(tint: stateTint, opacity: 0.12)
        } else if isHovered {
            bg = bg.applyingMD3StateLayer(tint: stateTint, opacity: 0.08)
        }

        return (bg, textCol, borderCol, borderWidth)
    }

    private func updateColors() {
        let colors = getColors()

        labelField.textColor = colors.textCol
        let font: NSFont
        if let custom = customFontSize {
            font = NSFont.systemFont(ofSize: custom, weight: self.state == .on ? .semibold : .medium)
        } else if style == .nav {
            font = NSFont.systemFont(ofSize: 14, weight: self.state == .on ? .semibold : .medium)
        } else if style == .segment {
            font = NSFont.systemFont(ofSize: 10.0, weight: self.state == .on ? .semibold : .medium)
        } else {
            font = NSFont.systemFont(ofSize: 13, weight: .medium)
        }
        labelField.font = font

        if let img = iconView.image {
            img.isTemplate = true
            iconView.contentTintColor = colors.textCol
        }

        self.needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        guard let layer = self.layer else { return }

        let colors = getColors()
        MD3Motion.animateBackgroundColor(layer, to: colors.bg.cgColor, duration: 0.14)
        let supportsShapeMorph: Bool = {
            switch style {
            case .filled, .tonal, .outlined, .destructive, .icon, .iconPrimary, .iconDestructive: return true
            default: return false
            }
        }()
        let targetRadius = (supportsShapeMorph && isPressed)
            ? min(10, bounds.height * 0.28)
            : bounds.height / 2
        if abs(layer.cornerRadius - targetRadius) > 0.5 {
            let morph = CABasicAnimation(keyPath: "cornerRadius")
            morph.fromValue = layer.presentation()?.cornerRadius ?? layer.cornerRadius
            morph.toValue = targetRadius
            morph.duration = isPressed ? 0.10 : 0.18
            morph.timingFunction = MD3Motion.emphasizedDecelerate
            layer.cornerRadius = targetRadius
            layer.add(morph, forKey: "md3ShapeMorph")
        } else {
            layer.cornerRadius = targetRadius
        }
        layer.borderColor = colors.borderCol.cgColor
        layer.borderWidth = colors.borderWidth

        if (style == .filled || style == .iconPrimary) && isEnabled && !isPressed {
            layer.shadowColor = MD3.primary.cgColor
            layer.shadowOpacity = isHovered ? (MD3.isDark ? 0.34 : 0.28) : (style == .iconPrimary ? 0.22 : 0)
            layer.shadowRadius = isHovered ? 8 : 6
            layer.shadowOffset = CGSize(width: 0, height: -2)
        } else if (style == .icon || style == .iconDestructive) && isEnabled {
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = MD3.isDark ? 0.26 : (isHovered ? 0.12 : 0.08)
            layer.shadowRadius = isHovered ? 10 : 8
            layer.shadowOffset = CGSize(width: 0, height: -2)
        } else {
            layer.shadowOpacity = 0
        }
    }

    override var intrinsicContentSize: NSSize {
        if style == .icon || style == .iconPrimary || style == .iconDestructive {
            let h = ConsoleControlLayout.actionHeight
            return NSSize(width: h, height: h)
        }
        if title.isEmpty && !iconView.isHidden {
            let h = ConsoleControlLayout.actionHeight
            return NSSize(width: h, height: h)
        }
        let labelSize = labelField.intrinsicContentSize
        let iconSize = iconView.isHidden ? .zero : NSSize(width: 18, height: 18)

        var width = labelSize.width
        if !iconView.isHidden {
            width += iconSize.width + contentStack.spacing
        }

        if style == .nav {
            width += 32
            return NSSize(width: max(width, 160), height: 40)
        } else if style == .segment {
            width += 24
            return NSSize(width: max(width, 60), height: 36)
        } else {
            width += 32
            return NSSize(width: max(width, 80), height: ConsoleControlLayout.actionHeight)
        }
    }

    func themeChanged() {
        updateColors()
    }
}
