import AppKit
import XCTest
@testable import TungBox

final class ConsoleUITests: XCTestCase {
    // MARK: - MD3 Theme, Palette, & Assets

    @MainActor
    func testMD3ColorsUseSRGBAndCacheInvalidatesOnThemeOrSchemeChange() {
        withAppearance(isDark: false, schemeIndex: 0) {
            let firstPrimary = MD3.primary
            let secondPrimary = MD3.primary
            let lightSurface = MD3.surfaceContainer
            XCTAssertTrue(firstPrimary === secondPrimary, "Cached palette should reuse color instances")
            XCTAssertEqual(firstPrimary.colorSpace, .sRGB)
            XCTAssertEqual(lightSurface.colorSpace, .sRGB)
            XCTAssertEqual(MD3.onPrimary.colorSpace, .sRGB)
            XCTAssertEqual(MD3.secondaryContainer.colorSpace, .sRGB)
            XCTAssertEqual(MD3.background.colorSpace, .sRGB)
            XCTAssertEqual(MD3.downloadColor.colorSpace, .sRGB)

            MD3.isDark = true
            let darkSurface = MD3.surfaceContainer
            XCTAssertNotEqual(lightSurface, darkSurface)
            XCTAssertEqual(darkSurface.colorSpace, .sRGB)

            MD3.currentSchemeIndex = 1
            let emeraldPrimary = MD3.primary
            XCTAssertNotEqual(firstPrimary, emeraldPrimary)
            XCTAssertEqual(emeraldPrimary.colorSpace, .sRGB)
        }
    }

    @MainActor
    func testBundledDockIconHelperRespectsBundlePolicyAndDownsamples() throws {
        XCTAssertFalse(AppResources.shouldOverrideApplicationIcon(
            bundleURL: URL(fileURLWithPath: "/Applications/TungBox.app"),
            infoDictionary: ["CFBundleIconName": "AppIcon"]
        ))
        XCTAssertFalse(AppResources.shouldOverrideApplicationIcon(
            bundleURL: URL(fileURLWithPath: "/Applications/TungBox.app"),
            infoDictionary: ["CFBundleIconFile": "AppIcon"]
        ))
        XCTAssertTrue(AppResources.shouldOverrideApplicationIcon(
            bundleURL: URL(fileURLWithPath: "/tmp/TungBox"),
            infoDictionary: [:]
        ))

        let logoURL = try XCTUnwrap(AppResources.url(forResource: "logo", withExtension: "png", subdirectory: "Tray"))
        let image = try XCTUnwrap(AppResources.dockIconImage(from: logoURL))
        XCTAssertEqual(image.size, NSSize(width: 128, height: 128))
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertLessThanOrEqual(cgImage.width, 256)
        XCTAssertLessThanOrEqual(cgImage.height, 256)
    }

    // MARK: - Compact Console Layouts & Subscription Card (168pt / 56pt Traffic Box)

    @MainActor
    func testSubscriptionCardFitsDesignHeightTrafficBoxAndActiveSwitchStates() throws {
        // Post-dac3877 design: rowHeight = 168, trafficBox.height = 56, separated selected vs active pill.
        try withAppearance(isDark: true) {
            try withOffscreenWindow(size: NSSize(width: 375, height: 168), styleMask: [.borderless]) { window in
                let card = MD3SubscriptionItemView(frame: NSRect(x: 0, y: 0, width: 375, height: 168))
                window.contentView = card
                let sub = Subscription(
                    id: UUID(),
                    name: "tt",
                    url: "https://tungcloud.vip/config",
                    profileID: UUID(),
                    updatedAt: Date(),
                    upload: 20 * 1024,
                    download: 184 * 1024 * 1024 * 1024,
                    total: 3 * 1024 * 1024 * 1024 * 1024
                )
                card.configure(with: sub, selected: true, active: false)
                card.layoutSubtreeIfNeeded()

                XCTAssertEqual(card.updatedAtPill.frame.height, 22, accuracy: 0.5)
                XCTAssertEqual(card.menuButton.frame.height, 26, accuracy: 0.5)
                XCTAssertEqual(card.menuButton.frame.width, 26, accuracy: 0.5)
                XCTAssertEqual(card.trafficBox.frame.height, 56, accuracy: 0.5)
                XCTAssertFalse(card.hasAmbiguousLayout)
                for view in [card.titleLabel, card.updatedAtPill, card.menuButton, card.trafficBox, card.expireRow, card.switchButton] {
                    XCTAssertTrue(card.bounds.contains(card.convert(view.bounds, from: view)))
                }

                // Separate selection click from switch callback while inactive.
                var selections = 0
                var switches = 0
                card.onClick = { selections += 1 }
                card.onSwitch = { switches += 1 }
                card.mouseDown(with: try makeMouseEvent())
                XCTAssertEqual(selections, 1)
                XCTAssertEqual(switches, 0)
                XCTAssertEqual(card.switchButton.title, "切换")
                XCTAssertTrue(card.switchButton.isEnabled)
                XCTAssertFalse(card.switchButton.isHidden)
                XCTAssertTrue(card.activeStatusLabel.isHidden)
                card.switchButton.performClick(nil)
                XCTAssertEqual(selections, 1)
                XCTAssertEqual(switches, 1)

                // Active state swaps switchButton for activeStatusLabel and ignores stale switch clicks.
                card.configure(with: sub, selected: true, active: true)
                card.layoutSubtreeIfNeeded()
                XCTAssertEqual(card.switchButton.title, "使用中")
                XCTAssertFalse(card.switchButton.isEnabled)
                XCTAssertTrue(card.switchButton.isHidden)
                XCTAssertFalse(card.activeStatusLabel.isHidden)
                XCTAssertEqual(card.activeStatusLabel.textColor, MD3.success)
                card.switchButton.performClick(nil)
                XCTAssertEqual(switches, 1)

                // Pending subscription without profileID disables switch button.
                card.configure(with: Subscription(id: UUID(), name: "Pending", url: "https://example.com"), selected: false)
                XCTAssertFalse(card.switchButton.isEnabled)

                // Domain/traffic/expiry formatting details.
                let formatted = Subscription(
                    id: UUID(),
                    name: "萌喵加速",
                    url: "https://sub.cat.net/clash",
                    profileID: nil,
                    updatedAt: Date(),
                    lastError: nil,
                    upload: 10 * 1024 * 1024 * 1024,
                    download: 40 * 1024 * 1024 * 1024,
                    total: 500 * 1024 * 1024 * 1024,
                    expiresAt: Calendar.current.date(byAdding: .day, value: 30, to: Date())
                )
                card.configure(with: formatted, selected: true)
                XCTAssertEqual(card.titleLabel.stringValue, "萌喵加速")
                XCTAssertEqual(card.domainLabel.stringValue, "sub.cat.net")
                XCTAssertEqual(card.trafficPercentLabel.stringValue, "10.0%")
                XCTAssertEqual(card.expireTitleLabel.stringValue, "到期时间")
                XCTAssertFalse(card.expiresLabel.stringValue.isEmpty)
            }
        }

        // Switch button fits cleanly beside expiration row across widths.
        for width: CGFloat in [320, 375, 390, 500] {
            let item = MD3SubscriptionItemView(frame: NSRect(x: 0, y: 0, width: width, height: 168))
            item.configure(with: Subscription(id: UUID(), name: "测试订阅", url: "https://example.com", profileID: UUID()), selected: false)
            item.layoutSubtreeIfNeeded()
            let button = item.convert(item.switchButton.bounds, from: item.switchButton)
            let expiration = item.convert(item.expireRow.bounds, from: item.expireRow)
            XCTAssertGreaterThan(button.width, 0)
            XCTAssertTrue(item.bounds.contains(button))
            XCTAssertFalse(button.intersects(expiration))
        }
    }

