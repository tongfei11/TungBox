import AppKit
import Foundation

enum TrayIconStyle: Int {
    case iconOnly = 0
    case iconAndSpeed = 1
    case speedOnly = 2

    static let defaultsKey = "trayIconStyle"

    static var current: TrayIconStyle {
        TrayIconStyle(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .iconOnly
    }

    var title: String {
        switch self {
        case .iconOnly: return "仅显示图标"
        case .iconAndSpeed: return "显示图标和实时速度"
        case .speedOnly: return "仅显示实时速度"
        }
    }
}

struct TrayStatusPresentation: Equatable {
    let style: TrayIconStyle
    let iconName: String?
    let title: String

    var length: CGFloat {
        switch style {
        case .iconOnly: return 24
        case .speedOnly: return 52
        case .iconAndSpeed: return 78
        }
    }
}

enum TrayPresentationState {
    static func isActive(systemProxyEnabled: Bool, tunEnabled: Bool, lanProxyEnabled: Bool = false) -> Bool {
        systemProxyEnabled || tunEnabled || lanProxyEnabled
    }

    static func formatSpeed(_ bytes: Int) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var value = Double(bytes)
        var index = 0
        while value >= 999.5 && index < units.count - 1 {
            value /= 1024.0
            index += 1
        }
        return "\(Int(value.rounded()))\(units[index])"
    }

    static func buttonPresentation(
        style: TrayIconStyle,
        isActive: Bool,
        uploadSpeed: Int,
        downloadSpeed: Int
    ) -> TrayStatusPresentation {
        let iconName = style == .speedOnly ? nil : (isActive ? "on" : "off")
        let title = style == .iconOnly
            ? ""
            : "↑ \(formatSpeed(uploadSpeed))\n↓ \(formatSpeed(downloadSpeed))"
        return TrayStatusPresentation(style: style, iconName: iconName, title: title)
    }
}

extension MainWindowController {

    private var isTrayPresentationActive: Bool {
        TrayPresentationState.isActive(
            systemProxyEnabled: isSystemProxyEnabled,
            tunEnabled: isTunEnabled,
            lanProxyEnabled: isLANProxyEnabled
        )
    }
    
