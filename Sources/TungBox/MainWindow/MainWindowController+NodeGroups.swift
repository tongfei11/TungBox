import AppKit
import Foundation

@MainActor
final class CustomNodeGroupDialogContext {
    let existing: CustomNodeGroup?
    let nameField: MD3TextField
    let matchModeControl: MD3SegmentedControl
    let keywordsField: MD3TextField
    let excludeField: MD3TextField
    let previewLabel: NSTextField
    let keywordContainer: NSView
    let manualContainer: NSView
    let manualCountLabel: NSTextField
    let manualCheckboxes: [(tag: String, checkbox: MD3Checkbox)]
    let modeSlotStack: NSStackView
    var regexHelpPopover: NSPopover?
    var observers: [NSObjectProtocol] = []

    func cleanupObservers() {
        regexHelpPopover?.close()
        regexHelpPopover = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    init(
        existing: CustomNodeGroup?,
        nameField: MD3TextField,
        matchModeControl: MD3SegmentedControl,
        keywordsField: MD3TextField,
        excludeField: MD3TextField,
        previewLabel: NSTextField,
        keywordContainer: NSView,
        manualContainer: NSView,
        manualCountLabel: NSTextField,
        manualCheckboxes: [(tag: String, checkbox: MD3Checkbox)],
        modeSlotStack: NSStackView
    ) {
        self.existing = existing
        self.nameField = nameField
        self.matchModeControl = matchModeControl
        self.keywordsField = keywordsField
        self.excludeField = excludeField
        self.previewLabel = previewLabel
        self.keywordContainer = keywordContainer
        self.manualContainer = manualContainer
        self.manualCountLabel = manualCountLabel
        self.manualCheckboxes = manualCheckboxes
        self.modeSlotStack = modeSlotStack
    }
}

extension MainWindowController {

    // MARK: - Loading & Helpers

    func loadCustomNodeGroupsForCurrentSubscription() {
        guard let sub = currentSubscription() else {
            customNodeGroups = []
            return
        }
        customNodeGroups = store.loadCustomNodeGroups(for: sub.id)
    }

    func customNodeGroup(named tag: String) -> CustomNodeGroup? {
        customNodeGroups.first { $0.name == tag }
    }

    func activeCustomNodeGroupTags() -> [String] {
        let customNames = Set(customNodeGroups.map(\.name))
        return nodeGroups
            .map(\.tag)
            .filter {
                !NodeGroupProjector.builtInGroupTags.contains($0)
                    && !NodeGroupProjector.isCompanionAutoTag($0)
                    && (customNames.isEmpty || customNames.contains($0))
            }
    }

