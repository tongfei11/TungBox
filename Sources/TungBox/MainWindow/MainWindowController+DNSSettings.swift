import AppKit
import Foundation

extension MainWindowController: NSTextViewDelegate, NSTextFieldDelegate {

    func makeSettingsDNSPage() -> NSView {
        let controlWidth: CGFloat = 340

        // -------- 上游 --------
        dnsLocalServerField.stringValue = DNSConfig.localServer
        dnsLocalServerField.placeholderString = DNSConfig.defaultLocalServer
        dnsLocalServerField.translatesAutoresizingMaskIntoConstraints = false
        dnsLocalServerField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        dnsLocalServerField.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        dnsLocalServerField.target = self
        dnsLocalServerField.action = #selector(dnsLocalServerCommitted(_:))
        dnsLocalServerField.delegate = self

        dnsProxyServerField.stringValue = DNSConfig.proxyServer
        dnsProxyServerField.placeholderString = DNSConfig.defaultProxyServer
        dnsProxyServerField.translatesAutoresizingMaskIntoConstraints = false
        dnsProxyServerField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        dnsProxyServerField.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        dnsProxyServerField.target = self
        dnsProxyServerField.action = #selector(dnsProxyServerCommitted(_:))
        dnsProxyServerField.delegate = self

        dnsStrategyPopup.removeAllItems()
        for strategy in DNSConfig.Strategy.allCases {
            dnsStrategyPopup.addItem(withTitle: strategy.displayName)
        }
        if let idx = DNSConfig.Strategy.allCases.firstIndex(of: DNSConfig.strategy) {
            dnsStrategyPopup.selectItem(at: idx)
        }
        dnsStrategyPopup.target = self
        dnsStrategyPopup.action = #selector(dnsStrategyChanged(_:))
        dnsStrategyPopup.translatesAutoresizingMaskIntoConstraints = false
        dnsStrategyPopup.heightAnchor.constraint(equalToConstant: 34).isActive = true
        dnsStrategyPopup.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true

        let localDNSRow = settingsRow(
            icon: "house",
            title: "国内 DNS",
            subtitle: "直连域名使用的上游解析器",
            trailing: dnsLocalServerField
        )
        let proxyDNSRow = settingsRow(
            icon: "globe",
            title: "国外 DNS",
            subtitle: "默认经当前代理节点发出，防污染",
            trailing: dnsProxyServerField
        )
        let strategyRow = settingsRow(
            icon: "arrow.left.arrow.right",
            title: "DNS 策略",
            subtitle: "IPv4 / IPv6 解析优先级",
            trailing: dnsStrategyPopup
        )

        // -------- Fake-IP --------
        dnsFakeIPCheckbox.title = ""
        dnsFakeIPCheckbox.target = self
        dnsFakeIPCheckbox.action = #selector(dnsFakeIPToggled(_:))
        dnsFakeIPCheckbox.state = DNSConfig.fakeIPEnabled ? .on : .off
        let fakeIPRow = settingsRow(
            icon: "bolt.shield",
            title: "启用 Fake-IP",
            subtitle: "防 DNS 污染并省去一次解析往返",
            trailing: dnsFakeIPCheckbox
        )

        dnsFakeIPRangeField.stringValue = DNSConfig.fakeIPRange
        dnsFakeIPRangeField.placeholderString = DNSConfig.defaultFakeIPRange
        dnsFakeIPRangeField.translatesAutoresizingMaskIntoConstraints = false
        dnsFakeIPRangeField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        dnsFakeIPRangeField.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        dnsFakeIPRangeField.target = self
        dnsFakeIPRangeField.action = #selector(dnsFakeIPRangeCommitted(_:))
        dnsFakeIPRangeField.delegate = self

        let rangeRow = settingsRow(
            icon: "network",
            title: "Fake-IP 网段",
            subtitle: "虚拟地址池 IPv4 CIDR 范围",
            trailing: dnsFakeIPRangeField
        )

        let excludesLabel = settingsLabel("跳过 Fake-IP 的域名（每行一个，使用域名后缀匹配）")
        let excludesTextView = NSTextView()
        dnsFakeIPExcludesTextView = excludesTextView
        let excludesScroll = makeMultilineTextHost(textView: excludesTextView,
                                                   initial: DNSConfig.fakeIPExcludes.joined(separator: "\n"),
                                                   height: 116)
        let excludesBlock = NSStackView(views: [excludesLabel, excludesScroll])
        excludesBlock.orientation = .vertical
        excludesBlock.alignment = .leading
        excludesBlock.spacing = 8
        excludesBlock.translatesAutoresizingMaskIntoConstraints = false
        excludesScroll.leadingAnchor.constraint(equalTo: excludesBlock.leadingAnchor).isActive = true
        excludesScroll.trailingAnchor.constraint(equalTo: excludesBlock.trailingAnchor).isActive = true

        // -------- Hosts（两个子区独立，互不依赖）--------
        let hostsCustomTitle = settingsLabel("自定义 hosts")
        hostsCustomTitle.font = .systemFont(ofSize: 13.5, weight: .medium)
        let customHostsLabel = dnsHintLabel("每行一条，格式 `域名=IP`；多 IP 用 ; 分隔。例：`api.local=10.0.0.5`")
        let customHostsTextView = NSTextView()
        dnsCustomHostsTextView = customHostsTextView
        let customHostsScroll = makeMultilineTextHost(textView: customHostsTextView,
                                                      initial: DNSConfig.customHosts,
                                                      height: 108)
        let customHostsBlock = NSStackView(views: [hostsCustomTitle, customHostsLabel, customHostsScroll])
        customHostsBlock.orientation = .vertical
        customHostsBlock.alignment = .leading
        customHostsBlock.spacing = 6
        customHostsBlock.translatesAutoresizingMaskIntoConstraints = false
        customHostsScroll.leadingAnchor.constraint(equalTo: customHostsBlock.leadingAnchor).isActive = true
        customHostsScroll.trailingAnchor.constraint(equalTo: customHostsBlock.trailingAnchor).isActive = true

        dnsReadSystemHostsCheckbox.title = ""
        dnsReadSystemHostsCheckbox.target = self
        dnsReadSystemHostsCheckbox.action = #selector(dnsReadSystemHostsToggled(_:))
        dnsReadSystemHostsCheckbox.state = DNSConfig.readSystemHosts ? .on : .off
        let systemHostsRow = settingsRow(
            icon: "doc.plaintext",
            title: "读取系统 /etc/hosts",
            subtitle: "命中后直连映射 IP，同名域名以自定义 hosts 为准",
            trailing: dnsReadSystemHostsCheckbox
        )

        // -------- 重置（独立放底部，不进 panel）--------
        let resetButton = settingsButton(title: "重置为默认值", action: #selector(dnsSettingsResetClicked), style: .outlined)
        let resetRow = NSStackView(views: [resetButton])
        resetRow.orientation = .horizontal
        resetRow.alignment = .centerY
        resetRow.spacing = 0
        resetRow.translatesAutoresizingMaskIntoConstraints = false

        return settingsPageStack([
            settingsGroupedCard(
                title: "DNS 上游",
                rows: [localDNSRow, proxyDNSRow, strategyRow],
                footer: "支持裸 IP（默认 UDP/53）、tls://(DoT)、https://(DoH)、quic://(DoQ)、h3://(DoH3)。"
            ),
            settingsGroupedCard(
                title: "Fake-IP",
                rows: [fakeIPRow, rangeRow, excludesBlock],
                footer: "国内域名、私有网段、跳过列表会走真实 DNS；国外域名走 Fake-IP。"
            ),
            settingsGroupedCard(
                title: "Hosts",
                rows: [customHostsBlock, systemHostsRow]
            ),
            resetRow
        ])
    }

    // MARK: - 多行文本编辑器宿主

    private func makeMultilineTextHost(textView: NSTextView, initial: String, height: CGFloat, placeholder: String? = nil) -> NSView {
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
        _ = placeholder
        return container
    }

    // MARK: - 控件事件（即时保存 + 触发应用）

    @objc func dnsLocalServerCommitted(_ sender: NSTextField) {
        let v = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = v.isEmpty ? DNSConfig.defaultLocalServer : v
        if !v.isEmpty, !isPlausibleDNSURL(v) {
            showToast("国内 DNS 格式不识别：\(v)", style: .warning)
            sender.stringValue = DNSConfig.localServer
            return
        }
        guard normalized != DNSConfig.localServer else { return }
        DNSConfig.localServer = v
        scheduleDNSApply()
    }

    @objc func dnsProxyServerCommitted(_ sender: NSTextField) {
        let v = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = v.isEmpty ? DNSConfig.defaultProxyServer : v
        if !v.isEmpty, !isPlausibleDNSURL(v) {
            showToast("国外 DNS 格式不识别：\(v)", style: .warning)
            sender.stringValue = DNSConfig.proxyServer
            return
        }
        guard normalized != DNSConfig.proxyServer else { return }
        DNSConfig.proxyServer = v
        scheduleDNSApply()
    }

    @objc func dnsStrategyChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        let all = DNSConfig.Strategy.allCases
        guard idx >= 0 && idx < all.count else { return }
        let chosen = all[idx]
        guard chosen != DNSConfig.strategy else { return }
        DNSConfig.strategy = chosen
        scheduleDNSApply()
    }

