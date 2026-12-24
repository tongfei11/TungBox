import AppKit
import Foundation

enum LANPageSelection: Equatable {
    case proxy
    case gateway
    case device(String)
}

/// Self-updating themed label so dynamically rebuilt LAN rows/details never
/// append closures to `MainWindowController.themeObservers`.
@MainActor
private final class LANThemedLabel: NSTextField, MD3Themeable {
    enum Tone {
        case primary
        case secondary
        case accent
        case success
    }

    private let tone: Tone

    init(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, tone: Tone = .primary, monospaced: Bool = false) {
        self.tone = tone
        super.init(frame: .zero)
        stringValue = text
        isEditable = false
        isSelectable = false
        isBezeled = false
        drawsBackground = false
        font = monospaced
            ? .monospacedSystemFont(ofSize: size, weight: weight)
            : .systemFont(ofSize: size, weight: weight)
        translatesAutoresizingMaskIntoConstraints = false
        applyColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyColor() {
        switch tone {
        case .primary: textColor = MD3.onSurface
        case .secondary: textColor = MD3.onSurfaceVariant
        case .accent: textColor = MD3.primary
        case .success: textColor = MD3.success
        }
    }

    func themeChanged() {
        applyColor()
    }
}

@MainActor
private final class LANThemedIconView: NSImageView, MD3Themeable {
    enum Tone {
        case secondary
        case primary
        case muted
    }

    private let tone: Tone

    init(symbol: String, pointSize: CGFloat = 15, weight: NSFont.Weight = .regular, tone: Tone = .secondary) {
        self.tone = tone
        super.init(frame: .zero)
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            img.isTemplate = true
            self.image = img
        }
        imageScaling = .scaleProportionallyDown
        translatesAutoresizingMaskIntoConstraints = false
        applyColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyColor() {
        switch tone {
        case .secondary: contentTintColor = MD3.onSurfaceVariant
        case .primary: contentTintColor = MD3.primary
        case .muted: contentTintColor = MD3.onSurfaceVariant.withAlphaComponent(0.6)
        }
    }

    func themeChanged() {
        applyColor()
    }
}

@MainActor
private final class LANRowDividerView: NSView, MD3Themeable {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        applyColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyColor() {
        layer?.backgroundColor = MD3.outlineVariant.withAlphaComponent(0.32).cgColor
    }

    func themeChanged() {
        applyColor()
    }
}

@MainActor
private final class LANSecurePasswordFieldCell: NSSecureTextFieldCell {
    var textInsets = NSEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var newRect = super.drawingRect(forBounds: rect)
        newRect.origin.x += textInsets.left
        newRect.origin.y += textInsets.top
        newRect.size.width -= (textInsets.left + textInsets.right)
        newRect.size.height -= (textInsets.top + textInsets.bottom)
        return newRect
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate anObject: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: anObject, start: selStart, length: selLength)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate anObject: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: anObject, event: event)
    }
}

@MainActor
private final class LANSecurePasswordField: NSSecureTextField, MD3Themeable {
    override class var cellClass: AnyClass? {
        get { LANSecurePasswordFieldCell.self }
        set {}
    }

    convenience init(string: String) {
        self.init(frame: .zero)
        self.stringValue = string
    }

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
        focusRingType = .none
        isBezeled = false
        drawsBackground = false
        font = .systemFont(ofSize: 13)
        NotificationCenter.default.addObserver(self, selector: #selector(focusChanged), name: NSControl.textDidBeginEditingNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(focusChanged), name: NSControl.textDidEndEditingNotification, object: self)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func focusChanged() {
        needsDisplay = true
    }

    private var isFocused: Bool {
        if let window, let editor = currentEditor(), window.firstResponder === editor {
            return true
        }
        return false
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        super.updateLayer()
        layer?.cornerRadius = 10
        layer?.borderWidth = isFocused ? 1.5 : 0
        layer?.borderColor = (isFocused ? MD3.primary : NSColor.clear).cgColor
        layer?.backgroundColor = (isEnabled ? MD3.surfaceContainerHigh : MD3.surfaceContainerHigh.withAlphaComponent(0.5)).cgColor
        textColor = isEnabled ? MD3.onSurface : MD3.onSurfaceVariant.withAlphaComponent(0.5)
    }

    func themeChanged() {
        needsDisplay = true
    }
}

@MainActor
private final class LANCodeSurfaceView: NSView, MD3Themeable {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        applyColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyColor() {
        layer?.backgroundColor = MD3.surfaceContainerHigh.cgColor
        layer?.borderColor = MD3.outlineVariant.withAlphaComponent(0.35).cgColor
    }

    func themeChanged() {
        applyColor()
    }
}

@MainActor
private final class LANMasterRowView: NSView, MD3Themeable {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let dotView = NSView()
    private var isSelectedRow: Bool
    private var isActiveDot: Bool?
    private var isMutedIcon: Bool
    private var isHovered = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?
    var onClick: (() -> Void)?

    init(
        iconName: String,
        title: String,
        subtitle: String,
        badge: String? = nil,
        activeDot: Bool? = nil,
        muted: Bool = false,
        selected: Bool
    ) {
        self.isSelectedRow = selected
        self.isActiveDot = activeDot
        self.isMutedIcon = muted
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        translatesAutoresizingMaskIntoConstraints = false

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        if let img = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)?.withSymbolConfiguration(symbolConfig) {
            img.isTemplate = true
            iconView.image = img
        }
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.stringValue = subtitle
        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.isHidden = (activeDot == nil)

