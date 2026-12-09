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

        iconView.image = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.stringValue = subtitle
        subtitleLabel.font = .systemFont(ofSize: 11)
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

    private func applyColors() {
        if isSelectedRow {
            layer?.backgroundColor = MD3.primaryContainer.cgColor
            iconView.contentTintColor = MD3.onPrimaryContainer
            titleLabel.textColor = MD3.onPrimaryContainer
            subtitleLabel.textColor = MD3.onPrimaryContainer.withAlphaComponent(0.75)
            badgeLabel.textColor = MD3.onPrimaryContainer
        } else {
            layer?.backgroundColor = isHovered ? MD3.surfaceContainerHigh.cgColor : NSColor.clear.cgColor
            iconView.contentTintColor = isMutedIcon ? MD3.onSurfaceVariant.withAlphaComponent(0.6) : MD3.primary
            titleLabel.textColor = isMutedIcon ? MD3.onSurfaceVariant : MD3.onSurface
            subtitleLabel.textColor = MD3.onSurfaceVariant
            badgeLabel.textColor = MD3.onSurfaceVariant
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

    override func mouseEntered(with event: NSEvent) {
        guard !isBlockedByMD3Dialog else { return }
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseUp(with event: NSEvent) {
        guard !isBlockedByMD3Dialog,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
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
        let subtitle = LANThemedLabel("向同一局域网下的手机、平板、主机等设备共享代理", size: 12, tone: .secondary)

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
            headerStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),

            masterPanel.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
            masterPanel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 18),
            masterPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -28),
            masterPanel.widthAnchor.constraint(equalToConstant: 264),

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

            detailScroll.leadingAnchor.constraint(equalTo: masterPanel.trailingAnchor, constant: 16),
            detailScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            detailScroll.topAnchor.constraint(equalTo: masterPanel.topAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: masterPanel.bottomAnchor),

            detailDocument.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            detailDocument.trailingAnchor.constraint(equalTo: detailScroll.contentView.trailingAnchor),
            detailDocument.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
            detailDocument.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor)
        ])

        refreshLANNetworkInfo(forceARP: true)
        refreshLANPage()
        return view
    }

    // MARK: - Data & State Sync

    func refreshLANPageIfVisible() {
        guard isConsoleWindowVisible, isLANPageSelected() else { return }
        refreshLANPage()
    }

    func refreshLANPage() {
        guard loadedTabIndices.contains(ConsolePage.lan.rawValue) else { return }
        rebuildLANMasterList()
        rebuildLANDetail()
    }

    func refreshLANNetworkInfo(forceARP: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldReadARP = forceARP || (now - lastLANARPProbeTime >= 15)
        guard !isProbingLANNetwork else { return }
        isProbingLANNetwork = true

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let addresses = LANNetworkInfo.activeLANAddresses()
            let arp = shouldReadARP ? LANNetworkInfo.readARPTable() : nil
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
                }
                if addressesChanged || arp != nil {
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
        if isLANPageSelected(), now - lastLANARPProbeTime >= 20 {
            refreshLANNetworkInfo(forceARP: true)
        }
        refreshLANPageIfVisible()
    }

    func persistLANDevices(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force, now - lastLANDevicesPersistTime < 10 { return }
        lastLANDevicesPersistTime = now
        store.saveLANDevices(lanDeviceTracker.allRecords)
    }

    func setLANSharingMode(_ targetMode: LANSharingMode, source: String) {
        if targetMode == .gateway {
            showToast("局域网网关（透明旁路由）将在下一阶段提供")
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
        }

        let previousMode = lanSharingMode
        guard previousMode != targetMode else {
            refreshLANPageIfVisible()
            return
        }

        lanSharingMode = targetMode
        LANSharingConfig.mode = targetMode
        refreshTrayIcon()
        refreshLANPageIfVisible()

        let actionName = targetMode == .proxy ? "开启" : "关闭"
        appendLog("[局域网] \(source)已\(actionName)局域网代理（端口 \(LANSharingConfig.proxyPort)）\n")
        RecentStatusTracker.shared.record("局域网代理已\(actionName)", level: .info)

        // If user proxy is already running, force restart so sing-box picks up the added/removed `lan-mixed-in` listener.
        let needRestart = runner.isRunning && (isSystemProxyEnabled || targetMode == .proxy)
        reconcileRuntime(reason: "\(source)\(actionName)局域网代理", forceRestart: needRestart, refreshNodeDelays: false)
    }

    // MARK: - Master Column

    private func rebuildLANMasterList() {
        guard let stack = lanMasterListStack else { return }
        stack.arrangedSubviews.forEach { view in
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let settings = LANSharingConfig.snapshot()
        let grouped = lanDeviceTracker.snapshots()

        // If the currently selected device was cleared, fall back to `.proxy`.
        if case .device(let ip) = lanSelectedItem,
           !grouped.online.contains(where: { $0.ip == ip }),
           !grouped.offline.contains(where: { $0.ip == ip }) {
            lanSelectedItem = .proxy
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
            badge: "Phase 2",
            activeDot: false,
            muted: true,
            selected: lanSelectedItem == .gateway
        )
        gatewayRow.onClick = { [weak self] in
            self?.lanSelectedItem = .gateway
            self?.refreshLANPage()
        }
        addMasterRow(gatewayRow, to: stack)

        addMasterSpacer(height: 8, to: stack)
        addMasterSectionHeader("在线设备 (\(grouped.online.count))", to: stack)

        if grouped.online.isEmpty {
            let empty = LANThemedLabel("暂无在线局域网设备", size: 12, tone: .secondary)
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
        } else {
            for device in grouped.online {
                let row = LANMasterRowView(
                    iconName: device.icon.rawValue,
                    title: device.displayName,
                    subtitle: "\(device.ip) · \(device.accessType.displayName)",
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
            actionTitle: grouped.offline.isEmpty ? nil : "清理",
            action: #selector(clearOfflineLANDevicesClicked),
            to: stack
        )

        if grouped.offline.isEmpty {
            let empty = LANThemedLabel("暂无离线记录", size: 12, tone: .secondary)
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
        } else {
            for device in grouped.offline {
                let row = LANMasterRowView(
                    iconName: device.icon.rawValue,
                    title: device.displayName,
                    subtitle: "\(device.ip) · \(formatRelativeLANTime(device.lastSeenAt))",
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

    private func addMasterSectionHeader(
        _ text: String,
        actionTitle: String? = nil,
        action: Selector? = nil,
        to stack: NSStackView
    ) {
        let label = LANThemedLabel(text, size: 11, weight: .semibold, tone: .secondary)
        let row = NSStackView(views: [label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(spacer)

        if let actionTitle, let action {
            let button = MD3Button()
            button.title = actionTitle
            button.style = .text
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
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

    private func rebuildLANDetail() {
        guard let container = lanDetailContainer else { return }
        container.subviews.forEach { $0.removeFromSuperview() }

        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 14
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
    }

    private func buildLANProxyDetail(in stack: NSStackView) {
        let settings = LANSharingConfig.snapshot()
        let activeIP = lanSelectedIP ?? lanAddresses.first?.ip ?? "未检测到局域网 IP"

        // 1. Header & Toggle Card
        let headerTitle = LANThemedLabel("局域网代理", size: 18, weight: .bold, tone: .primary)
        let headerSub = LANThemedLabel("同局域网设备手动填写代理地址与端口接入（HTTP / SOCKS5 混合端口，非热点）", size: 12, tone: .secondary)
        headerSub.lineBreakMode = .byWordWrapping
        headerSub.maximumNumberOfLines = 0
        headerSub.usesSingleLineMode = false

        let leftInfo = NSStackView(views: [headerTitle, headerSub])
        leftInfo.orientation = .vertical
        leftInfo.alignment = .leading
        leftInfo.spacing = 4

        let statusChip = MD3StatusChip()
        statusChip.status = isLANProxyEnabled ? .active : .inactive
        statusChip.translatesAutoresizingMaskIntoConstraints = false
        self.lanProxyStatusChip = statusChip

        let toggle = MD3Switch()
        toggle.isOn = isLANProxyEnabled
        toggle.target = self
        toggle.action = #selector(lanProxySwitchToggled(_:))
        toggle.translatesAutoresizingMaskIntoConstraints = false
        self.lanProxySwitch = toggle

        let headerRow = NSStackView(views: [leftInfo, NSView(), statusChip, toggle])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 12
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let statusCard = makeLANCard(views: [headerRow])
        stack.addArrangedSubview(statusCard)
        statusCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 2. Connection Info Card
        let ipLabel = LANThemedLabel("本机局域网 IP", size: 13, weight: .medium, tone: .secondary)
        let ipPopup = MD3PopUpButton()
        ipPopup.removeAllItems()
        if lanAddresses.isEmpty {
            ipPopup.addItem(withTitle: "未检测到局域网 IP")
            ipPopup.isEnabled = false
        } else {
            for addr in lanAddresses {
                let suffix = addr.isPrimary ? " (\(addr.interface) · 默认)" : " (\(addr.interface))"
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
        ipPopup.heightAnchor.constraint(equalToConstant: 34).isActive = true
        ipPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 210).isActive = true
        self.lanIPPopup = ipPopup

        let refreshIPButton = MD3Button()
        refreshIPButton.title = "刷新"
        refreshIPButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        refreshIPButton.style = .tonal
        refreshIPButton.target = self
        refreshIPButton.action = #selector(refreshLANAddressesClicked)
        refreshIPButton.translatesAutoresizingMaskIntoConstraints = false
        refreshIPButton.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let ipRow = NSStackView(views: [ipLabel, NSView(), ipPopup, refreshIPButton])
        ipRow.orientation = .horizontal
        ipRow.alignment = .centerY
        ipRow.spacing = 10

        let addressValue = "\(activeIP):\(settings.proxyPort)"
        let addressTitle = LANThemedLabel("代理地址（HTTP / SOCKS5）", size: 12, weight: .medium, tone: .secondary)
        let addressLabel = LANThemedLabel(addressValue, size: 14, weight: .semibold, tone: .primary, monospaced: true)
        addressLabel.isSelectable = true
        self.lanProxyAddressLabel = addressLabel

        let copyAddressBtn = MD3Button()
        copyAddressBtn.title = "复制地址"
        copyAddressBtn.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyAddressBtn.style = .outlined
        copyAddressBtn.target = self
        copyAddressBtn.action = #selector(copyLANProxyAddressClicked)
        copyAddressBtn.translatesAutoresizingMaskIntoConstraints = false
        copyAddressBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let addressRow = NSStackView(views: [addressLabel, NSView(), copyAddressBtn])
        addressRow.orientation = .horizontal
        addressRow.alignment = .centerY
        addressRow.spacing = 10

        let cmdTitle = LANThemedLabel("终端环境变量命令", size: 12, weight: .medium, tone: .secondary)
        let cmdLabel = LANThemedLabel(settings.shellExportCommand(host: activeIP), size: 11, tone: .secondary, monospaced: true)
        cmdLabel.isSelectable = true
        cmdLabel.lineBreakMode = .byCharWrapping
        cmdLabel.maximumNumberOfLines = 0
        cmdLabel.usesSingleLineMode = false
        self.lanShellCommandLabel = cmdLabel

        let copyCmdBtn = MD3Button()
        copyCmdBtn.title = "复制命令"
        copyCmdBtn.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        copyCmdBtn.style = .outlined
        copyCmdBtn.target = self
        copyCmdBtn.action = #selector(copyLANShellCommandClicked)
        copyCmdBtn.translatesAutoresizingMaskIntoConstraints = false
        copyCmdBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let cmdRow = NSStackView(views: [cmdLabel, copyCmdBtn])
        cmdRow.orientation = .horizontal
        cmdRow.alignment = .centerY
        cmdRow.spacing = 10

        let guideLabel = LANThemedLabel(
            "设备接入方式：确保设备与本机连接至同一路由器，在设备的 Wi-Fi 代理设置中选择「手动」，服务器填 \(activeIP)，端口填 \(settings.proxyPort)（HTTP 与 SOCKS5 共用此端口）。",
            size: 12,
            tone: .secondary
        )
        guideLabel.lineBreakMode = .byWordWrapping
        guideLabel.maximumNumberOfLines = 0
        guideLabel.usesSingleLineMode = false

        let infoCard = makeLANCard(title: "接入信息", views: [ipRow, addressTitle, addressRow, cmdTitle, cmdRow, guideLabel])
        stack.addArrangedSubview(infoCard)
        infoCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 3. Port & Authentication Card
        let portLabel = LANThemedLabel("监听端口", size: 13, weight: .medium, tone: .secondary)
        let portField = MD3TextField(string: "\(settings.proxyPort)")
        portField.placeholderString = "\(LANSharingConfig.defaultProxyPort)"
        portField.translatesAutoresizingMaskIntoConstraints = false
        portField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        portField.widthAnchor.constraint(equalToConstant: 120).isActive = true
        self.lanPortField = portField

        let portHint = LANThemedLabel("与本机 7890 端口隔离，修改端口或认证后点击保存立即生效", size: 12, tone: .secondary)
        let portRow = NSStackView(views: [portLabel, portField, portHint, NSView()])
        portRow.orientation = .horizontal
        portRow.alignment = .centerY
        portRow.spacing = 12

        let authCheckbox = MD3Checkbox(checkboxWithTitle: "启用身份认证（仅作用于局域网代理，不影响本机系统代理）", target: self, action: #selector(lanAuthCheckboxChanged(_:)))
        authCheckbox.state = settings.authEnabled ? .on : .off
        authCheckbox.translatesAutoresizingMaskIntoConstraints = false
        self.lanAuthCheckbox = authCheckbox

        let userLabel = LANThemedLabel("用户名", size: 13, weight: .medium, tone: .secondary)
        let userField = MD3TextField(string: settings.authUsername)
        userField.placeholderString = LANSharingConfig.defaultAuthUsername
        userField.isEnabled = settings.authEnabled
        userField.translatesAutoresizingMaskIntoConstraints = false
        userField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        userField.widthAnchor.constraint(equalToConstant: 180).isActive = true
        self.lanAuthUsernameField = userField

        let passLabel = LANThemedLabel("密码", size: 13, weight: .medium, tone: .secondary)
        let passField = MD3TextField(string: isLANPasswordVisible ? settings.authPassword : String(repeating: "•", count: settings.authPassword.count))
        if !isLANPasswordVisible {
            passField.stringValue = settings.authPassword
        }
        passField.placeholderString = "留空则无法开启认证"
        passField.isEnabled = settings.authEnabled
        passField.translatesAutoresizingMaskIntoConstraints = false
        passField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        passField.widthAnchor.constraint(equalToConstant: 180).isActive = true
        self.lanAuthPasswordField = passField

        let genPassBtn = MD3Button()
        genPassBtn.title = "随机密码"
        genPassBtn.style = .tonal
        genPassBtn.target = self
        genPassBtn.action = #selector(generateLANPasswordClicked)
        genPassBtn.isEnabled = settings.authEnabled
        genPassBtn.translatesAutoresizingMaskIntoConstraints = false
        genPassBtn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        self.lanPasswordVisibilityButton = genPassBtn

        let credRow = NSStackView(views: [userLabel, userField, passLabel, passField, genPassBtn, NSView()])
        credRow.orientation = .horizontal
        credRow.alignment = .centerY
        credRow.spacing = 10

        let saveButton = MD3Button()
        saveButton.title = "保存并应用"
        saveButton.style = .filled
        saveButton.target = self
        saveButton.action = #selector(saveLANProxySettingsClicked)
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

        let saveRow = NSStackView(views: [saveButton, NSView()])
        saveRow.orientation = .horizontal
        saveRow.alignment = .centerY

        let configCard = makeLANCard(title: "端口与身份认证", views: [portRow, authCheckbox, credRow, saveRow])
        stack.addArrangedSubview(configCard)
        configCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildLANGatewayDetail(in stack: NSStackView) {
        let title = LANThemedLabel("局域网网关（透明旁路由）", size: 18, weight: .bold, tone: .primary)
        let badge = LANThemedLabel("Phase 2 规划中", size: 12, weight: .semibold, tone: .accent)
        let headerRow = NSStackView(views: [title, NSView(), badge])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY

        let desc = LANThemedLabel(
            "局域网网关模式将复用 TungBox 的 root TUN 守护进程，在开启后自动启用内核 IPv4 转发、pf NAT 规则与 :53 DNS 接管。\n\n同一局域网下的手机、Apple TV、Switch 等设备只需将默认网关与 DNS 设为本机局域网 IP，即可透明走代理，无需逐个配置代理端口。\n\n该模式与「局域网代理」互斥切换，将在下一阶段（Phase 2）中完整上线。",
            size: 13,
            tone: .secondary
        )
        desc.lineBreakMode = .byWordWrapping
        desc.maximumNumberOfLines = 0
        desc.usesSingleLineMode = false

        let card = makeLANCard(views: [headerRow, desc])
        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildLANDeviceDetail(_ device: LANDeviceSnapshot, in stack: NSStackView) {
        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: device.icon.rawValue, accessibilityDescription: nil)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 24, weight: .medium)
        iconView.contentTintColor = device.isOnline ? MD3.primary : MD3.onSurfaceVariant
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 32).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let nameLabel = LANThemedLabel(device.displayName, size: 18, weight: .bold, tone: .primary)
        let stateText = device.isOnline ? "在线 · \(device.accessType.displayName)" : "离线 · 最近活跃 \(formatRelativeLANTime(device.lastSeenAt))"
        let stateLabel = LANThemedLabel(stateText, size: 12, tone: device.isOnline ? .success : .secondary)
        let nameStack = NSStackView(views: [nameLabel, stateLabel])
        nameStack.orientation = .vertical
        nameStack.alignment = .leading
        nameStack.spacing = 2

        let editBtn = MD3Button()
        editBtn.title = "编辑备注"
        editBtn.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
        editBtn.style = .tonal
        editBtn.target = self
        editBtn.action = #selector(editSelectedLANDeviceClicked)
        editBtn.translatesAutoresizingMaskIntoConstraints = false
        editBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let inspectBtn = MD3Button()
        inspectBtn.title = "查看连接"
        inspectBtn.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)
        inspectBtn.style = .filled
        inspectBtn.target = self
        inspectBtn.action = #selector(inspectSelectedLANDeviceConnectionsClicked)
        inspectBtn.translatesAutoresizingMaskIntoConstraints = false
        inspectBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let headerRow = NSStackView(views: [iconView, nameStack, NSView(), editBtn, inspectBtn])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 12

        let headerCard = makeLANCard(views: [headerRow])
        stack.addArrangedSubview(headerCard)
        headerCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let rows: [(String, String)] = [
            ("IP 地址", device.ip),
            ("MAC 地址", device.mac ?? "暂未解析"),
            ("接入方式", device.accessType.displayName),
            ("当前活跃连接", "\(device.activeConnections)"),
            ("实时速率", "↑ \(formatBytes(device.uploadSpeed))/s   ↓ \(formatBytes(device.downloadSpeed))/s"),
            ("累计流量", "↑ \(formatBytes(SaturatingArithmetic.clampedInt(device.totalUpload)))   ↓ \(formatBytes(SaturatingArithmetic.clampedInt(device.totalDownload)))"),
            ("最近活跃", formatExactLANTime(device.lastSeenAt))
        ]

        let detailViews: [NSView] = rows.map { key, value in
            let k = LANThemedLabel(key, size: 13, weight: .medium, tone: .secondary)
            let v = LANThemedLabel(value, size: 13, weight: .medium, tone: .primary, monospaced: key == "IP 地址" || key == "MAC 地址")
            v.isSelectable = true
            let row = NSStackView(views: [k, NSView(), v])
            row.orientation = .horizontal
            row.alignment = .centerY
            return row
        }

        let statsCard = makeLANCard(title: "设备详情与流量统计", views: detailViews)
        stack.addArrangedSubview(statsCard)
        statsCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func makeLANCard(title: String? = nil, views: [NSView]) -> MD3Panel {
        let panel = MD3Panel()
        panel.type = .filled
        panel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let title {
            let header = LANThemedLabel(title, size: 14, weight: .semibold, tone: .primary)
            stack.addArrangedSubview(header)
        }

        for item in views {
            item.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        panel.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -16)
        ])
        return panel
    }

    // MARK: - Actions

    @objc func lanProxySwitchToggled(_ sender: MD3Switch) {
        setLANSharingMode(sender.isOn ? .proxy : .off, source: "局域网页面")
    }

    @objc func lanIPSelectionChanged(_ sender: MD3PopUpButton) {
        let index = sender.indexOfSelectedItem
        guard lanAddresses.indices.contains(index) else { return }
        lanSelectedIP = lanAddresses[index].ip
        refreshLANPage()
    }

    @objc func refreshLANAddressesClicked() {
        refreshLANNetworkInfo(forceARP: true)
        showToast("已刷新本机局域网地址")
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
    }

    @objc func generateLANPasswordClicked() {
        lanAuthPasswordField?.stringValue = LANSharingConfig.generateRandomPassword()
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

        refreshLANPage()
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
        nameField.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let iconPopup = MD3PopUpButton()
        iconPopup.removeAllItems()
        for icon in LANDeviceIcon.allCases {
            iconPopup.addItem(withTitle: icon.displayName)
        }
        if let idx = LANDeviceIcon.allCases.firstIndex(of: device.icon) {
            iconPopup.selectItem(at: idx)
        }
        iconPopup.translatesAutoresizingMaskIntoConstraints = false
        iconPopup.heightAnchor.constraint(equalToConstant: 34).isActive = true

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
            let icon = LANDeviceIcon.allCases.indices.contains(iconIndex) ? LANDeviceIcon.allCases[iconIndex] : .network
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
