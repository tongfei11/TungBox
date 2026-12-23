import AppKit
import Foundation

extension MainWindowController {
    
    func makeNodesView() -> NSView {
        let title = NSTextField(labelWithString: "节点")
        title.font = .systemFont(ofSize: 26, weight: .bold)
        title.textColor = MD3.onSurface
        title.translatesAutoresizingMaskIntoConstraints = false
        tightenLabelCell(title)
        registerThemeObserver { [weak title] in
            title?.textColor = MD3.onSurface
        }

        let subtitle = NSTextField(labelWithString: "选择节点或让系统自动选择最优节点")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = MD3.onSurfaceVariant
        subtitle.translatesAutoresizingMaskIntoConstraints = false
        tightenLabelCell(subtitle)
        registerThemeObserver { [weak subtitle] in
            subtitle?.textColor = MD3.onSurfaceVariant
        }

        let headerStack = NSStackView(views: [title, subtitle])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 3
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        nodesModeControl.items = ["直连 / 绕过代理", "全局代理", "规则判定"]
        nodesModeControl.selectedSegment = 2
        nodesModeControl.target = self
        nodesModeControl.action = #selector(nodesModeChanged)
        nodesModeControl.translatesAutoresizingMaskIntoConstraints = false
        ConsoleControlLayout.configurePageTabs(nodesModeControl)

        let addGroupButton = MD3Button.makeIconButton(
            symbol: "plus",
            tooltip: "新建节点组",
            style: .icon,
            target: self,
            action: #selector(showAddCustomNodeGroupDialog)
        )

        let testButton = MD3Button.makeIconButton(
            symbol: "bolt.fill",
            tooltip: "全量延迟测试",
            style: .iconPrimary,
            target: self,
            action: #selector(testAllNodesClicked)
        )

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topBar = NSStackView(views: [nodesModeControl, spacer, addGroupButton, testButton])
        topBar.orientation = .horizontal
        topBar.spacing = 10
        topBar.alignment = .centerY
        topBar.distribution = .fill
        topBar.translatesAutoresizingMaskIntoConstraints = false

        let scroll = MD3ScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.applyThinOverlayScroller()

        nodeGroupsStack.orientation = .vertical
        nodeGroupsStack.spacing = 16
        nodeGroupsStack.alignment = .leading
        nodeGroupsStack.translatesAutoresizingMaskIntoConstraints = false

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(nodeGroupsStack)
        // 节点分组 stack 直接贴 document（不再内缩 8pt），卡片左右缘和上方按钮齐
        NSLayoutConstraint.activate([
            nodeGroupsStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            nodeGroupsStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            nodeGroupsStack.topAnchor.constraint(equalTo: document.topAnchor),
            nodeGroupsStack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -8)
        ])
        scroll.documentView = document
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        let view = NSView()
        view.addSubview(headerStack)
        view.addSubview(topBar)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            headerStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),

            topBar.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            topBar.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 18),
            topBar.heightAnchor.constraint(equalToConstant: 38),
            nodesModeControl.widthAnchor.constraint(equalToConstant: 420),

            scroll.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            scroll.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24)
        ])

        refreshNodeGroupsView()
        refreshModeFromEditor()
        return view
    }

    func refreshNodeGroupsView() {
        refreshTrayMenuContents()
        guard loadedTabIndices.contains(ConsolePage.nodes.rawValue) else {
            nodeGroupsViewNeedsRefresh = true
            return
        }
        nodeGroupsViewNeedsRefresh = false
        nodeTileActions.removeAll()
        customGroupButtonActions.removeAll()
        nextNodeTileTag = 1
        nodeGroupsStack.arrangedSubviews.forEach { view in
            nodeGroupsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        func showGroupsHint(_ text: String) {
            let hint = NSTextField(labelWithString: text)
            hint.textColor = MD3.onSurfaceVariant
            hint.font = .systemFont(ofSize: 13)
            hint.translatesAutoresizingMaskIntoConstraints = false
            nodeGroupsStack.addArrangedSubview(hint)
            hint.leadingAnchor.constraint(equalTo: nodeGroupsStack.leadingAnchor).isActive = true
            hint.trailingAnchor.constraint(equalTo: nodeGroupsStack.trailingAnchor).isActive = true
        }

        guard !nodeGroups.isEmpty else {
            showGroupsHint("当前配置没有代理分组。刷新订阅后会显示 selector / urltest 分组。")
            return
        }

        // Show only the groups relevant to the current outbound mode:
        //   Rule   → 节点选择 + 自动选择   Global → 全局 + 自动选择   Direct → none.
        let modeValue = selectedMode().value.lowercased()
        if modeValue == "direct" {
            showGroupsHint("当前模式不使用代理节点（直连 / 绕过代理）。")
            return
        }
        let visibleGroups = nodeGroups.filter { group in
            if NodeGroupProjector.isCompanionAutoTag(group.tag) { return false }
            if modeValue == "global" { return group.tag != TungBoxConfig.tagManual }
            return group.tag != TungBoxConfig.tagGlobal
        }
        let activeGroupTags = Set(visibleGroups.map(\.tag))
        let inactiveCustomGroups = customNodeGroups.filter { !activeGroupTags.contains($0.name) }

        guard !visibleGroups.isEmpty || !inactiveCustomGroups.isEmpty else {
            showGroupsHint(modeValue == "global"
                ? "全局分组将在启动服务后生成。"
                : "当前模式暂无可显示的分组。")
            return
        }

        let autoGroup = visibleGroups.first { $0.tag == TungBoxConfig.tagAuto }
        let fallbackGroup = visibleGroups.first { $0.tag == TungBoxConfig.tagFallback }
        let mainGroups = visibleGroups.filter {
            $0.tag != TungBoxConfig.tagAuto && $0.tag != TungBoxConfig.tagFallback
        }

        let nodeByTag = Dictionary(uniqueKeysWithValues: nodes.map { ($0.tag, $0) })
        let customOrder = Dictionary(uniqueKeysWithValues: customNodeGroups.enumerated().map { ($0.element.name, $0.offset) })
        func groupSortRank(_ group: NodeGroupInfo) -> (Int, Int, String) {
            if group.tag == TungBoxConfig.tagManual || group.tag == TungBoxConfig.tagGlobal { return (0, 0, group.tag) }
            if let order = customOrder[group.tag] { return (1, order, group.tag) }
            return (2, 0, group.tag)
        }
        let sortedGroups = mainGroups.sorted { groupSortRank($0) < groupSortRank($1) }

        let customTagSet = Set(customNodeGroups.map(\.name))
        let primaryGroupTag = activePrimaryProxyGroupTag()
        let totalMainCardCount = sortedGroups.count + inactiveCustomGroups.count

        if totalMainCardCount == 1 {
            let singleCard: NSView
            if let onlyGroup = sortedGroups.first {
                singleCard = nodeGroupCard(group: onlyGroup, nodeByTag: nodeByTag, tileColumns: 4)
            } else {
                singleCard = inactiveCustomGroupCard(group: inactiveCustomGroups[0])
            }
            nodeGroupsStack.addArrangedSubview(singleCard)
            NSLayoutConstraint.activate([
                singleCard.leadingAnchor.constraint(equalTo: nodeGroupsStack.leadingAnchor),
                singleCard.trailingAnchor.constraint(equalTo: nodeGroupsStack.trailingAnchor)
            ])
        } else if totalMainCardCount >= 2 {
            var cardEntries: [(view: NSView, weight: Int)] = sortedGroups.map { group in
                let rawMembers = group.members.isEmpty ? nodes.map(\.tag) : group.members
                let visibleCount = (group.tag == primaryGroupTag)
                    ? rawMembers.filter { !customTagSet.contains($0) }.count
                    : rawMembers.count
                let rows = max(1, (visibleCount + 1) / 2)
                return (nodeGroupCard(group: group, nodeByTag: nodeByTag, tileColumns: 2), rows + 2)
            }
            cardEntries.append(contentsOf: inactiveCustomGroups.map { (inactiveCustomGroupCard(group: $0), 3) })

            let leftColumn = NSStackView()
            leftColumn.orientation = .vertical
            leftColumn.spacing = 16
            leftColumn.alignment = .leading
            leftColumn.setContentHuggingPriority(.required, for: .vertical)
            leftColumn.translatesAutoresizingMaskIntoConstraints = false

            let rightColumn = NSStackView()
            rightColumn.orientation = .vertical
            rightColumn.spacing = 16
            rightColumn.alignment = .leading
            rightColumn.setContentHuggingPriority(.required, for: .vertical)
            rightColumn.translatesAutoresizingMaskIntoConstraints = false

            var leftWeight = 0
            var rightWeight = 0
            for entry in cardEntries {
                let targetColumn: NSStackView
                if leftWeight <= rightWeight {
                    targetColumn = leftColumn
                    leftWeight += entry.weight
                } else {
                    targetColumn = rightColumn
                    rightWeight += entry.weight
                }
                targetColumn.addArrangedSubview(entry.view)
                NSLayoutConstraint.activate([
                    entry.view.leadingAnchor.constraint(equalTo: targetColumn.leadingAnchor),
                    entry.view.trailingAnchor.constraint(equalTo: targetColumn.trailingAnchor)
                ])
            }

            let columnsStack = NSStackView(views: [leftColumn, rightColumn])
            columnsStack.orientation = .horizontal
            columnsStack.spacing = 16
            columnsStack.distribution = .fillEqually
            columnsStack.alignment = .top
            columnsStack.translatesAutoresizingMaskIntoConstraints = false

            nodeGroupsStack.addArrangedSubview(columnsStack)
            NSLayoutConstraint.activate([
                columnsStack.leadingAnchor.constraint(equalTo: nodeGroupsStack.leadingAnchor),
                columnsStack.trailingAnchor.constraint(equalTo: nodeGroupsStack.trailingAnchor),
                leftColumn.widthAnchor.constraint(equalTo: rightColumn.widthAnchor)
            ])
        }

        if let autoGroup {
            let autoCard = collapsibleGroupCard(
                group: autoGroup,
                nodeByTag: nodeByTag,
                isExpanded: isAutoGroupExpanded,
                toggleSelector: #selector(toggleAutoGroupExpanded)
            )
            nodeGroupsStack.addArrangedSubview(autoCard)
            NSLayoutConstraint.activate([
                autoCard.leadingAnchor.constraint(equalTo: nodeGroupsStack.leadingAnchor),
                autoCard.trailingAnchor.constraint(equalTo: nodeGroupsStack.trailingAnchor)
            ])
        }

        if let fallbackGroup {
            let fallbackCard = collapsibleGroupCard(
                group: fallbackGroup,
                nodeByTag: nodeByTag,
                isExpanded: isFallbackGroupExpanded,
                toggleSelector: #selector(toggleFallbackGroupExpanded)
            )
            nodeGroupsStack.addArrangedSubview(fallbackCard)
            NSLayoutConstraint.activate([
                fallbackCard.leadingAnchor.constraint(equalTo: nodeGroupsStack.leadingAnchor),
                fallbackCard.trailingAnchor.constraint(equalTo: nodeGroupsStack.trailingAnchor)
            ])
        }
    }

    @objc func toggleAutoGroupExpanded() {
        isAutoGroupExpanded.toggle()
        refreshNodeGroupsView()
    }

    @objc func toggleFallbackGroupExpanded() {
        isFallbackGroupExpanded.toggle()
        refreshNodeGroupsView()
    }

    private func collapsibleGroupCard(
        group: NodeGroupInfo,
        nodeByTag: [String: NodeInfo],
        isExpanded: Bool,
        toggleSelector: Selector
    ) -> NSView {
        let card = MD3Panel()
        card.type = .elevated
        card.translatesAutoresizingMaskIntoConstraints = false

        let chevron = NSImageView()
        let symbolName = isExpanded ? "chevron.down" : "chevron.right"
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            img.isTemplate = true
            chevron.image = img
        }
        chevron.contentTintColor = MD3.onSurfaceVariant
        chevron.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: group.tag)
        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = MD3.onSurface
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let members = group.members.isEmpty ? nodes.map(\.tag) : group.members
        let metaLabel = NSTextField(labelWithString: "· \(groupDisplayType(for: group)) · \(members.count)/\(members.count)")
        metaLabel.font = .systemFont(ofSize: 10, weight: .medium)
        metaLabel.textColor = MD3.onSurfaceVariant
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        let resolved = resolveActiveOutboundForGroup(groupTag: group.tag, proxiesObj: isProxyRuntimeRunning() ? lastProxiesObj : nil)
        let currentLabel = NSTextField(labelWithString: "➜ \(resolved.name)")
        currentLabel.font = .systemFont(ofSize: 12, weight: .medium)
        currentLabel.textColor = MD3.onSurfaceVariant
        currentLabel.lineBreakMode = .byTruncatingTail
        currentLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        currentLabel.translatesAutoresizingMaskIntoConstraints = false

        let headerTapArea = NSStackView(views: [chevron, titleLabel, metaLabel, currentLabel])
        headerTapArea.orientation = .horizontal
        headerTapArea.spacing = 6
        headerTapArea.alignment = .centerY
        headerTapArea.translatesAutoresizingMaskIntoConstraints = false
        let click = NSClickGestureRecognizer(target: self, action: toggleSelector)
        headerTapArea.addGestureRecognizer(click)

        let toggleButton = makeCustomGroupCardButton(title: isExpanded ? "收起" : "展开", style: .text) { [weak self] in
            guard let self else { return }
            self.perform(toggleSelector)
        }

        let currentDelay = groupDelay(group: group, nodeByTag: nodeByTag)
        let delayButton = MD3GroupDelayButton()
        delayButton.translatesAutoresizingMaskIntoConstraints = false
        delayButton.delayValue = currentDelay
        delayButton.onClick = { [weak self] in
            guard let self = self,
                  let group = self.nodeGroups.first(where: { $0.tag == group.tag }) else { return }
            self.testGroupNodes(group)
        }

        let headerActions = NSStackView(views: [toggleButton, delayButton])
        headerActions.orientation = .horizontal
        headerActions.spacing = 4
        headerActions.alignment = .centerY
        headerActions.setContentHuggingPriority(.required, for: .horizontal)
        headerActions.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(headerTapArea)
        card.addSubview(headerActions)

        var constraints: [NSLayoutConstraint] = [
            chevron.widthAnchor.constraint(equalToConstant: 12),
            chevron.heightAnchor.constraint(equalToConstant: 12),

            headerTapArea.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            headerTapArea.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            headerTapArea.trailingAnchor.constraint(lessThanOrEqualTo: headerActions.leadingAnchor, constant: -10),

            headerActions.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            headerActions.centerYAnchor.constraint(equalTo: headerTapArea.centerYAnchor)
        ]

        if isExpanded {
            let grid = NSStackView()
            grid.orientation = .vertical
            grid.spacing = 8
            grid.alignment = .leading
            grid.translatesAutoresizingMaskIntoConstraints = false

            let columns = 4
            for rowStart in stride(from: 0, to: members.count, by: columns) {
                var rowViews: [NSView] = []
                for offset in 0..<columns {
                    let idx = rowStart + offset
                    if idx < members.count {
                        let tag = members[idx]
                        rowViews.append(nodeTile(group: group, nodeTag: tag, node: nodeByTag[tag], isGroupActive: true))
                    } else {
                        let spacer = NSView()
                        spacer.translatesAutoresizingMaskIntoConstraints = false
                        spacer.heightAnchor.constraint(equalToConstant: 46).isActive = true
                        rowViews.append(spacer)
                    }
                }
                let rowStack = NSStackView(views: rowViews)
                rowStack.orientation = .horizontal
                rowStack.spacing = 8
                rowStack.distribution = .fillEqually
                rowStack.translatesAutoresizingMaskIntoConstraints = false
                grid.addArrangedSubview(rowStack)
                rowStack.leadingAnchor.constraint(equalTo: grid.leadingAnchor).isActive = true
                rowStack.trailingAnchor.constraint(equalTo: grid.trailingAnchor).isActive = true
                rowStack.heightAnchor.constraint(equalToConstant: 46).isActive = true
                if let first = rowViews.first {
                    for other in rowViews.dropFirst() {
                        other.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
                    }
                }
            }

            card.addSubview(grid)
            constraints.append(contentsOf: [
                grid.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
                grid.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
                grid.topAnchor.constraint(equalTo: headerTapArea.bottomAnchor, constant: 12),
                grid.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
            ])
        } else {
            constraints.append(headerTapArea.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14))
        }

        NSLayoutConstraint.activate(constraints)
        return card
    }

    private func activePrimaryProxyGroupTag() -> String {
        OutboundSelection.group(for: selectedMode().value)
    }

    private func currentSelection(for groupTag: String) -> String {
        if isProxyRuntimeRunning(),
           let proxies = lastProxiesObj?["proxies"] as? [String: Any],
           let runtimeGroup = proxies[groupTag] as? [String: Any],
           let now = runtimeGroup["now"] as? String, !now.isEmpty {
            return now
        }
        return nodeGroups.first(where: { $0.tag == groupTag })?.current ?? ""
    }

    func nodeGroupCard(group: NodeGroupInfo, nodeByTag: [String: NodeInfo], tileColumns: Int = 2) -> NSView {
        let card = MD3Panel()
        card.type = .elevated
        card.setContentHuggingPriority(.required, for: .vertical)
        card.translatesAutoresizingMaskIntoConstraints = false

        let primaryGroupTag = activePrimaryProxyGroupTag()
        let primaryCurrent = currentSelection(for: primaryGroupTag)
        let customTagSet = Set(customNodeGroups.map(\.name))
        let isPrimaryGroup = (group.tag == primaryGroupTag)
        let customMeta = customNodeGroup(named: group.tag)
        let isCustomGroup = (customMeta != nil)
        let isGroupActiveAsPrimary: Bool = {
            if isPrimaryGroup { return !customTagSet.contains(primaryCurrent) }
            if isCustomGroup { return primaryCurrent == group.tag }
            return true
        }()

        let rawMembers = group.members.isEmpty ? nodes.map(\.tag) : group.members
        let displayMembers: [String] = isPrimaryGroup
            ? rawMembers.filter { !customTagSet.contains($0) }
            : rawMembers
        let displayCount = isCustomGroup
            ? displayMembers.filter { !NodeGroupProjector.isCompanionAutoTag($0) }.count
            : displayMembers.count

        let subscriptionName = currentSubscription()?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let manualGroupTitle = subscriptionName.isEmpty ? "代理组" : subscriptionName
        let groupTitle = group.tag == TungBoxConfig.tagGlobal ? "Global"
            : (group.tag == TungBoxConfig.tagManual ? manualGroupTitle : group.tag)
        let titleLabel = NSTextField(labelWithString: groupTitle)
        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = MD3.onSurface
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let matchTag = customMeta.map {
            $0.matchMode == .keyword ? (NodeGroupProjector.usesRegexMatching($0) ? " · 正则" : " · 关键词") : " · 手动"
        } ?? ""
        let metaLabel = NSTextField(labelWithString: "· \(groupDisplayType(group.type))\(matchTag) · \(displayCount)/\(displayCount)")
        metaLabel.font = .systemFont(ofSize: 10, weight: .medium)
        metaLabel.textColor = MD3.onSurfaceVariant
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        let currentDelay = groupDelay(group: group, nodeByTag: nodeByTag)
        let delayButton = MD3GroupDelayButton()
        delayButton.translatesAutoresizingMaskIntoConstraints = false
        delayButton.delayValue = currentDelay
        delayButton.onClick = { [weak self] in
            guard let self = self,
                  let group = self.nodeGroups.first(where: { $0.tag == group.tag }) else { return }
            self.testGroupNodes(group)
        }

        var headerRightViews: [NSView] = []
        if let customMeta {
            headerRightViews.append(makeCustomGroupCardButton(title: "编辑", style: .text) { [weak self] in
                self?.editCustomNodeGroup(customMeta)
            })
            headerRightViews.append(makeCustomGroupCardButton(title: "删除", style: .text) { [weak self] in
                self?.deleteCustomNodeGroup(customMeta)
            })
        }
        headerRightViews.append(delayButton)
        let headerActions = NSStackView(views: headerRightViews)
        headerActions.orientation = .horizontal
        headerActions.spacing = 2
        headerActions.alignment = .centerY
        headerActions.setContentHuggingPriority(.required, for: .horizontal)
        headerActions.translatesAutoresizingMaskIntoConstraints = false

        let resolved = resolveActiveOutboundForGroup(groupTag: group.tag, proxiesObj: isProxyRuntimeRunning() ? lastProxiesObj : nil)
        let isAutoGroup = ["urltest", "url-test", "fallback"].contains(group.type.lowercased())
        let groupCurrent = currentSelection(for: group.tag)
        let isSelectedAuto = groupCurrent == TungBoxConfig.tagAuto || NodeGroupProjector.isCompanionAutoTag(groupCurrent)
        let isSelectedFallback = groupCurrent == TungBoxConfig.tagFallback
        let headerStatusText: String
        let headerStatusColor: NSColor
        if !isAutoGroup && (isPrimaryGroup || isCustomGroup) {
            if isGroupActiveAsPrimary {
                if isSelectedAuto {
                    headerStatusText = "已生效 · 自动选择"
                } else if isSelectedFallback {
                    headerStatusText = "已生效 · 故障转移"
                } else {
                    headerStatusText = "已生效 · \(resolved.name)"
                }
                headerStatusColor = MD3.primary
            } else {
                headerStatusText = "未生效"
                headerStatusColor = MD3.onSurfaceVariant
            }
        } else {
            headerStatusText = "➜ \(resolved.name)"
            headerStatusColor = MD3.onSurfaceVariant
        }
        let currentLabel = NSTextField(labelWithString: headerStatusText)
        currentLabel.font = .systemFont(ofSize: 12, weight: .medium)
        currentLabel.textColor = headerStatusColor
        currentLabel.lineBreakMode = .byTruncatingTail
        currentLabel.translatesAutoresizingMaskIntoConstraints = false

        let grid = NSStackView()
        grid.orientation = .vertical
        grid.spacing = 8
        grid.alignment = .leading
        grid.setContentHuggingPriority(.required, for: .vertical)
        grid.translatesAutoresizingMaskIntoConstraints = false

        let columns = max(1, tileColumns)
        var rowViews: [[NSView]] = []
        let members = displayMembers
        for rowStart in stride(from: 0, to: members.count, by: columns) {
            var row: [NSView] = []
            for offset in 0..<columns {
                let idx = rowStart + offset
                if idx < members.count {
                    let tag = members[idx]
                    row.append(nodeTile(group: group, nodeTag: tag, node: nodeByTag[tag], isGroupActive: isGroupActiveAsPrimary))
                } else {
                    let spacer = NSView()
                    spacer.translatesAutoresizingMaskIntoConstraints = false
                    spacer.heightAnchor.constraint(equalToConstant: 46).isActive = true
                    row.append(spacer)
                }
            }
            rowViews.append(row)
        }
        if rowViews.isEmpty {
            var fallbackRow: [NSView] = [nodeTile(group: group, nodeTag: group.current, node: nodeByTag[group.current], isGroupActive: isGroupActiveAsPrimary)]
            for _ in 1..<columns {
                let spacer = NSView()
                spacer.translatesAutoresizingMaskIntoConstraints = false
                spacer.heightAnchor.constraint(equalToConstant: 46).isActive = true
                fallbackRow.append(spacer)
            }
            rowViews = [fallbackRow]
        }
        for row in rowViews {
            let rowStack = NSStackView(views: row)
            rowStack.orientation = .horizontal
            rowStack.spacing = 8
            rowStack.distribution = .fillEqually
            rowStack.translatesAutoresizingMaskIntoConstraints = false

            grid.addArrangedSubview(rowStack)
            rowStack.leadingAnchor.constraint(equalTo: grid.leadingAnchor).isActive = true
            rowStack.trailingAnchor.constraint(equalTo: grid.trailingAnchor).isActive = true
            rowStack.heightAnchor.constraint(equalToConstant: 46).isActive = true
            // 硬约束等宽：fillEqually 在 cell 有 intrinsicContentSize 差时会被
            // 内容强度推到不等宽。显式同宽约束确保各列宽度永远一致。
            if let first = row.first {
                for other in row.dropFirst() {
                    other.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
                }
            }
        }

        card.addSubview(titleLabel)
        card.addSubview(metaLabel)
        card.addSubview(headerActions)
        card.addSubview(currentLabel)
        card.addSubview(grid)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),

            metaLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            metaLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerActions.leadingAnchor, constant: -6),

            headerActions.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            headerActions.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            currentLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            currentLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            currentLabel.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -16),

            grid.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: currentLabel.bottomAnchor, constant: 14),
            grid.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
        ])

        return card
    }

    private func makeCustomGroupCardButton(title: String, style: MD3Button.ButtonStyle, action: @escaping () -> Void) -> MD3Button {
        let button = MD3Button()
        button.title = title
        button.style = style
        button.customFontSize = 11
        button.tag = nextNodeTileTag
        nextNodeTileTag += 1
        customGroupButtonActions[button.tag] = action
        button.target = self
        button.action = #selector(customGroupCardActionClicked(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        button.widthAnchor.constraint(equalToConstant: 46).isActive = true
        return button
    }

    @objc func customGroupCardActionClicked(_ sender: NSButton) {
        customGroupButtonActions[sender.tag]?()
    }

    private func inactiveCustomGroupCard(group: CustomNodeGroup) -> NSView {
        let card = MD3Panel()
        card.type = .elevated
        card.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: group.name)
        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = MD3.onSurfaceVariant
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let typeText = "Selector"
        let matchText = group.matchMode == .keyword ? (NodeGroupProjector.usesRegexMatching(group) ? "正则" : "关键词") : "手动"
        let statusText = group.enabled ? "0 个匹配节点" : "已停用"
        let metaLabel = NSTextField(labelWithString: "· \(typeText) · \(matchText) · \(statusText)")
        metaLabel.font = .systemFont(ofSize: 10, weight: .medium)
        metaLabel.textColor = MD3.onSurfaceVariant
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        let toggleBtn = makeCustomGroupCardButton(title: group.enabled ? "停用" : "启用", style: .text) { [weak self] in
            self?.toggleCustomNodeGroup(group)
        }
        let editBtn = makeCustomGroupCardButton(title: "编辑", style: .text) { [weak self] in
            self?.editCustomNodeGroup(group)
        }
        let deleteBtn = makeCustomGroupCardButton(title: "删除", style: .text) { [weak self] in
            self?.deleteCustomNodeGroup(group)
        }
        let actions = NSStackView(views: [toggleBtn, editBtn, deleteBtn])
        actions.orientation = .horizontal
        actions.spacing = 2
        actions.alignment = .centerY
        actions.setContentHuggingPriority(.required, for: .horizontal)
        actions.translatesAutoresizingMaskIntoConstraints = false

        let detailText: String
        if !group.enabled {
            detailText = "该自定义节点组已停用，点击「启用」即可恢复。"
        } else if group.matchMode == .keyword {
            let kws = group.keywords.joined(separator: "、")
            detailText = "当前订阅没有匹配「\(kws)」的节点，暂未写入出站。订阅刷新匹配到节点后会自动生效。"
        } else {
            detailText = "当前订阅中没有已勾选的节点，请点击「编辑」重新选择。"
        }
        let detailLabel = NSTextField(labelWithString: detailText)
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = MD3.onSurfaceVariant
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 0
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(titleLabel)
        card.addSubview(metaLabel)
        card.addSubview(actions)
        card.addSubview(detailLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),

            metaLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            metaLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -6),

            actions.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            actions.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            detailLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
        ])

        return card
    }

    func nodeTile(group: NodeGroupInfo, nodeTag: String, node: NodeInfo?, isGroupActive: Bool = true) -> NSView {
        let proxies = lastProxiesObj?["proxies"] as? [String: Any]
        let runtimeGroup = proxies?[group.tag] as? [String: Any]
        let current = isProxyRuntimeRunning() ? (runtimeGroup?["now"] as? String ?? group.current) : group.current
        let isSelected = isGroupActive && (nodeTag == current)
        let tile = MD3NodeTileView()
        tile.groupTag = group.tag
        tile.nodeTag = nodeTag
        tile.isSelected = isSelected
        let nestedGroup = nodeGroups.first { $0.tag == nodeTag }
        let isNestedGroupMember = nestedGroup != nil
        tile.isActionEnabled = !isNestedGroupMember
        let isSelector = group.type.lowercased() == "selector"
        // Nested groups (auto or custom selector) are selectable in a parent Selector,
        // but their delay affordance remains display-only. Selecting the group must not start a test.
        tile.isInteractive = isSelector
        
        var displayName = NodeGroupProjector.isCompanionAutoTag(nodeTag) ? TungBoxConfig.tagAuto : nodeTag
        var displayDelay = node?.delay ?? ""
        let displayType = node?.type.lowercased() ?? specialNodeType(nodeTag)
        
        if let nestedGroup {
            displayName = NodeGroupProjector.isCompanionAutoTag(nodeTag) ? TungBoxConfig.tagAuto : nodeTag
            let resolvedTag = resolveActiveOutboundForGroup(groupTag: nestedGroup.tag, proxiesObj: isProxyRuntimeRunning() ? lastProxiesObj : nil).name
            if let resolvedNodeInfo = nodes.first(where: { $0.tag == (resolvedTag.isEmpty ? nestedGroup.current : resolvedTag) }) {
                displayDelay = resolvedNodeInfo.delay
            }
        }
        
        tile.nameLabel.stringValue = displayName
        tile.subLabel.stringValue = nodeSubLabel(displayType: displayType, node: node)
        tile.delayValue = displayDelay
        
        tile.onClick = { [weak self] in
            guard let self = self else { return }
            if group.type.lowercased() == "selector" {
                self.selectNode(nodeTag, inGroup: group.tag)
            }
        }

        // Individual leaf nodes remain manually testable. Nested group tiles are
        // display-only; their result is refreshed when any of their members is tested
        // or when the group header/page test is used.
        if !isNestedGroupMember {
            tile.onTestClick = { [weak self] in
                self?.testSingleNode(tag: nodeTag)
            }
        }

        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.heightAnchor.constraint(equalToConstant: 46).isActive = true
        
        return tile
    }

    /// Build an accurate node sub-label: protocol · transport/security · UDP|TCP.
    /// Replaces the old hardcoded "type / udp" that mislabeled every node as udp.
    func nodeSubLabel(displayType: String, node: NodeInfo?) -> String {
        guard let node else { return displayType }
        var parts = [displayType]
        if !node.transport.isEmpty {
            parts.append(node.transport)
        } else if node.tls {
            parts.append("tls")
        }
        parts.append(node.supportsUDP ? "TCP+UDP" : "仅TCP")
        return parts.joined(separator: " · ")
    }

    func specialNodeType(_ tag: String) -> String {
        if tag == TungBoxConfig.tagFallback {
            return "fallback"
        }
        if let group = nodeGroups.first(where: { $0.tag == tag }) {
            return group.type.lowercased()
        }
        switch tag {
        case TungBoxConfig.tagAuto: return "urltest"
        case TungBoxConfig.tagDirect: return "direct"
        case TungBoxConfig.tagBlock: return "reject"
        default: return "outbound"
        }
    }

    func groupDisplayType(for group: NodeGroupInfo) -> String {
        if group.tag == TungBoxConfig.tagFallback {
            return "Fallback"
        }
        return groupDisplayType(group.type)
    }

    func groupDisplayType(_ type: String) -> String {
        switch type.lowercased() {
        case "urltest", "url-test": return "URLTest"
        case "selector": return "Selector"
        case "fallback": return "Fallback"
        default: return type
        }
    }

    func groupDelay(group: NodeGroupInfo, nodeByTag: [String: NodeInfo]) -> String {
        let current = resolveActiveOutboundForGroup(groupTag: group.tag, proxiesObj: isProxyRuntimeRunning() ? lastProxiesObj : nil).name
        let delay = nodeByTag[current]?.delay ?? "—"
        return delay == "未测试" || delay.isEmpty ? "—" : delay
    }

    func parsedDelay(_ value: String) -> Int? {
        let digits = value.filter { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }

    func testGroupNodes(_ group: NodeGroupInfo) {
        let leafSet = Set(nodes.map(\.tag))
        var resolved: [String] = []
        var visited = Set<String>()
        func collectLeaves(of members: [String]) {
            for member in members {
                if leafSet.contains(member) {
                    resolved.append(member)
                } else if visited.insert(member).inserted,
                          let nested = nodeGroups.first(where: { $0.tag == member }) {
                    collectLeaves(of: nested.members)
                }
            }
        }
        collectLeaves(of: group.members.isEmpty ? nodes.map(\.tag) : group.members)
        runNodeDelayTest(tags: resolved.isEmpty ? nodes.map(\.tag) : resolved, title: group.tag)
    }

    /// Every entry point shares runtime reselection and freshness checks.
    func runNodeDelayTest(tags requestedTags: [String], title: String) {
        guard !nodeDelayTestState.isActive else {
            showToast("测速正在进行，请等待完成", style: .warning)
            return
        }
        guard !isProxyServiceTransitioning else {
            showToast("正在切换运行状态，请稍后再测")
            return
        }
        do {
            let config = try saveCurrent()
            let tags = Array(Set(requestedTags)).sorted()
            guard !tags.isEmpty else { return }
            let enteredURL = nodeTestURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let testURL = enteredURL.isEmpty ? TungBoxConfig.urlTestURL : enteredURL
            let requestID = UUID()
            nodeDelayTestID = requestID
            guard nodeDelayTestState.begin(id: requestID, tags: tags) else { return }
            let transitionID = runtimeTransitionID
            let configText = editor.string
            let configIdentity = NodeDelayTestPolicy.configurationIdentity(configText)
            let selectionID = selectorSelectionID
            let profileID = selectedIndex.map { profiles[$0].id }
            let runtimeRunning = isProxyRuntimeRunning()
            let apiPort = delayAPIPort()
            let tunRunning = isTunRuntimeRunning()
            let userRunning = runner.isRunning
            let runner = runner
            let serverByTag = Dictionary(uniqueKeysWithValues: nodes.map { ($0.tag, $0.server) })
            // Resolve nested membership, including a test of an auto-group tile itself.
            let groups = nodeGroups
            func containsTested(_ tag: String, visited: Set<String> = []) -> Bool {
                if tags.contains(tag) { return true }
                guard !visited.contains(tag), let group = groups.first(where: { $0.tag == tag }) else { return false }
                return group.members.contains { containsTested($0, visited: visited.union([tag])) }
            }
            let autoGroups = groups.filter {
                ["urltest", "url-test", "fallback"].contains($0.type.lowercased()) && containsTested($0.tag)
            }.map(\.tag)
            for index in nodes.indices {
                if nodes[index].delay == "测试中" { nodes[index].delay = "未测试" }
                if tags.contains(nodes[index].tag) { nodes[index].delay = "测试中" }
            }
            nodeTestStatusLabel.stringValue = nodeDelayTestState.statusText
            refreshNodeGroupsView()
            appendLog("[节点] 开始测速：\(tags.count) 个节点\n")
            nodeDelayTestTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.finishNodeDelayTest(id: requestID, succeeded: false) }
                @MainActor func isCurrent() -> Bool {
                    !Task.isCancelled && self.nodeDelayTestID == requestID && self.runtimeTransitionID == transitionID
                        && self.selectorSelectionID == selectionID
                        && (self.editor.string == configText || (configIdentity != nil && NodeDelayTestPolicy.configurationIdentity(self.editor.string) == configIdentity))
                        && self.selectedIndex.map { self.profiles[$0].id } == profileID
                        && !self.isProxyServiceTransitioning
                        && self.runner.isRunning == userRunning && self.isTunRuntimeRunning() == tunRunning
                        && self.delayAPIPort() == apiPort
                }
                await withTaskGroup(of: (String, String).self) { tasks in
                    for tag in tags {
                        let server = serverByTag[tag]
                        tasks.addTask {
                            if runtimeRunning {
                                do { return (tag, "\(try await ClashAPI.delay(node: tag, url: testURL, port: apiPort)) ms") }
                                catch { return (tag, "失败") }
                            }
                            return (tag, await MainWindowController.fastDelayProbe(serverHostPort: server, runner: runner, config: config, outbound: tag, testURL: testURL))
                        }
                    }
                    for await (tag, result) in tasks {
                        guard isCurrent() else { tasks.cancelAll(); continue }
                        if let index = self.nodes.firstIndex(where: { $0.tag == tag }) { self.nodes[index].delay = result }
                        self.nodeDelayTestState.receivedResult(id: requestID, tag: tag)
                        self.nodeTestStatusLabel.stringValue = self.nodeDelayTestState.statusText
                        self.refreshNodeDelayTiles()
                    }
                }
                guard isCurrent() else { return }
                var selectionRefreshFailed = false
                if runtimeRunning {
                    self.nodeDelayTestState.refreshSelection(id: requestID)
                    self.nodeTestStatusLabel.stringValue = self.nodeDelayTestState.statusText
                    self.appendLog("[节点] 节点结果已返回，开始刷新自动选择\n")
                    // Both independent cores must retest; no selector PUT or invented minimum selection.
                    let ports: [Int?] = userRunning && tunRunning ? [nil, TungBoxConfig.tunDaemonClashPort] : [apiPort]
                    for port in ports {
                        for group in autoGroups {
                            guard isCurrent() else { return }
                            do {
                                try await ClashAPI.testGroup(group, url: testURL, port: port)
                                guard isCurrent() else { return }
                            } catch {
                                guard isCurrent() else { return }
                                selectionRefreshFailed = true
                                self.appendLog("[节点] 自动分组 \(group) 测速失败：\(error.localizedDescription)\n")
                            }
                        }
                    }
                    do {
                        let observation = self.selectorCoordinator.observationToken
                        let proxies = try await ClashAPI.proxies(port: apiPort)
                        guard isCurrent(), self.selectorCoordinator.acceptsObservation(observation) else { return }
                        self.recordSelectorObservation(proxies, port: apiPort ?? TungBoxConfig.userClashAPIPort, source: "测速读回")
                        self.lastProxiesObj = proxies
                        self.syncNodeDelaysFromClashAPI(proxiesObj: proxies)
                        let active = self.resolveActiveOutbound(proxiesObj: proxies)
                        self.currentNodeNameLabel.stringValue = active.name
                        self.currentNodeAutoBadge.isHidden = !active.isAuto
                        self.currentNodeDelayLabel.stringValue = self.nodes.first(where: { $0.tag == active.name })?.delay ?? "—"
                        self.currentNodeDelayLabel.textColor = MD3.latencyTextColor(self.currentNodeDelayLabel.stringValue)
                        self.refreshTrayIcon()
                    } catch {
                        guard isCurrent() else { return }
                        selectionRefreshFailed = true
                        self.appendLog("[节点] 读取实际选中节点失败：\(error.localizedDescription)\n")
                    }
                }
                guard isCurrent() else { return }
                self.finishNodeDelayTest(id: requestID, succeeded: true)
                let summary = self.delayTestSummary(memberTags: tags)
                self.showToast(selectionRefreshFailed ? "测速完成，但自动选择状态刷新失败" : "\(title) 测速完成（\(summary)）", style: selectionRefreshFailed || summary.contains("可用 0") ? .warning : .success)
            }
        } catch { showError(error) }
    }

    func finishNodeDelayTest(id: UUID, succeeded: Bool) {
        guard nodeDelayTestState.finish(id: id, succeeded: succeeded) else { return }
        nodeDelayTestTask = nil
        NodeDelayTestState.clearPendingDelays(in: &nodes)
        nodeTestStatusLabel.stringValue = nodeDelayTestState.statusText
        refreshNodeGroupsView()
        appendLog(succeeded ? "[节点] 测速已完成\n" : "[节点] 测速已取消，运行状态或配置已变化\n")
    }

    func refreshNodeDelayTiles() {
        refreshTrayMenuContents()
        guard loadedTabIndices.contains(ConsolePage.nodes.rawValue) else {
            nodeGroupsViewNeedsRefresh = true
            return
        }
        var delays = Dictionary(nodes.map { ($0.tag, $0.delay) }, uniquingKeysWith: { first, _ in first })
        for group in nodeGroups {
            let resolved = resolveActiveOutboundForGroup(groupTag: group.tag, proxiesObj: isProxyRuntimeRunning() ? lastProxiesObj : nil).name
            delays[group.tag] = delays[resolved.isEmpty ? group.current : resolved]
        }
        MD3NodeTileView.refreshDelays(in: nodeGroupsStack, delays: delays)
    }

    /// 以节点服务器 TCP 连接作为稳定的可用性与延迟基准；UDP-only 节点
    /// 或 TCP 失败时再回退到 sing-box URLTest。
    nonisolated static func fastDelayProbe(serverHostPort: String?, runner: Runner, config: URL, outbound: String, testURL: String) async -> String {
        if let hp = serverHostPort, !hp.isEmpty, !hp.hasSuffix(":") {
            if let ms = await Runner.tcpDialDelayMs(serverHostPort: hp, timeout: 3.0) {
                return "\(ms) ms"
            }
        }
        do {
            return try await runner.urlTest(config: config, outbound: outbound, testURL: testURL)
        } catch {
            return error.localizedDescription.contains("超时") ? "超时" : "失败"
        }
    }

    /// 统计指定节点们的"可用 X / 共 N · 最快 Yms"概要。
    func delayTestSummary(memberTags: [String]) -> String {
        let total = memberTags.count
        var ok = 0
        var fastest = Int.max
        for t in memberTags {
            guard let n = nodes.first(where: { $0.tag == t }) else { continue }
            let v = n.delay.replacingOccurrences(of: " ms", with: "")
            if let ms = Int(v) {
                ok += 1
                fastest = min(fastest, ms)
            }
        }
        if ok == 0 { return "可用 0 / 共 \(total)" }
        return "可用 \(ok) / 共 \(total) · 最快 \(fastest)ms"
    }

    @objc func groupTestClicked(_ sender: NSButton) {
        guard let groupTag = groupTestActions[sender.tag],
              let group = nodeGroups.first(where: { $0.tag == groupTag }) else { return }
        testGroupNodes(group)
    }

    func testSingleNode(tag: String) {
        runNodeDelayTest(tags: [tag], title: tag)
    }

    @objc func testAllNodesClicked() {
        runNodeDelayTest(tags: nodes.map(\.tag), title: "全部节点")
    }


    @objc func modeChanged() {
        nodesModeControl.selectedSegment = modeControl.selectedSegment
        do {
            try applySelectedMode()
            RecentStatusTracker.shared.record("出站模式切换为\(selectedMode().displayName)", level: .info)
            showToast("出站模式：\(selectedMode().displayName)", style: .info)
        } catch {
            refreshModeFromEditor()
            showError(error)
        }
    }

    @objc func nodesModeChanged() {
        modeControl.selectedSegment = nodesModeControl.selectedSegment
        do {
            try applySelectedMode()
            RecentStatusTracker.shared.record("出站模式切换为\(selectedMode().displayName)", level: .info)
            showToast("出站模式：\(selectedMode().displayName)", style: .info)
        } catch {
            refreshModeFromEditor()
            showError(error)
        }
    }

    @objc func nodeTileClicked(_ sender: NSButton) {
        guard let action = nodeTileActions[sender.tag] else { return }
        selectNode(action.node, inGroup: action.group)
    }

    @objc func refreshNodesClicked() {
        refreshNodesFromEditor()
        showToast("节点列表已刷新（\(nodes.count) 个）", style: .info)
    }

    func refreshNodesFromEditor() {
        // Re-parsing the editor rebuilds NodeInfo with delay "未测试", which would
        // wipe latencies already measured this session (e.g. when switching the
        // selected node from auto to a manual one). Carry the measured delay over
        // for nodes that are still the same (matched by tag + server).
        let previousDelays = Dictionary(
            nodes.map { ("\($0.tag)\u{1}\($0.server)", $0.delay) },
            uniquingKeysWith: { first, _ in first }
        )
        var parsed = parseNodes(from: editor.string)
        for index in parsed.indices {
            let key = "\(parsed[index].tag)\u{1}\(parsed[index].server)"
            if let previous = previousDelays[key], previous != "未测试", previous != "测试中" {
                parsed[index].delay = previous
            }
        }
        nodes = parsed
        nodeGroups = parseNodeGroups(from: editor.string)
        populateRuleStrategyPopup()
        refreshNodeGroupsView()
    }

    func activeSelectorAPIPorts() -> [Int] {
        var ports: [Int] = []
        if runner.isRunning { ports.append(TungBoxConfig.userClashAPIPort) }
        if isTunRuntimeRunning() { ports.append(TungBoxConfig.tunDaemonClashPort) }
        return ports
    }

    func selectNode(at index: Int) {
        guard nodes.indices.contains(index) else { return }
        selectNode(nodes[index].tag, inGroup: TungBoxConfig.tagManual)
    }

    static func optimisticSelectionState(
        nodeGroups: [NodeGroupInfo],
        proxiesObj: [String: Any]?,
        updates: [(group: String, node: String)]
    ) -> (nodeGroups: [NodeGroupInfo], proxiesObj: [String: Any]?) {
        var updatedGroups = nodeGroups
        var updatedProxiesObj = proxiesObj
        for update in updates {
            if let index = updatedGroups.firstIndex(where: { $0.tag == update.group }) {
                updatedGroups[index].current = update.node
            }
            if var root = updatedProxiesObj,
               var proxies = root["proxies"] as? [String: Any] {
                var runtimeGroup = proxies[update.group] as? [String: Any] ?? [:]
                runtimeGroup["now"] = update.node
                proxies[update.group] = runtimeGroup
                root["proxies"] = proxies
                updatedProxiesObj = root
            }
        }
        return (updatedGroups, updatedProxiesObj)
    }

    static func optimisticSelectionState(
        nodeGroups: [NodeGroupInfo],
        proxiesObj: [String: Any]?,
        nodeTag: String,
        groupTag: String
    ) -> (nodeGroups: [NodeGroupInfo], proxiesObj: [String: Any]?) {
        optimisticSelectionState(
            nodeGroups: nodeGroups,
            proxiesObj: proxiesObj,
            updates: [(group: groupTag, node: nodeTag)]
        )
    }

    func applyOptimisticNodeSelection(updates: [(group: String, node: String)], fallbackNodeTag: String) {
        let state = Self.optimisticSelectionState(
            nodeGroups: nodeGroups,
            proxiesObj: lastProxiesObj,
            updates: updates
        )
        nodeGroups = state.nodeGroups
        lastProxiesObj = state.proxiesObj
        refreshNodeGroupsView()

        if isProxyServiceActiveOrRequested() {
            let active = resolveActiveOutbound(proxiesObj: lastProxiesObj)
            currentNodeNameLabel.stringValue = active.name.isEmpty ? fallbackNodeTag : active.name
            currentNodeAutoBadge.isHidden = !active.isAuto
            let delay = nodes.first(where: { $0.tag == active.name })?.delay ?? "—"
            currentNodeDelayLabel.stringValue = delay == "未测试" ? "—" : delay
            currentNodeDelayLabel.textColor = MD3.latencyTextColor(currentNodeDelayLabel.stringValue)
            refreshTrayIcon()
        }
    }

    func applyOptimisticNodeSelection(nodeTag: String, groupTag: String) {
        applyOptimisticNodeSelection(updates: [(group: groupTag, node: nodeTag)], fallbackNodeTag: nodeTag)
    }

    func selectNode(_ nodeTag: String, inGroup groupTag: String) {
        guard !runtimeCoordinator.state.isTerminating, let index = selectedIndex,
              profiles.indices.contains(index) else { return }
        let profileID = profiles[index].id
        let previousConfig = editor.string
        let previousNodeGroups = nodeGroups
        let previousProxiesObj = lastProxiesObj
        selectorSelectionID = UUID()
        let selectionID = selectorSelectionID
        let transitionID = runtimeTransitionID

        // Selecting a node inside a custom Selector group also switches the active
        // primary selector (节点选择 / 全局) to that custom group so main traffic follows
        // it and the default proxy group unchecks cleanly.
        let primaryGroupTag = activePrimaryProxyGroupTag()
        var updates: [(group: String, node: String)] = [(group: groupTag, node: nodeTag)]
        if groupTag != primaryGroupTag,
           let primaryGroup = nodeGroups.first(where: { $0.tag == primaryGroupTag }),
           primaryGroup.type.lowercased() == "selector",
           primaryGroup.members.contains(groupTag) {
            updates.append((group: primaryGroupTag, node: groupTag))
        }

        applyOptimisticNodeSelection(updates: updates, fallbackNodeTag: nodeTag)
        do {
            guard var config = parseConfigObject(from: previousConfig),
                  var outbounds = config["outbounds"] as? [[String: Any]] else {
                throw NSError.user("当前配置不是有效 JSON")
            }
            for update in updates {
                guard let group = outbounds.firstIndex(where: {
                    $0["tag"] as? String == update.group && ($0["type"] as? String)?.lowercased() == "selector"
                }),
                (outbounds[group]["outbounds"] as? [String] ?? []).contains(update.node) else {
                    throw NSError.user("当前配置中未找到可用的节点选择：\(update.group) / \(update.node)")
                }
                // Persist intent before yielding to HTTP. A concurrent startup/reload
                // must see this choice rather than restoring the previous auto default.
                outbounds[group]["default"] = update.node
            }
            config["outbounds"] = outbounds
            editor.string = try renderConfig(config)
            _ = try saveCurrent()
            for update in updates {
                selectorCoordinator.remember(profile: profileID, group: update.group, node: update.node)
            }
            applyOptimisticNodeSelection(updates: updates, fallbackNodeTag: nodeTag)
        } catch {
            editor.string = previousConfig
            nodeGroups = previousNodeGroups
            lastProxiesObj = previousProxiesObj
            refreshNodeGroupsView()
            showError(error)
            return
        }

        selectorSelectionTask = Task { @MainActor in
            defer {
                if selectorSelectionID == selectionID {
                    selectorSelectionTask = nil
                    selectorSelectionID = UUID() // invalidate responses captured during the switch
                }
            }
            let current: @MainActor @Sendable () -> Bool = { [self] in
                selectorSelectionID == selectionID && runtimeTransitionID == transitionID
                    && selectedIndex.map { profiles[$0].id } == profileID && !runtimeCoordinator.state.isTerminating
            }
            guard current() else { return }
            do {
                if isProxyRuntimeRunning() {
                    // Replay all saved selectors so rapid choices in two groups
                    // remain independent when an older click is superseded.
                    let selections = selectorCoordinator.selections(in: editor.string, profile: profileID)
                    let applied = try await selectorCoordinator.apply(selections: selections, ports: activeSelectorAPIPorts(),
                        isCurrent: current, write: { [self] selection, port in
                            try await ClashAPI.selectProxy(group: selection.group, node: selection.node, port: port)
                            appendLog("[节点选择 \(Date.now.ISO8601Format())] 来源=手动同步 模式=\(selectedMode().value) 端口=\(port) 分组=\(selection.group) 已确认=\(selection.node)\n")
                        }, finishPort: { port in _ = try? await ClashAPI.closeConnections(port: port) })
                    guard applied, current() else { return }
                }
                appendLog("[节点] \(groupTag) 已选择并保存: \(nodeTag)\n")
                RecentStatusTracker.shared.record("切换节点至 \(nodeTag)", level: .info)
            } catch {
                guard current() else { return }
                appendLog("[节点] 运行时选择未确认，按已保存的手动选择恢复：\(error.localizedDescription)\n")
                if isTunEnabled {
                    _ = await reloadTunConfigInPlace(configText: editor.string)
                    guard current() else { return }
                }
                if isSystemProxyEnabled { reconcileRuntime(reason: "节点切换后恢复", forceRestart: true, refreshNodeDelays: false) }
            }
            refreshStatus()
        }
    }
    func parseNodes(from text: String) -> [NodeInfo] {
        ConfigInspection.parseNodes(from: text)
    }

    func parseNodeGroups(from text: String) -> [NodeGroupInfo] {
        ConfigInspection.parseNodeGroups(from: text)
    }
    func resolveActiveOutbound(proxiesObj: [String: Any]?) -> (name: String, isAuto: Bool) {
        return resolveActiveOutboundForGroup(groupTag: OutboundSelection.group(for: selectedMode().value), proxiesObj: proxiesObj)
    }

    nonisolated static func automaticSelectionTransition(
        previous: String?,
        currentName: String,
        isAutomatic: Bool
    ) -> (next: String?, didChange: Bool) {
        guard isAutomatic, !currentName.isEmpty, currentName != "自动选择" else {
            return (nil, false)
        }
        return (currentName, previous != nil && previous != currentName)
    }

    func resolveActiveOutboundForGroup(groupTag: String, proxiesObj: [String: Any]?) -> (name: String, isAuto: Bool) {
        OutboundSelection.resolve(group: groupTag, proxiesObject: proxiesObj, groups: nodeGroups,
                                  configText: editor.string, fallback: nodes.first?.tag ?? "默认")
    }

    func recordSelectorObservation(_ snapshot: [String: Any], port: Int, source: String) {
        guard let proxies = snapshot["proxies"] as? [String: Any] else { return }
        var observed: [String: String] = [:]
        for group in nodeGroups where group.type.lowercased() == "selector" {
            guard let info = proxies[group.tag] as? [String: Any],
                  let node = info["now"] as? String else { continue }
            observed[group.tag] = node
            let previous = lastObservedSelectorChoices[port]?[group.tag]
            if previous != node {
                appendLog("[节点状态 \(Date.now.ISO8601Format())] 来源=\(source) 端口=\(port) 分组=\(group.tag) 先前=\(previous ?? "未记录") 当前=\(node)\n")
            }
        }
        lastObservedSelectorChoices[port] = observed
    }

    func syncNodeDelaysFromClashAPI(proxiesObj: [String: Any]?) {
        guard let proxiesObj = proxiesObj,
              let proxies = proxiesObj["proxies"] as? [String: Any] else { return }

        var updated = nodeDelayTestState.syncBackgroundDelays(proxies: proxies, in: &nodes)

        // Sync group active nodes (current values) from Clash API
        for index in nodeGroups.indices {
            let groupTag = nodeGroups[index].tag
            if let groupData = proxies[groupTag] as? [String: Any],
               let now = groupData["now"] as? String {
                if nodeGroups[index].current != now {
                    nodeGroups[index].current = now
                    updated = true
                }
            }
        }

        if updated {
            refreshNodeGroupsView()
        }
    }

    func modeDisplayName(_ mode: String) -> String {
        ConfigInspection.modeDisplayName(mode)
    }

    func refreshModeFromEditor() {
        guard let config = parseConfigObject(from: editor.string) else {
            syncModeControls(mode: "Rule")
            modeStatusLabel.stringValue = "当前模式：无法读取配置"
            return
        }
        let mode = readMode(from: config)
        syncModeControls(mode: mode)
        updateModeStatus()
    }

    func syncModeControls(mode: String) {
        let segment = modeSegment(for: mode)
        modeControl.selectedSegment = segment
        nodesModeControl.selectedSegment = segment
        modeControl.layoutSubtreeIfNeeded()
        nodesModeControl.layoutSubtreeIfNeeded()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.modeControl.selectedSegment = segment
            self.nodesModeControl.selectedSegment = segment
            self.modeControl.layoutSubtreeIfNeeded()
            self.nodesModeControl.layoutSubtreeIfNeeded()
        }
    }

    func updateModeStatus() {
        let mode = selectedMode()
        let hasClashModeRules = editor.string.contains("\"clash_mode\"")
        let suffix = hasClashModeRules
            ? "配置中已包含 clash_mode 规则。"
            : "配置中暂未看到 clash_mode 规则，切换模式时会补 direct/global 前置规则。"
        modeStatusLabel.stringValue = "当前模式：\(mode.displayName)\n\(suffix)"
    }

    func applySelectedMode() throws {
        guard !runtimeCoordinator.state.isTerminating else { return }
        guard var config = parseConfigObject(from: editor.string) else {
            throw NSError.user("当前配置不是有效 JSON")
        }
        let previousMode = readMode(from: config)
        let mode = selectedMode()
        let refreshDelays = NodeDelayTestPolicy.refreshAfterModeChange(
            from: previousMode, to: mode.value,
            pendingRefresh: modeChangeNeedsDelayRefresh
        )
        config = ensureModeSupport(in: config, mode: mode)
        editor.string = try renderConfig(config)
        let url = try saveCurrent()
        let output = try runner.check(config: url)
        appendLog("[mode] 已切换到 \(mode.displayName)：\(output)\n")
        refreshModeFromEditor()
        refreshNodeGroupsView()   // re-filter shown groups for the new mode

        if isProxyServiceActiveOrRequested() {
            applyRuntimeMode(mode.value, refreshNodeDelays: refreshDelays)
        } else if refreshDelays {
            testAllNodesClicked()
        }
    }
    struct Mode {
        var value: String
        var displayName: String
    }

    func selectedMode() -> Mode {
        switch modeControl.selectedSegment {
        case 0: return Mode(value: "Direct", displayName: "直连/绕过代理")
        case 1: return Mode(value: "Global", displayName: "全局代理")
        default: return Mode(value: "Rule", displayName: "规则判定")
        }
    }

    func modeSegment(for mode: String) -> Int {
        switch mode.lowercased() {
        case "direct": return 0
        case "global": return 1
        default: return 2
        }
    }

    func nodesModeSegment(forHomeSegment segment: Int) -> Int {
        segment
    }

    func homeModeSegment(forNodesSegment segment: Int) -> Int {
        segment
    }
}
