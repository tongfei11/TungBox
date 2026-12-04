import AppKit

/// Builds and recycles rule table cells without requiring a running window or controller.
@MainActor
enum RuleTableCell {
    private enum CellKind {
        case statusText
        case checkbox
        case icon
        case typePill
        case strategyPill
        case text

        var identifier: NSUserInterfaceItemIdentifier {
            switch self {
            case .statusText: return NSUserInterfaceItemIdentifier("RuleCell-statusText")
            case .checkbox: return NSUserInterfaceItemIdentifier("RuleCell-checkbox")
            case .icon: return NSUserInterfaceItemIdentifier("RuleCell-icon")
            case .typePill: return NSUserInterfaceItemIdentifier("RuleCell-typePill")
            case .strategyPill: return NSUserInterfaceItemIdentifier("RuleCell-strategyPill")
            case .text: return NSUserInterfaceItemIdentifier("RuleCell-text")
            }
        }
    }

    private static func cellKind(for rule: RuleInfo, columnID: String) -> CellKind {
        if columnID == "enabled" && !rule.isSection && (rule.referenceError != nil || rule.ruleSetID != nil || rule.ruleSetInvalidURL != nil) {
            return .statusText
        }
        if columnID == "enabled" && !rule.isSection && rule.ruleSetExpansionKey != nil {
            return .icon
        }
        if columnID == "enabled" && !rule.isSection {
            return .checkbox
        }
        if columnID == "enabled" && rule.isSection {
            return .icon
        }
        if columnID == "type" && !rule.isSection && !rule.type.isEmpty {
            return .typePill
        }
        if columnID == "strategy" && !rule.isSection && !rule.strategy.isEmpty {
            return .strategyPill
        }
        return .text
    }

    static func dequeueOrMake(
        in tableView: NSTableView,
        for rule: RuleInfo,
        columnID: String,
        configureCheckbox: (MD3Checkbox, UUID) -> Void = { _, _ in }
    ) -> NSView {
        let kind = cellKind(for: rule, columnID: columnID)
        let id = kind.identifier
        if let existing = tableView.makeView(withIdentifier: id, owner: nil) as? RuleReusableCellView {
            existing.configure(with: rule, columnID: columnID, configureCheckbox: configureCheckbox)
            return existing
        }
        let created = makeCell(kind: kind)
        created.identifier = id
        created.configure(with: rule, columnID: columnID, configureCheckbox: configureCheckbox)
        return created
    }

    static func make(for rule: RuleInfo, columnID: String, configureCheckbox: (MD3Checkbox, UUID) -> Void = { _, _ in }) -> NSView {
        let kind = cellKind(for: rule, columnID: columnID)
        let cell = makeCell(kind: kind)
        cell.identifier = kind.identifier
        cell.configure(with: rule, columnID: columnID, configureCheckbox: configureCheckbox)
        return cell
    }

    private static func makeCell(kind: CellKind) -> RuleReusableCellView {
        switch kind {
        case .statusText: return RuleStatusTextCellView()
        case .checkbox: return RuleCheckboxCellView()
        case .icon: return RuleIconCellView()
        case .typePill: return RulePillCellView(isStrategy: false)
        case .strategyPill: return RulePillCellView(isStrategy: true)
        case .text: return RuleTextCellView()
        }
    }
}

@MainActor
private protocol RuleReusableCellView: NSView {
    func configure(with rule: RuleInfo, columnID: String, configureCheckbox: (MD3Checkbox, UUID) -> Void)
}

@MainActor
private final class RuleStatusTextCellView: NSView, RuleReusableCellView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: 13)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with rule: RuleInfo, columnID: String, configureCheckbox: (MD3Checkbox, UUID) -> Void) {
        let mark = rule.referenceError != nil || rule.ruleSetInvalidURL != nil ? "⚠" : (rule.enabled ? "●" : "○")
        label.stringValue = mark
        label.textColor = rule.referenceError != nil ? MD3.warning :
            (rule.ruleSetInvalidURL != nil ? .systemRed : (rule.enabled ? MD3.primary : MD3.onSurfaceVariant))
        label.toolTip = rule.referenceError.map { $0 + (rule.enabled ? "" : "（规则已停用）") } ?? rule.note
    }
}

@MainActor
private final class RuleCheckboxCellView: NSView, RuleReusableCellView {
    private let button = MD3Checkbox(checkboxWithTitle: "", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with rule: RuleInfo, columnID: String, configureCheckbox: (MD3Checkbox, UUID) -> Void) {
        button.target = nil
        button.action = nil
        button.tag = -1
        button.state = rule.enabled ? .on : .off
        button.isEnabled = rule.customRuleID != nil
        if let ruleID = rule.customRuleID {
            configureCheckbox(button, ruleID)
        }
    }
}