    @objc func dnsFakeIPToggled(_ sender: MD3Checkbox) {
        let on = sender.state == .on
        guard on != DNSConfig.fakeIPEnabled else { return }
        DNSConfig.fakeIPEnabled = on
        scheduleDNSApply()
    }

    @objc func dnsFakeIPRangeCommitted(_ sender: NSTextField) {
        let v = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = DNSConfig.fakeIPRange
        guard DNSConfig.setFakeIPRange(v, defaults: .standard) else {
            showToast("Fake-IP 网段须为 IPv4 CIDR，前缀范围 0–32（例如 198.18.0.0/15）", style: .warning)
            sender.stringValue = previous
            return
        }
        sender.stringValue = DNSConfig.fakeIPRange
        guard DNSConfig.fakeIPRange != previous else { return }
        scheduleDNSApply()
    }

    @objc func dnsReadSystemHostsToggled(_ sender: MD3Checkbox) {
        let on = sender.state == .on
        guard on != DNSConfig.readSystemHosts else { return }
        DNSConfig.readSystemHosts = on
        lastKnownSystemHostsFingerprint = nil
        syncHostsToRunningConfig(reason: on ? "启用系统 hosts" : "停用系统 hosts")
    }

    @objc func dnsSettingsResetClicked() {
        DNSConfig.resetAll()
        dnsLocalServerField.stringValue = DNSConfig.defaultLocalServer
        dnsProxyServerField.stringValue = DNSConfig.defaultProxyServer
        dnsFakeIPCheckbox.state = DNSConfig.defaultFakeIPEnabled ? .on : .off
        dnsFakeIPRangeField.stringValue = DNSConfig.defaultFakeIPRange
        dnsFakeIPExcludesTextView?.string = DNSConfig.defaultFakeIPExcludes.joined(separator: "\n")
        dnsReadSystemHostsCheckbox.state = DNSConfig.defaultReadSystemHosts ? .on : .off
        dnsCustomHostsTextView?.string = DNSConfig.defaultCustomHosts
        if let idx = DNSConfig.Strategy.allCases.firstIndex(of: DNSConfig.defaultStrategy) {
            dnsStrategyPopup.selectItem(at: idx)
        }
        appendLog("[DNS] 已重置为默认值\n")
        showToast("DNS 设置已重置为默认值", style: .info)
        scheduleDNSApply()
    }