    /// Upgrades legacy urltest-only custom node groups on profile load so every custom
    /// group becomes a Selector paired with an embedded auto-select (`urltest`) member.
    func migrateLegacyCustomNodeGroupsIfNeeded(profileURL: URL) {
        guard let sub = currentSubscription(),
              !customNodeGroups.isEmpty,
              let parsed = parseConfigObject(from: editor.string),
              NodeGroupProjector.needsSelectorMigration(config: parsed, customGroups: customNodeGroups) else {
            return
        }
        let migratedGroups = customNodeGroups.map { group -> CustomNodeGroup in
            var copy = group
            copy.type = .selector
            return copy
        }
        let projection = NodeGroupProjector.project(
            config: parsed,
            customGroups: migratedGroups,
            managedTags: Set(customNodeGroups.map(\.name))
        )
        guard let rendered = try? renderConfig(projection.config) else { return }
        try? store.saveCustomNodeGroups(migratedGroups, for: sub.id)
        customNodeGroups = migratedGroups
        editor.string = rendered
        try? rendered.write(to: profileURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Actions

    @objc func showAddCustomNodeGroupDialog() {
        guard currentSubscription() != nil else {
            showError(NSError.user("请先选择一个订阅，自定义节点组按订阅单独保存。"))
            return
        }
        presentCustomNodeGroupDialog(existing: nil)
    }

    func editCustomNodeGroup(_ group: CustomNodeGroup) {
        presentCustomNodeGroupDialog(existing: group)
    }

    func toggleCustomNodeGroup(_ group: CustomNodeGroup) {
        var updated = group
        updated.enabled.toggle()
        Task { @MainActor [updated] in
            await self.commitCustomNodeGroupMutation(
                actionDescription: updated.enabled ? "已启用节点组「\(updated.name)」" : "已停用节点组「\(updated.name)」"
            ) { groups in
                if let idx = groups.firstIndex(where: { $0.id == updated.id }) {
                    groups[idx] = updated
                }
            }
        }
    }

    func deleteCustomNodeGroup(_ group: CustomNodeGroup) {
        let dialog = showMD3Dialog(
            title: "删除节点组",
            message: "确定删除自定义节点组「\(group.name)」吗？引用该分组的规则将变为未生效状态。",
            customView: nil,
            confirmTitle: "删除",
            cancelTitle: "取消"
        )
        dialog.onConfirm = { [weak self, weak dialog] in
            dialog?.dismiss()
            guard let self else { return }
            Task { @MainActor in
                await self.commitCustomNodeGroupMutation(
                    actionDescription: "已删除节点组「\(group.name)」"
                ) { groups in
                    groups.removeAll { $0.id == group.id }
                }
            }
        }
        dialog.onCancel = { [weak dialog] in dialog?.dismiss() }
    }

    // MARK: - Dialog

    private func presentCustomNodeGroupDialog(existing: CustomNodeGroup?) {
        customNodeGroupDialogContext?.cleanupObservers()
        customNodeGroupDialogContext = nil
        let isEditing = existing != nil

        func sectionLabel(_ title: String) -> NSTextField {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 13, weight: .bold)
            label.textColor = MD3.primary
            label.translatesAutoresizingMaskIntoConstraints = false
            registerThemeObserver { [weak label] in label?.textColor = MD3.primary }
            return label
        }

        let nameField = MD3TextField()
        nameField.stringValue = existing?.name ?? ""
        nameField.placeholderString = "例如 美国 / 日本 / AI 专用"
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true

        let matchModeControl = MD3SegmentedControl()
        matchModeControl.items = ["关键词 / 正则", "手动勾选"]
        matchModeControl.selectedSegment = (existing?.matchMode == .manual) ? 1 : 0
        matchModeControl.target = self
        matchModeControl.action = #selector(customNodeGroupMatchModeChanged)
        matchModeControl.translatesAutoresizingMaskIntoConstraints = false
        matchModeControl.heightAnchor.constraint(equalToConstant: 34).isActive = true

        // Keyword / auto-regex mode fields
        let formatStoredPatterns: ([String], Bool) -> String = { list, legacyRegex in
            guard !list.isEmpty else { return "" }
            if legacyRegex || list.contains(where: { $0.contains(",") }) {
                return list.joined(separator: "\n")
            }
            return list.joined(separator: ", ")
        }
        let keywordsField = MD3TextField()
        keywordsField.stringValue = existing.map { formatStoredPatterns($0.keywords, $0.useRegex) } ?? ""
        keywordsField.placeholderString = "美国, US 或 (HK|香港)(?!.*倍率)"
        keywordsField.translatesAutoresizingMaskIntoConstraints = false
        keywordsField.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
        keywordsField.target = self
        keywordsField.action = #selector(customNodeGroupKeywordsChanged)

        let excludeField = MD3TextField()
        excludeField.stringValue = existing.map { formatStoredPatterns($0.excludeKeywords, $0.useRegex) } ?? ""
        excludeField.placeholderString = "倍率, 家宽 或 (倍率|官网)"
        excludeField.translatesAutoresizingMaskIntoConstraints = false
        excludeField.heightAnchor.constraint(equalToConstant: ConsoleControlLayout.actionHeight).isActive = true
        excludeField.target = self
        excludeField.action = #selector(customNodeGroupKeywordsChanged)

        let regexHelpButton = NSButton()
        regexHelpButton.isBordered = false
        regexHelpButton.bezelStyle = .inline
        regexHelpButton.toolTip = "查看正则使用说明"
        if let icon = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: "正则说明") {
            icon.isTemplate = true
            regexHelpButton.image = icon
            regexHelpButton.imagePosition = .imageOnly
            regexHelpButton.contentTintColor = MD3.onSurfaceVariant
            registerThemeObserver { [weak regexHelpButton] in
                regexHelpButton?.contentTintColor = MD3.onSurfaceVariant
            }
        } else {
            regexHelpButton.title = "!"
            regexHelpButton.font = .systemFont(ofSize: 12, weight: .bold)
        }
        regexHelpButton.target = self
        regexHelpButton.action = #selector(showCustomNodeGroupRegexHelp(_:))
        regexHelpButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            regexHelpButton.widthAnchor.constraint(equalToConstant: 18),
            regexHelpButton.heightAnchor.constraint(equalToConstant: 18)
        ])

