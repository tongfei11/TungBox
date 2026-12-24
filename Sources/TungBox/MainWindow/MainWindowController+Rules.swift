import AppKit
import Foundation

extension MainWindowController {
    nonisolated static let ruleSetPreviewLimit = 500
    nonisolated static let ruleSetSearchMatchLimit = 500
    
    func makeRulesView() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = MD3.background.cgColor
        registerThemeObserver { [weak view] in
            view?.layer?.backgroundColor = MD3.background.cgColor
        }

        let title = NSTextField(labelWithString: "规则")
        title.font = .systemFont(ofSize: 26, weight: .bold)
        title.textColor = MD3.onSurface
        title.translatesAutoresizingMaskIntoConstraints = false
        tightenLabelCell(title)
        registerThemeObserver { [weak title] in
            title?.textColor = MD3.onSurface
        }

        let subtitle = NSTextField(labelWithString: "规则将按照从上到下的顺序匹配")
        subtitle.textColor = MD3.onSurfaceVariant
        subtitle.font = .systemFont(ofSize: 12)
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

        ruleSearchField.placeholderString = "搜索规则（类型 / 域名 / 关键词...）"
        ruleSearchField.target = self
        ruleSearchField.action = #selector(filterRulesClicked)
        ruleSearchField.translatesAutoresizingMaskIntoConstraints = false
        ruleSearchField.heightAnchor.constraint(equalToConstant: 34).isActive = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(filterRulesClicked),
            name: NSControl.textDidChangeNotification,
            object: ruleSearchField
        )

        let addRuleSetButton = MD3Button.makeIconButton(
            symbol: "square.stack.3d.up",
            tooltip: "添加规则集",
            style: .icon,
            target: self,
            action: #selector(showAddRuleSetDialog)
        )

        let deleteRuleButton = MD3Button.makeIconButton(
            symbol: "trash",
            tooltip: "删除选中规则",
            style: .iconDestructive,
            target: self,
            action: #selector(deleteSelectedRuleClicked)
        )

        let addRuleButton = MD3Button.makeIconButton(
            symbol: "plus",
            tooltip: "添加规则",
            style: .iconPrimary,
            target: self,
            action: #selector(showAddCustomRuleDialog)
        )

        let ruleToolbar = NSStackView(views: [ruleSearchField, addRuleSetButton, deleteRuleButton, addRuleButton])
        ruleToolbar.orientation = .horizontal
        ruleToolbar.spacing = 10
        ruleToolbar.alignment = .centerY
        ruleToolbar.translatesAutoresizingMaskIntoConstraints = false
        ruleSearchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        ruleSearchField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let scroll = RuleTableScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.applyThinOverlayScroller()
        scroll.documentView = rulesTable

        rulesTable.backgroundColor = .clear
        rulesTable.usesAlternatingRowBackgroundColors = false
        rulesTable.headerView = NSTableHeaderView()
        rulesTable.delegate = self
        rulesTable.dataSource = self
        rulesTable.rowHeight = 44
        rulesTable.columnAutoresizingStyle = .noColumnAutoresizing
        rulesTable.gridStyleMask = [.solidHorizontalGridLineMask]
        rulesTable.gridColor = MD3.outlineVariant.withAlphaComponent(0.25)
        rulesTable.onContextMenu = { [weak self] row, screenPoint in
            self?.showRuleContextMenu(forRow: row, at: screenPoint)
        }
        rulesTable.target = self
        rulesTable.action = #selector(rulesTableClicked(_:))
        rulesTable.doubleAction = #selector(rulesTableDoubleClicked(_:))
        rulesTable.registerForDraggedTypes([.string])
        rulesTable.draggingDestinationFeedbackStyle = .gap
        for column in RuleTableLayout.columns {
            rulesTable.addTableColumn(ruleColumn(column.id, title: column.title, width: column.minimum))
        }

        let panel = MD3Panel()
        panel.type = .filled
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(scroll)

        view.addSubview(headerStack)
        view.addSubview(ruleToolbar)
        view.addSubview(panel)

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            headerStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 44),

            ruleToolbar.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
            ruleToolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            ruleToolbar.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 18),
            ruleToolbar.heightAnchor.constraint(equalToConstant: 34),

            panel.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            panel.topAnchor.constraint(equalTo: ruleToolbar.bottomAnchor, constant: 14),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),

            scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: panel.topAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -6)
        ])

        refreshRulesFromEditor()
        return view
    }

    private func ruleColumn(_ id: String, title: String, width: CGFloat) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = width
        column.headerCell.font = .systemFont(ofSize: 12, weight: .semibold)
        column.resizingMask = []
        return column
    }

    private func showRuleContextMenu(forRow row: Int, at screenPoint: NSPoint) {
        activeContextMenu?.close()
        activeContextMenu = nil

        if row >= 0 {
            rulesTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        let rows = filteredRuleRows()
        guard rows.indices.contains(rulesTable.selectedRow), let window else { return }
        let selected = rows[rulesTable.selectedRow]

        var items: [NSMenuItem] = []
        func add(_ title: String, symbol: String, destructive: Bool = false, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
                icon.isTemplate = true
                item.image = icon
            }
            if destructive {
                item.attributedTitle = NSAttributedString(
                    string: title,
                    attributes: [.foregroundColor: MD3.error, .font: NSFont.systemFont(ofSize: 13, weight: .medium)]
                )
            }
            items.append(item)
        }

        if selected.customRuleID != nil {
            add("编辑自定义规则", symbol: "pencil", #selector(editCustomRuleClicked))
            add("\(selected.enableActionTitle)自定义规则", symbol: "power", #selector(toggleSelectedCustomRuleEnabled))
            items.append(.separator())
            add("删除自定义规则", symbol: "trash", destructive: true, #selector(deleteCustomRuleClicked))
        } else if let setID = selected.ruleSetID, customRuleSets.contains(where: { $0.id == setID }) {
            add("编辑规则集", symbol: "pencil", #selector(editRuleSetClicked))
            add("\(selected.enableActionTitle)规则集", symbol: "power", #selector(toggleRuleSetEnabledClicked))
            items.append(.separator())
            add("删除规则集", symbol: "trash", destructive: true, #selector(deleteRuleSetClicked))
        } else if selected.ruleSetInvalidURL != nil {
            add("在访达中显示", symbol: "folder", #selector(revealInvalidRuleSetClicked))
            items.append(.separator())
            add("删除无效规则集文件", symbol: "trash", destructive: true, #selector(deleteInvalidRuleSetClicked))
        } else if selected.ruleSetExpansionKey != nil {
            add(
                selected.isRuleSetExpanded ? "收起规则集内容" : "展开规则集内容",
                symbol: selected.isRuleSetExpanded ? "chevron.up" : "chevron.down",
                #selector(toggleSelectedRuleSetExpansionClicked)
            )
        }

        guard !items.isEmpty else { return }
        let controller = MD3DropdownMenuController(
            screenPoint: screenPoint,
            parentWindow: window,
            items: items,
            minWidth: 168,
            onSelect: { [weak self] index in
                guard let self, items.indices.contains(index) else { return }
                let item = items[index]
                if let action = item.action {
                    NSApp.sendAction(action, to: item.target ?? self, from: item)
                }
            },
            onDismiss: { [weak self] in
                self?.activeContextMenu = nil
            }
        )
        activeContextMenu = controller
        controller.show()
    }

    /// The rule set for the currently-selected rule-set row, if any.
    func selectedRuleSet() -> CustomRuleSet? {
        let rows = filteredRuleRows()
        guard rows.indices.contains(rulesTable.selectedRow),
              let id = rows[rulesTable.selectedRow].ruleSetID else { return nil }
        return customRuleSets.first { $0.id == id }
    }

    func selectedInvalidRuleSet() -> InvalidRuleSet? {
        let rows = filteredRuleRows()
        guard rows.indices.contains(rulesTable.selectedRow),
              let url = rows[rulesTable.selectedRow].ruleSetInvalidURL else { return nil }
        return invalidRuleSets.first { $0.fileURL == url }
    }

    @objc func editRuleSetClicked() {
        if let set = selectedRuleSet() { editRuleSet(set) }
    }

    @objc func toggleRuleSetEnabledClicked() {
        let rows = filteredRuleRows()
        guard rows.indices.contains(rulesTable.selectedRow), let set = selectedRuleSet() else { return }
        setRuleSetEnabled(set, to: !rows[rulesTable.selectedRow].isEffectivelyEnabled)
    }

    @objc func deleteRuleSetClicked() {
        if let set = selectedRuleSet() { deleteRuleSet(set) }
    }

    @objc func deleteSelectedRuleClicked() {
        let rows = filteredRuleRows()
        let row = rulesTable.selectedRow
        guard rows.indices.contains(row) else {
            showToast("请先选中要删除的规则", style: .warning)
            return
        }
        let selected = rows[row]
        if selected.customRuleID != nil {
            deleteCustomRuleClicked()
        } else if let setID = selected.ruleSetID,
                  let set = customRuleSets.first(where: { $0.id == setID }) {
            deleteRuleSet(set)
        } else if selected.ruleSetInvalidURL != nil {
            deleteInvalidRuleSetClicked()
        } else {
            showToast("订阅内置规则不能删除", style: .info)
        }
    }

    @objc func revealInvalidRuleSetClicked() {
        if let invalid = selectedInvalidRuleSet() {
            NSWorkspace.shared.activateFileViewerSelecting([invalid.fileURL])
        }
    }

    @objc func deleteInvalidRuleSetClicked() {
        if let invalid = selectedInvalidRuleSet() { deleteInvalidRuleSet(invalid) }
    }

    @objc func toggleSelectedRuleSetExpansionClicked() {
        let rows = filteredRuleRows()
        guard rows.indices.contains(rulesTable.selectedRow),
              let key = rows[rulesTable.selectedRow].ruleSetExpansionKey,
              let tag = rows[rulesTable.selectedRow].ruleSetCacheTag else { return }
        toggleRuleSetExpansion(key: key, tag: tag)
    }

    @objc func filterRulesClicked() {
        cachedFilteredRuleRows = nil
        cachedRuleSearchQuery = nil
        ruleSetSearchWorkItem?.cancel()
        ruleSetSearchWorkItem = nil
        ruleSetSearchGeneration += 1

        let query = ruleSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        ruleSetSearchMatches.removeAll()
        rulesTable.reloadData()
        guard !query.isEmpty else { return }

        let generation = ruleSetSearchGeneration
        let text = editor.string
        let subscriptionID = currentSubscription()?.id
        guard let config = parseConfigObject(from: text) else { return }
        let references = ConfigInspection.ruleSetReferences(in: config)
        guard !references.isEmpty else { return }

        var mutableURLsByTag: [String: URL] = [:]
        for ref in references where mutableURLsByTag[ref.tag] == nil {
            let url = ruleSetJSONURL(for: ref.tag)
            if FileManager.default.fileExists(atPath: url.path) {
                mutableURLsByTag[ref.tag] = url
            }
        }
        guard !mutableURLsByTag.isEmpty else { return }
        let urlsByTag = mutableURLsByTag

        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.ruleSetSearchGeneration == generation else { return }
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    var matchedRows: [RuleInfo] = []
                    var remaining = Self.ruleSetSearchMatchLimit
                    var anyTruncated = false
                    var matchIndex = 1

                    for ref in references {
                        guard remaining > 0 else {
                            anyTruncated = true
                            break
                        }
                        guard let url = urlsByTag[ref.tag],
                              let data = try? Data(contentsOf: url) else { continue }
                        let result = ConfigInspection.searchRuleSetEntries(
                            from: data,
                            tag: ref.tag,
                            strategy: ref.strategy,
                            query: query,
                            limit: remaining
                        )
                        if result.truncated { anyTruncated = true }
                        remaining -= result.matches.count
                        for entry in result.matches {
                            matchedRows.append(RuleInfo(
                                customRuleID: nil,
                                enabled: true,
                                id: "S\(matchIndex)",
                                type: entry.type,
                                value: entry.value,
                                strategy: ref.strategy,
                                count: "0",
                                note: ref.tag,
                                isSection: false
                            ))
                            matchIndex += 1
                        }
                    }

                    if !matchedRows.isEmpty {
                        matchedRows.insert(
                            RuleInfo(
                                customRuleID: nil,
                                enabled: false,
                                id: "",
                                type: "",
                                value: "# 规则集匹配结果",
                                strategy: "",
                                count: "",
                                note: "",
                                isSection: true
                            ),
                            at: 0
                        )
                        if anyTruncated {
                            matchedRows.append(RuleInfo(
                                customRuleID: nil,
                                enabled: false,
                                id: "…",
                                type: "INFO",
                                value: "搜索结果已截断（仅显示规则集前 \(Self.ruleSetSearchMatchLimit) 条匹配）",
                                strategy: "",
                                count: "0",
                                note: "请输入更精确的关键词缩小范围",
                                isSection: false
                            ))
                        }
                    }

                    DispatchQueue.main.async { [weak self] in
                        guard let self,
                              self.ruleSetSearchGeneration == generation,
                              self.editor.string == text,
                              self.currentSubscription()?.id == subscriptionID,
                              self.ruleSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                        self.ruleSetSearchMatches = matchedRows
                        self.cachedFilteredRuleRows = nil
                        self.cachedRuleSearchQuery = nil
                        self.rulesTable.reloadData()
                    }
                }
            }
        }
        ruleSetSearchWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    @objc func deleteCustomRuleClicked() {
        Task { @MainActor [weak self] in await self?.deleteSelectedCustomRule() }
    }

    private func deleteSelectedCustomRule() async {
        guard beginRuleChange() else { return }
        defer { isApplyingRuleSets = false }
        do {
            let rows = filteredRuleRows()
            let row = rulesTable.selectedRow
            guard rows.indices.contains(row), let ruleID = rows[row].customRuleID else {
                throw NSError.user("请先选中一条自定义规则")
            }
            guard let subscription = currentSubscription() else {
                throw NSError.user("请先选择一个订阅")
            }
            try ensureRuleBase(for: subscription)
            guard customRules.contains(where: { $0.id == ruleID }) else {
                throw NSError.user("没有找到选中的自定义规则")
            }
            let previousRules = customRules
            let previousConfig = editor.string
            customRules.removeAll { $0.id == ruleID }
            let attemptedRules = customRules
            store.saveCustomRules(customRules)
            let candidate = try renderConfig(try applyCustomRules(to: previousConfig, subscriptionID: subscription.id))
            do {
                try await commitRuleConfig(candidate, previous: previousConfig)
            } catch {
                restoreCustomRuleMutation(previous: previousRules, attempted: attemptedRules, subscriptionID: subscription.id)
                throw error
            }
            appendLog("[规则] 已删除选中的自定义规则\n")
            refreshRulesFromEditor()
            showToast("已删除自定义规则", style: .success)
        } catch {
            showError(error)
        }
    }

    @objc func toggleRuleEnabled(_ sender: MD3Checkbox) {
        setCustomRuleEnabled(at: sender.tag, to: sender.state == .on)
    }

    @objc func toggleSelectedCustomRuleEnabled() {
        let rows = filteredRuleRows()
        guard rows.indices.contains(rulesTable.selectedRow),
              let ruleID = rows[rulesTable.selectedRow].customRuleID,
              let index = customRules.firstIndex(where: { $0.id == ruleID }) else { return }
        setCustomRuleEnabled(at: index, to: !rows[rulesTable.selectedRow].isEffectivelyEnabled)
    }

    /// Covers blank space around a checkbox; warning marks stay read-only.
    /// The checkbox consumes its own click so these paths never toggle twice.
    @objc func rulesTableClicked(_ sender: NSTableView) {
        let row = sender.clickedRow
        let column = sender.clickedColumn
        guard row >= 0, column >= 0,
              sender.tableColumns[column].identifier.rawValue == "enabled" else { return }
        let rows = filteredRuleRows()
        guard rows.indices.contains(row) else { return }
        if let key = rows[row].ruleSetExpansionKey, let tag = rows[row].ruleSetCacheTag {
            toggleRuleSetExpansion(key: key, tag: tag)
            return
        }
        guard rows[row].referenceError == nil,
              let ruleID = rows[row].customRuleID,
              let idx = customRules.firstIndex(where: { $0.id == ruleID }) else { return }
        setCustomRuleEnabled(at: idx, to: !customRules[idx].enabled)
    }

    @objc func rulesTableDoubleClicked(_ sender: NSTableView) {
        let row = sender.clickedRow
        let column = sender.clickedColumn
        guard row >= 0 else { return }
        if column >= 0, sender.tableColumns[column].identifier.rawValue == "enabled" {
            return
        }
        let rows = filteredRuleRows()
        guard rows.indices.contains(row),
              let key = rows[row].ruleSetExpansionKey,
              let tag = rows[row].ruleSetCacheTag else { return }
        toggleRuleSetExpansion(key: key, tag: tag)
    }

    func toggleRuleSetExpansion(key: String, tag: String) {
        if expandedRuleSetKeys.contains(key) {
            expandedRuleSetKeys.remove(key)
            expandedRuleSetTagsByKey.removeValue(forKey: key)
            let activeTags = Set(expandedRuleSetTagsByKey.values)
            expandedRuleSetEntries = expandedRuleSetEntries.filter { activeTags.contains($0.key) }
            _ = RuleSetCacheRequests.forOwner(self).beginRows()
            ruleRows = buildRuleRows(from: editor.string)
            cachedRuleSearchQuery = nil
            cachedFilteredRuleRows = nil
            rulesTable.reloadData()
            return
        }

        guard FileManager.default.fileExists(atPath: ruleSetJSONURL(for: tag).path) else { return }
        expandedRuleSetKeys.insert(key)
        expandedRuleSetTagsByKey[key] = tag
        ruleRows = buildRuleRows(from: editor.string)
        cachedRuleSearchQuery = nil
        cachedFilteredRuleRows = nil
        rulesTable.reloadData()
        refreshRuleRowsFromCachesInBackground()
    }

    func setCustomRuleEnabled(at idx: Int, to enabled: Bool) {
        guard customRules.indices.contains(idx) else { return }
        let id = customRules[idx].id
        Task { @MainActor [weak self] in await self?.applyCustomRuleEnabled(id: id, to: enabled) }
    }

    private func applyCustomRuleEnabled(id: UUID, to enabled: Bool) async {
        guard let idx = customRules.firstIndex(where: { $0.id == id }), beginRuleChange() else { return }
        defer { isApplyingRuleSets = false }
        guard customRules[idx].enabled != enabled else { return }
        if enabled, let error = RuleRouting.enableError(for: customRules[idx], config: parseConfigObject(from: editor.string)) {
            showError(NSError.user("启用失败：\(error)"))
            refreshRulesFromEditor()
            return
        }
        let previousRules = customRules
        let previousConfig = editor.string
        customRules[idx].enabled = enabled
        let attemptedRules = customRules
        store.saveCustomRules(customRules)
        appendLog("[规则] 正在\(enabled ? "启用" : "停用") \(customRules[idx].type) \(customRules[idx].value)\n")

        // Regenerate config to apply the toggle
        if let sub = currentSubscription() {
            do {
                try ensureRuleBase(for: sub)
                let candidate = try renderConfig(try applyCustomRules(to: previousConfig, subscriptionID: sub.id))
                try await commitRuleConfig(candidate, previous: previousConfig)
                showToast("规则已\(enabled ? "启用" : "停用")：\(ruleSetApplyStatus)",
                          style: ruleSetApplyStatus.hasPrefix("已生效") ? .success : .info)
            } catch {
                // Rollback
                restoreCustomRuleMutation(previous: previousRules, attempted: attemptedRules, subscriptionID: sub.id)
                showToast("规则更新失败：\(error.localizedDescription)", style: .error)
            }
        }
        refreshRulesFromEditor()
    }

    func refreshRulesFromEditor() {
        _ = RuleSetCacheRequests.forOwner(self).beginRows()
        ruleSetSearchWorkItem?.cancel()
        ruleSetSearchWorkItem = nil
        ruleSetSearchGeneration += 1
        ruleSetSearchMatches.removeAll()
        loadRuleSetsForCurrentSubscription()
        if loadedTabIndices.contains(ConsolePage.rules.rawValue) {
            ruleRows = buildRuleRows(from: editor.string)
            cachedRuleSearchQuery = nil
            cachedFilteredRuleRows = nil
            rulesTable.reloadData()
        } else {
            ruleRows.removeAll()
            cachedRuleSearchQuery = nil
            cachedFilteredRuleRows = nil
        }
        refreshRuleSetCachesIfNeeded()
        let isRulesTabActive = (pages?.selectedTabViewItem?.identifier as? String) == "rules"
        if isRulesTabActive && !expandedRuleSetKeys.isEmpty {
            refreshRuleRowsFromCachesInBackground()
        }
        if isRulesTabActive && !ruleSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            filterRulesClicked()
        }
    }

    func releaseTransientRuleDisplayCaches() {
        ruleSetSearchWorkItem?.cancel()
        ruleSetSearchWorkItem = nil
        ruleSetSearchGeneration += 1

        let hadTransientState = !expandedRuleSetKeys.isEmpty
            || !expandedRuleSetTagsByKey.isEmpty
            || !expandedRuleSetEntries.isEmpty
            || !ruleSetSearchMatches.isEmpty
            || cachedFilteredRuleRows != nil
            || ruleRows.count > 200
        guard hadTransientState else { return }

        expandedRuleSetKeys.removeAll()
        expandedRuleSetTagsByKey.removeAll()
        expandedRuleSetEntries.removeAll()
        ruleSetSearchMatches.removeAll()
        cachedFilteredRuleRows = nil
        cachedRuleSearchQuery = nil
        _ = RuleSetCacheRequests.forOwner(self).beginRows()
        ruleRows = buildRuleRows(from: editor.string)
        if loadedTabIndices.contains(ConsolePage.rules.rawValue) {
            rulesTable.reloadData()
        }
    }

    @objc func refreshRuleSetsManuallyClicked() {
        let sets = currentRouteRuleSets()
        guard !sets.isEmpty else { showToast("当前配置没有规则集", style: .warning); return }
        appendLog("[规则集] 手动刷新 \(sets.count) 个规则集\n")
        refreshRuleSetCachesIfNeeded(force: true)
    }

    @objc func clearRuleSetCacheClicked() {
        RuleSetCacheRequests.forOwner(self).invalidate()
        ruleSetSearchWorkItem?.cancel()
        ruleSetSearchWorkItem = nil
        ruleSetSearchGeneration += 1
        expandedRuleSetKeys.removeAll()
        expandedRuleSetTagsByKey.removeAll()
        expandedRuleSetEntries.removeAll()
        ruleSetEntryCounts.removeAll()
        ruleSetSearchMatches.removeAll()
        cachedRuleSearchQuery = nil
        cachedFilteredRuleRows = nil

        let dir = store.ruleSetsURL
        guard FileManager.default.fileExists(atPath: dir.path) else { showToast("缓存为空", style: .info); return }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var n = 0
        for f in files where f.pathExtension == "json" {
            do { try FileManager.default.removeItem(at: f); n += 1 } catch {
                appendLog("[规则集] 缓存清理失败：\(error.localizedDescription)\n")
            }
        }
        ruleSetDownloads.removeAll()
        refreshRuleRowsFromCachesInBackground()
        appendLog("[规则集] 已清空缓存（\(n) 个文件）\n")
        showToast("已清空 \(n) 个展示缓存，保留运行规则", style: .success)
    }

    func filteredRuleRows() -> [RuleInfo] {
        let query = ruleSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return ruleRows
        }
        if cachedRuleSearchQuery == query, let cachedFilteredRuleRows {
            return cachedFilteredRuleRows
        }

        var filteredRows = ruleRows.filter { row in
            RuleSearch.matches(
                type: row.type,
                value: row.value,
                strategy: row.strategy,
                note: row.note,
                isSection: row.isSection,
                query: query
            )
        }
        if !ruleSetSearchMatches.isEmpty {
            var seenExpandedKeys = Set<String>()
            for row in filteredRows where !row.isSection && row.customRuleID == nil && row.ruleSetID == nil && row.ruleSetExpansionKey == nil {
                seenExpandedKeys.insert("\(row.type)\u{0}\(row.value)\u{0}\(row.strategy)\u{0}\(row.note)")
            }
            var pendingSection: RuleInfo?
            for match in ruleSetSearchMatches {
                if match.isSection {
                    pendingSection = match
                    continue
                }
                let dedupKey = "\(match.type)\u{0}\(match.value)\u{0}\(match.strategy)\u{0}\(match.note)"
                guard !seenExpandedKeys.contains(dedupKey) else { continue }
                if let section = pendingSection {
                    filteredRows.append(section)
                    pendingSection = nil
                }
                filteredRows.append(match)
            }
        }
        cachedRuleSearchQuery = query
        cachedFilteredRuleRows = filteredRows
        return filteredRows
    }

    func customRulesForCurrentSubscription() -> [CustomRule] {
        guard let subscription = currentSubscription() else { return [] }
        return customRules
            .filter { $0.subscriptionID == subscription.id }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func applyCustomRules(
        to text: String,
        subscriptionID: UUID,
        customRulesOverride: [CustomRule]? = nil,
        ruleSetsOverride: [CustomRuleSet]? = nil
    ) throws -> [String: Any] {
        guard let config = parseConfigObject(from: text) else { throw NSError.user("当前配置不是有效 JSON") }
        let base = try store.baseRouteRules(for: subscriptionID)
        let sets = ruleSetsOverride ?? store.loadRuleSets(for: subscriptionID).valid
        let projection = try RuleConfigProjector.project(
            config: config, subscriptionID: subscriptionID, base: base,
            customRules: customRulesOverride ?? customRules, ruleSets: sets, fallbackProxyTag: nodes.first?.tag ?? "direct"
        )
        pendingRuleProjection = (subscriptionID, projection.routeRules)
        return projection.config
    }

    func buildRuleRows(from text: String) -> [RuleInfo] {
        guard let config = parseConfigObject(from: text) else {
            return ConfigInspection.ruleRows(in: nil)
        }
        let sets = ruleSetsForCurrentSubscription()
        let availableTags = Set(ConfigInspection.referencedRuleSetTags(in: config).filter {
            FileManager.default.fileExists(atPath: ruleSetJSONURL(for: $0).path)
        })
        let context = ConfigInspection.RuleContext(
            customRules: customRulesForCurrentSubscription(),
            ruleSets: sets.map { .init(ruleSet: $0, referenceError: ruleSetReferenceError($0, config: config)) },
            invalidRuleSets: invalidRuleSets,
            ruleSetApplyStatus: ruleSetApplyStatus,
            cachedRuleSetEntries: expandedRuleSetEntries,
            downloadingRuleSets: ruleSetDownloads,
            availableRuleSetTags: availableTags,
            ruleSetEntryCounts: ruleSetEntryCounts,
            expandedRuleSetKeys: expandedRuleSetKeys,
            maxExpandedEntriesPerRuleSet: Self.ruleSetPreviewLimit
        )
        return ConfigInspection.ruleRows(in: config, context: context)
    }

    /// Snapshot UI-owned model values, then inspect cache availability and load only expanded rule sets off the main queue.
    func refreshRuleRowsFromCachesInBackground() {
        let text = editor.string
        guard let config = parseConfigObject(from: text) else { return }
        let subscriptionID = currentSubscription()?.id
        let request = RuleSetCacheRequests.forOwner(self).beginRows()
        let urls = ConfigInspection.referencedRuleSetTags(in: config).map { ($0, ruleSetJSONURL(for: $0)) }
        let expandedKeys = expandedRuleSetKeys
        let expandedTags = Set(expandedKeys.compactMap { expandedRuleSetTagsByKey[$0] })
        let context = ConfigInspection.RuleContext(
            customRules: customRulesForCurrentSubscription(),
            ruleSets: ruleSetsForCurrentSubscription().map { .init(ruleSet: $0, referenceError: ruleSetReferenceError($0, config: config)) },
            invalidRuleSets: invalidRuleSets,
            ruleSetApplyStatus: ruleSetApplyStatus,
            cachedRuleSetEntries: expandedRuleSetEntries,
            downloadingRuleSets: ruleSetDownloads,
            ruleSetEntryCounts: ruleSetEntryCounts,
            expandedRuleSetKeys: expandedKeys,
            maxExpandedEntriesPerRuleSet: Self.ruleSetPreviewLimit
        )
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var snapshot = context
            var availableTags = Set<String>()
            var loadedEntries: [String: [RuleSetEntry]] = [:]
            var loadedCounts: [String: Int] = [:]

            for (tag, url) in urls {
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                availableTags.insert(tag)
                guard expandedTags.contains(tag),
                      let data = try? Data(contentsOf: url) else { continue }
                let preview = ConfigInspection.previewRuleSetEntries(from: data, limit: Self.ruleSetPreviewLimit)
                loadedEntries[tag] = preview.entries
                loadedCounts[tag] = preview.totalCount
            }

            snapshot.availableRuleSetTags = availableTags
            snapshot.cachedRuleSetEntries.merge(loadedEntries) { _, new in new }
            snapshot.ruleSetEntryCounts.merge(loadedCounts) { _, new in new }
            let rows = ConfigInspection.ruleRows(in: ConfigCodec.parseObject(from: text), context: snapshot)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.editor.string == text,
                      self.currentSubscription()?.id == subscriptionID,
                      RuleSetCacheRequests.forOwner(self).isCurrentRows(request),
                      self.expandedRuleSetKeys == expandedKeys else { return }
                for (tag, entries) in loadedEntries {
                    self.expandedRuleSetEntries[tag] = entries
                }
                for (tag, count) in loadedCounts {
                    self.ruleSetEntryCounts[tag] = count
                }
                self.ruleRows = rows
                self.cachedRuleSearchQuery = nil
                self.cachedFilteredRuleRows = nil
                self.rulesTable.reloadData()
            }
        }
    }

    func ruleSetSRSURL(for tag: String) -> URL {
        store.ruleSetsURL.appendingPathComponent(safeFileName(tag)).appendingPathExtension("srs")
    }

    func ruleSetJSONURL(for tag: String) -> URL {
        store.ruleSetsURL.appendingPathComponent(safeFileName(tag)).appendingPathExtension("json")
    }

    func safeFileName(_ text: String) -> String {
        text.map { char in
            char.isLetter || char.isNumber || char == "-" || char == "_" ? char : "_"
        }.map(String.init).joined()
    }

    func refreshRuleSetCachesIfNeeded(force: Bool = false) {
        let ruleSets = currentRouteRuleSets()
        guard !ruleSets.isEmpty else { return }
        let requests = RuleSetCacheRequests.forOwner(self)
        if force { requests.beginManualRefresh() }
        guard let binary = runner.findSingBox() else {
            if force { showToast("无法刷新规则集：未找到 sing-box Core", style: .warning) }
            return
        }
        var queued = 0
        var queuedTags = Set<String>()
        for ruleSet in ruleSets {
            guard let tag = ruleSet["tag"] as? String,
                  !ruleSetJSONURL(for: tag).path.isEmpty,
                  (force || !FileManager.default.fileExists(atPath: ruleSetJSONURL(for: tag).path)),
                  (force || !ruleSetDownloads.contains(tag)) else { continue }
            guard queuedTags.insert(tag).inserted else { continue }
            let srsURL = ruleSetSRSURL(for: tag)
            let jsonURL = ruleSetJSONURL(for: tag)
            let action: RuleSetRuntime.CachePreparationAction = force && ruleSet["url"] != nil ? .download : RuleSetRuntime.cachePreparationAction(
                hasLocalSRS: FileManager.default.fileExists(atPath: srsURL.path),
                hasConnected: firstConnectionGate.hasConnected
            )
            guard action != .waitForConnection else { continue }
            let sourceURL = (ruleSet["url"] as? String).flatMap(URL.init(string:))
            guard action != .download || sourceURL != nil else { continue }
            if force {
                guard let sourceURL, ["http", "https"].contains(sourceURL.scheme?.lowercased() ?? "") else { continue }
            }
            let request = requests.begin(tag: tag)
            queued += 1
            if force { requests.trackManual(request) }
            let context = editor.string
            let subscriptionID = currentSubscription()?.id
            let proxyPort = runner.isRunning ? getMixedProxyPort() : nil
            ruleSetDownloads.insert(tag)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.prepareRuleSetCache(
                    tag: tag,
                    request: request,
                    context: context,
                    subscriptionID: subscriptionID,
                    proxyPort: proxyPort,
                    sourceURL: sourceURL,
                    action: action,
                    srsURL: srsURL,
                    jsonURL: jsonURL,
                    singBoxBinary: binary
                )
            }
        }
        if force {
            if queued == 0 {
                showToast("未刷新规则集：没有可用的远端 HTTP(S) 下载地址", style: .warning)
            } else {
                showToast("正在刷新 \(queued) 个规则集，跳过 \(ruleSets.count - queued) 个", style: .info)
            }
        }
    }

    func finishManualRuleSetRefresh(_ request: UUID, succeeded: Bool, discarded: Bool = false) {
        guard let result = RuleSetCacheRequests.forOwner(self).completeManual(request, succeeded: succeeded, discarded: discarded) else { return }
        showToast("规则集缓存刷新：成功 \(result.succeeded)，失败 \(result.failed)，取消 \(result.discarded)。运行规则下次重启生效",
                  style: result.failed > 0 ? .warning : .info)
    }

    nonisolated func prepareRuleSetCache(
        tag: String,
        request: UUID,
        context: String,
        subscriptionID: UUID?,
        proxyPort: Int?,
        sourceURL: URL?,
        action: RuleSetRuntime.CachePreparationAction,
        srsURL: URL,
        jsonURL: URL,
        singBoxBinary: String
    ) {
        let temporarySRS = srsURL.deletingLastPathComponent()
            .appendingPathComponent(".\(RuleSetRuntime.safeFileName(for: tag))-\(UUID().uuidString).srs")
        let temporaryJSON = jsonURL.deletingLastPathComponent()
            .appendingPathComponent(".\(RuleSetRuntime.safeFileName(for: tag))-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: temporarySRS)
            try? FileManager.default.removeItem(at: temporaryJSON)
        }
        do {
            let inputSRS: URL
            if action == .download {
                guard let sourceURL, ["http", "https"].contains(sourceURL.scheme?.lowercased() ?? "") else { throw NSError.user("规则集缺少有效的 HTTP(S) 下载地址") }
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 30
                configuration.timeoutIntervalForResource = 45
                configuration.connectionProxyDictionary = StartupNetworkPolicy.postConnectionProxyDictionary(proxyPort: proxyPort)
                var request = URLRequest(url: sourceURL, timeoutInterval: 30)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, response) = try BoundedRemoteDataLoader.fetch(
                    request: request, configuration: configuration,
                    maxBytes: SecurityLimits.ruleSetBytes, timeout: 50)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode), !data.isEmpty else {
                    throw NSError.user("规则集服务器返回无效响应")
                }
                try data.write(to: temporarySRS, options: .atomic)
                inputSRS = temporarySRS
            } else {
                inputSRS = srsURL
            }

            let process = Process()
            process.currentDirectoryURL = srsURL.deletingLastPathComponent()
            process.executableURL = URL(fileURLWithPath: singBoxBinary)
            process.arguments = ["rule-set", "decompile", inputSRS.path, "-o", temporaryJSON.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                let data = output
                let message = String(data: data, encoding: .utf8) ?? "规则集解包失败"
                throw NSError.user(message)
            }

            try autoreleasepool {
                let decoded = try JSONSerialization.jsonObject(with: Data(contentsOf: temporaryJSON))
                guard let object = decoded as? [String: Any], object["rules"] is [[String: Any]] else {
                    throw NSError.user("规则集解包结果无效")
                }
            }

            // Publication runs only after the current editor and request generation are checked.
            // Network/decompilation remain on the utility queue.
            DispatchQueue.main.sync { [weak self] in
                guard let self,
                      RuleSetCacheRequests.forOwner(self).finish(tag: tag, request: request) else { return }
                self.ruleSetDownloads.remove(tag)
                guard self.editor.string == context,
                      self.currentSubscription()?.id == subscriptionID else {
                    self.finishManualRuleSetRefresh(request, succeeded: false, discarded: true)
                    return
                }
                do {
                    try RuleSetCacheRequests.publish(
                        srs: action == .download ? temporarySRS : nil, json: temporaryJSON,
                        toSRS: srsURL, toJSON: jsonURL)
                } catch {
                    self.finishManualRuleSetRefresh(request, succeeded: false)
                    self.appendLog("[规则集] \(tag) 缓存保存失败：\(error.localizedDescription)\n")
                    return
                }
                _ = RuleSetCacheRequests.forOwner(self).beginRows()
                self.finishManualRuleSetRefresh(request, succeeded: true)
                self.appendLog("[规则集] \(tag) 已\(action == .download ? "下载并" : "从本地")解包\n")
                // Hidden rules must not parse large JSON caches while the user operates the dashboard.
                guard (self.pages?.selectedTabViewItem?.identifier as? String) == "rules" else { return }
                self.refreshRuleRowsFromCachesInBackground()
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                guard let self, RuleSetCacheRequests.forOwner(self).finish(tag: tag, request: request) else { return }
                self.ruleSetDownloads.remove(tag)
                self.finishManualRuleSetRefresh(request, succeeded: false)
                self.appendLog("[规则集] \(tag) 缓存准备失败：\(error.localizedDescription)\n")
            }
        }
    }

    func currentRouteRuleSets() -> [[String: Any]] {
        guard let config = parseConfigObject(from: editor.string),
              let route = config["route"] as? [String: Any],
              let ruleSets = route["rule_set"] as? [[String: Any]] else { return [] }
        return ruleSets
    }

    func makeRuleCell(for rule: RuleInfo, columnID: String) -> NSView {
        RuleTableCell.dequeueOrMake(in: rulesTable, for: rule, columnID: columnID) { [self] button, ruleID in
            // The action indexes persisted rules, not display rows with section headers.
            button.tag = customRules.firstIndex(where: { $0.id == ruleID }) ?? -1
            button.target = self
            button.action = #selector(toggleRuleEnabled(_:))
        }
    }
}
