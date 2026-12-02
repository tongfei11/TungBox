import AppKit
import XCTest
@testable import TungBox

/// Only constructs individual cells, never a controller or running application.
final class RuleTableCellTests: XCTestCase {
    private func rule(isSet: Bool, enabled: Bool = true, error: String? = nil, strategyError: String? = nil) -> RuleInfo {
        .init(customRuleID: isSet ? nil : UUID(), enabled: enabled, id: "1", type: isSet ? "规则集" : "DOMAIN",
              value: "warning-demo.invalid", strategy: "旧节点", count: "0", note: error ?? "测试", isSection: false,
              ruleSetID: isSet ? UUID() : nil, referenceError: error, strategyReferenceError: strategyError)
    }

    func testMenuOffersEnableForInvalidReferencesRegardlessOfSavedPreference() {
        for isSet in [false, true] {
            for enabled in [false, true] {
                let invalid = rule(isSet: isSet, enabled: enabled, error: "出站不存在：旧节点")
                XCTAssertFalse(invalid.isEffectivelyEnabled)
                XCTAssertEqual(invalid.enableActionTitle, "启用")
                XCTAssertEqual(invalid.enabled, enabled)
                let valid = rule(isSet: isSet, enabled: enabled)
                XCTAssertEqual(valid.isEffectivelyEnabled, enabled)
                XCTAssertEqual(valid.enableActionTitle, enabled ? "停用" : "启用")
            }
        }
    }