        badgeLabel.stringValue = badge ?? ""
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badgeLabel.alignment = .right
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.isHidden = (badge == nil || badge?.isEmpty == true)
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(textStack)
        addSubview(dotView)
        addSubview(badgeLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 48),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: dotView.leadingAnchor, constant: -8),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: badgeLabel.leadingAnchor, constant: -8),

            badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            dotView.trailingAnchor.constraint(equalTo: badgeLabel.isHidden ? trailingAnchor : badgeLabel.leadingAnchor, constant: badgeLabel.isHidden ? -12 : -6),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 8),
            dotView.heightAnchor.constraint(equalToConstant: 8)
        ])

        applyColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        super.updateLayer()
        applyColors()
    }

    private func applyColors(animated: Bool = false) {
        let targetBg: CGColor
        if isSelectedRow {
            targetBg = MD3.primaryContainer.cgColor
            iconView.contentTintColor = MD3.onPrimaryContainer
            titleLabel.textColor = MD3.onPrimaryContainer
            subtitleLabel.textColor = MD3.onPrimaryContainer.withAlphaComponent(0.75)
            badgeLabel.textColor = MD3.onPrimaryContainer
        } else {
            targetBg = (isHovered ? MD3.surfaceContainerHigh : NSColor.clear).cgColor
            iconView.contentTintColor = isMutedIcon ? MD3.onSurfaceVariant.withAlphaComponent(0.6) : MD3.primary
            titleLabel.textColor = isMutedIcon ? MD3.onSurfaceVariant : MD3.onSurface
            subtitleLabel.textColor = MD3.onSurfaceVariant
            badgeLabel.textColor = MD3.onSurfaceVariant
        }
        if animated {
            MD3Motion.animateBackgroundColor(layer, to: targetBg, duration: 0.14)
        } else {
            layer?.backgroundColor = targetBg
        }
        if let active = isActiveDot {
            dotView.layer?.backgroundColor = (active ? MD3.success : MD3.outlineVariant).cgColor
        }
    }

    func themeChanged() {
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        guard !isBlockedByMD3Dialog else { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !isBlockedByMD3Dialog,
              bounds.contains(convert(point, from: superview)) else { return nil }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        !isBlockedByMD3Dialog
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseEntered(with event: NSEvent) {
        guard !isBlockedByMD3Dialog else { return }
        isHovered = true
        applyColors(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyColors(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        guard !isBlockedByMD3Dialog,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        // Fire immediately on mouseDown so periodic list updates can never swallow a click.
        onClick?()
    }
}

extension MainWindowController {

    // MARK: - Page Construction

    func makeLANView() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = MD3.background.cgColor
        registerThemeObserver { [weak view] in
            view?.layer?.backgroundColor = MD3.background.cgColor
        }

        let title = LANThemedLabel("局域网", size: 26, weight: .bold, tone: .primary)
        tightenLabelCell(title)
        let subtitle = LANThemedLabel("向同一局域网下的手机、平板、主机等设备共享代理", size: 12, tone: .secondary)
        tightenLabelCell(subtitle)

        let headerStack = NSStackView(views: [title, subtitle])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 3
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        // Master panel (left column)
        let masterPanel = MD3Panel()
        masterPanel.type = .filled
        masterPanel.translatesAutoresizingMaskIntoConstraints = false

        let masterScroll = MD3ScrollView()
        masterScroll.translatesAutoresizingMaskIntoConstraints = false
        masterScroll.hasVerticalScroller = true
        masterScroll.drawsBackground = false
        masterScroll.applyThinOverlayScroller()

        let masterDocument = FlippedClipContentView()
        masterDocument.translatesAutoresizingMaskIntoConstraints = false

        let masterStack = NSStackView()
        masterStack.orientation = .vertical
        masterStack.alignment = .leading
        masterStack.spacing = 6
        masterStack.translatesAutoresizingMaskIntoConstraints = false
        self.lanMasterListStack = masterStack

        masterDocument.addSubview(masterStack)
        masterScroll.documentView = masterDocument
        masterPanel.addSubview(masterScroll)

        // Detail container (right column)
        let detailScroll = MD3ScrollView()
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false
        detailScroll.applyThinOverlayScroller()

        let detailDocument = FlippedClipContentView()
        detailDocument.translatesAutoresizingMaskIntoConstraints = false
        self.lanDetailContainer = detailDocument
        detailScroll.documentView = detailDocument

        view.addSubview(headerStack)
        view.addSubview(masterPanel)
        view.addSubview(detailScroll)

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            headerStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 44),

            masterPanel.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
            masterPanel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 18),
            masterPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -28),
            masterPanel.widthAnchor.constraint(equalToConstant: 268),

            masterScroll.leadingAnchor.constraint(equalTo: masterPanel.leadingAnchor, constant: 10),
            masterScroll.trailingAnchor.constraint(equalTo: masterPanel.trailingAnchor, constant: -10),
            masterScroll.topAnchor.constraint(equalTo: masterPanel.topAnchor, constant: 12),
            masterScroll.bottomAnchor.constraint(equalTo: masterPanel.bottomAnchor, constant: -12),

            masterDocument.leadingAnchor.constraint(equalTo: masterScroll.contentView.leadingAnchor),
            masterDocument.trailingAnchor.constraint(equalTo: masterScroll.contentView.trailingAnchor),
            masterDocument.topAnchor.constraint(equalTo: masterScroll.contentView.topAnchor),
            masterDocument.widthAnchor.constraint(equalTo: masterScroll.contentView.widthAnchor),

            masterStack.leadingAnchor.constraint(equalTo: masterDocument.leadingAnchor),
            masterStack.trailingAnchor.constraint(equalTo: masterDocument.trailingAnchor),
            masterStack.topAnchor.constraint(equalTo: masterDocument.topAnchor),
            masterStack.bottomAnchor.constraint(equalTo: masterDocument.bottomAnchor),

            detailScroll.leadingAnchor.constraint(equalTo: masterPanel.trailingAnchor, constant: 18),
            detailScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            detailScroll.topAnchor.constraint(equalTo: masterPanel.topAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: masterPanel.bottomAnchor),

            detailDocument.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            detailDocument.trailingAnchor.constraint(equalTo: detailScroll.contentView.trailingAnchor),
            detailDocument.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
            detailDocument.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor)
        ])

        if lanSharingMode == .gateway {
            lanSelectedItem = .gateway
        } else if lanSharingMode == .proxy {
            lanSelectedItem = .proxy
        }
        refreshLANNetworkInfo(forceARP: true)
        refreshLANPage()
        return view
    }

    // MARK: - Data & State Sync

    func refreshLANPageIfVisible(forceRebuildDetail: Bool = false) {
        guard isConsoleWindowVisible, isLANPageSelected() else { return }
        refreshLANPage(forceRebuildDetail: forceRebuildDetail)
    }

    func refreshLANPage(forceRebuildDetail: Bool = false) {
        guard loadedTabIndices.contains(ConsolePage.lan.rawValue) else { return }
        rebuildLANMasterListIfNeeded()
        let selectionChanged = (lanRenderedSelection != lanSelectedItem)
        let shouldAnimateTransition = selectionChanged && lanRenderedSelection != nil
        let shouldRebuildDetail: Bool
        if forceRebuildDetail || selectionChanged {
            shouldRebuildDetail = true
        } else if case .device = lanSelectedItem {
            shouldRebuildDetail = true
        } else {
            shouldRebuildDetail = false
        }

        if shouldRebuildDetail {
            rebuildLANDetail(animated: shouldAnimateTransition)
        } else {
            syncLANModeStatusControls()
        }
    }

    private func syncLANModeStatusControls() {
        if lanRenderedSelection == .proxy {
            if let toggle = lanProxySwitch, toggle.isOn != isLANProxyEnabled {
                toggle.setOn(isLANProxyEnabled, animated: true)
            }
            let targetStatus: MD3StatusChip.Status = isLANProxyEnabled ? .active : .inactive
            if let chip = lanProxyStatusChip, chip.status != targetStatus {
                chip.status = targetStatus
            }
        } else if lanRenderedSelection == .gateway {
            if let toggle = lanGatewaySwitch, toggle.isOn != isLANGatewayEnabled {
                toggle.setOn(isLANGatewayEnabled, animated: true)
            }
            let targetStatus: MD3StatusChip.Status = isLANGatewayEnabled ? .active : .inactive
            if let chip = lanGatewayStatusChip, chip.status != targetStatus {
                chip.status = targetStatus
            }
            if let dnsLabel = lanGatewayDNSStatusLabel {
                if let conflict = lanPort53Conflict {
                    dnsLabel.stringValue = "端口冲突：\(conflict.processName) (PID \(conflict.pid))"
                    dnsLabel.textColor = MD3.primary
                } else if isLANGatewayEnabled {
                    dnsLabel.stringValue = "运行中 (0.0.0.0:53)"
                    dnsLabel.textColor = MD3.success
                } else {
                    dnsLabel.stringValue = "53 端口可用"
                    dnsLabel.textColor = MD3.onSurfaceVariant
                }
            }
        }
    }

    func syncLANKeepAwakeState() {
        lanKeepAwakeManager.setEnabled(isLANGatewayEnabled && LANSharingConfig.keepAwakeEnabled)
    }

    func refreshLANNetworkInfo(forceARP: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldReadARP = forceARP || (now - lastLANARPProbeTime >= 15)
        let shouldCheckDiagnostics = forceARP || lanSelectedItem == .gateway || lanSelectedItem == .proxy
        let configuredProxyPort = LANSharingConfig.proxyPort
        guard !isProbingLANNetwork else { return }
        isProbingLANNetwork = true

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let addresses = LANNetworkInfo.activeLANAddresses()
            let arp = shouldReadARP ? LANNetworkInfo.readARPTable() : nil
            let port53Conflict = shouldCheckDiagnostics ? LANNetworkInfo.detectPort53Conflict() : nil
            let proxyPortConflict = shouldCheckDiagnostics ? LANNetworkInfo.detectTCPPortConflict(port: configuredProxyPort) : nil
            let firewallState = shouldCheckDiagnostics ? LANNetworkInfo.checkFirewallState() : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isProbingLANNetwork = false
                let addressesChanged = self.lanAddresses != addresses
                self.lanAddresses = addresses
                if let currentSelected = self.lanSelectedIP,
                   !addresses.contains(where: { $0.ip == currentSelected }) {
                    self.lanSelectedIP = addresses.first?.ip
                } else if self.lanSelectedIP == nil {
                    self.lanSelectedIP = addresses.first?.ip
                }
                if let arp {
                    self.lanARPTable = arp
                    self.lastLANARPProbeTime = ProcessInfo.processInfo.systemUptime
                    if self.lanDeviceTracker.updateARPTable(arp) {
                        self.persistLANDevices(force: false)
                    }
                }
                var diagnosticsChanged = false
                if shouldCheckDiagnostics {
                    if self.lanPort53Conflict != port53Conflict {
                        self.lanPort53Conflict = port53Conflict
                        diagnosticsChanged = true
                    }
                    if self.lanProxyPortConflict != proxyPortConflict {
                        self.lanProxyPortConflict = proxyPortConflict
                        diagnosticsChanged = true
                    }
                    if let firewallState, self.lanFirewallState != firewallState {
                        self.lanFirewallState = firewallState
                        diagnosticsChanged = true
                    }
                }
                if addressesChanged {
                    self.refreshLANPageIfVisible(forceRebuildDetail: self.lanSelectedItem == .proxy || self.lanSelectedItem == .gateway)
                } else if diagnosticsChanged && (self.lanSelectedItem == .gateway || self.lanSelectedItem == .proxy) {
                    self.refreshLANPageIfVisible(forceRebuildDetail: true)
                } else if arp != nil {
                    self.refreshLANPageIfVisible()
                }
            }
        }
    }

    func updateLANDevices(from snapshot: ClashAPI.ConnectionSnapshot) {
        let localIPs = LANNetworkInfo.allLocalIPAddresses()
        let mutated = lanDeviceTracker.update(
            connectionsByPort: snapshot.connectionsByPort,
            localIPs: localIPs,
            arpTable: lanARPTable
        )
        if mutated {
            persistLANDevices(force: false)
        }
        let now = ProcessInfo.processInfo.systemUptime
        let hasMissingMAC = lanDeviceTracker.snapshots().online.contains { $0.mac == nil }
        if (hasMissingMAC && now - lastLANARPProbeTime >= 3) || (isLANPageSelected() && now - lastLANARPProbeTime >= 20) {
            refreshLANNetworkInfo(forceARP: true)
        }
        probeLANHostnamesIfNeeded()
        if isConsoleWindowVisible && isLANPageSelected(), !lanDeviceTracker.snapshots().online.isEmpty {
            triggerLANActiveDiscovery()
        }
        refreshLANPageIfVisible()
    }

    func triggerLANActiveDiscovery(force: Bool = false) {
        if !force {
            guard isConsoleWindowVisible, isLANPageSelected() else { return }
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !force, now - lastLANActiveDiscoveryTime < 120 { return }
        lastLANActiveDiscoveryTime = now

        if lanBonjourDiscovery == nil {
            let discovery = LANBonjourDiscovery()
            discovery.onDeviceDiscovered = { [weak self] ip, identity in
                guard let self else { return }
                if self.lanDeviceTracker.recordDiscoveredIdentity(ip: ip, identity: identity) {
                    self.persistLANDevices(force: false)
                    self.refreshLANPageIfVisible()
                }
            }
            lanBonjourDiscovery = discovery
        }
        lanBonjourDiscovery?.startScan(duration: 8.0)

        guard !isProbingLANSSDP else { return }
        isProbingLANSSDP = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let discovered = LANSSDPDiscovery.discoverDevices(listenDuration: 2.0)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isProbingLANSSDP = false
                guard !discovered.isEmpty else { return }
                var changed = false
                for (ip, identity) in discovered {
                    if self.lanDeviceTracker.recordDiscoveredIdentity(ip: ip, identity: identity) {
                        changed = true
                    }
                }
                if changed {
                    self.persistLANDevices(force: false)
                    self.refreshLANPageIfVisible()
                }
            }
        }
    }

    private func probeLANHostnamesIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        let online = lanDeviceTracker.snapshots().online
        let targets = online.map(\.ip).filter { ip in
            guard let last = lanHostnameProbeTimes[ip] else { return true }
            return now - last >= 300
        }
        guard !targets.isEmpty else { return }
        for ip in targets {
            lanHostnameProbeTimes[ip] = now
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var resolved: [(String, String)] = []
            for ip in targets {
                if let host = LANNetworkInfo.resolveHostname(forIP: ip) {
                    resolved.append((ip, host))
                }
            }
            guard !resolved.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var changed = false
                for (ip, host) in resolved {
                    if self.lanDeviceTracker.updateResolvedHostname(ip: ip, hostname: host) {
                        changed = true
                    }
                }
                if changed {
                    self.persistLANDevices(force: false)
                    self.refreshLANPageIfVisible()
                }
            }
        }
    }

    func persistLANDevices(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force, now - lastLANDevicesPersistTime < 10 { return }
        lastLANDevicesPersistTime = now
        store.saveLANDevices(lanDeviceTracker.allRecords)
    }

    func setLANSharingMode(_ targetMode: LANSharingMode, source: String) {
        let previousMode = lanSharingMode
        guard previousMode != targetMode else {
            refreshLANPageIfVisible()
            return
        }

        if targetMode == .proxy {
            let port = LANSharingConfig.proxyPort
            if let errorMessage = LANSharingConfig.validateProxyPort(port, localMixedPort: getMixedProxyPort()) {
                showToast(errorMessage, style: .warning)
                refreshLANPageIfVisible()
                return
            }
            if LANSharingConfig.authEnabled && !LANSharingConfig.snapshot().hasValidCredentials {
                showToast("已开启身份认证，请先填写用户名和密码", style: .warning)
                refreshLANPageIfVisible()
                return
            }
        } else if targetMode == .gateway {
            let tunStatus = TunServiceManager.status(store: store)
            guard tunStatus.isUsable else {
                let message = tunStatus.needsUpdate
                    ? "局域网网关需要更新 TUN 守护服务，请前往 设置 > TUN 设置 重新安装"
                    : "局域网网关依赖 TUN 服务，请先前往 设置 > TUN 设置 安装 TUN 服务"
                showToast(message, style: .warning)
                refreshLANPageIfVisible()
                return
            }
            if let conflict = LANNetworkInfo.detectPort53Conflict() {
                lanPort53Conflict = conflict
                showToast("53 端口被占用：\(conflict.summary)，请先释放后再开启局域网网关", style: .warning)
                refreshLANPageIfVisible(forceRebuildDetail: lanSelectedItem == .gateway)
                return
            }
        }

        lanSharingMode = targetMode
        LANSharingConfig.mode = targetMode
        if previousMode == .proxy {
            lanDeviceTracker.markDevicesOffline(accessType: .proxy)
        } else if previousMode == .gateway {
            lanDeviceTracker.markDevicesOffline(accessType: .gateway)
        }
        TunServiceManager.setGatewayRequested(targetMode == .gateway, store: store)
        syncLANKeepAwakeState()
        refreshTrayIcon()
        refreshLANPageIfVisible()

        if targetMode == .gateway {
            appendLog("[局域网] \(source)已开启局域网网关（透明旁路由，自动接管 :53 DNS 与内核转发）\n")
            RecentStatusTracker.shared.record("局域网网关已开启", level: .info)

            if isTunEnabled && TunServiceManager.hasEnableRequest(store: store) {
                // Already running TUN: reload in place to inject `lan-dns-in` and trigger `apply_lan_gateway`.
                Task { [weak self] in
                    guard let self else { return }
                    _ = await self.reloadTunConfigInPlace(configText: self.editor.string, reason: "\(source)开启局域网网关")
                }
                // If transitioning from `.proxy`, also stop/restart user proxy to release `lan-mixed-in`.
                if previousMode == .proxy {
                    let needUserRestart = runner.isRunning && isSystemProxyEnabled
                    reconcileRuntime(reason: "\(source)切换至局域网网关", forceRestart: needUserRestart, refreshNodeDelays: false)
                }
            } else {
                isTunEnabled = true
                UserDefaults.standard.set(true, forKey: "tunEnabled")
                beginFeatureTransition(tun: .starting)
                syncProxyPreferenceControls()
                let needUserRestart = (previousMode == .proxy) && runner.isRunning && isSystemProxyEnabled
                reconcileRuntime(reason: "\(source)开启局域网网关", forceRestart: needUserRestart, refreshNodeDelays: false)
            }
            return
        }

        if previousMode == .gateway {
            appendLog("[局域网] \(source)已关闭局域网网关\n")
            RecentStatusTracker.shared.record("局域网网关已关闭", level: .info)
            if isTunEnabled && TunServiceManager.hasEnableRequest(store: store) {
                Task { [weak self] in
                    guard let self else { return }
                    _ = await self.reloadTunConfigInPlace(configText: self.editor.string, reason: "\(source)关闭局域网网关")
                }
            }
        }

        if targetMode == .proxy || previousMode == .proxy {
            let actionName = targetMode == .proxy ? "开启" : "关闭"
            appendLog("[局域网] \(source)已\(actionName)局域网代理（端口 \(LANSharingConfig.proxyPort)）\n")
            RecentStatusTracker.shared.record("局域网代理已\(actionName)", level: .info)
            let needRestart = runner.isRunning && (isSystemProxyEnabled || targetMode == .proxy)
            reconcileRuntime(reason: "\(source)\(actionName)局域网代理", forceRestart: needRestart, refreshNodeDelays: false)
        }
    }

    // MARK: - Master Column

    private func rebuildLANMasterListIfNeeded() {
        guard let stack = lanMasterListStack else { return }

        let settings = LANSharingConfig.snapshot()
        let grouped = lanDeviceTracker.snapshots()

        // If the currently selected device was cleared, fall back to `.proxy`.
        if case .device(let ip) = lanSelectedItem,
           !grouped.online.contains(where: { $0.ip == ip }),
           !grouped.offline.contains(where: { $0.ip == ip }) {
            lanSelectedItem = .proxy
        }

        let onlineSig = grouped.online.map {
            "\($0.ip)|\($0.displayName)|\($0.icon.rawValue)|\($0.activeConnections)|\($0.accessType.rawValue)"
        }.joined(separator: ";")
        let offlineSig = grouped.offline.map {
            "\($0.ip)|\($0.displayName)|\($0.icon.rawValue)|\(formatRelativeLANTime($0.lastSeenAt))"
        }.joined(separator: ";")
        let signature = "\(lanSharingMode.rawValue)|\(settings.proxyPort)|\(lanSelectedItem)|\(onlineSig)|\(offlineSig)"
        guard signature != lanMasterRenderSignature || stack.arrangedSubviews.isEmpty else { return }
        lanMasterRenderSignature = signature

        stack.arrangedSubviews.forEach { view in
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        addMasterSectionHeader("共享模式", to: stack)

        let proxyRow = LANMasterRowView(
            iconName: "network",
            title: "局域网代理",
            subtitle: "混合端口 \(settings.proxyPort)",
            badge: isLANProxyEnabled ? "运行中" : "已关闭",
            activeDot: isLANProxyEnabled,
            selected: lanSelectedItem == .proxy
        )
        proxyRow.onClick = { [weak self] in
            self?.lanSelectedItem = .proxy
            self?.refreshLANPage()
        }
        addMasterRow(proxyRow, to: stack)

        let gatewayRow = LANMasterRowView(
            iconName: "wifi.router",
            title: "局域网网关",
            subtitle: "透明旁路由",
            badge: isLANGatewayEnabled ? "运行中" : "已关闭",
            activeDot: isLANGatewayEnabled,
            muted: false,
            selected: lanSelectedItem == .gateway
        )
        gatewayRow.onClick = { [weak self] in
            self?.lanSelectedItem = .gateway
            self?.refreshLANNetworkInfo(forceARP: true)
            self?.refreshLANPage()
        }
        addMasterRow(gatewayRow, to: stack)

        addMasterSpacer(height: 8, to: stack)
        addMasterSectionHeader("在线设备 (\(grouped.online.count))", to: stack)

        if grouped.online.isEmpty {
            addMasterEmptyHint("暂无在线局域网设备", to: stack)
        } else {
            for device in grouped.online {
                let subtitle = device.hasReadableName
                    ? "\(device.ip) · \(device.accessType.shortName)"
                    : device.accessType.displayName
                let row = LANMasterRowView(
                    iconName: device.icon.rawValue,
                    title: device.displayName,
                    subtitle: subtitle,
                    badge: "\(device.activeConnections) 连接",
                    activeDot: true,
                    selected: lanSelectedItem == .device(device.ip)
                )
                row.onClick = { [weak self] in
                    self?.lanSelectedItem = .device(device.ip)
                    self?.refreshLANPage()
                }
                addMasterRow(row, to: stack)
            }
        }

        addMasterSpacer(height: 8, to: stack)
        addMasterSectionHeader(
            "离线设备 (\(grouped.offline.count))",
            actionSymbol: grouped.offline.isEmpty ? nil : "trash",
            actionTooltip: "清理离线记录",
            action: #selector(clearOfflineLANDevicesClicked),
            to: stack
        )

        if grouped.offline.isEmpty {
            addMasterEmptyHint("暂无离线记录", to: stack)
        } else {
            for device in grouped.offline {
                let subtitle = device.hasReadableName
                    ? "\(device.ip) · \(formatRelativeLANTime(device.lastSeenAt))"
                    : formatRelativeLANTime(device.lastSeenAt)
                let row = LANMasterRowView(
                    iconName: device.icon.rawValue,
                    title: device.displayName,
                    subtitle: subtitle,
                    badge: nil,
                    activeDot: nil,
                    muted: true,
                    selected: lanSelectedItem == .device(device.ip)
                )
                row.onClick = { [weak self] in
                    self?.lanSelectedItem = .device(device.ip)
                    self?.refreshLANPage()
                }
                addMasterRow(row, to: stack)
            }
        }
    }

    private func addMasterEmptyHint(_ text: String, to stack: NSStackView) {
        let empty = LANThemedLabel(text, size: 12, tone: .secondary)
        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 10),
            empty.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -10),
            empty.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 4),
            empty.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -4)
        ])
        stack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func addMasterSectionHeader(
        _ text: String,
        actionSymbol: String? = nil,
        actionTooltip: String? = nil,
        action: Selector? = nil,
        to stack: NSStackView
    ) {
        let label = LANThemedLabel(text, size: 12, weight: .semibold, tone: .secondary)
        let row = NSStackView(views: [label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(spacer)

        if let actionSymbol, let action {
            let button = MD3Button.makeIconButton(
                symbol: actionSymbol,
                tooltip: actionTooltip ?? "",
                style: .iconDestructive,
                size: 26,
                target: self,
                action: action
            )
            row.addArrangedSubview(button)
        }

        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -2)
        ])
        stack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func addMasterRow(_ row: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func addMasterSpacer(height: CGFloat, to stack: NSStackView) {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.heightAnchor.constraint(equalToConstant: height).isActive = true
        stack.addArrangedSubview(spacer)
    }

    // MARK: - Detail Column

    private func rebuildLANDetail(animated: Bool = false) {
        guard let container = lanDetailContainer else { return }
        lanRenderedSelection = lanSelectedItem
        container.subviews.forEach { $0.removeFromSuperview() }

        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.wantsLayer = true
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        switch lanSelectedItem {
        case .proxy:
            buildLANProxyDetail(in: contentStack)
        case .gateway:
            buildLANGatewayDetail(in: contentStack)
        case .device(let ip):
            if let device = lanDeviceTracker.snapshot(forIP: ip) {
                buildLANDeviceDetail(device, in: contentStack)
            } else {
                buildLANProxyDetail(in: contentStack)
            }
        }

        container.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: container.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
        ])

        if animated, let layer = contentStack.layer {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0

            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = 10.0
            slide.toValue = 0.0

            let group = CAAnimationGroup()
            group.animations = [fade, slide]
            group.duration = 0.22
            group.timingFunction = MD3Motion.emphasizedDecelerate
            layer.add(group, forKey: "lanDetailEnter")
        }
    }

    private func buildLANProxyDetail(in stack: NSStackView) {
        let settings = LANSharingConfig.snapshot()
        let activeIP = lanSelectedIP ?? lanAddresses.first?.ip ?? "未检测到局域网 IP"
        let localMixedPort = getMixedProxyPort()

        // 1. Service Status Card
        let statusChip = MD3StatusChip()
        statusChip.status = isLANProxyEnabled ? .active : .inactive
        statusChip.translatesAutoresizingMaskIntoConstraints = false
        self.lanProxyStatusChip = statusChip

        let toggle = MD3Switch()
        toggle.setOn(isLANProxyEnabled, animated: false)
        toggle.target = self
        toggle.action = #selector(lanProxySwitchToggled(_:))
        toggle.translatesAutoresizingMaskIntoConstraints = false
        self.lanProxySwitch = toggle

        let trailingStatus = NSStackView(views: [statusChip, toggle])
        trailingStatus.orientation = .horizontal
        trailingStatus.alignment = .centerY
        trailingStatus.spacing = 12
        trailingStatus.translatesAutoresizingMaskIntoConstraints = false

        let toggleRow = makeLANRow(
            icon: "network",
            title: "局域网代理",
            subtitle: "同局域网设备手动填写代理地址与端口接入（HTTP / SOCKS5 合一，非热点）",
            trailing: trailingStatus
        )
        let statusCard = makeLANPanel(rows: [toggleRow])
        stack.addArrangedSubview(statusCard)
        statusCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        appendLANFirewallAndPortNotices(in: stack, portConflict: lanProxyPortConflict, portLabel: "代理端口 \(settings.proxyPort)")

        // 2. Connection Info Grouped Card
        let ipPopup = MD3PopUpButton()
        ipPopup.removeAllItems()
        if lanAddresses.isEmpty {
            ipPopup.addItem(withTitle: "未检测到局域网 IP")
            ipPopup.isEnabled = false
        } else {
            for addr in lanAddresses {
                let suffix = addr.isPrimary ? " (\(addr.displayName) · 默认)" : " (\(addr.displayName))"
                ipPopup.addItem(withTitle: "\(addr.ip)\(suffix)")
            }
            if let idx = lanAddresses.firstIndex(where: { $0.ip == activeIP }) {
                ipPopup.selectItem(at: idx)
            }
            ipPopup.isEnabled = true
        }
        ipPopup.target = self
        ipPopup.action = #selector(lanIPSelectionChanged(_:))
        ipPopup.translatesAutoresizingMaskIntoConstraints = false
        ipPopup.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
        ipPopup.widthAnchor.constraint(equalToConstant: 240).isActive = true
        self.lanIPPopup = ipPopup

        let refreshIPButton = MD3Button.makeIconButton(
            symbol: "arrow.clockwise",
            tooltip: "刷新本机局域网地址",
            style: .icon,
            target: self,
            action: #selector(refreshLANAddressesClicked)
        )

        let ipTrailing = NSStackView(views: [ipPopup, refreshIPButton])
        ipTrailing.orientation = .horizontal
        ipTrailing.alignment = .centerY
        ipTrailing.spacing = 8
        ipTrailing.translatesAutoresizingMaskIntoConstraints = false

        let ipRow = makeLANRow(
            icon: "wifi",
            title: "本机局域网 IP",
            subtitle: "多网卡时可切换用于展示和复制的地址",
            trailing: ipTrailing
        )

        let addressValue = "\(activeIP):\(settings.proxyPort)"
        let addressLabel = LANThemedLabel(addressValue, size: 13.5, weight: .semibold, tone: .primary, monospaced: true)
        addressLabel.isSelectable = true
        self.lanProxyAddressLabel = addressLabel

        let copyAddressBtn = MD3Button.makeIconButton(
            symbol: "doc.on.doc",
            tooltip: "复制代理地址",
            style: .icon,
            target: self,
            action: #selector(copyLANProxyAddressClicked)
        )

        let addressTrailing = NSStackView(views: [addressLabel, copyAddressBtn])
        addressTrailing.orientation = .horizontal
        addressTrailing.alignment = .centerY
        addressTrailing.spacing = 10
        addressTrailing.translatesAutoresizingMaskIntoConstraints = false

        let addressRow = makeLANRow(
            icon: "link",
            title: "代理地址",
            subtitle: "HTTP 与 SOCKS5 共用此混合端口",
            trailing: addressTrailing
        )

        let cmdText = settings.shellExportCommand(host: activeIP, masked: true)
        let cmdLabel = LANThemedLabel(cmdText, size: 11.5, tone: .secondary, monospaced: true)
        cmdLabel.isSelectable = true
        cmdLabel.lineBreakMode = .byCharWrapping
        cmdLabel.maximumNumberOfLines = 0
        cmdLabel.usesSingleLineMode = false
        cmdLabel.cell?.wraps = true
        self.lanShellCommandLabel = cmdLabel

        let copyCmdBtn = MD3Button.makeIconButton(
            symbol: "doc.on.doc",
            tooltip: "复制终端代理命令",
            style: .icon,
            target: self,
            action: #selector(copyLANShellCommandClicked)
        )

        let cmdHeaderRow = makeLANRow(
            icon: "apple.terminal",
            title: "终端环境变量",
            subtitle: "适用于同局域网内的终端 / curl / git",
            trailing: copyCmdBtn
        )

        let cmdBox = LANCodeSurfaceView()
        cmdBox.addSubview(cmdLabel)
        NSLayoutConstraint.activate([
            cmdLabel.leadingAnchor.constraint(equalTo: cmdBox.leadingAnchor, constant: 12),
            cmdLabel.trailingAnchor.constraint(equalTo: cmdBox.trailingAnchor, constant: -12),
            cmdLabel.topAnchor.constraint(equalTo: cmdBox.topAnchor, constant: 9),
            cmdLabel.bottomAnchor.constraint(equalTo: cmdBox.bottomAnchor, constant: -9)
        ])

        let cmdRow = NSView()
        cmdRow.translatesAutoresizingMaskIntoConstraints = false
        cmdRow.addSubview(cmdHeaderRow)
        cmdRow.addSubview(cmdBox)
        NSLayoutConstraint.activate([
            cmdHeaderRow.leadingAnchor.constraint(equalTo: cmdRow.leadingAnchor),
            cmdHeaderRow.trailingAnchor.constraint(equalTo: cmdRow.trailingAnchor),
            cmdHeaderRow.topAnchor.constraint(equalTo: cmdRow.topAnchor),

            cmdBox.leadingAnchor.constraint(equalTo: cmdRow.leadingAnchor, constant: 34),
            cmdBox.trailingAnchor.constraint(equalTo: cmdRow.trailingAnchor),
            cmdBox.topAnchor.constraint(equalTo: cmdHeaderRow.bottomAnchor, constant: 4),
            cmdBox.bottomAnchor.constraint(equalTo: cmdRow.bottomAnchor, constant: -6)
        ])

        let infoCard = makeLANGroupedCard(
            title: "接入信息",
            rows: [ipRow, addressRow, cmdRow],
            footer: "设备接入方式：确保设备与本机连接同一路由器，在 Wi-Fi 代理中选择「手动」，服务器填写 \(activeIP)，端口填写 \(settings.proxyPort)。"
        )
        stack.addArrangedSubview(infoCard)
        infoCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 3. Port & Authentication Grouped Card
        let fieldWidth: CGFloat = 240

        let portField = MD3TextField(string: "\(settings.proxyPort)")
        portField.placeholderString = "\(LANSharingConfig.defaultProxyPort)"
        portField.translatesAutoresizingMaskIntoConstraints = false
        portField.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
        portField.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        self.lanPortField = portField

        let portRow = makeLANRow(
            icon: "number",
            title: "监听端口",
            subtitle: "与本机 \(localMixedPort) 端口隔离，范围 1024–65535",
            trailing: portField
        )

        let authCheckbox = MD3Checkbox(checkboxWithTitle: "", target: self, action: #selector(lanAuthCheckboxChanged(_:)))
        authCheckbox.state = settings.authEnabled ? .on : .off
        authCheckbox.translatesAutoresizingMaskIntoConstraints = false
        self.lanAuthCheckbox = authCheckbox

        let authRow = makeLANRow(
            icon: "lock.shield",
            title: "身份认证",
            subtitle: "仅作用于局域网代理，不影响 Mac 本机系统代理",
            trailing: authCheckbox
        )

        let userField = MD3TextField(string: settings.authUsername)
        userField.placeholderString = LANSharingConfig.defaultAuthUsername
        userField.isEnabled = settings.authEnabled
        userField.translatesAutoresizingMaskIntoConstraints = false
        userField.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
        userField.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        self.lanAuthUsernameField = userField

        let userRow = makeLANRow(
            icon: "person",
            title: "用户名",
            subtitle: "局域网客户端认证账号",
            trailing: userField
        )

        let passwordValue = lanDraftPassword ?? settings.authPassword
        let passFieldWidth = fieldWidth - (ConsoleControlLayout.actionHeight + 8) * 2
        let passField: NSTextField
        if isLANPasswordVisible {
            let plainField = MD3TextField(string: passwordValue)
            plainField.placeholderString = "留空则无法开启认证"
            plainField.isEnabled = settings.authEnabled
            passField = plainField
        } else {
            let secureField = LANSecurePasswordField(string: passwordValue)
            secureField.placeholderString = "留空则无法开启认证"
            secureField.isEnabled = settings.authEnabled
            passField = secureField
        }
        passField.translatesAutoresizingMaskIntoConstraints = false
        passField.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
        passField.widthAnchor.constraint(equalToConstant: max(120, passFieldWidth)).isActive = true
        self.lanAuthPasswordField = passField

        let togglePassVisBtn = MD3Button.makeIconButton(
            symbol: isLANPasswordVisible ? "eye.slash" : "eye",
            tooltip: isLANPasswordVisible ? "隐藏密码" : "显示密码",
            style: .icon,
            target: self,
            action: #selector(toggleLANPasswordVisibilityClicked)
        )
        togglePassVisBtn.isEnabled = settings.authEnabled
        self.lanPasswordVisibilityButton = togglePassVisBtn

        let genPassBtn = MD3Button.makeIconButton(
            symbol: "die.face.5",
            tooltip: "生成随机密码",
            style: .icon,
            target: self,
            action: #selector(generateLANPasswordClicked)
        )
        genPassBtn.isEnabled = settings.authEnabled
        self.lanGeneratePasswordButton = genPassBtn

        let passTrailing = NSStackView(views: [passField, togglePassVisBtn, genPassBtn])
        passTrailing.orientation = .horizontal
        passTrailing.alignment = .centerY
        passTrailing.spacing = 8
        passTrailing.translatesAutoresizingMaskIntoConstraints = false

        let passRow = makeLANRow(
            icon: "key",
            title: "密码",
            subtitle: "独立保存于本机受保护密钥文件（0600）",
            trailing: passTrailing
        )

        let saveButton = MD3Button()
        saveButton.title = "保存并应用"
        saveButton.style = .filled
        saveButton.target = self
        saveButton.action = #selector(saveLANProxySettingsClicked)
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

        let saveRow = NSView()
        saveRow.translatesAutoresizingMaskIntoConstraints = false
        saveRow.addSubview(saveButton)
        NSLayoutConstraint.activate([
            saveButton.leadingAnchor.constraint(equalTo: saveRow.leadingAnchor, constant: 34),
            saveButton.topAnchor.constraint(equalTo: saveRow.topAnchor, constant: 6),
            saveButton.bottomAnchor.constraint(equalTo: saveRow.bottomAnchor, constant: -4),
            saveButton.trailingAnchor.constraint(lessThanOrEqualTo: saveRow.trailingAnchor)
        ])

        let configCard = makeLANGroupedCard(
            title: "端口与身份认证",
            rows: [portRow, authRow, userRow, passRow, saveRow],
            footer: "修改端口或认证凭据后点击「保存并应用」；若局域网代理正在运行，将自动重载代理核心使新配置生效。"
        )
        stack.addArrangedSubview(configCard)
        configCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildLANGatewayDetail(in stack: NSStackView) {
        let activeIP = lanSelectedIP ?? lanAddresses.first?.ip ?? "未检测到局域网 IP"
        let tunStatus = TunServiceManager.status(store: store)

        // 1. Gateway Status & Toggle Card
        let statusChip = MD3StatusChip()
        statusChip.status = isLANGatewayEnabled ? .active : .inactive
        statusChip.translatesAutoresizingMaskIntoConstraints = false
        self.lanGatewayStatusChip = statusChip

        let toggle = MD3Switch()
        toggle.setOn(isLANGatewayEnabled, animated: false)
        toggle.target = self
        toggle.action = #selector(lanGatewaySwitchToggled(_:))
        toggle.translatesAutoresizingMaskIntoConstraints = false
        self.lanGatewaySwitch = toggle

        let trailingStatus = NSStackView(views: [statusChip, toggle])
        trailingStatus.orientation = .horizontal
        trailingStatus.alignment = .centerY
        trailingStatus.spacing = 12
        trailingStatus.translatesAutoresizingMaskIntoConstraints = false

        let toggleRow = makeLANRow(
            icon: "wifi.router",
            title: "局域网网关",
            subtitle: "透明旁路由模式：设备改网关与 DNS 即可走代理，无需配置代理端口（与局域网代理互斥）",
            trailing: trailingStatus
        )
        let statusCard = makeLANPanel(rows: [toggleRow])
        stack.addArrangedSubview(statusCard)
        statusCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Optional warning card if TUN service is not installed or needs update to v28
        if !tunStatus.isUsable {
            let goTunBtn = MD3Button()
            goTunBtn.title = tunStatus.needsUpdate ? "前往更新" : "前往安装"
            goTunBtn.style = .filled
            goTunBtn.target = self
            goTunBtn.action = #selector(openTunSettingsFromLANClicked)
            goTunBtn.translatesAutoresizingMaskIntoConstraints = false
            goTunBtn.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

            let warnRow = makeLANRow(
                icon: "exclamationmark.triangle",
                title: tunStatus.needsUpdate ? "需要更新 TUN 守护服务" : "尚未安装 TUN 守护服务",
                subtitle: tunStatus.needsUpdate
                    ? "当前 TUN 守护脚本版本不支持局域网网关转发与 NAT，请重新安装后开启"
                    : "局域网网关依赖 root TUN 守护进程，请先安装 TUN 服务",
                trailing: goTunBtn
            )
            let warnCard = makeLANPanel(rows: [warnRow])
            stack.addArrangedSubview(warnCard)
            warnCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        appendLANFirewallAndPortNotices(in: stack, portConflict: nil, portLabel: "DNS 端口 53")

        // 2. Gateway Connection Info Card
        let ipPopup = MD3PopUpButton()
        ipPopup.removeAllItems()
        if lanAddresses.isEmpty {
            ipPopup.addItem(withTitle: "未检测到局域网 IP")
            ipPopup.isEnabled = false
        } else {
            for addr in lanAddresses {
                let suffix = addr.isPrimary ? " (\(addr.displayName) · 默认)" : " (\(addr.displayName))"
                ipPopup.addItem(withTitle: "\(addr.ip)\(suffix)")
            }
            if let idx = lanAddresses.firstIndex(where: { $0.ip == activeIP }) {
                ipPopup.selectItem(at: idx)
            }
            ipPopup.isEnabled = true
        }
        ipPopup.target = self
        ipPopup.action = #selector(lanIPSelectionChanged(_:))
        ipPopup.translatesAutoresizingMaskIntoConstraints = false
        ipPopup.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
        ipPopup.widthAnchor.constraint(equalToConstant: 240).isActive = true
        self.lanIPPopup = ipPopup

        let refreshIPButton = MD3Button.makeIconButton(
            symbol: "arrow.clockwise",
            tooltip: "刷新本机局域网地址与端口状态",
            style: .icon,
            target: self,
            action: #selector(refreshLANAddressesClicked)
        )

        let ipTrailing = NSStackView(views: [ipPopup, refreshIPButton])
        ipTrailing.orientation = .horizontal
        ipTrailing.alignment = .centerY
        ipTrailing.spacing = 8
        ipTrailing.translatesAutoresizingMaskIntoConstraints = false

        let ipRow = makeLANRow(
            icon: "wifi",
            title: "本机局域网 IP",
            subtitle: "作为同局域网其他设备的默认网关与 DNS 服务器",
            trailing: ipTrailing
        )

        let gwLabel = LANThemedLabel(activeIP, size: 13.5, weight: .semibold, tone: .primary, monospaced: true)
        gwLabel.isSelectable = true
        let copyGWBtn = MD3Button.makeIconButton(
            symbol: "doc.on.doc",
            tooltip: "复制网关与 DNS 地址",
            style: .icon,
            target: self,
            action: #selector(copyLANGatewayIPClicked)
        )
        let gwTrailing = NSStackView(views: [gwLabel, copyGWBtn])
        gwTrailing.orientation = .horizontal
        gwTrailing.alignment = .centerY
        gwTrailing.spacing = 10
        gwTrailing.translatesAutoresizingMaskIntoConstraints = false

        let gwRow = makeLANRow(
            icon: "arrow.triangle.branch",
            title: "网关 & DNS 地址",
            subtitle: "在目标设备的静态 IP 设置中，将路由器（网关）与 DNS 均填写此地址",
            trailing: gwTrailing
        )

        let dnsStatusText: String
        let dnsTone: LANThemedLabel.Tone
        if let conflict = lanPort53Conflict {
            dnsStatusText = "端口冲突：\(conflict.processName) (PID \(conflict.pid))"
            dnsTone = .accent
        } else {
            dnsStatusText = isLANGatewayEnabled ? "运行中 (0.0.0.0:53)" : "53 端口可用"
            dnsTone = isLANGatewayEnabled ? .success : .secondary
        }
        let dnsStatusLabel = LANThemedLabel(dnsStatusText, size: 12.5, weight: .medium, tone: dnsTone)
        self.lanGatewayDNSStatusLabel = dnsStatusLabel
        let dnsRow = makeLANRow(
            icon: "server.rack",
            title: "DNS 接管服务 (:53)",
            subtitle: "自动拦截并分流局域网设备的 DNS 查询，支持 Fake-IP",
            trailing: dnsStatusLabel
        )

        let infoCard = makeLANGroupedCard(
            title: "接入信息",
            rows: [ipRow, gwRow, dnsRow],
            footer: "设备接入方式：在手机、Apple TV 或 Switch 的 Wi-Fi 设置中将 IP 配置改为「手动」，保留原设备 IP 与子网掩码，将「路由器（网关）」和「DNS」均改为 \(activeIP)。"
        )
        stack.addArrangedSubview(infoCard)
        infoCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 3. Gateway Options Card
        let keepAwakeCheckbox = MD3Checkbox(checkboxWithTitle: "", target: self, action: #selector(lanKeepAwakeCheckboxChanged(_:)))
        keepAwakeCheckbox.state = LANSharingConfig.keepAwakeEnabled ? .on : .off
        keepAwakeCheckbox.translatesAutoresizingMaskIntoConstraints = false
        self.lanKeepAwakeCheckbox = keepAwakeCheckbox

        let keepAwakeRow = makeLANRow(
            icon: "moon.zzz",
            title: "网关运行时防止系统休眠",
            subtitle: "使用 IOKit 电源断言阻止 Mac 自动进入休眠，避免局域网设备断网",
            trailing: keepAwakeCheckbox
        )

        let optionsCard = makeLANGroupedCard(
            title: "网关选项",
            rows: [keepAwakeRow],
            footer: "关闭局域网网关、关闭 TUN 或退出 TungBox 时，系统内核转发（net.inet.ip.forwarding）与专属 pf NAT 规则（com.apple/tungbox.gateway）均会自动清理还原。"
        )
        stack.addArrangedSubview(optionsCard)
        optionsCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildLANDeviceDetail(_ device: LANDeviceSnapshot, in stack: NSStackView) {
        let iconView = LANThemedIconView(
            symbol: device.icon.rawValue,
            pointSize: 22,
            weight: .medium,
            tone: device.isOnline ? .primary : .secondary
        )
        iconView.widthAnchor.constraint(equalToConstant: 28).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let nameLabel = LANThemedLabel(device.displayName, size: 16, weight: .semibold, tone: .primary)
        let stateText = device.isOnline ? "在线 · \(device.accessType.displayName)" : "离线 · 最近活跃 \(formatRelativeLANTime(device.lastSeenAt))"
        let stateLabel = LANThemedLabel(stateText, size: 12, tone: device.isOnline ? .success : .secondary)
        let nameStack = NSStackView(views: [nameLabel, stateLabel])
        nameStack.orientation = .vertical
        nameStack.alignment = .leading
        nameStack.spacing = 2

        let editBtn = MD3Button.makeIconButton(
            symbol: "pencil",
            tooltip: "编辑设备备注",
            style: .icon,
            target: self,
            action: #selector(editSelectedLANDeviceClicked)
        )

        let inspectBtn = MD3Button.makeIconButton(
            symbol: "arrow.left.arrow.right",
            tooltip: "在连接页查看此设备流量",
            style: .iconPrimary,
            target: self,
            action: #selector(inspectSelectedLANDeviceConnectionsClicked)
        )

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let headerRow = NSStackView(views: [iconView, nameStack, spacer, editBtn, inspectBtn])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 12
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let headerCard = makeLANPanel(rows: [headerRow])
        stack.addArrangedSubview(headerCard)
        headerCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let macDisplay: String
        let macIsMono: Bool
        if let mac = device.mac, !mac.isEmpty {
            if LANDeviceIdentifier.isRandomizedMAC(mac) {
                macDisplay = "随机 MAC"
                macIsMono = false
            } else {
                macDisplay = mac
                macIsMono = true
            }
        } else {
            macDisplay = "暂未解析"
            macIsMono = false
        }

        let items: [(icon: String, key: String, value: String, mono: Bool)] = [
            ("network", "IP 地址", device.ip, true),
            ("cpu", "MAC 地址", macDisplay, macIsMono),
            ("point.3.connected.trianglepath.dotted", "接入方式", device.accessType.displayName, false),
            ("arrow.left.arrow.right", "当前活跃连接", "\(device.activeConnections)", true),
            ("speedometer", "实时速率", "↑ \(formatBytes(device.uploadSpeed))/s   ↓ \(formatBytes(device.downloadSpeed))/s", true),
            ("chart.bar", "累计流量", "↑ \(formatBytes(SaturatingArithmetic.clampedInt(device.totalUpload)))   ↓ \(formatBytes(SaturatingArithmetic.clampedInt(device.totalDownload)))", true),
            ("clock", "最近活跃", formatExactLANTime(device.lastSeenAt), true)
        ]

        let statRows = items.map { item -> NSView in
            let valueLabel = LANThemedLabel(item.value, size: 13, weight: .medium, tone: .primary, monospaced: item.mono)
            valueLabel.isSelectable = true
            return makeLANRow(icon: item.icon, title: item.key, trailing: valueLabel)
        }

        let statsCard = makeLANGroupedCard(title: "设备详情与流量统计", rows: statRows)
        stack.addArrangedSubview(statsCard)
        statsCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    // MARK: - MD3 Grouped Card Helpers (Zero Observer Growth)

    private func makeLANRow(
        icon: String,
        title: String,
        subtitle: String? = nil,
        trailing: NSView,
        alignTop: Bool = false
    ) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let iconView = LANThemedIconView(symbol: icon, pointSize: 15, weight: .regular, tone: .secondary)

        let titleLabel = LANThemedLabel(title, size: 13.5, weight: .medium, tone: .primary)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        let textStack = NSStackView(views: [titleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        if let subtitle, !subtitle.isEmpty {
            let subLabel = LANThemedLabel(subtitle, size: 11.5, weight: .regular, tone: .secondary)
            subLabel.lineBreakMode = .byWordWrapping
            subLabel.maximumNumberOfLines = alignTop ? 3 : 2
            subLabel.usesSingleLineMode = false
            subLabel.cell?.wraps = true
            textStack.addArrangedSubview(subLabel)
        }

        trailing.translatesAutoresizingMaskIntoConstraints = false
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)

        container.addSubview(iconView)
        container.addSubview(textStack)
        container.addSubview(trailing)

        if alignTop {
            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                iconView.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
                iconView.widthAnchor.constraint(equalToConstant: 20),
                iconView.heightAnchor.constraint(equalToConstant: 20),

                textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
                textStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
                textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16),
                textStack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -10),

                trailing.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                trailing.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
                trailing.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
            ])
        } else {
            NSLayoutConstraint.activate([
                container.heightAnchor.constraint(greaterThanOrEqualToConstant: subtitle == nil ? 44 : 52),

                iconView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                iconView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 20),
                iconView.heightAnchor.constraint(equalToConstant: 20),

                textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
                textStack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16),

                trailing.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                trailing.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
        }

        return container
    }

    private func makeLANPanel(rows: [NSView]) -> MD3Panel {
        let panel = MD3Panel()
        panel.type = .filled
        panel.translatesAutoresizingMaskIntoConstraints = false

        var arranged: [NSView] = []
        for (index, row) in rows.enumerated() {
            arranged.append(row)
            if index < rows.count - 1 {
                arranged.append(LANRowDividerView())
            }
        }

        let stack = NSStackView(views: arranged)
        stack.orientation = .vertical
        stack.spacing = 6
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -10)
        ])
        for item in arranged {
            item.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
            item.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }
        return panel
    }

    private func makeLANGroupedCard(title: String, rows: [NSView], footer: String? = nil) -> NSView {
        let section = NSView()
        section.translatesAutoresizingMaskIntoConstraints = false

        let header = LANThemedLabel(title, size: 13, weight: .semibold, tone: .secondary)
        let panel = makeLANPanel(rows: rows)

        section.addSubview(header)
        section.addSubview(panel)

        var constraints = [
            header.leadingAnchor.constraint(equalTo: section.leadingAnchor, constant: 10),
            header.trailingAnchor.constraint(equalTo: section.trailingAnchor, constant: -10),
            header.topAnchor.constraint(equalTo: section.topAnchor),

            panel.leadingAnchor.constraint(equalTo: section.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: section.trailingAnchor),
            panel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8)
        ]

        if let footer, !footer.isEmpty {
            let footerLabel = LANThemedLabel(footer, size: 11.5, tone: .secondary)
            footerLabel.lineBreakMode = .byWordWrapping
            footerLabel.maximumNumberOfLines = 0
            footerLabel.usesSingleLineMode = false
            footerLabel.cell?.wraps = true
            footerLabel.cell?.isScrollable = false
            section.addSubview(footerLabel)
            constraints.append(contentsOf: [
                footerLabel.leadingAnchor.constraint(equalTo: section.leadingAnchor, constant: 12),
                footerLabel.trailingAnchor.constraint(equalTo: section.trailingAnchor, constant: -12),
                footerLabel.topAnchor.constraint(equalTo: panel.bottomAnchor, constant: 8),
                footerLabel.bottomAnchor.constraint(equalTo: section.bottomAnchor)
            ])
        } else {
            constraints.append(panel.bottomAnchor.constraint(equalTo: section.bottomAnchor))
        }

        NSLayoutConstraint.activate(constraints)
        return section
    }

    // MARK: - Actions

    @objc func lanProxySwitchToggled(_ sender: MD3Switch) {
        setLANSharingMode(sender.isOn ? .proxy : .off, source: "局域网页面")
    }

    @objc func lanGatewaySwitchToggled(_ sender: MD3Switch) {
        setLANSharingMode(sender.isOn ? .gateway : .off, source: "局域网页面")
    }

    @objc func lanKeepAwakeCheckboxChanged(_ sender: MD3Checkbox) {
        let enabled = sender.state == .on
        LANSharingConfig.keepAwakeEnabled = enabled
        syncLANKeepAwakeState()
        showToast(enabled ? "已开启网关防休眠" : "已关闭网关防休眠")
    }

    @objc func copyLANGatewayIPClicked() {
        guard let ip = lanSelectedIP ?? lanAddresses.first?.ip else {
            showToast("未检测到可用局域网 IP", style: .warning)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
        showToast("已复制网关地址：\(ip)")
    }

    private func appendLANFirewallAndPortNotices(in stack: NSStackView, portConflict: LANPortConflict?, portLabel: String) {
        var noticeRows: [NSView] = []

        if let title = lanFirewallState.warningTitle, let subtitle = lanFirewallState.warningSubtitle {
            let openFirewallBtn = MD3Button()
            openFirewallBtn.title = "防火墙设置"
            openFirewallBtn.style = .tonal
            openFirewallBtn.target = self
            openFirewallBtn.action = #selector(openFirewallSettingsFromLANClicked)
            openFirewallBtn.translatesAutoresizingMaskIntoConstraints = false
            openFirewallBtn.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

            noticeRows.append(makeLANRow(
                icon: "flame",
                title: title,
                subtitle: subtitle,
                trailing: openFirewallBtn
            ))
        }

        if let portConflict {
            let badge = LANThemedLabel("端口被占用", size: 12, weight: .semibold, tone: .accent)
            noticeRows.append(makeLANRow(
                icon: "exclamationmark.triangle",
                title: "\(portLabel) 冲突",
                subtitle: "\(portConflict.summary)，请更换端口或先关闭占用进程",
                trailing: badge
            ))
        }

        guard !noticeRows.isEmpty else { return }
        let noticeCard = makeLANPanel(rows: noticeRows)
        stack.addArrangedSubview(noticeCard)
        noticeCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    @objc func openFirewallSettingsFromLANClicked() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Firewall") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openTunSettingsFromLANClicked() {
        selectPage(.settings)
        showSettingsSubpage(at: 2)
    }

    @objc func lanIPSelectionChanged(_ sender: MD3PopUpButton) {
        let index = sender.indexOfSelectedItem
        guard lanAddresses.indices.contains(index) else { return }
        lanSelectedIP = lanAddresses[index].ip
        refreshLANPage(forceRebuildDetail: true)
    }

    @objc func refreshLANAddressesClicked() {
        refreshLANNetworkInfo(forceARP: true)
        triggerLANActiveDiscovery(force: true)
        showToast("已刷新本机局域网地址与设备信息")
    }

    @objc func copyLANProxyAddressClicked() {
        guard let ip = lanSelectedIP ?? lanAddresses.first?.ip else {
            showToast("未检测到可用局域网 IP", style: .warning)
            return
        }
        let text = "\(ip):\(LANSharingConfig.proxyPort)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("已复制代理地址：\(text)")
    }

    @objc func copyLANShellCommandClicked() {
        guard let ip = lanSelectedIP ?? lanAddresses.first?.ip else {
            showToast("未检测到可用局域网 IP", style: .warning)
            return
        }
        let command = LANSharingConfig.snapshot().shellExportCommand(host: ip)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        showToast("已复制终端代理命令")
    }

    @objc func lanAuthCheckboxChanged(_ sender: MD3Checkbox) {
        let enabled = sender.state == .on
        lanAuthUsernameField?.isEnabled = enabled
        lanAuthPasswordField?.isEnabled = enabled
        lanPasswordVisibilityButton?.isEnabled = enabled
        lanGeneratePasswordButton?.isEnabled = enabled
    }

    @objc func toggleLANPasswordVisibilityClicked() {
        lanDraftPassword = lanAuthPasswordField?.stringValue
        isLANPasswordVisible.toggle()
        refreshLANPage(forceRebuildDetail: true)
    }

    @objc func generateLANPasswordClicked() {
        let generated = LANSharingConfig.generateRandomPassword()
        lanDraftPassword = generated
        lanAuthPasswordField?.stringValue = generated
    }

    @objc func saveLANProxySettingsClicked() {
        let portText = lanPortField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let port = Int(portText) else {
            showToast("请输入有效的端口号", style: .warning)
            return
        }
        if let errorMessage = LANSharingConfig.validateProxyPort(port, localMixedPort: getMixedProxyPort()) {
            showToast(errorMessage, style: .warning)
            return
        }

        let authEnabled = lanAuthCheckbox?.state == .on
        let username = lanAuthUsernameField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let password = lanAuthPasswordField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if authEnabled && (username.isEmpty || password.isEmpty) {
            showToast("启用身份认证时，用户名和密码均不能为空", style: .warning)
            return
        }

        do {
            try LANSharingConfig.savePassword(password)
        } catch {
            showError(error)
            return
        }

        LANSharingConfig.proxyPort = port
        LANSharingConfig.authEnabled = authEnabled
        LANSharingConfig.authUsername = username.isEmpty ? LANSharingConfig.defaultAuthUsername : username
        lanDraftPassword = nil
        isLANPasswordVisible = false

        refreshLANPage(forceRebuildDetail: true)
        if isLANProxyEnabled {
            appendLog("[局域网] 代理设置已更新（端口 \(port)，认证：\(authEnabled ? "开" : "关")），正在重载代理核心\n")
            reconcileRuntime(reason: "更新局域网代理设置", forceRestart: true, refreshNodeDelays: false)
            showToast("已保存并应用局域网代理设置")
        } else {
            showToast("局域网代理设置已保存")
        }
    }

    @objc func clearOfflineLANDevicesClicked() {
        let removed = lanDeviceTracker.clearOfflineDevices()
        if removed > 0 {
            persistLANDevices(force: true)
            refreshLANPage()
            showToast("已清理 \(removed) 条离线设备记录")
        }
    }

    @objc func inspectSelectedLANDeviceConnectionsClicked() {
        guard case .device(let ip) = lanSelectedItem else { return }
        connectionSourceFilter = .lan
        connectionSourceFilterControl.selectedSegment = ConnectionSourceFilter.lan.rawValue
        connectionFilterField.stringValue = ip
        selectPage(.connections)
        refreshConnectionsTable()
    }

    @objc func editSelectedLANDeviceClicked() {
        guard case .device(let ip) = lanSelectedItem,
              let device = lanDeviceTracker.snapshot(forIP: ip) else { return }

        let nameField = MD3TextField(string: device.customName ?? "")
        nameField.placeholderString = "例如：我的 iPhone / 客厅 Apple TV"
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

        let iconPopup = MD3PopUpButton()
        iconPopup.removeAllItems()
        for icon in LANDeviceIcon.allCases {
            iconPopup.addItem(withTitle: icon.displayName)
        }
        if let idx = LANDeviceIcon.allCases.firstIndex(of: device.icon) {
            iconPopup.selectItem(at: idx)
        }
        iconPopup.translatesAutoresizingMaskIntoConstraints = false
        iconPopup.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

        let form = NSStackView(views: [
            LANThemedLabel("设备名称", size: 12, weight: .medium, tone: .secondary),
            nameField,
            LANThemedLabel("设备图标", size: 12, weight: .medium, tone: .secondary),
            iconPopup
        ])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8
        form.translatesAutoresizingMaskIntoConstraints = false
        nameField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        iconPopup.widthAnchor.constraint(equalToConstant: 300).isActive = true

        let dialog = showMD3Dialog(
            title: "编辑设备备注",
            message: "为 \(ip) 设置便于识别的名称和图标。",
            customView: form,
            confirmTitle: "保存",
            cancelTitle: "取消"
        )
        dialog.onConfirm = { [weak self, weak dialog] in
            guard let self else { return }
            let iconIndex = iconPopup.indexOfSelectedItem
            let icon = LANDeviceIcon.allCases.indices.contains(iconIndex) ? LANDeviceIcon.allCases[iconIndex] : .other
            self.lanDeviceTracker.updateMetadata(ip: ip, customName: nameField.stringValue, icon: icon)
            self.persistLANDevices(force: true)
            self.refreshLANPage()
            dialog?.dismiss()
        }
        dialog.onCancel = { [weak dialog] in
            dialog?.dismiss()
        }
    }

    private func formatRelativeLANTime(_ date: Date) -> String {
        let delta = max(0, Int(Date().timeIntervalSince(date)))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(delta / 60) 分钟前" }
        if delta < 86400 { return "\(delta / 3600) 小时前" }
        return "\(delta / 86400) 天前"
    }

    private func formatExactLANTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

private final class FlippedClipContentView: NSView {
    override var isFlipped: Bool { true }
}