    func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        configureStatusButton(item.button)
        item.isVisible = true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        rebuildTrayMenu(menu)
        refreshTrayRuntimeState(for: menu)
    }

    func rebuildTrayMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = isTrayPresentationActive ? "运行中" : "已关闭"
        let statusItem = NSMenuItem(title: "\(TungBoxVersion.display) \(status)", action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)
        menu.addItem(.separator())

        let systemProxyItem = NSMenuItem(title: "系统代理", action: #selector(toggleProxyServiceFromTray), keyEquivalent: "")
        systemProxyItem.target = self
        systemProxyItem.state = isSystemProxyEnabled ? .on : .off
        menu.addItem(systemProxyItem)

        let tunItem = NSMenuItem(title: "TUN 模式", action: #selector(toggleTunFromTray), keyEquivalent: "")
        tunItem.target = self
        tunItem.state = isTunEnabled ? .on : .off
        menu.addItem(tunItem)

        let lanPort = LANSharingConfig.proxyPort
        let lanItem = NSMenuItem(title: "局域网代理 (\(lanPort))", action: #selector(toggleLANProxyFromTray), keyEquivalent: "")
        lanItem.target = self
        lanItem.state = isLANProxyEnabled ? .on : .off
        menu.addItem(lanItem)

        let gatewayItem = NSMenuItem(title: "局域网网关", action: #selector(toggleLANGatewayFromTray), keyEquivalent: "")
        gatewayItem.target = self
        gatewayItem.state = isLANGatewayEnabled ? .on : .off
        menu.addItem(gatewayItem)

        menu.addItem(.separator())

        let modeMenu = NSMenu()
        for (title, mode) in [("直连/绕过代理", "Direct"), ("全局代理", "Global"), ("规则判定", "Rule")] {
            let item = NSMenuItem(title: title, action: #selector(modeFromTray(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode
            item.state = readMode(from: parseConfigObject(from: editor.string) ?? [:]).caseInsensitiveCompare(mode) == .orderedSame ? .on : .off
            modeMenu.addItem(item)
        }
        let modeRoot = NSMenuItem(title: "出站模式", action: nil, keyEquivalent: "")
        modeRoot.submenu = modeMenu
        menu.addItem(modeRoot)

        menu.addItem(.separator())

        let currentMode = readMode(from: parseConfigObject(from: editor.string) ?? [:])
        let primaryProxyGroup = (currentMode.caseInsensitiveCompare("Global") == .orderedSame
            && nodeGroups.contains(where: { $0.tag == TungBoxConfig.tagGlobal }))
            ? TungBoxConfig.tagGlobal
            : TungBoxConfig.tagManual
        menu.addItem(proxyGroupMenu(title: "代理", group: primaryProxyGroup, includeActiveSubgroupPicker: true))
        menu.addItem(proxyGroupMenu(title: "自动选择", group: TungBoxConfig.tagAuto))

        menu.addItem(.separator())
        
        let showConsole = NSMenuItem(title: "显示控制台", action: #selector(showConsoleFromTray), keyEquivalent: "")
        showConsole.target = self
        menu.addItem(showConsole)

        let openConfig = NSMenuItem(title: "打开配置目录", action: #selector(openFolderClicked), keyEquivalent: "")
        openConfig.target = self
        menu.addItem(openConfig)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(quitFromTray), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func proxyGroupMenu(
        title: String,
        group: String,
        includeLatencyTest: Bool = true,
        includeActiveSubgroupPicker: Bool = false
    ) -> NSMenuItem {
        let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        let groupInfo = nodeGroups.first { $0.tag == group }
        let members = groupInfo?.members ?? []
        let groupType = groupInfo?.type.lowercased() ?? ""
        let isReadOnly = (group == TungBoxConfig.tagAuto)
            || ["urltest", "url-test", "fallback"].contains(groupType)

        let width = members.map { (trayProxyNodeTitle(for: $0).string + " (9999 ms)" as NSString)
            .size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width + 48 }.max() ?? 240

        if includeLatencyTest {
            let testItem = NSMenuItem(title: "延迟测试", action: nil, keyEquivalent: "")
            let testView = TrayLatencyTestView(width: max(240, width))
            testView.onTest = { [weak self] in self?.testAllNodesClicked() }
            testView.update(isTesting: nodeDelayTestState.isActive)
            testItem.view = testView
            menu.addItem(testItem)
            menu.addItem(.separator())
        }

        if includeActiveSubgroupPicker,
           let currentMember = groupInfo?.current,
           currentMember != TungBoxConfig.tagAuto,
           currentMember != group,
           let activeSubgroup = nodeGroups.first(where: { $0.tag == currentMember }) {
            let subMenuItem = proxyGroupMenu(
                title: "当前分组：\(activeSubgroup.tag)",
                group: activeSubgroup.tag,
                includeLatencyTest: false,
                includeActiveSubgroupPicker: false
            )
            menu.addItem(subMenuItem)
            menu.addItem(.separator())
        }
        
        if members.isEmpty {
            menu.addItem(NSMenuItem(title: "暂无节点", action: nil, keyEquivalent: ""))
        } else {
            for node in members {
                let displayTitle = trayProxyNodeTitle(for: node)
                let item = NSMenuItem(title: displayTitle.string, action: isReadOnly ? nil : #selector(proxyNodeFromTray(_:)), keyEquivalent: "")
                item.attributedTitle = displayTitle
                item.representedObject = ["group": group, "node": node]
                if !isReadOnly {
                    item.target = self
                } else {
                    item.isEnabled = false
                    let row = TrayReadOnlyNodeView(width: max(240, width))
                    row.update(title: displayTitle, selected: groupInfo?.current == node)
                    item.view = row
                }
                item.state = groupInfo?.current == node ? .on : .off
                menu.addItem(item)
            }
        }
        root.submenu = menu
        return root
    }

    private func refreshTrayRuntimeState(for menu: NSMenu) {
        guard isProxyRuntimeRunning() else { return }
        let transitionID = runtimeTransitionID
        let selectionID = selectorSelectionID
        let observation = selectorCoordinator.observationToken
        let profileID = selectedIndex.map { profiles[$0].id }
        Task { [weak self, weak menu] in
            let apiPort = await MainActor.run { [weak self] in self?.delayAPIPort() }
            guard let proxiesObj = try? await ClashAPI.proxies(port: apiPort) else { return }
            await MainActor.run { [weak self, weak menu] in
                guard let self, let menu, menu === self.statusItem?.menu,
                      self.runtimeTransitionID == transitionID, self.selectorSelectionID == selectionID,
                      self.selectedIndex.map({ self.profiles[$0].id }) == profileID,
                      self.selectorCoordinator.acceptsObservation(observation) else { return }
                self.recordSelectorObservation(proxiesObj, port: apiPort ?? TungBoxConfig.userClashAPIPort, source: "托盘刷新")
                self.lastProxiesObj = proxiesObj
                self.syncNodeDelaysFromClashAPI(proxiesObj: proxiesObj)
                self.refreshTrayMenuContents()
            }
        }
    }

    func refreshTrayMenuContents() {
        guard let menu = statusItem?.menu else { return }
        refreshTraySubmenu(menu)
    }

    private func refreshTraySubmenu(_ menu: NSMenu) {
        for item in menu.items {
            if let submenu = item.submenu {
                refreshTraySubmenu(submenu)
            }
            if let testView = item.view as? TrayLatencyTestView {
                testView.update(isTesting: nodeDelayTestState.isActive)
            }
            guard let info = item.representedObject as? [String: String],
                  let node = info["node"], let group = info["group"] else { continue }
            let title = trayProxyNodeTitle(for: node)
            item.title = title.string
            item.attributedTitle = title
            item.state = nodeGroups.first(where: { $0.tag == group })?.current == node ? .on : .off
            (item.view as? TrayReadOnlyNodeView)?.update(title: title, selected: item.state == .on)
        }
    }

    private func trayProxyNodeTitle(for node: String) -> NSAttributedString {
        var baseString = ""
        var delayStr: String? = nil
        
        if let group = nodeGroups.first(where: { $0.tag == node }),
           NodeGroupProjector.groupOutboundTypes.contains(group.type.lowercased()) {
            let labelName = NodeGroupProjector.isCompanionAutoTag(node) ? TungBoxConfig.tagAuto : node
            let resolved = resolveActiveOutboundForGroup(groupTag: group.tag, proxiesObj: lastProxiesObj)
            let resolvedNode = resolved.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !resolvedNode.isEmpty, resolvedNode != node {
                baseString = "\(labelName) - \(resolvedNode)"
                let delay = nodes.first(where: { $0.tag == resolvedNode })?.delay
                if let delay, !delay.isEmpty, delay != "未测试" {
                    delayStr = delay
                }
            } else {
                baseString = labelName
            }
        } else {
            baseString = node
            delayStr = nodes.first(where: { $0.tag == node })?.delay ?? "未测试"
        }
        
        let font = NSFont.menuFont(ofSize: 0)
        let result = NSMutableAttributedString(string: baseString, attributes: [
            .font: font,
            .foregroundColor: NSColor.labelColor
        ])
        
        if let delayStr = delayStr {
            let delayColor = TrayLatencyStyle.color(for: delayStr)
            let suffix = " (\(delayStr))"
            let suffixAttr = NSAttributedString(string: suffix, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold),
                .foregroundColor: delayColor
            ])
            result.append(suffixAttr)
        }
        
        return result
    }

    func trayIcon() -> NSImage? {
        let name = isTrayPresentationActive ? "on" : "off"
        if let cached = trayIconCache[name] {
            return cached
        }
        guard let url = AppResources.url(forResource: name, withExtension: "png", subdirectory: "Tray"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 20, height: 20)
        image.isTemplate = true
        trayIconCache[name] = image
        return image
    }

    func refreshTrayIcon() {
        configureStatusButton(statusItem?.button)
    }

    func getOrCreateTraySubviews(in button: NSStatusBarButton) -> (NSImageView, NSTextField) {
        if let imageView = self.trayImageView, let label = self.traySpeedLabel {
            return (imageView, label)
        }
        
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyDown
        button.addSubview(imageView)
        self.trayImageView = imageView
        
        let label = NSTextField(labelWithString: "")
        label.isBezeled = false
        label.drawsBackground = false
        label.isEditable = false
        label.isSelectable = false
        label.alignment = .right
        label.textColor = NSColor.labelColor
        label.cell?.isScrollable = false
        label.cell?.wraps = true
        label.maximumNumberOfLines = 2
        button.addSubview(label)
        self.traySpeedLabel = label
        
        return (imageView, label)
    }

    @MainActor
    private static let traySpeedTitleAttributes: [NSAttributedString.Key: Any] = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.minimumLineHeight = 10
        paragraph.maximumLineHeight = 10
        return [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .paragraphStyle: paragraph,
            .baselineOffset: -4.5
        ]
    }()

    func configureStatusButton(_ button: NSStatusBarButton?) {
        guard let button, let statusItem = self.statusItem else { return }
        let presentation = TrayPresentationState.buttonPresentation(
            style: TrayIconStyle.current,
            isActive: isTrayPresentationActive,
            uploadSpeed: currentUploadSpeed,
            downloadSpeed: currentDownloadSpeed
        )
        guard lastTrayPresentation != presentation else { return }
        lastTrayPresentation = presentation

        // Use the native status-bar button. Nested custom views force AppKit to
        // continuously snapshot the status-item replicant on recent macOS.
        statusItem.length = presentation.length
        button.image = presentation.iconName == nil ? nil : trayIcon()
        button.imageScaling = .scaleProportionallyDown
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.alignment = .center
        button.cell?.wraps = true
        button.cell?.isScrollable = false
        button.cell?.truncatesLastVisibleLine = false
        button.title = presentation.title
        button.attributedTitle = presentation.title.isEmpty
            ? NSAttributedString(string: "")
            : NSAttributedString(string: presentation.title, attributes: Self.traySpeedTitleAttributes)
    }

    func formatTraySpeed(_ bytes: Int) -> String {
        TrayPresentationState.formatSpeed(bytes)
    }

    @objc func toggleProxyServiceFromTray() {
        isSystemProxyEnabled.toggle()
        UserDefaults.standard.set(isSystemProxyEnabled, forKey: "systemProxyEnabled")
        beginFeatureTransition(systemProxy: isSystemProxyEnabled ? .starting : .stopping)
        syncProxyPreferenceControls()
        refreshTrayIcon()
        appendLog("[托盘] 系统代理已\(isSystemProxyEnabled ? "开启" : "关闭")\n")
        reconcileRuntime(reason: "托盘系统代理")
    }

    @objc func toggleTunFromTray() {
        setCaptureMode(tunEnabled: !isTunEnabled, source: "托盘")
    }

    @objc func toggleLANProxyFromTray() {
        setLANSharingMode(isLANProxyEnabled ? .off : .proxy, source: "托盘")
    }

    @objc func toggleLANGatewayFromTray() {
        setLANSharingMode(isLANGatewayEnabled ? .off : .gateway, source: "托盘")
    }

    @objc func showConsoleFromTray() {
        showConsoleWindow()
    }

    @objc func modeFromTray(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        syncModeControls(mode: mode)
        do {
            try applySelectedMode()
        } catch {
            refreshModeFromEditor()
            showError(error)
        }
    }

    @objc func proxyNodeFromTray(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: String],
              let group = info["group"],
              let node = info["node"] else { return }
        selectNode(node, inGroup: group)
    }

    @objc func quitFromTray() {
        NSApp.terminate(nil)
    }
}
