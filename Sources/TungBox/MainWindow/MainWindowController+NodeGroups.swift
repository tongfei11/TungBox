import AppKit
import Foundation

@MainActor
final class CustomNodeGroupDialogContext {
    let existing: CustomNodeGroup?
    let nameField: MD3TextField
    let presetPopup: MD3PopUpButton
    let matchModeControl: MD3SegmentedControl
    let keywordsField: MD3TextField
    let excludeField: MD3TextField
    let regexCheckbox: MD3Checkbox
    let previewLabel: NSTextField
    let keywordContainer: NSView
    let manualContainer: NSView
    let manualCountLabel: NSTextField
    let manualCheckboxes: [(tag: String, checkbox: MD3Checkbox)]
    let modeSlotStack: NSStackView
    var observers: [NSObjectProtocol] = []

    func cleanupObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    init(
        existing: CustomNodeGroup?,
        nameField: MD3TextField,
        presetPopup: MD3PopUpButton,
        matchModeControl: MD3SegmentedControl,
        keywordsField: MD3TextField,
        excludeField: MD3TextField,
        regexCheckbox: MD3Checkbox,
        previewLabel: NSTextField,
        keywordContainer: NSView,
        manualContainer: NSView,
        manualCountLabel: NSTextField,
        manualCheckboxes: [(tag: String, checkbox: MD3Checkbox)],
        modeSlotStack: NSStackView
    ) {
        self.existing = existing
        self.nameField = nameField
        self.presetPopup = presetPopup
        self.matchModeControl = matchModeControl
        self.keywordsField = keywordsField
        self.excludeField = excludeField
        self.regexCheckbox = regexCheckbox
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

        let presetPopup = MD3PopUpButton()
        presetPopup.translatesAutoresizingMaskIntoConstraints = false
        presetPopup.heightAnchor.constraint(equalToConstant: 36).isActive = true
        presetPopup.addItem(withTitle: "选择常见国家/地区模板快速填充…")
        for preset in CountryFlagHelper.regionPresets {
            presetPopup.addItem(withTitle: "\(preset.name)  (\(preset.keywords.prefix(3).joined(separator: ", ")))")
        }
        presetPopup.target = self
        presetPopup.action = #selector(customNodeGroupPresetSelected(_:))

        let nameField = MD3TextField()
        nameField.stringValue = existing?.name ?? ""
        nameField.placeholderString = "例如 🇺🇸 美国 / 🇯🇵 日本 / AI 专用"
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let matchModeControl = MD3SegmentedControl()
        matchModeControl.items = ["关键词自动匹配", "手动勾选节点"]
        matchModeControl.selectedSegment = (existing?.matchMode == .manual) ? 1 : 0
        matchModeControl.target = self
        matchModeControl.action = #selector(customNodeGroupMatchModeChanged)
        matchModeControl.translatesAutoresizingMaskIntoConstraints = false
        matchModeControl.heightAnchor.constraint(equalToConstant: 34).isActive = true

        // Keyword mode fields
        let initialUseRegex = existing?.useRegex ?? false
        let keywordsField = MD3TextField()
        keywordsField.stringValue = existing.map { $0.useRegex ? $0.keywords.joined(separator: "\n") : $0.keywords.joined(separator: ", ") } ?? ""
        keywordsField.translatesAutoresizingMaskIntoConstraints = false
        keywordsField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        keywordsField.target = self
        keywordsField.action = #selector(customNodeGroupKeywordsChanged)

        let excludeField = MD3TextField()
        excludeField.stringValue = existing.map { $0.useRegex ? $0.excludeKeywords.joined(separator: "\n") : $0.excludeKeywords.joined(separator: ", ") } ?? ""
        excludeField.translatesAutoresizingMaskIntoConstraints = false
        excludeField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        excludeField.target = self
        excludeField.action = #selector(customNodeGroupKeywordsChanged)

        let regexCheckbox = MD3Checkbox()
        regexCheckbox.title = "使用正则表达式匹配（不区分大小写）"
        regexCheckbox.isChecked = initialUseRegex
        regexCheckbox.target = self
        regexCheckbox.action = #selector(customNodeGroupRegexToggled)

        let previewLabel = NSTextField(labelWithString: "")
        previewLabel.font = .systemFont(ofSize: 11.5)
        previewLabel.textColor = MD3.onSurfaceVariant
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.maximumNumberOfLines = 2
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        registerThemeObserver { [weak previewLabel] in previewLabel?.textColor = MD3.onSurfaceVariant }

        let keywordHint = NSTextField(labelWithString: "刷新订阅（含定时刷新）时会自动按规则重新匹配最新节点。")
        keywordHint.font = .systemFont(ofSize: 11)
        keywordHint.textColor = MD3.onSurfaceVariant
        keywordHint.translatesAutoresizingMaskIntoConstraints = false

        let keywordStack = NSStackView(views: [
            sectionLabel("包含关键词 / 正则"), keywordsField,
            sectionLabel("排除关键词 / 正则（可选）"), excludeField,
            regexCheckbox,
            previewLabel,
            keywordHint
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

        // Manual mode checklist
        let selectedManualSet = Set(existing?.manualNodes ?? [])
        let manualListStack = NSStackView()
        manualListStack.orientation = .vertical
        manualListStack.alignment = .leading
        manualListStack.spacing = 4
        manualListStack.translatesAutoresizingMaskIntoConstraints = false

        var manualCheckboxes: [(tag: String, checkbox: MD3Checkbox)] = []
        for node in nodes {
            let cb = MD3Checkbox()
            cb.title = node.tag
            cb.isChecked = selectedManualSet.contains(node.tag)
            cb.target = self
            cb.action = #selector(customNodeGroupManualCheckboxToggled)
            manualListStack.addArrangedSubview(cb)
            manualCheckboxes.append((node.tag, cb))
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
            manualListStack.leadingAnchor.constraint(equalTo: manualDoc.leadingAnchor, constant: 8),
            manualListStack.trailingAnchor.constraint(equalTo: manualDoc.trailingAnchor, constant: -8),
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
        manualScroll.heightAnchor.constraint(equalToConstant: 150).isActive = true

        let manualCountLabel = NSTextField(labelWithString: "")
        manualCountLabel.font = .systemFont(ofSize: 11.5)
        manualCountLabel.textColor = MD3.onSurfaceVariant
        manualCountLabel.translatesAutoresizingMaskIntoConstraints = false

        let manualStack = NSStackView(views: [sectionLabel("勾选节点"), manualScroll, manualCountLabel])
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
            presetPopup: presetPopup,
            matchModeControl: matchModeControl,
            keywordsField: keywordsField,
            excludeField: excludeField,
            regexCheckbox: regexCheckbox,
            previewLabel: previewLabel,
            keywordContainer: keywordContainer,
            manualContainer: manualContainer,
            manualCountLabel: manualCountLabel,
            manualCheckboxes: manualCheckboxes,
            modeSlotStack: modeSlotStack
        )
        customNodeGroupDialogContext = ctx
        updateCustomNodeGroupFieldPlaceholders()

        let activeModeView = (existing?.matchMode == .manual) ? manualContainer : keywordContainer
        modeSlotStack.addArrangedSubview(activeModeView)
        activeModeView.widthAnchor.constraint(equalTo: modeSlotStack.widthAnchor).isActive = true

        let stack = NSStackView(views: [
            sectionLabel("快速模板（可选）"), presetPopup,
            sectionLabel("分组名称"), nameField,
            sectionLabel("节点匹配方式"), matchModeControl,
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
            container.widthAnchor.constraint(equalToConstant: 460),
            presetPopup.widthAnchor.constraint(equalTo: stack.widthAnchor),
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
            title: isEditing ? "编辑节点组" : "新建自定义节点组",
            message: isEditing
                ? "修改后点击保存即可更新并重新生成配置。"
                : "自定义节点组支持组内自动选择或手动切换单个节点，可在节点页直接选用或在规则分流中引用。",
            customView: container,
            confirmTitle: isEditing ? "保存" : "创建"
        )
        dialog.window?.initialFirstResponder = nameField

        dialog.onConfirm = { [weak self, weak dialog] in
            guard let self, let ctx = self.customNodeGroupDialogContext else { return }
            let name = ctx.nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchMode: NodeGroupMatchMode = ctx.matchModeControl.selectedSegment == 1 ? .manual : .keyword
            let useRegex = matchMode == .keyword && ctx.regexCheckbox.isChecked
            let keywords = NodeGroupProjector.parsePatterns(ctx.keywordsField.stringValue, useRegex: useRegex)
            let excludes = NodeGroupProjector.parsePatterns(ctx.excludeField.stringValue, useRegex: useRegex)
            let manualNodes = ctx.manualCheckboxes.filter { $0.checkbox.isChecked }.map(\.tag)

            Task { @MainActor in
                let ok = await self.saveCustomNodeGroupFromDialog(
                    existing: ctx.existing,
                    name: name,
                    type: .selector,
                    matchMode: matchMode,
                    keywords: keywords,
                    excludeKeywords: excludes,
                    useRegex: useRegex,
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

    @objc private func customNodeGroupPresetSelected(_ sender: MD3PopUpButton) {
        guard let ctx = customNodeGroupDialogContext else { return }
        let idx = sender.indexOfSelectedItem - 1
        guard CountryFlagHelper.regionPresets.indices.contains(idx) else { return }
        let preset = CountryFlagHelper.regionPresets[idx]
        ctx.nameField.stringValue = preset.name
        if ctx.regexCheckbox.isChecked {
            ctx.keywordsField.stringValue = preset.keywords
                .map(NSRegularExpression.escapedPattern(for:))
                .joined(separator: "|")
        } else {
            ctx.keywordsField.stringValue = preset.keywords.joined(separator: ", ")
        }
        if ctx.matchModeControl.selectedSegment != 0 {
            ctx.matchModeControl.selectedSegment = 0
            customNodeGroupMatchModeChanged()
        }
        updateCustomNodeGroupPreview()
    }

    @objc private func customNodeGroupRegexToggled() {
        updateCustomNodeGroupFieldPlaceholders()
        updateCustomNodeGroupPreview()
    }

    private func updateCustomNodeGroupFieldPlaceholders() {
        guard let ctx = customNodeGroupDialogContext else { return }
        if ctx.regexCheckbox.isChecked {
            ctx.keywordsField.placeholderString = "输入正则表达式，如 (HK|香港)(?!.*倍率)"
            ctx.excludeField.placeholderString = "可选，排除匹配此正则的节点，如 (倍率|过期|官网)"
        } else {
            ctx.keywordsField.placeholderString = "用逗号分隔，如 美国, US, United States"
            ctx.excludeField.placeholderString = "可选，排除包含这些词的节点，如 倍率, 家宽"
        }
    }

    @objc private func customNodeGroupMatchModeChanged() {
        guard let ctx = customNodeGroupDialogContext else { return }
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
        let useRegex = ctx.regexCheckbox.isChecked
        let keywords = NodeGroupProjector.parsePatterns(ctx.keywordsField.stringValue, useRegex: useRegex)
        let excludes = NodeGroupProjector.parsePatterns(ctx.excludeField.stringValue, useRegex: useRegex)
        if keywords.isEmpty {
            ctx.previewLabel.stringValue = useRegex ? "请输入正则表达式以预览匹配到的节点" : "请输入关键词以预览匹配到的节点"
            ctx.previewLabel.textColor = MD3.onSurfaceVariant
            return
        }
        let probe = CustomNodeGroup(
            subscriptionID: currentSubscription()?.id ?? UUID(),
            name: "preview",
            matchMode: .keyword,
            keywords: keywords,
            excludeKeywords: excludes,
            useRegex: useRegex
        )
        let matched: [String]
        do {
            matched = try NodeGroupProjector.matchingNodeTagsOrThrow(for: probe, in: nodes.map(\.tag))
        } catch {
            ctx.previewLabel.stringValue = error.localizedDescription
            ctx.previewLabel.textColor = MD3.error
            return
        }
        if matched.isEmpty {
            ctx.previewLabel.stringValue = "当前订阅暂无匹配节点（仍可保存，后续订阅刷新匹配到后自动生效）"
            ctx.previewLabel.textColor = MD3.warning
        } else {
            let sample = matched.prefix(4).joined(separator: "、")
            let suffix = matched.count > 4 ? " 等" : ""
            ctx.previewLabel.stringValue = "当前匹配 \(matched.count) 个节点：\(sample)\(suffix)"
            ctx.previewLabel.textColor = MD3.primary
        }
    }

    private func updateCustomNodeGroupManualCount() {
        guard let ctx = customNodeGroupDialogContext else { return }
        let count = ctx.manualCheckboxes.filter { $0.checkbox.isChecked }.count
        ctx.manualCountLabel.stringValue = "已选择 \(count) / \(ctx.manualCheckboxes.count) 个节点"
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