        let includeHeader = NSStackView(views: [sectionLabel("包含"), regexHelpButton])
        includeHeader.orientation = .horizontal
        includeHeader.alignment = .centerY
        includeHeader.spacing = 4
        includeHeader.translatesAutoresizingMaskIntoConstraints = false

        let previewLabel = NSTextField(labelWithString: "")
        previewLabel.font = .systemFont(ofSize: 11.5)
        previewLabel.textColor = MD3.onSurfaceVariant
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.maximumNumberOfLines = 2
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak previewLabel] in previewLabel?.textColor = MD3.onSurfaceVariant }

        let keywordStack = NSStackView(views: [
            includeHeader, keywordsField,
            sectionLabel("排除（可选）"), excludeField,
            previewLabel
        ])
        keywordStack.orientation = .vertical
        keywordStack.alignment = .leading
        keywordStack.spacing = 6
        keywordStack.translatesAutoresizingMaskIntoConstraints = false

        let keywordContainer = NSView()
        keywordContainer.translatesAutoresizingMaskIntoConstraints = false
        keywordContainer.addSubview(keywordStack)
        NSLayoutConstraint.activate([
            keywordStack.leadingAnchor.constraint(equalTo: keywordContainer.leadingAnchor),
            keywordStack.trailingAnchor.constraint(equalTo: keywordContainer.trailingAnchor),
            keywordStack.topAnchor.constraint(equalTo: keywordContainer.topAnchor),
            keywordStack.bottomAnchor.constraint(equalTo: keywordContainer.bottomAnchor),
            keywordsField.widthAnchor.constraint(equalTo: keywordStack.widthAnchor),
            excludeField.widthAnchor.constraint(equalTo: keywordStack.widthAnchor),
            previewLabel.widthAnchor.constraint(equalTo: keywordStack.widthAnchor)
        ])

        // Manual mode 2-column checklist
        let selectedManualSet = Set(existing?.manualNodes ?? [])
        let manualListStack = NSStackView()
        manualListStack.orientation = .vertical
        manualListStack.alignment = .leading
        manualListStack.spacing = 6
        manualListStack.translatesAutoresizingMaskIntoConstraints = false

        var manualCheckboxes: [(tag: String, checkbox: MD3Checkbox)] = []
        for idx in stride(from: 0, to: nodes.count, by: 2) {
            let firstNode = nodes[idx]
            let firstCB = MD3Checkbox()
            firstCB.title = firstNode.tag
            firstCB.isChecked = selectedManualSet.contains(firstNode.tag)
            firstCB.target = self
            firstCB.action = #selector(customNodeGroupManualCheckboxToggled)
            manualCheckboxes.append((firstNode.tag, firstCB))

            let secondView: NSView
            if idx + 1 < nodes.count {
                let secondNode = nodes[idx + 1]
                let secondCB = MD3Checkbox()
                secondCB.title = secondNode.tag
                secondCB.isChecked = selectedManualSet.contains(secondNode.tag)
                secondCB.target = self
                secondCB.action = #selector(customNodeGroupManualCheckboxToggled)
                manualCheckboxes.append((secondNode.tag, secondCB))
                secondView = secondCB
            } else {
                let placeholder = NSView()
                placeholder.translatesAutoresizingMaskIntoConstraints = false
                placeholder.heightAnchor.constraint(equalToConstant: 24).isActive = true
                secondView = placeholder
            }

            let rowStack = NSStackView(views: [firstCB, secondView])
            rowStack.orientation = .horizontal
            rowStack.alignment = .centerY
            rowStack.distribution = .fillEqually
            rowStack.spacing = 8
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            manualListStack.addArrangedSubview(rowStack)
            NSLayoutConstraint.activate([
                rowStack.leadingAnchor.constraint(equalTo: manualListStack.leadingAnchor),
                rowStack.trailingAnchor.constraint(equalTo: manualListStack.trailingAnchor)
            ])
        }
        if manualCheckboxes.isEmpty {
            let empty = NSTextField(labelWithString: "当前配置没有可选节点")
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = MD3.onSurfaceVariant
            manualListStack.addArrangedSubview(empty)
        }

        let manualDoc = FlippedView()
        manualDoc.translatesAutoresizingMaskIntoConstraints = false
        manualDoc.addSubview(manualListStack)
        NSLayoutConstraint.activate([
            manualListStack.leadingAnchor.constraint(equalTo: manualDoc.leadingAnchor, constant: 10),
            manualListStack.trailingAnchor.constraint(equalTo: manualDoc.trailingAnchor, constant: -10),
            manualListStack.topAnchor.constraint(equalTo: manualDoc.topAnchor, constant: 8),
            manualListStack.bottomAnchor.constraint(lessThanOrEqualTo: manualDoc.bottomAnchor, constant: -8)
        ])

        let manualScroll = MD3ScrollView()
        manualScroll.translatesAutoresizingMaskIntoConstraints = false
        manualScroll.hasVerticalScroller = true
        manualScroll.applyThinOverlayScroller()
        manualScroll.wantsLayer = true
        manualScroll.layer?.cornerRadius = 8
        manualScroll.layer?.borderWidth = 1
        manualScroll.layer?.borderColor = MD3.outlineVariant.cgColor
        manualScroll.documentView = manualDoc
        manualDoc.widthAnchor.constraint(equalTo: manualScroll.contentView.widthAnchor).isActive = true
        manualScroll.heightAnchor.constraint(equalToConstant: 180).isActive = true

        let manualCountLabel = NSTextField(labelWithString: "")
        manualCountLabel.font = .systemFont(ofSize: 11.5)
        manualCountLabel.textColor = MD3.onSurfaceVariant
        manualCountLabel.translatesAutoresizingMaskIntoConstraints = false

        let manualStack = NSStackView(views: [sectionLabel("选择节点"), manualScroll, manualCountLabel])
        manualStack.orientation = .vertical
        manualStack.alignment = .leading
        manualStack.spacing = 6
        manualStack.translatesAutoresizingMaskIntoConstraints = false

        let manualContainer = NSView()
        manualContainer.translatesAutoresizingMaskIntoConstraints = false
        manualContainer.addSubview(manualStack)
        NSLayoutConstraint.activate([
            manualStack.leadingAnchor.constraint(equalTo: manualContainer.leadingAnchor),
            manualStack.trailingAnchor.constraint(equalTo: manualContainer.trailingAnchor),
            manualStack.topAnchor.constraint(equalTo: manualContainer.topAnchor),
            manualStack.bottomAnchor.constraint(equalTo: manualContainer.bottomAnchor),
            manualScroll.widthAnchor.constraint(equalTo: manualStack.widthAnchor)
        ])

        let modeSlotStack = NSStackView()
        modeSlotStack.orientation = .vertical
        modeSlotStack.alignment = .leading
        modeSlotStack.spacing = 0
        modeSlotStack.translatesAutoresizingMaskIntoConstraints = false

        let ctx = CustomNodeGroupDialogContext(
            existing: existing,
            nameField: nameField,
            matchModeControl: matchModeControl,
            keywordsField: keywordsField,
            excludeField: excludeField,
            previewLabel: previewLabel,
            keywordContainer: keywordContainer,
            manualContainer: manualContainer,
            manualCountLabel: manualCountLabel,
            manualCheckboxes: manualCheckboxes,
            modeSlotStack: modeSlotStack
        )
        customNodeGroupDialogContext = ctx

        let activeModeView = (existing?.matchMode == .manual) ? manualContainer : keywordContainer
        modeSlotStack.addArrangedSubview(activeModeView)
        activeModeView.widthAnchor.constraint(equalTo: modeSlotStack.widthAnchor).isActive = true

        let stack = NSStackView(views: [
            sectionLabel("名称"), nameField,
            sectionLabel("匹配方式"), matchModeControl,
            modeSlotStack
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            nameField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            matchModeControl.widthAnchor.constraint(equalTo: stack.widthAnchor),
            modeSlotStack.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        ctx.observers = [
            NotificationCenter.default.addObserver(
                forName: NSControl.textDidChangeNotification,
                object: keywordsField,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.updateCustomNodeGroupPreview() }
            },
            NotificationCenter.default.addObserver(
                forName: NSControl.textDidChangeNotification,
                object: excludeField,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.updateCustomNodeGroupPreview() }
            }
        ]

        updateCustomNodeGroupPreview()
        updateCustomNodeGroupManualCount()

        let dialog = showMD3Dialog(
            title: isEditing ? "编辑节点组" : "新建节点组",
            message: "按关键词、正则或手动筛选节点",
            customView: container,
            confirmTitle: isEditing ? "保存" : "创建"
        )
        dialog.window?.initialFirstResponder = nameField

        dialog.onConfirm = { [weak self, weak dialog] in
            guard let self, let ctx = self.customNodeGroupDialogContext else { return }
            let name = ctx.nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchMode: NodeGroupMatchMode = ctx.matchModeControl.selectedSegment == 1 ? .manual : .keyword
            let keywords = NodeGroupProjector.parseAutoPatterns(ctx.keywordsField.stringValue)
            let excludes = NodeGroupProjector.parseAutoPatterns(ctx.excludeField.stringValue)
            let manualNodes = ctx.manualCheckboxes.filter { $0.checkbox.isChecked }.map(\.tag)

            Task { @MainActor in
                let ok = await self.saveCustomNodeGroupFromDialog(
                    existing: ctx.existing,
                    name: name,
                    type: .selector,
                    matchMode: matchMode,
                    keywords: keywords,
                    excludeKeywords: excludes,
                    useRegex: false,
                    manualNodes: manualNodes
                )
                if ok {
                    self.customNodeGroupDialogContext?.cleanupObservers()
                    self.customNodeGroupDialogContext = nil
                    dialog?.dismiss()
                }
            }
        }
        dialog.onCancel = { [weak self, weak dialog] in
            self?.customNodeGroupDialogContext?.cleanupObservers()
            self?.customNodeGroupDialogContext = nil
            dialog?.dismiss()
        }
    }

    @objc private func showCustomNodeGroupRegexHelp(_ sender: NSButton) {
        guard let ctx = customNodeGroupDialogContext else { return }
        if let existingPopover = ctx.regexHelpPopover, existingPopover.isShown {
            existingPopover.close()
            ctx.regexHelpPopover = nil
            return
        }
        let helpText = """
        自动识别关键词与正则（不区分大小写）

        • 关键词：逗号分隔，如 美国, US
        • 或匹配：HK|香港
        • 排除词：(HK|香港)(?!.*倍率)
        • 开头/编号：^🇯🇵.*0[1-3]、US\\s*\\d{1,2}
        • 强制正则：用 /.../ 包裹，如 /香港 01/
        """
        let label = NSTextField(wrappingLabelWithString: helpText)
        label.font = .systemFont(ofSize: 12)
        label.textColor = MD3.onSurface
        label.isSelectable = true
        label.translatesAutoresizingMaskIntoConstraints = false

        let contentView = NSView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
            contentView.widthAnchor.constraint(equalToConstant: 290)
        ])

        let vc = NSViewController()
        vc.view = contentView
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = vc
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
        ctx.regexHelpPopover = popover
    }

    @objc private func customNodeGroupMatchModeChanged() {
        guard let ctx = customNodeGroupDialogContext else { return }
        ctx.regexHelpPopover?.close()
        let showManual = ctx.matchModeControl.selectedSegment == 1
        let targetView = showManual ? ctx.manualContainer : ctx.keywordContainer
        let otherView = showManual ? ctx.keywordContainer : ctx.manualContainer
        if otherView.superview != nil {
            ctx.modeSlotStack.removeArrangedSubview(otherView)
            otherView.removeFromSuperview()
        }
        if targetView.superview == nil {
            ctx.modeSlotStack.addArrangedSubview(targetView)
            targetView.widthAnchor.constraint(equalTo: ctx.modeSlotStack.widthAnchor).isActive = true
        }
        if showManual {
            updateCustomNodeGroupManualCount()
        } else {
            updateCustomNodeGroupPreview()
        }
    }

    @objc private func customNodeGroupKeywordsChanged() {
        updateCustomNodeGroupPreview()
    }

    @objc private func customNodeGroupManualCheckboxToggled() {
        updateCustomNodeGroupManualCount()
    }

    private func updateCustomNodeGroupPreview() {
        guard let ctx = customNodeGroupDialogContext else { return }
        let keywords = NodeGroupProjector.parseAutoPatterns(ctx.keywordsField.stringValue)
        let excludes = NodeGroupProjector.parseAutoPatterns(ctx.excludeField.stringValue)
        if keywords.isEmpty {
            ctx.previewLabel.stringValue = "输入关键词或正则以预览匹配结果"
            ctx.previewLabel.textColor = MD3.onSurfaceVariant
            return
        }
        let probe = CustomNodeGroup(
            subscriptionID: currentSubscription()?.id ?? UUID(),
            name: "preview",
            matchMode: .keyword,
            keywords: keywords,
            excludeKeywords: excludes,
            useRegex: false
        )
        let matched: [String]
        do {
            matched = try NodeGroupProjector.matchingNodeTagsOrThrow(for: probe, in: nodes.map(\.tag))
        } catch {
            ctx.previewLabel.stringValue = error.localizedDescription
            ctx.previewLabel.textColor = MD3.error
            return
        }
        let modeBadge = NodeGroupProjector.usesRegexMatching(probe) ? "正则" : "关键词"
        if matched.isEmpty {
            ctx.previewLabel.stringValue = "[\(modeBadge)] 暂无匹配节点（保存后随订阅刷新生效）"
            ctx.previewLabel.textColor = MD3.warning
        } else {
            let sample = matched.prefix(4).joined(separator: "、")
            let suffix = matched.count > 4 ? " 等" : ""
            ctx.previewLabel.stringValue = "[\(modeBadge)] 匹配 \(matched.count) 个节点：\(sample)\(suffix)"
            ctx.previewLabel.textColor = MD3.primary
        }
    }

    private func updateCustomNodeGroupManualCount() {
        guard let ctx = customNodeGroupDialogContext else { return }
        let count = ctx.manualCheckboxes.filter { $0.checkbox.isChecked }.count
        ctx.manualCountLabel.stringValue = "已选 \(count) / \(ctx.manualCheckboxes.count) 个节点"
    }

    // MARK: - Persistence & Config Application

    private func saveCustomNodeGroupFromDialog(
        existing: CustomNodeGroup?,
        name: String,
        type: NodeGroupType,
        matchMode: NodeGroupMatchMode,
        keywords: [String],
        excludeKeywords: [String],
        useRegex: Bool,
        manualNodes: [String]
    ) async -> Bool {
        guard let sub = currentSubscription() else {
            showError(NSError.user("请先选择一个订阅"))
            return false
        }
        let candidate = CustomNodeGroup(
            id: existing?.id ?? UUID(),
            subscriptionID: sub.id,
            name: name,
            type: type,
            matchMode: matchMode,
            keywords: keywords,
            excludeKeywords: excludeKeywords,
            useRegex: useRegex,
            manualNodes: manualNodes,
            enabled: existing?.enabled ?? true,
            createdAt: existing?.createdAt ?? Date()
        )
        do {
            try NodeGroupProjector.validate(candidate, existing: customNodeGroups, nodeTags: nodes.map(\.tag))
        } catch {
            showError(error)
            return false
        }

        let verb = existing == nil ? "已创建节点组「\(name)」" : "已更新节点组「\(name)」"
        return await commitCustomNodeGroupMutation(actionDescription: verb) { groups in
            if let idx = groups.firstIndex(where: { $0.id == candidate.id }) {
                groups[idx] = candidate
            } else {
                groups.append(candidate)
            }
        }
    }

    @discardableResult
    func commitCustomNodeGroupMutation(
        actionDescription: String,
        mutate: (inout [CustomNodeGroup]) -> Void
    ) async -> Bool {
        guard beginRuleChange() else { return false }
        defer { isApplyingRuleSets = false }

        guard let sub = currentSubscription(),
              let index = selectedIndex,
              profiles.indices.contains(index),
              sub.profileID == profiles[index].id else {
            showError(NSError.user("请先选择该订阅的配置"))
            return false
        }

        let previousGroups = customNodeGroups
        let previousManagedTags = Set(previousGroups.map(\.name))
        var updatedGroups = previousGroups
        mutate(&updatedGroups)

        var renamedTags: [String: String] = [:]
        let previousByID = Dictionary(uniqueKeysWithValues: previousGroups.map { ($0.id, $0) })
        for group in updatedGroups {
            if let old = previousByID[group.id] {
                let oldName = old.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let newName = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !oldName.isEmpty, !newName.isEmpty, oldName != newName {
                    renamedTags[oldName] = newName
                }
            }
        }

        let previousCustomRules = customRules
        let previousRuleSets = store.loadRuleSets(for: sub.id).valid
        let rewriteResult = NodeGroupProjector.rewriteReferences(
            renamedTags: renamedTags,
            subscriptionID: sub.id,
            customRules: previousCustomRules,
            ruleSets: previousRuleSets
        )
        let changedRuleSets = zip(previousRuleSets, rewriteResult.ruleSets).filter { $0.0 != $0.1 }

        let previousEditor = editor.string
        do {
            try ensureRuleBase(for: sub)
            guard let currentConfig = parseConfigObject(from: previousEditor) else {
                throw NSError.user("当前配置不是有效 JSON")
            }
            let groupProjection = NodeGroupProjector.project(
                config: currentConfig,
                customGroups: updatedGroups,
                managedTags: previousManagedTags,
                renamedTags: renamedTags
            )
            let intermediateText = try renderConfig(groupProjection.config)
            let mergedConfig = try applyCustomRules(
                to: intermediateText,
                subscriptionID: sub.id,
                customRulesOverride: rewriteResult.customRules,
                ruleSetsOverride: rewriteResult.ruleSets
            )
            let candidateText = try renderConfig(mergedConfig)

            try store.saveCustomNodeGroups(updatedGroups, for: sub.id)
            customNodeGroups = updatedGroups

            var savedRuleSets: [CustomRuleSet] = []
            do {
                if rewriteResult.updatedRuleCount > 0 {
                    customRules = rewriteResult.customRules
                    store.saveCustomRules(customRules)
                }
                for (originalSet, updatedSet) in changedRuleSets {
                    try store.saveRuleSet(updatedSet)
                    savedRuleSets.append(originalSet)
                }
                try await commitRuleConfig(candidateText, previous: previousEditor)
            } catch {
                customNodeGroups = previousGroups
                try? store.saveCustomNodeGroups(previousGroups, for: sub.id)
                if rewriteResult.updatedRuleCount > 0 {
                    customRules = previousCustomRules
                    store.saveCustomRules(previousCustomRules)
                }
                for originalSet in savedRuleSets {
                    try? store.saveRuleSet(originalSet)
                }
                loadRuleSetsForCurrentSubscription()
                throw error
            }

            if rewriteResult.updatedRuleSetCount > 0 {
                loadRuleSetsForCurrentSubscription()
            }
            refreshNodesFromEditor()
            refreshRulesFromEditor()

            var toastText = actionDescription
            if rewriteResult.totalUpdatedCount > 0 {
                toastText += "（已同步更新 \(rewriteResult.totalUpdatedCount) 条关联规则/规则集）"
            }
            if !groupProjection.unmatchedGroupNames.isEmpty {
                let names = groupProjection.unmatchedGroupNames.joined(separator: "、")
                appendLog("[节点组] \(toastText)（\(names) 当前匹配 0 个节点，暂未写入出站）\n")
            } else {
                appendLog("[节点组] \(toastText)\n")
            }
            showToast(toastText, style: .success)
            return true
        } catch {
            showError(error)
            refreshNodesFromEditor()
            return false
        }
    }
}