    @MainActor
    func testMissingNodeShowsOrangeWarningAndStrategyForBothRuleKinds() throws {
        let error = "出站不存在：旧节点"
        let previousTheme = MD3.isDark
        defer { MD3.isDark = previousTheme }
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            MD3.isDark = appearanceName == .darkAqua
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            appearance.performAsCurrentDrawingAppearance {
                for isSet in [false, true] {
                    for enabled in [false, true] {
                        let row = rule(isSet: isSet, enabled: enabled, error: error, strategyError: error)
                        var configuredCheckbox = false
                        let status = RuleTableCell.make(for: row, columnID: "enabled") { _, _ in configuredCheckbox = true }
                        guard let mark = status.subviews.first as? NSTextField else {
                            XCTFail("警告状态缺少文本标记")
                            return
                        }
                        XCTAssertEqual(mark.stringValue, "⚠")
                        XCTAssertEqual(mark.textColor, MD3.warning)
                        XCTAssertEqual(mark.toolTip, error + (enabled ? "" : "（规则已停用）"))
                        XCTAssertFalse(configuredCheckbox, "警告应独立于复选框")
                        let strategy = RuleTableCell.make(for: row, columnID: "strategy")
                        guard let label = strategy.subviews.first as? NSTextField else {
                            XCTFail("策略单元格缺少节点名称")
                            return
                        }
                        XCTAssertEqual(label.stringValue, "旧节点")
                        XCTAssertEqual(label.textColor, MD3.warning)
                        XCTAssertEqual(label.toolTip, error)
                    }
                }
            }
        }
    }

    @MainActor
    func testRuleSetReferenceWarningLeavesValidStrategyNeutral() throws {
        for isSet in [false, true] {
            let row = rule(isSet: isSet, error: "规则集引用不存在：removed")
            let mark = try XCTUnwrap(RuleTableCell.make(for: row, columnID: "enabled").subviews.first as? NSTextField)
            XCTAssertEqual(mark.stringValue, "⚠")
            XCTAssertEqual(mark.textColor, MD3.warning)
            let strategy = try XCTUnwrap(RuleTableCell.make(for: row, columnID: "strategy").subviews.first as? NSTextField)
            XCTAssertEqual(strategy.textColor, MD3.onSurface)
            XCTAssertEqual(strategy.toolTip, "旧节点", "正常策略也能悬停查看完整节点名称")
        }
    }

    @MainActor
    func testValidRulesKeepCheckboxActionsAndEnabledDisabledMarks() throws {
        for enabled in [true, false] {
            let custom = rule(isSet: false, enabled: enabled)
            var configuredID: UUID?
            let cell = RuleTableCell.make(for: custom, columnID: "enabled") { button, id in
                configuredID = id
                button.tag = 7
            }
            let checkbox = try XCTUnwrap(cell.subviews.first as? MD3Checkbox)
            XCTAssertEqual(checkbox.state, enabled ? .on : .off)
            XCTAssertTrue(checkbox.isEnabled)
            XCTAssertEqual(checkbox.tag, 7)
            XCTAssertEqual(configuredID, custom.customRuleID)
            let set = rule(isSet: true, enabled: enabled)
            let mark = try XCTUnwrap(RuleTableCell.make(for: set, columnID: "enabled").subviews.first as? NSTextField)
            XCTAssertEqual(mark.stringValue, enabled ? "●" : "○")
            XCTAssertEqual(mark.textColor, enabled ? MD3.primary : MD3.onSurfaceVariant)
        }
    }

    @MainActor
    func testCollapsibleRuleSetRowShowsChevronAndReusesCells() throws {
        let collapsed = RuleInfo(
            customRuleID: nil, enabled: true, id: "1", type: "RULE-SET",
            value: "geosite-cn", strategy: "DIRECT", count: "0",
            note: "已缓存 · 点击展开", isSection: false,
            ruleSetCacheTag: "geosite-cn", ruleSetExpansionKey: "规则集:geosite-cn", isRuleSetExpanded: false
        )
        let expanded = RuleInfo(
            customRuleID: nil, enabled: true, id: "1", type: "RULE-SET",
            value: "geosite-cn", strategy: "DIRECT", count: "0",
            note: "已展开（10 条）· 点击收起", isSection: false,
            ruleSetCacheTag: "geosite-cn", ruleSetExpansionKey: "规则集:geosite-cn", isRuleSetExpanded: true
        )

        let collapsedCell = RuleTableCell.make(for: collapsed, columnID: "enabled")
        let collapsedIcon = try XCTUnwrap(collapsedCell.subviews.first as? NSImageView)
        XCTAssertEqual(collapsedIcon.toolTip, "点击展开规则集内容")

        let expandedCell = RuleTableCell.make(for: expanded, columnID: "enabled")
        let expandedIcon = try XCTUnwrap(expandedCell.subviews.first as? NSImageView)
        XCTAssertEqual(expandedIcon.toolTip, "点击收起规则集内容")

        let tableView = NSTableView(frame: NSRect(x: 0, y: 0, width: 640, height: 220))
        for col in RuleTableLayout.columns {
            tableView.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.id)))
        }
        let dataSource = ReusableRuleTableStub(rows: [collapsed])
        tableView.dataSource = dataSource
        tableView.delegate = dataSource

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 220),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = tableView
        tableView.reloadData()
        tableView.layoutSubtreeIfNeeded()

        let firstValueCell = try XCTUnwrap(tableView.view(atColumn: 3, row: 0, makeIfNecessary: false))
        let firstLabel = try XCTUnwrap(firstValueCell.subviews.first as? NSTextField)
        XCTAssertEqual(firstLabel.stringValue, "geosite-cn")

        // Moving the row out returns its cell view to AppKit's reuse queue for subsequent rows.
        dataSource.rows = []
        tableView.removeRows(at: IndexSet(integer: 0), withAnimation: [])
        dataSource.rows = [
            RuleInfo(customRuleID: nil, enabled: true, id: "2", type: "DOMAIN",
                     value: "reused.example", strategy: "Proxy", count: "0", note: "测试", isSection: false)
        ]
        tableView.insertRows(at: IndexSet(integer: 0), withAnimation: [])
        tableView.layoutSubtreeIfNeeded()

        let reusedValueCell = try XCTUnwrap(tableView.view(atColumn: 3, row: 0, makeIfNecessary: false))
        XCTAssertTrue(reusedValueCell === firstValueCell, "Cell view should be recycled via RuleTableCell.dequeueOrMake")
        let reusedLabel = try XCTUnwrap(reusedValueCell.subviews.first as? NSTextField)
        XCTAssertEqual(reusedLabel.stringValue, "reused.example")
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
}

@MainActor
private final class ReusableRuleTableStub: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var rows: [RuleInfo]

    init(rows: [RuleInfo]) {
        self.rows = rows
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let columnID = tableColumn?.identifier.rawValue else { return nil }
        return RuleTableCell.dequeueOrMake(in: tableView, for: rows[row], columnID: columnID)
    }
}