@MainActor
private final class RuleIconCellView: NSView, RuleReusableCellView {
    private let imageView = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 12),
            imageView.heightAnchor.constraint(equalToConstant: 12)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with rule: RuleInfo, columnID: String, configureCheckbox: (MD3Checkbox, UUID) -> Void) {
        let isCollapsibleRow = !rule.isSection && rule.ruleSetExpansionKey != nil
        let symbolName = (rule.isSection || rule.isRuleSetExpanded) ? "chevron.down" : "chevron.right"
        if let chevron = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            chevron.isTemplate = true
            imageView.image = chevron
        } else {
            imageView.image = nil
        }
        imageView.contentTintColor = isCollapsibleRow ? MD3.primary : MD3.onSurfaceVariant
        let tip = isCollapsibleRow ? (rule.isRuleSetExpanded ? "点击收起规则集内容" : "点击展开规则集内容") : nil
        imageView.toolTip = tip
        self.toolTip = tip
    }
}

@MainActor
private final class RulePillCellView: NSView, RuleReusableCellView {
    private let isStrategy: Bool
    private let label = CenteredPillLabel(labelWithString: "")

    init(isStrategy: Bool) {
        self.isStrategy = isStrategy
        super.init(frame: .zero)
        label.font = isStrategy ? .systemFont(ofSize: 11, weight: .semibold) : .monospacedSystemFont(ofSize: 11, weight: .semibold)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.wantsLayer = true
        label.layer?.cornerRadius = isStrategy ? 11 : 6
        label.layer?.borderWidth = 1
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.heightAnchor.constraint(equalToConstant: 22),
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: isStrategy ? 50 : 54)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with rule: RuleInfo, columnID: String, configureCheckbox: (MD3Checkbox, UUID) -> Void) {
        if isStrategy {
            label.stringValue = rule.strategy
            label.toolTip = rule.strategyReferenceError ?? rule.strategy
            if rule.strategyReferenceError != nil {
                label.textColor = MD3.warning
                label.layer?.backgroundColor = MD3.warning.withAlphaComponent(0.15).cgColor
                label.layer?.borderColor = MD3.warning.withAlphaComponent(0.4).cgColor
            } else if rule.strategy.uppercased() == "DIRECT" {
                label.textColor = MD3.onSurface
                label.layer?.backgroundColor = MD3.successContainer.cgColor
                label.layer?.borderColor = MD3.success.withAlphaComponent(0.3).cgColor
            } else if rule.strategy.uppercased() == "REJECT" {
                label.textColor = MD3.onSurface
                label.layer?.backgroundColor = MD3.errorContainer.cgColor
                label.layer?.borderColor = MD3.error.withAlphaComponent(0.3).cgColor
            } else {
                label.textColor = MD3.onSurface
                label.layer?.backgroundColor = MD3.primary.withAlphaComponent(0.16).cgColor
                label.layer?.borderColor = MD3.primary.withAlphaComponent(0.35).cgColor
            }
        } else {
            label.stringValue = rule.type
            label.toolTip = rule.type
            if rule.type == "规则集" {
                label.textColor = MD3.primary
                label.layer?.backgroundColor = MD3.primary.withAlphaComponent(0.18).cgColor
                label.layer?.borderColor = MD3.primary.withAlphaComponent(0.4).cgColor
            } else {
                label.textColor = MD3.onSurface
                label.layer?.backgroundColor = MD3.surfaceContainerHighest.withAlphaComponent(0.45).cgColor
                label.layer?.borderColor = MD3.outlineVariant.withAlphaComponent(0.3).cgColor
            }
        }
    }
}

@MainActor
private final class RuleTextCellView: NSView, RuleReusableCellView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with rule: RuleInfo, columnID: String, configureCheckbox: (MD3Checkbox, UUID) -> Void) {
        let text: String
        switch columnID {
        case "enabled": text = rule.isSection ? "#" : ""
        case "id": text = rule.id
        case "type": text = rule.type
        case "value": text = rule.value
        case "strategy": text = rule.strategy
        case "count": text = rule.count
        case "note": text = rule.note
        default: text = ""
        }

        label.stringValue = text
        label.font = rule.isSection ? .systemFont(ofSize: 13, weight: .bold) : .systemFont(ofSize: 12)
        label.textColor = columnID == "strategy" && rule.strategyReferenceError != nil ? MD3.warning :
            (rule.isSection ? MD3.onSurface : (columnID == "id" || columnID == "count" ? MD3.onSurfaceVariant : MD3.onSurface))
        label.toolTip = (columnID == "strategy" ? rule.strategyReferenceError : rule.referenceError) ?? text
    }
}
