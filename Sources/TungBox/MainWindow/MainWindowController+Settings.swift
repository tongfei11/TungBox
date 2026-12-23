import AppKit
import Foundation
import ServiceManagement

extension MainWindowController {
    
    func makeSettingsView() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = MD3.background.cgColor
        registerThemeObserver { [weak view] in
            view?.layer?.backgroundColor = MD3.background.cgColor
        }

        let title = NSTextField(labelWithString: "设置")
        title.font = .systemFont(ofSize: 30, weight: .bold)
        title.textColor = MD3.onSurface
        title.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak title] in
            title?.textColor = MD3.onSurface
        }

        let tabControl = MD3SegmentedControl()
        tabControl.items = SettingsPageNavigation.titles
        tabControl.selectedSegment = 0
        tabControl.target = self
        tabControl.action = #selector(settingsTabChanged(_:))
        tabControl.translatesAutoresizingMaskIntoConstraints = false
        tabControl.widthAnchor.constraint(equalToConstant: SettingsPageNavigation.width).isActive = true
        ConsoleControlLayout.configurePageTabs(tabControl)

        let headerStack = NSStackView(views: [title])
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 16
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        headerStack.addArrangedSubview(spacer)
        headerStack.addArrangedSubview(tabControl)

        settingsTabView.translatesAutoresizingMaskIntoConstraints = false
        settingsTabView.wantsLayer = true
        settingsTabView.layer?.backgroundColor = MD3.background.cgColor
        registerThemeObserver { [weak self] in
            self?.settingsTabView.layer?.backgroundColor = MD3.background.cgColor
        }

        settingsPages = Array(repeating: nil, count: SettingsPageNavigation.titles.count)
        showSettingsSubpage(at: 0)

        view.addSubview(headerStack)
        view.addSubview(settingsTabView)

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            headerStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),
            headerStack.heightAnchor.constraint(equalToConstant: 38),

            settingsTabView.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor, constant: -20),
            settingsTabView.trailingAnchor.constraint(equalTo: headerStack.trailingAnchor, constant: 20),
            settingsTabView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 20),
            settingsTabView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -28)
        ])

        return view
    }

    @objc func settingsTabChanged(_ sender: MD3SegmentedControl) {
        showSettingsSubpage(at: sender.selectedSegment)
    }

    private func ensureSettingsSubpageLoaded(at index: Int) -> NSView? {
        guard index >= 0, index < SettingsPageNavigation.titles.count else { return nil }
        if settingsPages.count != SettingsPageNavigation.titles.count {
            settingsPages = Array(repeating: nil, count: SettingsPageNavigation.titles.count)
        }
        if let existing = settingsPages[index] {
            return existing
        }
        let page: NSView
        switch index {
        case 0: page = makeSettingsGeneralPage()
        case 1: page = makeSettingsCorePage()
        case 2: page = makeSettingsTunPage()
        case 3: page = makeSettingsDNSPage()
        case 4: page = makeSettingsRuleSetPage()
        case 5: page = makeSettingsAppearancePage()
        case 6: page = makeSettingsAboutPage()
        default: return nil
        }
        ConsoleControlLayout.equalizePageActions(in: page)
        settingsPages[index] = page
        return page
    }

    func showSettingsSubpage(at index: Int) {
        guard let newPage = ensureSettingsSubpageLoaded(at: index) else { return }
        settingsTabView.subviews.forEach { $0.removeFromSuperview() }
        settingsTabView.addSubview(newPage)
        newPage.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            newPage.leadingAnchor.constraint(equalTo: settingsTabView.leadingAnchor),
            newPage.trailingAnchor.constraint(equalTo: settingsTabView.trailingAnchor),
            newPage.topAnchor.constraint(equalTo: settingsTabView.topAnchor),
            newPage.bottomAnchor.constraint(equalTo: settingsTabView.bottomAnchor)
        ])
    }

    func makeSettingsGeneralPage() -> NSView {
        settingsLaunchAtLoginCheckbox.title = ""
        settingsLaunchAtLoginCheckbox.target = self
        settingsLaunchAtLoginCheckbox.action = #selector(settingsLaunchAtLoginChanged(_:))
        settingsLaunchAtLoginCheckbox.state = isLaunchAtLoginEnabled ? .on : .off

        settingsStartSilentlyCheckbox.title = ""
        settingsStartSilentlyCheckbox.target = self
        settingsStartSilentlyCheckbox.action = #selector(settingsStartSilentlyChanged(_:))
        settingsStartSilentlyCheckbox.state = UserDefaults.standard.bool(forKey: "startSilently") ? .on : .off

        let launchRow = settingsRow(
            icon: "power",
            title: "开机自启动",
            subtitle: "登录 macOS 时自动启动 TungBox",
            trailing: settingsLaunchAtLoginCheckbox
        )
        let silentRow = settingsRow(
            icon: "eye.slash",
            title: "静默启动",
            subtitle: "仅在顶部状态栏后台运行，不自动弹出控制台窗口",
            trailing: settingsStartSilentlyCheckbox
        )

        // Subscription auto-refresh interval
        let refreshPopup = MD3PopUpButton()
        let intervals = SubscriptionRefreshSchedule.options
        refreshPopup.removeAllItems()
        for (title, _) in intervals { refreshPopup.addItem(withTitle: title) }
        let savedMinutes = SubscriptionRefreshSchedule.minutes()
        if let idx = intervals.firstIndex(where: { $0.1 == savedMinutes }) {
            refreshPopup.selectItem(at: idx)
        } else {
            refreshPopup.selectItem(at: 0) // default 关闭
        }
        refreshPopup.target = self
        refreshPopup.action = #selector(subscriptionRefreshIntervalChanged(_:))
        refreshPopup.translatesAutoresizingMaskIntoConstraints = false
        refreshPopup.heightAnchor.constraint(equalToConstant: 34).isActive = true
        refreshPopup.widthAnchor.constraint(equalToConstant: 150).isActive = true

        let refreshRow = settingsRow(
            icon: "arrow.triangle.2.circlepath",
            title: "订阅自动刷新间隔",
            subtitle: "按设定周期自动拉取最新订阅配置",
            trailing: refreshPopup
        )

        // 自动测速 interval / tolerance（写进 urltest outbound）
        let urlTestIntervalPopup = MD3PopUpButton()
        urlTestIntervalPopup.removeAllItems()
        for minutes in TungBoxConfig.urlTestIntervalOptionsMinutes {
            urlTestIntervalPopup.addItem(withTitle: "\(minutes) 分钟")
        }
        let currentInterval = TungBoxConfig.urlTestIntervalMinutes
        if let idx = TungBoxConfig.urlTestIntervalOptionsMinutes.firstIndex(of: currentInterval) {
            urlTestIntervalPopup.selectItem(at: idx)
        }
        urlTestIntervalPopup.target = self
        urlTestIntervalPopup.action = #selector(urlTestIntervalChanged(_:))
        urlTestIntervalPopup.translatesAutoresizingMaskIntoConstraints = false
        urlTestIntervalPopup.heightAnchor.constraint(equalToConstant: 34).isActive = true
        urlTestIntervalPopup.widthAnchor.constraint(equalToConstant: 150).isActive = true

        let urlTestIntervalRow = settingsRow(
            icon: "timer",
            title: "自动测速间隔",
            subtitle: "「自动选择」组重新拨测节点延迟的周期",
            trailing: urlTestIntervalPopup
        )

        let urlTestTolerancePopup = MD3PopUpButton()
        urlTestTolerancePopup.removeAllItems()
        for ms in TungBoxConfig.urlTestToleranceOptionsMs {
            urlTestTolerancePopup.addItem(withTitle: "\(ms) ms")
        }
        let currentTolerance = TungBoxConfig.urlTestTolerance
        if let idx = TungBoxConfig.urlTestToleranceOptionsMs.firstIndex(of: currentTolerance) {
            urlTestTolerancePopup.selectItem(at: idx)
        }
        urlTestTolerancePopup.target = self
        urlTestTolerancePopup.action = #selector(urlTestToleranceChanged(_:))
        urlTestTolerancePopup.translatesAutoresizingMaskIntoConstraints = false
        urlTestTolerancePopup.heightAnchor.constraint(equalToConstant: 34).isActive = true
        urlTestTolerancePopup.widthAnchor.constraint(equalToConstant: 150).isActive = true

        let urlTestToleranceRow = settingsRow(
            icon: "speedometer",
            title: "自动测速容差",
            subtitle: "当前节点比最快节点慢于此阈值时不切换，减少抖动",
            trailing: urlTestTolerancePopup
        )

        return settingsPageStack([
            settingsGroupedCard(title: "软件启动", rows: [launchRow, silentRow]),
            settingsGroupedCard(
                title: "订阅与测速",
                rows: [refreshRow, urlTestIntervalRow, urlTestToleranceRow],
                footer: "测速参数写入「自动选择」组的 sing-box urltest 配置，改动将在下次刷新订阅后生效。"
            )
        ])
    }

    func makeSettingsRuleSetPage() -> NSView {
        setupRuleSetURLFields()
        let fieldWidth: CGFloat = 460
        for field in [ruleSetPrivateURLField, ruleSetCNURLField, ruleSetGeoIPCNURLField, ruleSetGeolocationNotCNURLField] {
            field.isEditable = true
            field.isSelectable = true
            field.isEnabled = true
            field.translatesAutoresizingMaskIntoConstraints = false
            field.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
            field.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        }

        let privateRow = settingsRow(icon: "lock.rectangle", title: "geosite-private", subtitle: "局域网与私有域名集", trailing: ruleSetPrivateURLField)
        let cnRow = settingsRow(icon: "globe.asia.australia", title: "geosite-cn", subtitle: "中国大陆域名集", trailing: ruleSetCNURLField)
        let geoipRow = settingsRow(icon: "mappin.and.ellipse", title: "geoip-cn", subtitle: "中国大陆 IP 段规则集", trailing: ruleSetGeoIPCNURLField)
        let notCNRow = settingsRow(icon: "globe.americas", title: "geosite-geolocation-!cn", subtitle: "非中国大陆域名集", trailing: ruleSetGeolocationNotCNURLField)

        let saveRuleSetButton = settingsButton(title: "保存规则集地址", action: #selector(saveRuleSetURLsClicked))
        let saveRow = NSView()
        saveRow.translatesAutoresizingMaskIntoConstraints = false
        saveRow.addSubview(saveRuleSetButton)
        NSLayoutConstraint.activate([
            saveRuleSetButton.leadingAnchor.constraint(equalTo: saveRow.leadingAnchor, constant: 34),
            saveRuleSetButton.topAnchor.constraint(equalTo: saveRow.topAnchor, constant: 6),
            saveRuleSetButton.bottomAnchor.constraint(equalTo: saveRow.bottomAnchor, constant: -4),
            saveRuleSetButton.trailingAnchor.constraint(lessThanOrEqualTo: saveRow.trailingAnchor)
        ])

        let refreshRuleSetsButton = settingsButton(title: "刷新规则集", action: #selector(refreshRuleSetsManuallyClicked), style: .filled)
        let clearRuleSetsButton = settingsButton(title: "清空规则集缓存", action: #selector(clearRuleSetCacheClicked), style: .outlined)
        let cacheButtonGrid = settingsButtonGrid([
            refreshRuleSetsButton,
            clearRuleSetsButton
        ])

        return settingsPageStack([
            settingsGroupedCard(
                title: "规则集地址",
                rows: [privateRow, cnRow, geoipRow, notCNRow, saveRow],
                footer: "留空时优先使用订阅地址（输入框内灰字为内置默认地址）；自定义后点击「保存规则集地址」，刷新订阅即可生效。"
            ),
            settingsPanel(title: "规则集缓存", views: [cacheButtonGrid])
        ])
    }

    func settingsPageStack(_ cards: [NSView]) -> NSView {
        let view = MD3SettingsPageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.wantsLayer = true
        view.layer?.backgroundColor = MD3.background.cgColor
        registerThemeObserver { [weak view] in
            view?.layer?.backgroundColor = MD3.background.cgColor
        }

        let scroll = MD3ScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let content = MD3SettingsDocumentView()
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = content
        
        let stack = NSStackView(views: cards)
        stack.orientation = .vertical
        stack.spacing = 16
        stack.alignment = .width
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .vertical)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        content.addSubview(stack)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),

            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
        
        cards.forEach { card in
            card.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
            card.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }

        DispatchQueue.main.async { [weak scroll] in
            guard let scroll else { return }
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        
        return view
    }

    func settingsRowDivider() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = MD3.outlineVariant.withAlphaComponent(0.32).cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        registerThemeObserver { [weak line] in
            line?.layer?.backgroundColor = MD3.outlineVariant.withAlphaComponent(0.32).cgColor
        }
        return line
    }

    func settingsRow(icon: String, title: String, subtitle: String? = nil, trailing: NSView, alignTop: Bool = false) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        if let img = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(symbolConfig) {
            img.isTemplate = true
            iconView.image = img
        }
        iconView.contentTintColor = MD3.onSurfaceVariant
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak iconView] in
            iconView?.contentTintColor = MD3.onSurfaceVariant
        }

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.textColor = MD3.onSurface
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak titleLabel] in
            titleLabel?.textColor = MD3.onSurface
        }

        let textStack = NSStackView(views: [titleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        if let subtitle, !subtitle.isEmpty {
            let subLabel = NSTextField(labelWithString: subtitle)
            subLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
            subLabel.textColor = MD3.onSurfaceVariant
            subLabel.lineBreakMode = .byWordWrapping
            subLabel.maximumNumberOfLines = alignTop ? 3 : 1
            subLabel.usesSingleLineMode = !alignTop
            subLabel.cell?.wraps = alignTop
            subLabel.translatesAutoresizingMaskIntoConstraints = false
            registerThemeObserver { [weak subLabel] in
                subLabel?.textColor = MD3.onSurfaceVariant
            }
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

    func settingsGroupedCard(title: String, rows: [NSView], footer: String? = nil) -> NSView {
        let section = NSView()
        section.translatesAutoresizingMaskIntoConstraints = false

        let header = NSTextField(labelWithString: title)
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        header.textColor = MD3.onSurfaceVariant
        header.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak header] in
            header?.textColor = MD3.onSurfaceVariant
        }

        let panel = MD3Panel()
        panel.type = .filled
        panel.translatesAutoresizingMaskIntoConstraints = false

        var arranged: [NSView] = []
        for (index, row) in rows.enumerated() {
            arranged.append(row)
            if index < rows.count - 1 {
                arranged.append(settingsRowDivider())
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
            let footerLabel = NSTextField(labelWithString: footer)
            footerLabel.font = .systemFont(ofSize: 11.5)
            footerLabel.textColor = MD3.onSurfaceVariant
            footerLabel.lineBreakMode = .byWordWrapping
            footerLabel.maximumNumberOfLines = 0
            footerLabel.usesSingleLineMode = false
            footerLabel.cell?.wraps = true
            footerLabel.cell?.isScrollable = false
            footerLabel.translatesAutoresizingMaskIntoConstraints = false
            registerThemeObserver { [weak footerLabel] in
                footerLabel?.textColor = MD3.onSurfaceVariant
            }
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

    func settingsPanel(title: String, views: [NSView]) -> NSView {
        let section = NSView()
        section.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = MD3.onSurfaceVariant
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.required, for: .vertical)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        registerThemeObserver { [weak titleLabel] in
            titleLabel?.textColor = MD3.onSurfaceVariant
        }

        let panel = MD3Panel()
        panel.type = .filled
        panel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 12
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)

        section.addSubview(titleLabel)
        section.addSubview(panel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: section.leadingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: section.trailingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: section.topAnchor),

            panel.leadingAnchor.constraint(equalTo: section.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: section.trailingAnchor),
            panel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            panel.bottomAnchor.constraint(equalTo: section.bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: panel.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -16)
        ])
        return section
    }

    func settingsButton(title: String, action: Selector, style: MD3Button.ButtonStyle = .filled) -> MD3Button {
        let button = MD3Button()
        configureSettingsButton(button, title: title, action: action, style: style)
        return button
    }

    @discardableResult
    func configureSettingsButton(_ button: MD3Button, title: String, action: Selector, style: MD3Button.ButtonStyle = .filled) -> MD3Button {
        button.title = title
        button.style = style
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
        return button
    }

    func settingsButtonGrid(_ buttons: [NSView]) -> NSView {
        ConsoleControlLayout.settingsButtonGrid(buttons)
    }

    @objc func settingsSystemProxyChanged(_ sender: MD3Checkbox) {
        isSystemProxyDefaultEnabled = sender.state == .on
        UserDefaults.standard.set(isSystemProxyDefaultEnabled, forKey: "systemProxyDefaultEnabled")
        syncProxyPreferenceControls()
        appendLog("[设置] 默认开启代理服务已\(isSystemProxyDefaultEnabled ? "开启" : "关闭")\n")
        refreshStatus()
    }

    @objc func settingsCaptureModeChanged(_ sender: MD3RadioButton) {
        setCaptureMode(tunEnabled: sender.tag == 1, source: "设置")
    }

    @objc func settingsLaunchAtLoginChanged(_ sender: MD3Checkbox) {
        let enabled = sender.state == .on
        UserDefaults.standard.set(enabled, forKey: "launchAtLoginEnabled")
        
        if #available(macOS 13.0, *) {
            let appService = SMAppService.mainApp
            do {
                if enabled {
                    if appService.status != .enabled {
                        try appService.register()
                    }
                } else {
                    if appService.status == .enabled {
                        try appService.unregister()
                    }
                }
                appendLog("[设置] 开机自启动已\(enabled ? "开启" : "关闭")\n")
            } catch {
                showError(error)
                sender.state = enabled ? .off : .on
                UserDefaults.standard.set(!enabled, forKey: "launchAtLoginEnabled")
            }
        } else {
            let appPath = Bundle.main.bundlePath
            let script = enabled 
                ? "tell application \"System Events\" to make new login item at end with properties {path:\"\(appPath)\", hidden:false}"
                : "tell application \"System Events\" to delete (every login item whose path is \"\(appPath)\")"
            
            let appleScript = NSAppleScript(source: script)
            var errorInfo: NSDictionary?
            appleScript?.executeAndReturnError(&errorInfo)
            if let err = errorInfo {
                let msg = err[NSAppleScript.errorMessage] as? String ?? "AppleScript execution failed"
                showError(NSError.user(msg))
                sender.state = enabled ? .off : .on
                UserDefaults.standard.set(!enabled, forKey: "launchAtLoginEnabled")
            } else {
                appendLog("[设置] 开机自启动已\(enabled ? "开启" : "关闭")\n")
            }
        }
        
        refreshStatus()
    }

    @objc func settingsStartSilentlyChanged(_ sender: MD3Checkbox) {
        let enabled = sender.state == .on
        UserDefaults.standard.set(enabled, forKey: "startSilently")
        appendLog("[设置] 静默启动已\(enabled ? "开启" : "关闭")\n")
        refreshStatus()
    }

    @objc func subscriptionRefreshIntervalChanged(_ sender: MD3PopUpButton) {
        let intervals = SubscriptionRefreshSchedule.options
        guard intervals.indices.contains(sender.indexOfSelectedItem) else { return }
        let minutes = intervals[sender.indexOfSelectedItem].minutes
        UserDefaults.standard.set(minutes, forKey: SubscriptionRefreshSchedule.defaultsKey)
        startSubscriptionTimer()
        refreshHomeFeatureStatus()
        appendLog("[设置] 订阅自动刷新间隔已设为 \(sender.titleOfSelectedItem ?? "关闭")\n")
    }

    @objc func urlTestIntervalChanged(_ sender: MD3PopUpButton) {
        let options = TungBoxConfig.urlTestIntervalOptionsMinutes
        let index = max(0, min(sender.indexOfSelectedItem, options.count - 1))
        let minutes = options[index]
        UserDefaults.standard.set(minutes, forKey: "urlTestIntervalMinutes")
        appendLog("[设置] 自动测速间隔已设为 \(minutes) 分钟（下次刷新订阅生效）\n")
        showToast("自动测速间隔：\(minutes) 分钟（下次刷新订阅生效）", style: .info)
    }

    @objc func urlTestToleranceChanged(_ sender: MD3PopUpButton) {
        let options = TungBoxConfig.urlTestToleranceOptionsMs
        let index = max(0, min(sender.indexOfSelectedItem, options.count - 1))
        let ms = options[index]
        UserDefaults.standard.set(ms, forKey: "urlTestToleranceMs")
        appendLog("[设置] 自动测速容差已设为 \(ms) ms（下次刷新订阅生效）\n")
        showToast("自动测速容差：\(ms) ms（下次刷新订阅生效）", style: .info)
    }

    func syncProxyPreferenceControls() {
        // Two independent switches (system proxy + TUN, can both be on).
        serviceSwitch.isOn = isSystemProxyEnabled
        tunSwitch.isOn = isTunEnabled
        settingsLaunchAtLoginCheckbox.state = isLaunchAtLoginEnabled ? .on : .off
        settingsStartSilentlyCheckbox.state = UserDefaults.standard.bool(forKey: "startSilently") ? .on : .off
        if trayIconStylePopup.numberOfItems > TrayIconStyle.current.rawValue {
            trayIconStylePopup.selectItem(at: TrayIconStyle.current.rawValue)
        }
    }

    @objc func showLogsFromHomeClicked() {
        selectPage(.logs)
    }

    @objc func newClicked() {
        let name = "配置 \(profiles.count + 1)"
        createProfile(named: name, content: defaultConfig())
    }

    @objc func importClicked() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url, let text = try? String(contentsOf: url) {
            createProfile(named: url.deletingPathExtension().lastPathComponent, content: text)
        }
    }

    @objc func deleteClicked() {
        guard let index = selectedIndex else { return }
        let profile = profiles[index]
        store.deleteConfig(for: profile)
        profiles.remove(at: index)
        store.saveProfiles(profiles)
        selectedIndex = nil
        editor.string = ""
        if !profiles.isEmpty { selectProfile(at: min(index, profiles.count - 1)) }
    }

    func setupRuleSetURLFields() {
        let fields = [
            (ruleSetPrivateURLField, TungBoxConfig.ruleSetPrivate),
            (ruleSetCNURLField, TungBoxConfig.ruleSetCN),
            (ruleSetGeoIPCNURLField, TungBoxConfig.ruleSetGeoIPCN),
            (ruleSetGeolocationNotCNURLField, TungBoxConfig.ruleSetGeolocationNotCN)
        ]
        for (field, tag) in fields {
            field.stringValue = TungBoxConfig.ruleSetURLOverride(for: tag)
            field.placeholderString = TungBoxConfig.defaultRuleSetURLs[tag]
            field.translatesAutoresizingMaskIntoConstraints = false
        }
    }

    /// 标题在左、checkbox 在右、灰色提示文案在下的设置行。统一 4 处 DNS/TUN 的开关
    /// 视觉，避免 "[✓] 标题（长括号说明）" 那种把说明塞到 checkbox title 里的拥挤写法。
    /// - checkbox 的 title 会被清空，所以传进来时不用关心 title 字段。
    func settingsToggleRow(title: String, hint: String? = nil, checkbox: MD3Checkbox) -> NSView {
        checkbox.title = ""
        checkbox.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.textColor = MD3.onSurface
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        registerThemeObserver { [weak titleLabel] in
            titleLabel?.textColor = MD3.onSurface
        }

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

        let row = NSStackView(views: [titleLabel, spacer, checkbox])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 560).isActive = true

        guard let hint, !hint.isEmpty else { return row }

        let hintLabel = NSTextField(labelWithString: hint)
        hintLabel.textColor = MD3.onSurfaceVariant
        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.maximumNumberOfLines = 0
        hintLabel.usesSingleLineMode = false
        hintLabel.cell?.wraps = true
        hintLabel.cell?.isScrollable = false
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.preferredMaxLayoutWidth = 560
        registerThemeObserver { [weak hintLabel] in
            hintLabel?.textColor = MD3.onSurfaceVariant
        }

        let stack = NSStackView(views: [row, hintLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: 560).isActive = true
        return stack
    }

    /// 一条横向分隔线，宽度跟 panel 内容一致。用在同一 panel 里区分两组不相关的内容。
    func settingsDivider() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 560).isActive = true
        return box
    }

    func settingsLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = MD3.onSurfaceVariant
        label.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak label] in
            label?.textColor = MD3.onSurfaceVariant
        }
        return label
    }

    @objc func saveRuleSetURLsClicked() {
        let values = [
            (TungBoxConfig.ruleSetPrivate, ruleSetPrivateURLField.stringValue),
            (TungBoxConfig.ruleSetCN, ruleSetCNURLField.stringValue),
            (TungBoxConfig.ruleSetGeoIPCN, ruleSetGeoIPCNURLField.stringValue),
            (TungBoxConfig.ruleSetGeolocationNotCN, ruleSetGeolocationNotCNURLField.stringValue)
        ]
        for (tag, value) in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty || (URL(string: trimmed).map {
                ["http", "https"].contains($0.scheme?.lowercased() ?? "") && !($0.host ?? "").isEmpty
            } ?? false) else {
                showError(NSError.user("\(tag) 请输入有效的 HTTP 或 HTTPS 地址"))
                return
            }
        }
        for (tag, value) in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            TungBoxConfig.setRuleSetURL(trimmed, for: tag)
        }
        setupRuleSetURLFields()
        appendLog("[规则集] 已保存规则集获取地址。留空时使用订阅地址；订阅没有时使用内置默认地址。\n")
        showToast("规则集地址已保存，刷新订阅后生效", style: .success)
    }

    @discardableResult
    @MainActor
    func showMD3Dialog(
        title: String,
        message: String,
        customView: NSView?,
        confirmTitle: String = "确定",
        cancelTitle: String = "取消"
    ) -> MD3Dialog {
        if window?.contentView == nil {
            showConsoleWindow()
        }
        guard let contentView = window?.contentView else { fatalError("No content view") }
        let dialog = MD3Dialog(
            title: title,
            message: message,
            customView: customView,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle
        )
        dialog.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(dialog)
        
        NSLayoutConstraint.activate([
            dialog.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            dialog.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            dialog.topAnchor.constraint(equalTo: contentView.topAnchor),
            dialog.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
        
        dialog.present()
        return dialog
    }

    @objc func openFolderClicked() {
        NSWorkspace.shared.open(store.baseURL)
    }

}

final class MD3SettingsPageView: NSView, MD3Themeable {
    func themeChanged() {
        self.needsDisplay = true
    }
}

final class MD3SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}