    @MainActor
    func testSubscriptionCellReuseUsesLatestDataAndDeduplicatesRefresh() throws {
        let cell = MD3SubscriptionCellView()
        let left = Subscription(id: UUID(), name: "订阅 A", url: "https://first.invalid/config")
        let right = Subscription(id: UUID(), name: "订阅 B", url: "https://second.invalid/config", lastError: "演示错误")
        var clicked: [String] = []
        var refreshes = 0
        var edits = 0
        var deletes = 0
        cell.configure(leftSub: left, leftSelected: true, rightSub: right, rightSelected: false,
                       leftClick: { clicked.append("A") }, rightClick: { clicked.append("B") },
                       leftRefresh: { refreshes += 1 },
                       leftEdit: { edits += 1 },
                       leftDelete: { deletes += 1 })
        XCTAssertEqual(cell.leftItem.domainLabel.stringValue, "first.invalid")
        XCTAssertFalse(cell.rightItem.errorLabel.isHidden)
        XCTAssertTrue(cell.rightItem.trafficLabel.isHidden)

        cell.leftItem.mouseDown(with: try makeMouseEvent())
        let menu = cell.leftItem.makeActionMenu()
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), ["刷新", "编辑", "删除"])
        cell.leftItem.menuRefreshClicked()
        cell.leftItem.menuRefreshClicked()
        XCTAssertEqual(refreshes, 1, "刷新中重复点击不能触发第二次假刷新")
        cell.leftItem.isRefreshing = false
        cell.leftItem.menuEditClicked()
        cell.leftItem.menuDeleteClicked()
        XCTAssertEqual(edits, 1)
        XCTAssertEqual(deletes, 1)

        cell.configure(leftSub: right, leftSelected: false, rightSub: nil, rightSelected: false,
                       leftClick: { clicked.append("B") }, rightClick: nil)
        cell.leftItem.mouseDown(with: try makeMouseEvent())
        XCTAssertEqual(clicked, ["A", "B"])
        XCTAssertEqual(cell.leftItem.titleLabel.stringValue, "订阅 B")
        XCTAssertTrue(cell.rightItem.isHidden)
    }

    @MainActor
    func testConnectionIndexAndNodeTileLayoutAndInPlaceDelayRefresh() throws {
        try withOffscreenWindow(size: NSSize(width: 44, height: 38), styleMask: [.borderless]) { window in
            let cell = ConnectionTextCell(frame: NSRect(x: 0, y: 0, width: 44, height: 38))
            window.contentView = cell
            for text in ["01", "02", "09", "10", "65", "100"] {
                cell.update(text: text, isMuted: true)
                cell.layoutSubtreeIfNeeded()
                let label = try XCTUnwrap(cell.textField)
                XCTAssertEqual(label.stringValue, text)
                XCTAssertLessThanOrEqual(label.intrinsicContentSize.width, label.bounds.width, "序号不能被截成省略号：\(text)")
            }
        }

        for dark in [true, false] {
            withAppearance(isDark: dark) {
                withOffscreenWindow(size: NSSize(width: 390, height: 112), styleMask: [.borderless]) { window in
                    let root = NSView(frame: NSRect(x: 0, y: 0, width: 390, height: 112))
                    root.wantsLayer = true
                    root.layer?.backgroundColor = MD3.surface.cgColor
                    window.contentView = root
                    for (index, interactive) in [true, false].enumerated() {
                        let tile = MD3NodeTileView()
                        tile.isInteractive = interactive
                        tile.isSelected = true
                        tile.nameLabel.stringValue = "ATLS日本 03"
                        tile.subLabel.stringValue = "anytls · tls · TCP+UDP"
                        tile.delayValue = "1003 ms"
                        tile.translatesAutoresizingMaskIntoConstraints = false
                        root.addSubview(tile)
                        NSLayoutConstraint.activate([
                            tile.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: CGFloat(index * 190 + 5)),
                            tile.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
                            tile.widthAnchor.constraint(equalToConstant: 180),
                            tile.heightAnchor.constraint(equalToConstant: 46)
                        ])
                        root.layoutSubtreeIfNeeded()
                        XCTAssertEqual(tile.subviews.count, 3, "无选择圆点，仅保留名称、说明、延迟")
                        XCTAssertEqual(tile.nameLabel.alignmentRect(forFrame: tile.nameLabel.frame).minX, 10, accuracy: 0.5)
                        XCTAssertEqual(tile.actionButton.frame.midY, tile.bounds.midY, accuracy: 0.5)
                        XCTAssertFalse(tile.actionButton.frame.intersects(tile.nameLabel.frame))
                        XCTAssertFalse(tile.actionButton.frame.intersects(tile.subLabel.frame))
                        XCTAssertLessThanOrEqual(tile.subLabel.frame.maxX, tile.actionButton.frame.minX)
                        XCTAssertEqual(tile.layer?.backgroundColor,
                                       interactive ? MD3.primaryContainer.cgColor : (dark ? MD3.primary.withAlphaComponent(0.12).cgColor : MD3.primaryContainer.withAlphaComponent(0.4).cgColor))
                    }
                }
            }
        }

        // In-place delay updates do not rebuild container stack layout.
        let stackRoot = NSStackView()
        let nested = NSStackView()
        let first = MD3NodeTileView(), second = MD3NodeTileView()
        first.nodeTag = "first"; first.delayValue = "测试中"
        second.nodeTag = "second"; second.delayValue = "测试中"
        nested.addArrangedSubview(first)
        nested.addArrangedSubview(second)
        stackRoot.addArrangedSubview(nested)
        MD3NodeTileView.refreshDelays(in: stackRoot, delays: ["first": "20 ms"])
        XCTAssertEqual(first.delayValue, "20 ms")
        XCTAssertEqual(second.delayValue, "测试中")
        XCTAssertTrue(stackRoot.arrangedSubviews.first === nested)
        XCTAssertTrue(nested.arrangedSubviews.first === first)
        XCTAssertTrue(nested.arrangedSubviews.last === second)
        MD3NodeTileView.refreshDelays(in: stackRoot, delays: ["second": "失败"])
        XCTAssertEqual(second.delayValue, "失败")
    }

    @MainActor
    func testPageTabsAndCompactButtonGridsAndRuleColumnsLayoutCleanly() throws {
        _ = NSApplication.shared
        for (titles, width) in [(SettingsPageNavigation.titles, SettingsPageNavigation.width),
                                (["直连 / 绕过代理", "全局代理", "规则判定"], CGFloat(480))] {
            let control = MD3SegmentedControl(frame: NSRect(x: 0, y: 0, width: width, height: ConsoleControlLayout.actionHeight))
            control.items = titles
            ConsoleControlLayout.configurePageTabs(control)
            for selected in titles.indices {
                control.selectedSegment = selected
                control.layoutSubtreeIfNeeded()
                let pill = try XCTUnwrap(control.subviews.compactMap { $0 as? MD3PillView }.first)
                XCTAssertEqual(pill.frame.height, ConsoleControlLayout.actionHeight, accuracy: 0.5)
                let buttons = descendants(of: control).compactMap { $0 as? MD3Button }
                XCTAssertEqual(buttons.map(\.title), titles)
                for button in buttons {
                    let label = try XCTUnwrap(descendants(of: button).compactMap { $0 as? NSTextField }.first)
                    XCTAssertEqual(label.font?.pointSize, ConsoleControlLayout.tabFontSize)
                    XCTAssertGreaterThanOrEqual(label.frame.width + 0.5, label.intrinsicContentSize.width, button.title)
                    XCTAssertEqual(button.frame.height, ConsoleControlLayout.actionHeight, accuracy: 0.5)
                    XCTAssertTrue(control.bounds.insetBy(dx: -0.5, dy: -0.5).contains(control.convert(button.bounds, from: button)))
                }
            }
        }

        for (height, fontSize) in [(CGFloat(24), CGFloat(10)), (28, 12)] {
            try withOffscreenWindow(size: NSSize(width: 220, height: 48), styleMask: [.borderless]) { window in
                let host = try XCTUnwrap(window.contentView)
                let home = MD3SegmentedControl()
                home.translatesAutoresizingMaskIntoConstraints = false
                host.addSubview(home)
                NSLayoutConstraint.activate([
                    home.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                    home.topAnchor.constraint(equalTo: host.topAnchor),
                    home.widthAnchor.constraint(equalToConstant: 185),
                    home.heightAnchor.constraint(equalToConstant: height)
                ])
                home.selectionInset = 0
                if height == 28 { home.customFontSize = fontSize }
                home.items = height == 24 ? ["今日", "近 7 天", "近 30 天"] : ["直接连接", "全局代理", "规则判定"]
                let pill = try XCTUnwrap(home.subviews.compactMap { $0 as? MD3PillView }.first)
                for index in home.items.indices {
                    home.selectedSegment = index
                    home.needsLayout = true
                    host.layoutSubtreeIfNeeded()
                    let button = try XCTUnwrap(descendants(of: home).compactMap { $0 as? MD3Button }.first { $0.tag == index })
                    XCTAssertEqual(pill.frame, home.convert(button.bounds, from: button))
                    XCTAssertEqual(pill.frame.height, height, accuracy: 0.5)
                }
                for label in descendants(of: home).compactMap({ $0 as? NSTextField }) {
                    XCTAssertEqual(label.font?.pointSize, fontSize)
                }
            }
        }
        XCTAssertLessThan(SettingsPageNavigation.width + 100, ConsoleLayout.defaultContentSize.width - ConsoleLayout.sidebarWidth)

        let groups = [
            ["检查 Core 更新", "安装最新 Core", "导入 sing-box Core", "安装旧版 Core（测试）", "打开 Core 目录"],
            ["安装 TUN 服务", "重新安装 TUN 服务", "重载 TUN 服务", "打开 TUN 日志"],
            ["打开 GitHub 项目", "提交反馈", "查看版本发布", "打开配置目录"],
            ["刷新规则集", "清空规则集缓存"],
            ["添加规则集", "添加规则", "删除选中"],
            ["添加订阅", "从文件导入", "从剪贴板", "删除订阅"],
            ["刷新", "关闭全部"], ["复制", "清空"], ["⚡ 延迟测试"]
        ]
        for (index, titles) in groups.enumerated() {
            try withOffscreenWindow(size: NSSize(width: 600, height: 240), styleMask: [.borderless]) { window in
                let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
                window.contentView = root
                root.wantsLayer = true
                root.layer?.backgroundColor = MD3.background.cgColor
                let buttons = titles.map { title in
                    let button = MD3Button()
                    button.title = title
                    if index >= 4 && index <= 6 {
                        button.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
                    }
                    button.style = .outlined
                    button.translatesAutoresizingMaskIntoConstraints = false
                    button.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
                    return button
                }
                let grid: NSView
                if index < 4 {
                    grid = ConsoleControlLayout.settingsButtonGrid(buttons)
                } else {
                    let row = NSStackView(views: buttons)
                    row.orientation = .horizontal
                    row.spacing = 10
                    row.translatesAutoresizingMaskIntoConstraints = false
                    ConsoleControlLayout.equalizeActionWidths(buttons)
                    grid = row
                }
                root.addSubview(grid)
                NSLayoutConstraint.activate([
                    grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
                    grid.topAnchor.constraint(equalTo: root.topAnchor, constant: 20)
                ])
                root.layoutSubtreeIfNeeded()
                XCTAssertLessThan(grid.frame.width, index < 4 ? 416 : 756, "同页按钮等宽且留白紧凑")
                for button in buttons {
                    XCTAssertEqual(button.frame.height, ConsoleControlLayout.actionHeight, accuracy: 0.5)
                    XCTAssertEqual(button.frame.width, buttons.map { $0.intrinsicContentSize.width }.max() ?? 0, accuracy: 1)
                    let label = try XCTUnwrap(descendants(of: button).compactMap { $0 as? NSTextField }.first)
                    XCTAssertGreaterThanOrEqual(label.frame.width + 0.5, label.intrinsicContentSize.width, button.title)
                    XCTAssertTrue(grid.bounds.insetBy(dx: -0.5, dy: -0.5).contains(grid.convert(button.bounds, from: button)))
                }
            }
        }

        // Rule table columns fit across viewport resizes.
        let scroll = RuleTableScrollView(frame: NSRect(x: 0, y: 0, width: 739, height: 400))
        let table = ControlFriendlyTableView()
        table.columnAutoresizingStyle = .noColumnAutoresizing
        scroll.documentView = table
        for spec in RuleTableLayout.columns {
            let column = NSTableColumn(identifier: .init(spec.id))
            column.title = spec.title
            column.minWidth = spec.minimum
            column.width = spec.minimum
            table.addTableColumn(column)
        }
        for width in [739, 1219, 739] as [CGFloat] {
            scroll.setFrameSize(NSSize(width: width, height: 400))
            scroll.needsLayout = true
            scroll.layoutSubtreeIfNeeded()
            scroll.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(table.rect(ofColumn: 6).maxX, scroll.contentView.bounds.width + 1, "备注列不能被挤到窗口外")
            for (column, spec) in zip(table.tableColumns, RuleTableLayout.columns) {
                XCTAssertGreaterThanOrEqual(column.width, spec.minimum)
            }
        }
    }

    @MainActor
    func testWindowDelegateFixedSizeAndModernDashboardGrid() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: ConsoleLayout.defaultContentSize),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.delegate = nil; window.close() }
        let delegate = ConsoleWindowDelegate()
        delegate.configure(window)
        let fixedFrame = window.frame.size
        for size in [NSSize(width: 800, height: 500), NSSize(width: 1400, height: 900)] {
            XCTAssertEqual(delegate.windowWillResize(window, to: size), fixedFrame)
        }
        XCTAssertFalse(delegate.windowShouldZoom(window, toFrame: NSRect(x: 0, y: 0, width: 1400, height: 900)))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))

        let notice = Notification(name: NSWindow.willEnterFullScreenNotification, object: window)
        delegate.windowWillEnterFullScreen(notice)
        XCTAssertEqual(delegate.windowWillResize(window, to: NSSize(width: 1400, height: 900)), NSSize(width: 1400, height: 900))
        window.setContentSize(NSSize(width: 1400, height: 900))
        delegate.windowWillExitFullScreen(notice)
        delegate.windowDidExitFullScreen(notice)
        XCTAssertEqual(window.contentView?.bounds.size, ConsoleLayout.defaultContentSize)
        delegate.windowWillEnterFullScreen(notice)
        delegate.windowDidFailToEnterFullScreen(window)
        XCTAssertEqual(delegate.windowWillResize(window, to: NSSize(width: 1200, height: 800)), fixedFrame)
        var closeCount = 0
        delegate.onClose = { _ in closeCount += 1 }
        delegate.windowWillClose(notice)
        XCTAssertEqual(closeCount, 1)

        // Production 9-card modern dashboard grid and status chip row layout.
        for size in [ConsoleLayout.defaultContentSize, NSSize(width: 1440, height: 900)] {
            try withOffscreenWindow(size: size, styleMask: [.borderless]) { dashWindow in
                let root = FixedSidebarLayout(frame: NSRect(origin: .zero, size: size))
                dashWindow.contentView = root
                let chip = MD3StatusChip()
                chip.translatesAutoresizingMaskIntoConstraints = false
                chip.heightAnchor.constraint(equalToConstant: 28).isActive = true
                chip.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
                let toggle = MD3Switch()
                let row = NSStackView(views: [chip, NSView(), toggle])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = 4
                let statusCard = HomeDashboardLayout.card(title: "系统代理", views: [row]).view
                let placeholderCards = (1..<9).map { _ -> NSView in
                    let v = NSView()
                    v.translatesAutoresizingMaskIntoConstraints = false
                    return v
                }
                let cards = [statusCard] + placeholderCards
                let grid = HomeDashboardLayout.dashboardGrid(
                    systemProxyCard: cards[0], tunCard: cards[1], outboundCard: cards[2],
                    currentNodeCard: cards[3], trafficTrendCard: cards[4], realtimeSpeedCard: cards[5],
                    activeConnectionsCard: cards[6], trafficDestinationCard: cards[7], recentStatusCard: cards[8]
                )
                let page = NSView()
                root.layoutSubtreeIfNeeded()
                root.mainContent.install(page)
                page.addSubview(grid)
                NSLayoutConstraint.activate([
                    grid.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 24),
                    grid.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -24),
                    grid.topAnchor.constraint(equalTo: page.topAnchor, constant: 100)
                ])
                XCTAssertEqual(grid.subviews.count, 9)
                for state in [MD3StatusChip.Status.active, .inactive, .transitioning] {
                    chip.status = state
                    root.layoutSubtreeIfNeeded()
                    root.layoutSubtreeIfNeeded()
                    XCTAssertEqual(root.sidebar.frame.width, ConsoleLayout.sidebarWidth, accuracy: 0.5)
                    let label = try XCTUnwrap(descendants(of: chip).compactMap { $0 as? NSTextField }.first)
                    XCTAssertGreaterThanOrEqual(label.frame.width + 0.5, label.intrinsicContentSize.width)
                    let chipRect = statusCard.convert(chip.bounds, from: chip)
                    let switchRect = statusCard.convert(toggle.bounds, from: toggle)
                    XCTAssertFalse(chipRect.intersects(switchRect))
                    XCTAssertTrue(statusCard.bounds.contains(chipRect))
                    XCTAssertTrue(statusCard.bounds.contains(switchRect))
                }
            }
        }
    }

    // MARK: - Controls, Dialogs, Sidebar, Tray & Indicators

    @MainActor
    func testDashboardHelpersFlagsResourcesStatusTrackerAndRingBuffer() {
        XCTAssertEqual(CountryFlagHelper.flag(for: "香港 11"), "🇭🇰")
        XCTAssertEqual(CountryFlagHelper.flag(for: "HK - BGP 01"), "🇭🇰")
        XCTAssertEqual(CountryFlagHelper.flag(for: "UDP 美国 03"), "🇺🇸")
        XCTAssertEqual(CountryFlagHelper.flag(for: "ATLS 日本 03"), "🇯🇵")
        XCTAssertEqual(CountryFlagHelper.flag(for: "台湾 02"), "🇹🇼")
        XCTAssertEqual(CountryFlagHelper.flag(for: "英国 01"), "🇬🇧")
        XCTAssertEqual(CountryFlagHelper.flag(for: "土耳其 01"), "🇹🇷")
        XCTAssertEqual(CountryFlagHelper.flag(for: "未知节点"), "🌐")

        let bytes: UInt64 = 65 * 1024 * 1024 + 300 * 1024
        XCTAssertEqual(ProcessResourceProbe.formattedMemory(bytes: bytes), "65.3 MB")
        XCTAssertEqual(ProcessResourceProbe.memoryRatio(bytes: bytes, baselineMB: 512), 0.1275253, accuracy: 0.000001)

        let tracker = RecentStatusTracker()
        XCTAssertGreaterThan(tracker.items.count, 0)
        tracker.record("重复事件", level: .success)
        let afterFirst = tracker.items.count
        XCTAssertEqual(tracker.items.first?.message, "重复事件")
        XCTAssertEqual(tracker.items.first?.level, .success)
        tracker.record("重复事件", level: .success)
        XCTAssertEqual(tracker.items.count, afterFirst)
        for i in 1...15 { tracker.record("批量事件 \(i)", level: .info) }
        XCTAssertLessThanOrEqual(tracker.items.count, 10)

        let buffer = SpeedRingBuffer()
        for i in 1...30 { buffer.record(uploadSpeedBytes: i * 1024, downloadSpeedBytes: (i + 1) * 1024) }
        XCTAssertLessThanOrEqual(buffer.uploadSamples.count, 25)
        XCTAssertLessThanOrEqual(buffer.downloadSamples.count, 25)
        XCTAssertEqual(buffer.uploadSamples.last, 30.0)
        XCTAssertEqual(buffer.downloadSamples.last, 31.0)
    }

    @MainActor
    func testDialogProcessingHitTestingModalStackingAndDismissal() async throws {
        // Processing disables duplicate confirms via actual button and dismiss is immediate.
        let processingDialog = MD3Dialog(title: "Test", message: "Test", customView: nil)
        var processingConfirms = 0
        processingDialog.onConfirm = { processingConfirms += 1 }
        let confirmButton = try XCTUnwrap(descendants(of: processingDialog).compactMap { $0 as? MD3Button }.first { $0.title == "确定" })
        processingDialog.setProcessing(true, message: "检查中")
        XCTAssertFalse(confirmButton.isEnabled)
        confirmButton.performClick(nil)
        XCTAssertEqual(processingConfirms, 0)
        processingDialog.setProcessing(false, message: "重试")
        XCTAssertTrue(confirmButton.isEnabled)
        confirmButton.performClick(nil)
        XCTAssertEqual(processingConfirms, 1)
        processingDialog.dismiss()
        XCTAssertTrue(processingDialog.isDismissed)

        // Dialog routes passive hits inside, calls confirm/cancel without auto-dismissing, and removes on dismiss.
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let field = MD3TextField(string: "独立弹窗输入")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let dialog = MD3Dialog(title: "测试弹窗", message: "这段文字不能穿透到背景", customView: field)
        dialog.autoresizingMask = [.width, .height]
        dialog.frame = root.bounds
        root.addSubview(dialog)
        root.layoutSubtreeIfNeeded()
        var confirmed = 0, cancelled = 0
        dialog.onConfirm = { confirmed += 1 }
        dialog.onCancel = { cancelled += 1 }
        let views = descendants(of: dialog)
        let title = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.stringValue == "测试弹窗" })
        XCTAssertTrue(root.hitTest(title.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), to: root)) === dialog)
        XCTAssertTrue(root.hitTest(field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: root)) === field)
        let buttons = views.compactMap { $0 as? MD3Button }
        try XCTUnwrap(buttons.first { $0.title == "确定" }).performClick(nil)
        try XCTUnwrap(buttons.first { $0.title == "取消" }).performClick(nil)
        XCTAssertEqual(confirmed, 1)
        XCTAssertEqual(cancelled, 1)
        XCTAssertTrue(dialog.superview === root, "回调由调用者决定是否关闭弹窗")
        dialog.dismiss()
        for _ in 0..<20 where dialog.superview != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(dialog.superview)

        // Only top visible dialog allows interaction with its own descendants.
        withOffscreenWindow(size: NSSize(width: 800, height: 600), styleMask: [.borderless]) { window in
            let modalRoot = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            window.contentView = modalRoot
            let background = MD3Button(frame: NSRect(x: 10, y: 10, width: 100, height: 40))
            modalRoot.addSubview(background)
            let lowerField = MD3TextField()
            let lower = MD3Dialog(title: "下层", message: "", customView: lowerField)
            lower.autoresizingMask = [.width, .height]
            lower.frame = modalRoot.bounds
            modalRoot.addSubview(lower)
            let upperField = MD3TextField()
            let upper = MD3Dialog(title: "上层", message: "", customView: upperField)
            upper.autoresizingMask = [.width, .height]
            upper.frame = modalRoot.bounds
            modalRoot.addSubview(upper)
            XCTAssertFalse(window.isVisible)
            XCTAssertTrue(background.isBlockedByMD3Dialog)
            XCTAssertTrue(lowerField.isBlockedByMD3Dialog)
            XCTAssertFalse(upperField.isBlockedByMD3Dialog)
            upper.isHidden = true
            XCTAssertFalse(lowerField.isBlockedByMD3Dialog)
            upper.removeFromSuperview()
            lower.removeFromSuperview()
            XCTAssertFalse(background.isBlockedByMD3Dialog)
        }
    }

    @MainActor
    func testTableRowSelectionPillLabelsIndicatorsAndThemeRefresh() throws {
        // Table first-click validation, row selection text color, and thin overlay scroller.
        let table = ControlFriendlyTableView()
        let checkbox = MD3Checkbox()
        XCTAssertTrue(table.validateProposedFirstResponder(checkbox, for: try makeMouseEvent()))
        let row = MD3TableRowView()
        let cell = MD3NodeCellView()
        cell.configure(with: NodeInfo(tag: "测试节点", type: "trojan", server: "demo.invalid", delay: "20 ms"))
        row.addSubview(cell)
        row.isSelected = true
        XCTAssertEqual(cell.titleLabel.textColor, MD3.onPrimaryContainer)
        row.isSelected = false
        XCTAssertEqual(cell.titleLabel.stringValue, "测试节点")
        XCTAssertEqual(cell.titleLabel.textColor, MD3.onSurface)
        XCTAssertEqual(cell.urlDelayChip.value, "20 ms")
        let scroll = MD3ScrollView()
        scroll.scrollerStyle = .legacy
        scroll.tile()
        XCTAssertEqual(scroll.scrollerStyle, .overlay)
        XCTAssertTrue(scroll.verticalScroller is MD3ThinScroller)

        // Centered pill vertical padding calculation.
        let pillLabel = CenteredPillLabel(labelWithString: "DOMAIN-SUFFIX")
        pillLabel.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        let pillCell = try XCTUnwrap(pillLabel.cell as? CenteredPillTextFieldCell)
        XCTAssertGreaterThan(pillLabel.intrinsicContentSize.width, 90)
        let drawing = pillCell.drawingRect(forBounds: NSRect(x: 0, y: 0, width: 120, height: 22))
        XCTAssertGreaterThan(drawing.origin.y, 0)
        XCTAssertLessThan(drawing.origin.y, 8)

        // Status chip, spinner, latency chip color thresholds, text field & popup across dark/light themes.
        let chip = MD3StatusChip(frame: .zero)
        let chipStack = try XCTUnwrap(chip.subviews.first as? NSStackView)
        let chipLabel = try XCTUnwrap(chipStack.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(chipLabel.stringValue, "未启动")
        chip.transitioningText = "启动中"
        chip.status = .transitioning
        XCTAssertEqual(chipLabel.stringValue, "启动中")
        chip.isActive = true
        XCTAssertEqual(chipLabel.stringValue, "运行中")
        chip.status = .transitioning
        chip.transitioningText = "关闭中"
        chip.themeChanged()
        XCTAssertEqual(chipLabel.stringValue, "关闭中")
        chip.isActive = false
        XCTAssertEqual(chipLabel.stringValue, "未启动")

        let spinner = MD3Spinner(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
        XCTAssertTrue(spinner.isHidden)
        spinner.isAnimating = true
        spinner.themeChanged()
        XCTAssertFalse(spinner.isHidden)
        spinner.isAnimating = false
        XCTAssertTrue(spinner.isHidden)

        let latencyChip = MD3LatencyChip(frame: .zero)
        let latencyLabel = try XCTUnwrap(latencyChip.subviews.first as? NSTextField)
        var colors: [CGColor] = []
        for value in ["未测试", "测试中", "399 ms", "400 ms", "799 ms", "800 ms", "失败", "—"] {
            latencyChip.value = value
            latencyChip.themeChanged()
            latencyChip.updateLayer()
            XCTAssertEqual(latencyLabel.stringValue, value)
            colors.append(try XCTUnwrap(latencyChip.layer?.backgroundColor))
        }
        XCTAssertEqual(colors[2], MD3.successContainer.cgColor)
        XCTAssertNotEqual(colors[2], colors[3])
        XCTAssertEqual(colors[3], colors[4])
        XCTAssertNotEqual(colors[4], colors[5])
        XCTAssertEqual(colors[5], colors[6])
        XCTAssertEqual(colors[0], colors[7])

        try withAppearance(isDark: false) {
            let root = NSView()
            let container = NSView()
            let field = MD3TextField(string: "尚未保存的输入")
            field.placeholderString = "请输入规则"
            let popup = MD3PopUpButton()
            popup.addItems(withTitles: ["DIRECT", "测试节点"])
            popup.item(at: 1)?.representedObject = "node-id"
            popup.selectItem(at: 1)
            let button = MD3Button(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
            button.style = .filled
            button.title = "独立主题测试"
            button.image = NSImage(size: NSSize(width: 18, height: 18))
            root.addSubview(field)
            root.addSubview(popup)
            root.addSubview(container)
            container.addSubview(button)
            let bStack = try XCTUnwrap(button.subviews.compactMap { $0 as? NSStackView }.first)
            let bLabel = try XCTUnwrap(bStack.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
            let bIcon = try XCTUnwrap(bStack.arrangedSubviews.compactMap { $0 as? NSImageView }.first)
            let originalSize = button.intrinsicContentSize

            for dark in [false, true, false] {
                MD3.isDark = dark
                root.refreshSubviews()
                field.updateLayer()
                button.updateLayer()
                XCTAssertEqual(field.stringValue, "尚未保存的输入")
                XCTAssertEqual(field.placeholderAttributedString?.string, "请输入规则")
                XCTAssertEqual(field.textColor, MD3.onSurface)
                XCTAssertEqual(popup.titleOfSelectedItem, "测试节点")
                XCTAssertEqual(popup.selectedItem?.representedObject as? String, "node-id")
                XCTAssertEqual(bLabel.textColor, MD3.onPrimary)
                XCTAssertEqual(bIcon.contentTintColor, MD3.onPrimary)
                XCTAssertEqual(button.layer?.backgroundColor, MD3.primary.cgColor)
                XCTAssertEqual(button.intrinsicContentSize, originalSize)
                XCTAssertEqual(button.title, "独立主题测试")
            }
        }
    }

    @MainActor
    func testControlsSegmentButtonSwitchRadioAndSidebarHitTestingAndActions() throws {
        // Segmented control items change without spuriously firing target/action.
        let segmented = MD3SegmentedControl(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        let segRecorder = ControlRecorder()
        segmented.items = ["直连", "全局", "规则"]
        segmented.target = segRecorder
        segmented.action = #selector(ControlRecorder.selectSegment(_:))
        let stack = try XCTUnwrap(segmented.subviews.compactMap { $0 as? NSStackView }.first)
        let buttons = stack.arrangedSubviews.compactMap { $0 as? MD3Button }
        XCTAssertEqual(buttons.count, 3)
        buttons[2].performClick(nil)
        XCTAssertEqual(segmented.selectedSegment, 2)
        XCTAssertEqual(buttons.map(\.state), [.off, .off, .on])
        XCTAssertEqual(segRecorder.segments, [2])
        segmented.selectedSegment = 0
        segmented.items = ["今日", "近七天"]
        let replaced = stack.arrangedSubviews.compactMap { $0 as? MD3Button }
        XCTAssertEqual(replaced.map(\.title), ["今日", "近七天"])
        replaced[1].performClick(nil)
        XCTAssertEqual(segmented.selectedSegment, 1)
        XCTAssertEqual(segRecorder.segments, [2, 1], "程序刷新不应额外发送用户动作")

        // Button hit area and disabled state.
        let buttonRoot = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 150))
        let button = MD3Button(frame: NSRect(x: 30, y: 40, width: 200, height: 40))
        buttonRoot.addSubview(button)
        for style: MD3Button.ButtonStyle in [.filled, .tonal, .outlined, .text, .nav, .destructive, .segment] {
            button.style = style
            for title in ["", "测试按钮"] {
                button.title = title
                button.image = NSImage(size: NSSize(width: 18, height: 18))
                buttonRoot.layoutSubtreeIfNeeded()
                for point in [NSPoint(x: 2, y: 2), NSPoint(x: 100, y: 20), NSPoint(x: 198, y: 38)] {
                    XCTAssertTrue(buttonRoot.hitTest(button.convert(point, to: buttonRoot)) === button)
                }
                XCTAssertNil(button.hitTest(NSPoint(x: 29, y: 60)))
                if title.isEmpty { XCTAssertEqual(button.intrinsicContentSize.width, button.intrinsicContentSize.height) }
                else { XCTAssertGreaterThan(button.intrinsicContentSize.width, button.intrinsicContentSize.height) }
            }
        }
        let buttonRecorder = TestActionRecorder()
        button.title = "独立按钮测试"
        button.target = buttonRecorder
        button.action = #selector(TestActionRecorder.record(_:))
        button.performClick(nil)
        button.isEnabled = false
        button.performClick(nil)
        XCTAssertEqual(buttonRecorder.count, 1)
        button.isEnabled = true
        button.style = .outlined
        button.performClick(nil)
        XCTAssertEqual(buttonRecorder.count, 2)
        XCTAssertTrue(buttonRecorder.lastSender === button)

        // Checkbox and radio disabled/mouse dispatch.
        let inputRecorder = ControlRecorder()
        let checkbox = MD3Checkbox(checkboxWithTitle: "独立复选测试", target: inputRecorder, action: #selector(ControlRecorder.check(_:)))
        let radio = MD3RadioButton(radioButtonWithTitle: "独立单选测试", target: inputRecorder, action: #selector(ControlRecorder.selectRadio(_:)))
        let downEvent = try makeMouseEvent()
        checkbox.mouseDown(with: downEvent)
        checkbox.isEnabled = false
        checkbox.mouseDown(with: downEvent)
        checkbox.isEnabled = true
        checkbox.mouseDown(with: downEvent)
        XCTAssertEqual(inputRecorder.checks, [true, false])
        XCTAssertEqual(checkbox.state, .off)
        radio.mouseDown(with: downEvent)
        radio.mouseDown(with: downEvent)
        radio.state = .off
        radio.isEnabled = false
        radio.mouseDown(with: downEvent)
        XCTAssertEqual(inputRecorder.radios, [true])
        radio.isEnabled = true
        radio.mouseDown(with: downEvent)
        XCTAssertEqual(inputRecorder.radios, [true, true])

        // Switch hit testing, single action during mock delay test, first-click & outside-release guard.
        let switchRoot = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let sw = MD3Switch(frame: NSRect(x: 30, y: 30, width: 52, height: 28))
        switchRoot.addSubview(sw)
        for isOn in [false, true] {
            sw.isOn = isOn
            switchRoot.layoutSubtreeIfNeeded()
            for x: CGFloat in [2, 14, 26, 38, 50] {
                XCTAssertTrue(switchRoot.hitTest(sw.convert(NSPoint(x: x, y: 14), to: switchRoot)) === sw, "滑块和轨道应统一由开关响应")
            }
        }
        for refreshingSelection in [false, true] {
            let control = MD3Switch(frame: NSRect(x: 0, y: 0, width: 52, height: 28))
            let recorder = ControlRecorder()
            let id = UUID()
            recorder.testState.begin(id: id, tags: ["first", "second"])
            if refreshingSelection { recorder.testState.refreshSelection(id: id) }
            control.isOn = true
            control.target = recorder
            control.action = #selector(ControlRecorder.toggleSwitch(_:))
            let down = try makeMouseEvent(type: .leftMouseDown, at: control.convert(NSPoint(x: 38, y: 14), to: nil))
            let up = try makeMouseEvent(type: .leftMouseUp, at: control.convert(NSPoint(x: 38, y: 14), to: nil))
            control.mouseDown(with: down)
            control.isOn = true
            control.isOn = true
            XCTAssertTrue(recorder.switchValues.isEmpty)
            control.mouseUp(with: up)
            XCTAssertEqual(recorder.switchValues, [false])
            XCTAssertFalse(recorder.testState.isActive)
            XCTAssertEqual(recorder.testState.phase, .cancelled)
            control.mouseUp(with: up)
            XCTAssertEqual(recorder.switchValues, [false], "一次点击只能发出一次切换意图")
        }
        let guardSwitch = MD3Switch(frame: NSRect(x: 0, y: 0, width: 52, height: 28))
        let guardRecorder = ControlRecorder()
        guardSwitch.target = guardRecorder
        guardSwitch.action = #selector(ControlRecorder.toggleSwitch(_:))
        let swDown = try makeMouseEvent(type: .leftMouseDown, at: guardSwitch.convert(NSPoint(x: 2, y: 14), to: nil))
        let swInsideUp = try makeMouseEvent(type: .leftMouseUp, at: guardSwitch.convert(NSPoint(x: 2, y: 14), to: nil))
        let swOutsideUp = try makeMouseEvent(type: .leftMouseUp, at: guardSwitch.convert(NSPoint(x: 54, y: 14), to: nil))
        XCTAssertTrue(guardSwitch.acceptsFirstMouse(for: swDown))
        XCTAssertFalse(guardSwitch.mouseDownCanMoveWindow)
        guardSwitch.mouseDown(with: swDown)
        guardSwitch.mouseUp(with: swOutsideUp)
        XCTAssertTrue(guardRecorder.switchValues.isEmpty)
        guardSwitch.isEnabled = false
        XCTAssertFalse(guardSwitch.acceptsFirstMouse(for: swDown))
        guardSwitch.mouseDown(with: swDown)
        guardSwitch.mouseUp(with: swInsideUp)
        XCTAssertTrue(guardRecorder.switchValues.isEmpty)
        guardSwitch.isEnabled = true
        guardSwitch.mouseDown(with: swDown)
        guardSwitch.mouseUp(with: swInsideUp)
        XCTAssertEqual(guardRecorder.switchValues, [true])

        // Sidebar hover hit area, completed-click action, and first-click handling.
        let sideRoot = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let item = MD3SidebarItem(frame: NSRect(x: 30, y: 50, width: 144, height: 40))
        let sideRecorder = TestActionRecorder()
        item.title = "节点"
        item.iconName = "network"
        item.hasBadge = true
        item.target = sideRecorder
        item.action = #selector(TestActionRecorder.record(_:))
        sideRoot.addSubview(item)
        for folded in [false, true] {
            item.isFolded = folded
            for selected in [false, true] {
                item.isSelected = selected
                sideRoot.layoutSubtreeIfNeeded()
                for x: CGFloat in [2, 24, 64, 112, 142] {
                    for y: CGFloat in [2, 20, 38] {
                        XCTAssertTrue(sideRoot.hitTest(item.convert(NSPoint(x: x, y: y), to: sideRoot)) === item)
                    }
                }
            }
        }
        for (idx, pt) in [NSPoint(x: 130, y: 20), NSPoint(x: 72, y: 2), NSPoint(x: 72, y: 38)].enumerated() {
            let hit = try XCTUnwrap(sideRoot.hitTest(item.convert(pt, to: sideRoot)) as? MD3SidebarItem)
            let d = try makeMouseEvent(type: .leftMouseDown, at: item.convert(pt, to: nil))
            let u = try makeMouseEvent(type: .leftMouseUp, at: item.convert(pt, to: nil))
            XCTAssertTrue(hit.acceptsFirstMouse(for: d))
            XCTAssertFalse(hit.mouseDownCanMoveWindow)
            hit.mouseDown(with: d)
            XCTAssertEqual(sideRecorder.count, idx)
            hit.mouseUp(with: u)
            XCTAssertEqual(sideRecorder.count, idx + 1)
            hit.mouseUp(with: u)
            XCTAssertEqual(sideRecorder.count, idx + 1)
            XCTAssertTrue(sideRecorder.lastSender === item)
        }
        item.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, at: item.convert(NSPoint(x: 130, y: 20), to: nil)))
        item.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, at: item.convert(NSPoint(x: 150, y: 20), to: nil)))
        XCTAssertEqual(sideRecorder.count, 3, "按下后移出区域松开不应切换页面")
        XCTAssertNil(item.hitTest(NSPoint(x: 29, y: 70)))
        item.isHidden = true
        XCTAssertNil(item.hitTest(NSPoint(x: 60, y: 70)))
    }

    @MainActor
    func testTrayControlsAndBackgroundEqualizerAnimationLifecycle() {
        XCTAssertTrue(TrayPresentationState.isActive(systemProxyEnabled: true, tunEnabled: false))
        XCTAssertTrue(TrayPresentationState.isActive(systemProxyEnabled: false, tunEnabled: true))
        XCTAssertFalse(TrayPresentationState.isActive(systemProxyEnabled: false, tunEnabled: false))

        let idleIconOnly = TrayPresentationState.buttonPresentation(
            style: .iconOnly, isActive: false, uploadSpeed: 0, downloadSpeed: 0
        )
        let fluctuatingIconOnly = TrayPresentationState.buttonPresentation(
            style: .iconOnly, isActive: false, uploadSpeed: 500_000, downloadSpeed: 1_200_000
        )
        XCTAssertEqual(idleIconOnly, fluctuatingIconOnly)
        XCTAssertEqual(idleIconOnly.title, "")
        XCTAssertEqual(idleIconOnly.length, 24)
        XCTAssertEqual(idleIconOnly.iconName, "off")
        let activeIconOnly = TrayPresentationState.buttonPresentation(
            style: .iconOnly, isActive: true, uploadSpeed: 0, downloadSpeed: 0
        )
        XCTAssertNotEqual(idleIconOnly, activeIconOnly)
        XCTAssertEqual(activeIconOnly.iconName, "on")

        for style: TrayIconStyle in [.iconAndSpeed, .speedOnly] {
            let bucketA = TrayPresentationState.buttonPresentation(
                style: style, isActive: true, uploadSpeed: 1024, downloadSpeed: 1024
            )
            let bucketSame = TrayPresentationState.buttonPresentation(
                style: style, isActive: true, uploadSpeed: 1200, downloadSpeed: 1400
            )
            let bucketB = TrayPresentationState.buttonPresentation(
                style: style, isActive: true, uploadSpeed: 2048, downloadSpeed: 1024
            )
            XCTAssertEqual(bucketA, bucketSame)
            XCTAssertEqual(bucketA.title, "↑ 1KB/s\n↓ 1KB/s")
            XCTAssertNotEqual(bucketA, bucketB)
            XCTAssertEqual(bucketA.length, style == .speedOnly ? 52 : 78)
            XCTAssertEqual(bucketA.iconName, style == .speedOnly ? nil : "on")
        }
        XCTAssertNotEqual(
            TrayPresentationState.buttonPresentation(style: .iconAndSpeed, isActive: true, uploadSpeed: 1024, downloadSpeed: 1024),
            TrayPresentationState.buttonPresentation(style: .speedOnly, isActive: true, uploadSpeed: 1024, downloadSpeed: 1024)
        )

        let menu = NSMenu()
        let item = NSMenuItem(title: "延迟测试", action: nil, keyEquivalent: "")
        let view = TrayLatencyTestView(width: 280)
        var calls = 0
        view.onTest = { calls += 1; view.update(isTesting: true) }
        item.view = view
        menu.addItem(item)
        view.button.performClick(nil)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(item.menu === menu)
        XCTAssertTrue(item.view === view)
        XCTAssertNil(item.action)
        XCTAssertFalse(view.button.isEnabled)
        XCTAssertEqual(view.button.title, "正在测试…")
        view.update(isTesting: false)
        XCTAssertTrue(view.button.isEnabled)

        let result = TrayReadOnlyNodeView(width: 280)
        let title = NSAttributedString(string: "日本 03 (217 ms)", attributes: [.foregroundColor: TrayLatencyStyle.color(for: "217 ms")])
        result.update(title: title, selected: true)
        XCTAssertTrue(result.label.isEnabled)
        XCTAssertEqual(result.label.attributedStringValue, title)
        let updated = NSAttributedString(string: "日本 03 (998 ms)", attributes: [.foregroundColor: TrayLatencyStyle.color(for: "998 ms")])
        result.update(title: updated, selected: false)
        XCTAssertEqual(result.label.attributedStringValue, updated)

        // Equalizer animation eligibility & timer invalidation.
        XCTAssertTrue(EqualizerBarsView.shouldRunAnimation(
            isAnimationEnabled: true, hasWindow: true, windowIsVisible: true,
            windowIsMiniaturized: false, windowHasVisibleOcclusion: true, viewHasHiddenAncestor: false
        ))
        let blocked: [(Bool, Bool, Bool, Bool, Bool, Bool)] = [
            (false, true, true, false, true, false),
            (true, false, true, false, true, false),
            (true, true, false, false, true, false),
            (true, true, true, true, true, false),
            (true, true, true, false, false, false),
            (true, true, true, false, true, true)
        ]
        for state in blocked {
            XCTAssertFalse(EqualizerBarsView.shouldRunAnimation(
                isAnimationEnabled: state.0, hasWindow: state.1, windowIsVisible: state.2,
                windowIsMiniaturized: state.3, windowHasVisibleOcclusion: state.4, viewHasHiddenAncestor: state.5
            ))
        }

        let bars = EqualizerBarsView()
        bars.reconcileAnimationTimer(shouldRun: true)
        let firstTimer = bars.animationTimer
        XCTAssertNotNil(firstTimer)
        bars.reconcileAnimationTimer(shouldRun: true)
        XCTAssertTrue(bars.animationTimer === firstTimer)
        bars.reconcileAnimationTimer(shouldRun: false)
        XCTAssertNil(bars.animationTimer)
        XCTAssertFalse(firstTimer?.isValid ?? true)

        let hiddenParent = NSView()
        hiddenParent.addSubview(bars)
        bars.reconcileAnimationTimer(shouldRun: true)
        XCTAssertNotNil(bars.animationTimer)
        hiddenParent.isHidden = true
        XCTAssertNil(bars.animationTimer)

        weak var weakBars: EqualizerBarsView?
        let deallocTimer = autoreleasepool {
            let scoped = EqualizerBarsView()
            weakBars = scoped
            scoped.reconcileAnimationTimer(shouldRun: true)
            return scoped.animationTimer
        }
        XCTAssertNil(weakBars)
        XCTAssertFalse(deallocTimer?.isValid ?? true)
    }

    // MARK: - Settings Checkbox Handler Safety (Swift 6 @MainActor)

    @MainActor
    func testSettingsCheckboxCompileTimeSignaturesAndDispatchPersistence() throws {
        // Explicit @MainActor closure preserves strict Swift 6 concurrency safety while catching handler signature regressions.
        let _: @MainActor (MainWindowController) -> Void = { controller in
            let hosts: @MainActor (MD3Checkbox) -> Void = controller.dnsReadSystemHostsToggled(_:)
            let fakeIP: @MainActor (MD3Checkbox) -> Void = controller.dnsFakeIPToggled(_:)
            let strictRoute: @MainActor (MD3Checkbox) -> Void = controller.tunStrictRouteToggled(_:)
            let nat: @MainActor (MD3Checkbox) -> Void = controller.tunEINToggled(_:)
            _ = (hosts, fakeIP, strictRoute, nat)
        }

        try withIsolatedDefaults(prefix: "TungBox.SettingsCheckboxActionTests") { defaults, suite in
            let target = CheckboxDispatchTarget(defaults: defaults)
            let checkbox = MD3Checkbox(frame: .zero)
            checkbox.target = target
            checkbox.action = #selector(MainWindowController.dnsReadSystemHostsToggled(_:))
            XCTAssertEqual(checkbox.state, .off)

            let click = try makeMouseEvent()
            checkbox.mouseDown(with: click)
            XCTAssertEqual(target.receivedState, .on)
            XCTAssertTrue(DNSConfig.readSystemHosts(from: defaults))

            let reloadedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let recreated = MD3Checkbox(frame: .zero)
            recreated.state = DNSConfig.readSystemHosts(from: reloadedDefaults) ? .on : .off
            XCTAssertEqual(recreated.state, .on)
            recreated.target = target
            recreated.action = checkbox.action
            recreated.mouseDown(with: click)
            XCTAssertEqual(target.receivedState, .off)
            XCTAssertFalse(DNSConfig.readSystemHosts(from: defaults))
        }
    }
}

@MainActor
private final class ControlRecorder: NSObject {
    var segments: [Int] = []
    var checks: [Bool] = []
    var radios: [Bool] = []
    var switchValues: [Bool] = []
    var testState = NodeDelayTestState()

    @objc func selectSegment(_ sender: MD3SegmentedControl) { segments.append(sender.selectedSegment) }
    @objc func check(_ sender: MD3Checkbox) { checks.append(sender.isChecked) }
    @objc func selectRadio(_ sender: MD3RadioButton) { radios.append(sender.isSelected) }
    @objc func toggleSwitch(_ sender: MD3Switch) {
        switchValues.append(sender.isOn)
        if let id = testState.requestID { testState.finish(id: id, succeeded: false) }
    }
}

@MainActor
private final class CheckboxDispatchTarget: NSObject {
    let defaults: UserDefaults
    var receivedState: NSControl.StateValue?
    init(defaults: UserDefaults) { self.defaults = defaults }

    @objc func dnsReadSystemHostsToggled(_ sender: MD3Checkbox) {
        receivedState = sender.state
        DNSConfig.setReadSystemHosts(sender.state == .on, defaults: defaults)
    }
}
