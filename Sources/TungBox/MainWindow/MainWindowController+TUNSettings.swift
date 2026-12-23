import AppKit
import Foundation

extension MainWindowController {

    /// 返回 4 个 TUN 配置 panel + 重置按钮。由 makeSettingsTunPage() 拼接到「服务管理」
    /// panel 后面，共用同一个滚动页面。
    func makeTunConfigPanels() -> [NSView] {
        let controlWidth: CGFloat = 340

        // -------- 协议栈 --------
        tunStackPopup.removeAllItems()
        for s in TUNConfig.Stack.allCases {
            tunStackPopup.addItem(withTitle: s.displayName)
        }
        if let idx = TUNConfig.Stack.allCases.firstIndex(of: TUNConfig.stack) {
            tunStackPopup.selectItem(at: idx)
        }
        tunStackPopup.target = self
        tunStackPopup.action = #selector(tunStackChanged(_:))
        tunStackPopup.translatesAutoresizingMaskIntoConstraints = false
        tunStackPopup.heightAnchor.constraint(equalToConstant: 34).isActive = true
        tunStackPopup.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true

        let stackRow = settingsRow(
            icon: "square.3.layers.3d",
            title: "协议栈",
            subtitle: "Mixed = System TCP + GVisor UDP（默认）",
            trailing: tunStackPopup
        )

        // -------- 网络参数 --------
        tunMTUField.stringValue = String(TUNConfig.mtu)
        tunMTUField.placeholderString = String(TUNConfig.defaultMTU)
        tunMTUField.translatesAutoresizingMaskIntoConstraints = false
        tunMTUField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        tunMTUField.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        tunMTUField.target = self
        tunMTUField.action = #selector(tunMTUCommitted(_:))
        tunMTUField.delegate = self

        let mtuRow = settingsRow(
            icon: "gauge.with.dots.needle.67percent",
            title: "MTU",
            subtitle: "默认 9000；卡顿或 PPPoE / 热点环境可改 1500",
            trailing: tunMTUField
        )

        tunStrictRouteCheckbox.title = ""
        tunStrictRouteCheckbox.target = self
        tunStrictRouteCheckbox.action = #selector(tunStrictRouteToggled(_:))
        tunStrictRouteCheckbox.state = TUNConfig.strictRoute ? .on : .off
        let strictRow = settingsRow(
            icon: "lock.shield",
            title: "严格路由",
            subtitle: "防泄漏更严格，但会阻止外部访问局域网服务",
            trailing: tunStrictRouteCheckbox
        )

        // -------- 路由排除 --------
        let routeExcludeLabel = settingsLabel("排除的 CIDR（每行一条；命中的目标地址绕过 TUN 直连）")
        let routeTextView = NSTextView()
        tunRouteExcludeTextView = routeTextView
        let routeScroll = makeTunMultilineTextHost(textView: routeTextView,
                                                   initial: TUNConfig.routeExclude.joined(separator: "\n"),
                                                   height: 124)
        let routeBlock = NSStackView(views: [routeExcludeLabel, routeScroll])
        routeBlock.orientation = .vertical
        routeBlock.alignment = .leading
        routeBlock.spacing = 8
        routeBlock.translatesAutoresizingMaskIntoConstraints = false
        routeScroll.leadingAnchor.constraint(equalTo: routeBlock.leadingAnchor).isActive = true
        routeScroll.trailingAnchor.constraint(equalTo: routeBlock.trailingAnchor).isActive = true

        // -------- 高级 --------
        tunEINCheckbox.title = ""
        tunEINCheckbox.target = self
        tunEINCheckbox.action = #selector(tunEINToggled(_:))
        tunEINCheckbox.state = TUNConfig.endpointIndependentNAT ? .on : .off
        let einRow = settingsRow(
            icon: "gamecontroller",
            title: "端点独立 NAT",
            subtitle: "对 P2P / 游戏 / 语音通话更友好",
            trailing: tunEINCheckbox
        )

        tunIncludeIfaceField.stringValue = TUNConfig.includeInterface.joined(separator: ", ")
        tunIncludeIfaceField.placeholderString = "留空 = 全部接口；例：en0, en1"
        tunIncludeIfaceField.translatesAutoresizingMaskIntoConstraints = false
        tunIncludeIfaceField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        tunIncludeIfaceField.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        tunIncludeIfaceField.target = self
        tunIncludeIfaceField.action = #selector(tunIncludeIfaceCommitted(_:))
        tunIncludeIfaceField.delegate = self

        tunExcludeIfaceField.stringValue = TUNConfig.excludeInterface.joined(separator: ", ")
        tunExcludeIfaceField.placeholderString = "例：awdl0, llw0"
        tunExcludeIfaceField.translatesAutoresizingMaskIntoConstraints = false
        tunExcludeIfaceField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        tunExcludeIfaceField.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        tunExcludeIfaceField.target = self
        tunExcludeIfaceField.action = #selector(tunExcludeIfaceCommitted(_:))
        tunExcludeIfaceField.delegate = self

        let includeIfaceRow = settingsRow(
            icon: "cable.connector",
            title: "包含接口",
            subtitle: "仅让指定物理网卡流量进入 TUN",
            trailing: tunIncludeIfaceField
        )
        let excludeIfaceRow = settingsRow(
            icon: "nosign",
            title: "排除接口",
            subtitle: "强制指定虚拟接口绕过 TUN",
            trailing: tunExcludeIfaceField
        )

        let resetButton = settingsButton(title: "重置为默认值", action: #selector(tunSettingsResetClicked), style: .outlined)
        let resetRow = NSStackView(views: [resetButton])
        resetRow.orientation = .horizontal
        resetRow.alignment = .centerY
        resetRow.spacing = 0
        resetRow.translatesAutoresizingMaskIntoConstraints = false

        return [
            settingsGroupedCard(
                title: "网络与协议栈",
                rows: [stackRow, mtuRow, strictRow],
                footer: "System 最快但兼容性弱；GVisor 兼容最好略慢；Mixed 为推荐默认项。"
            ),
            settingsGroupedCard(
                title: "路由排除",
                rows: [routeBlock],
                footer: "默认包含全部私有/链路本地/回环段。需要保留某条 VPN 或局域网段直连时在此追加。"
            ),
            settingsGroupedCard(
                title: "高级",
                rows: [einRow, includeIfaceRow, excludeIfaceRow],
                footer: "多网卡场景可按接口精细过滤，普通用户无需修改。"
            ),
            resetRow
        ]
    }

    // MARK: - 多行文本宿主（跟 DNS 那边一份独立实现，私有命名避免重复）

    private func makeTunMultilineTextHost(textView: NSTextView, initial: String, height: CGFloat) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.backgroundColor = MD3.surfaceContainerHigh.cgColor
        container.layer?.borderWidth = 1
        container.layer?.borderColor = MD3.outlineVariant.withAlphaComponent(0.4).cgColor
        container.layer?.masksToBounds = true
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: height).isActive = true