    // MARK: - NSControlTextEditingDelegate / NSTextFieldDelegate
    // 文本框失焦时触发 action（fire on resign first responder）

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField,
              let action = field.action else { return }
        switch field {
        case dnsLocalServerField, dnsProxyServerField, dnsFakeIPRangeField,
             tunMTUField, tunIncludeIfaceField, tunExcludeIfaceField:
            NSApp.sendAction(action, to: field.target, from: field)
        default: break
        }
    }

    // MARK: - NSTextViewDelegate

    func textDidEndEditing(_ notification: Notification) {
        guard let tv = notification.object as? NSTextView else { return }
        if tv === dnsFakeIPExcludesTextView {
            let lines = tv.string.components(separatedBy: CharacterSet.newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard lines != DNSConfig.fakeIPExcludes else { return }
            DNSConfig.fakeIPExcludes = lines
            scheduleDNSApply()
        } else if tv === dnsCustomHostsTextView {
            let v = tv.string
            guard v != DNSConfig.customHosts else { return }
            DNSConfig.customHosts = v
            scheduleDNSApply()
        } else if tv === tunRouteExcludeTextView {
            let lines = tv.string.components(separatedBy: CharacterSet.newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard lines != TUNConfig.routeExclude else { return }
            TUNConfig.routeExclude = lines
            // 触发 TUN 应用——直接调用 TUN 那边的 schedule 通过 selector 化的中介，避免
            // 跨文件 private 函数访问问题。这里直接重新启动 reconcile（与 schedule 等价）。
            tunRouteExcludeChanged()
        }
    }

    // MARK: - 应用变更（debounced + 视情况重启代理）

    /// 防抖：连续修改多个控件时只在最后一次 500ms 后真正写盘 + 重启代理一次。
    /// 每个 handler 自己已经做了"值没变就 return"的判断，所以进到这里的都是真改动。
    private func scheduleDNSApply() {
        dnsApplyWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.applyDNSConfigToActiveProfile()
        }
        dnsApplyWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func applyDNSConfigToActiveProfile() {
        syncHostsToRunningConfig(reason: "DNS 设置变更")
    }

    func canonicalJSON(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return "" }
        return s
    }

    // MARK: - 校验

    private func isPlausibleDNSURL(_ s: String) -> Bool {
        if let schemeEnd = s.range(of: "://") {
            let scheme = s[s.startIndex..<schemeEnd.lowerBound].lowercased()
            let known: Set<String> = ["udp", "tcp", "tls", "https", "quic", "h3"]
            guard known.contains(String(scheme)) else { return false }
            return schemeEnd.upperBound < s.endIndex
        }
        return !s.contains("://")
    }

    // MARK: - hint

    private func dnsHintLabel(_ text: String) -> NSTextField {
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