        let scroll = MD3ScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        container.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.isEditable = true
        textView.isSelectable = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.textColor = MD3.onSurface
        textView.insertionPointColor = MD3.primary
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.string = initial
        textView.delegate = self
        registerThemeObserver { [weak container, weak textView] in
            container?.layer?.backgroundColor = MD3.surfaceContainerHigh.cgColor
            container?.layer?.borderColor = MD3.outlineVariant.withAlphaComponent(0.4).cgColor
            textView?.textColor = MD3.onSurface
            textView?.insertionPointColor = MD3.primary
        }
        scroll.documentView = textView
        return container
    }

    // MARK: - 控件事件（仅在值真改后保存 + 防抖应用）

    @objc func tunStackChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        let all = TUNConfig.Stack.allCases
        guard idx >= 0 && idx < all.count else { return }
        let v = all[idx]
        guard v != TUNConfig.stack else { return }
        TUNConfig.stack = v
        scheduleTUNApply()
    }

    @objc func tunMTUCommitted(_ sender: NSTextField) {
        let raw = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            guard TUNConfig.mtu != TUNConfig.defaultMTU else { return }
            TUNConfig.mtu = TUNConfig.defaultMTU
            sender.stringValue = String(TUNConfig.defaultMTU)
            scheduleTUNApply()
            return
        }
        guard let mtu = Int(raw), mtu >= 576, mtu <= 65535 else {
            showToast("MTU 不合法（576-65535）：\(raw)", style: .warning)
            sender.stringValue = String(TUNConfig.mtu)
            return
        }
        guard mtu != TUNConfig.mtu else { return }
        TUNConfig.mtu = mtu
        scheduleTUNApply()
    }

    @objc func tunStrictRouteToggled(_ sender: MD3Checkbox) {
        let on = sender.state == .on
        guard on != TUNConfig.strictRoute else { return }
        TUNConfig.strictRoute = on
        scheduleTUNApply()
    }

    @objc func tunEINToggled(_ sender: MD3Checkbox) {
        let on = sender.state == .on
        guard on != TUNConfig.endpointIndependentNAT else { return }
        TUNConfig.endpointIndependentNAT = on
        scheduleTUNApply()
    }

    @objc func tunIncludeIfaceCommitted(_ sender: NSTextField) {
        let parts = sender.stringValue
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard parts != TUNConfig.includeInterface else { return }
        TUNConfig.includeInterface = parts
        scheduleTUNApply()
    }

    @objc func tunExcludeIfaceCommitted(_ sender: NSTextField) {
        let parts = sender.stringValue
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard parts != TUNConfig.excludeInterface else { return }
        TUNConfig.excludeInterface = parts
        scheduleTUNApply()
    }

    @objc func tunSettingsResetClicked() {
        TUNConfig.resetAll()
        if let idx = TUNConfig.Stack.allCases.firstIndex(of: TUNConfig.defaultStack) {
            tunStackPopup.selectItem(at: idx)
        }
        tunMTUField.stringValue = String(TUNConfig.defaultMTU)
        tunStrictRouteCheckbox.state = TUNConfig.defaultStrictRoute ? .on : .off
        tunEINCheckbox.state = TUNConfig.defaultEndpointIndependentNAT ? .on : .off
        tunRouteExcludeTextView?.string = TUNConfig.defaultRouteExclude.joined(separator: "\n")
        tunIncludeIfaceField.stringValue = TUNConfig.defaultIncludeInterface.joined(separator: ", ")
        tunExcludeIfaceField.stringValue = TUNConfig.defaultExcludeInterface.joined(separator: ", ")
        appendLog("[TUN] 已重置为默认值\n")
        showToast("TUN 设置已重置为默认值", style: .info)
        scheduleTUNApply()
    }

    // MARK: - 应用变更

    /// 跨文件代理入口：路由排除 textview 写回是由 DNS 文件里的 NSTextViewDelegate
    /// dispatcher 触发的（因为 conformance 在那边），它没法直接调本文件的 private
    /// schedule，于是走这个 internal 方法。
    func tunRouteExcludeChanged() {
        scheduleTUNApply()
    }

    /// 跟 DNS 同样的 500ms 防抖；每个 handler 已经做了"值没变就 return"判断，进到这里
    /// 一定是真变更。
    private func scheduleTUNApply() {
        tunApplyWorkItem?.cancel()
        tunSettingsApplyID = UUID()
        let id = tunSettingsApplyID
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in await self?.applyTUNConfigToActiveProfile(id: id) }
        }
        tunApplyWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func applyTUNConfigToActiveProfile(id: UUID) async {
        let generation = runtimeTransitionID
        let profileID = selectedIndex.flatMap { profiles.indices.contains($0) ? profiles[$0].id : nil }
        let current = { [self] in
            tunSettingsApplyID == id && runtimeTransitionID == generation
                && !runtimeCoordinator.state.isTerminating
                && selectedIndex.flatMap { profiles.indices.contains($0) ? profiles[$0].id : nil } == profileID
        }
        let outcome = await TUNSettingsUpdate.apply(isCurrent: current, isBusy: { [self] in
            runtimeCoordinator.state.isTransitioning || isApplyingRuleSets || isSyncingHosts
        }, tunEnabled: { [self] in isTunEnabled }, reload: { [self] in
            guard parseConfigObject(from: editor.string) != nil else { return false }
            return await reloadTunConfigInPlace(configText: editor.string)
        })
        switch outcome {
        case .deferred:
            // Recheck the latest state after the user's switch/transaction finishes.
            guard tunSettingsApplyID == id else { return }
            scheduleTUNApply()
        case .saved:
            appendLog("[TUN] 设置已保存，下次启用 TUN 时生效\n")
        case .reloadRequested:
            appendLog("[TUN] 已按最新设置写入配置并请求 daemon 热重载\n")
            showToast("TUN 设置已保存，已请求重载", style: .info)
        case .failed:
            appendLog("[TUN] 设置已保存，但本次重载请求失败\n")
            showToast("TUN 设置已保存，重载失败，请查看日志", style: .warning)
        case .superseded:
            break
        }
    }

    private func tunHintLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.textColor = MD3.onSurfaceVariant
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.usesSingleLineMode = false
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.preferredMaxLayoutWidth = 560
        registerThemeObserver { [weak label] in
            label?.textColor = MD3.onSurfaceVariant
        }
        return label
    }
}
