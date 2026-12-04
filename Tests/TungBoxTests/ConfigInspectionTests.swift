import Foundation
import XCTest
@testable import TungBox

/// 只验证配置展示数据，不创建控制器，不读取本地规则集或执行系统操作。
final class ConfigInspectionTests: XCTestCase {
    private func rows(_ text: String, context: ConfigInspection.RuleContext = .init()) throws -> [RuleInfo] {
        ConfigInspection.ruleRows(in: try parseJSONObject(text), context: context)
    }
    private func records(_ rows: [RuleInfo]) -> [[String]] {
        rows.filter { !$0.isSection }.map { [$0.id, $0.type, $0.value, $0.strategy, $0.note, $0.count, $0.enabled ? "on" : "off"] }
    }
    private func customRule(_ type: String = "DOMAIN", value: String = "custom.test", strategy: String = "Proxy", enabled: Bool = true, note: String = "") -> CustomRule {
        .init(id: UUID(), subscriptionID: UUID(), type: type, value: value, strategy: strategy,
              note: note, enabled: enabled, createdAt: Date(timeIntervalSince1970: 0))
    }
    private func ruleSet(_ name: String, outbound: String = "DIRECT", enabled: Bool = true, rules: [RuleSetEntry] = []) -> CustomRuleSet {
        .init(id: UUID(), subscriptionID: UUID(), name: name, outbound: outbound, rules: rules,
              enabled: enabled, createdAt: Date(timeIntervalSince1970: 0))
    }

    func testNodesPreserveOrderFallbackTypesAndDisplayFields() {
        let text = #"""
        {"outbounds":[{"type":"DIRECT","tag":"hide"},{"type":"block"},{"type":"dns"},
          {"type":"selector"},{"type":"URLTEST"},{"type":"url-test"},
          {"type":"trojan","tag":"节点二","server":"host.test","server_port":443,"transport":{"type":"ws"},"network":"TCP","tls":{"enabled":true}},
          {"type":"HYSTERIA2","tag":"节点一","server":"2001:db8::1","server_port":"8443","network":"tcp"},
          {"type":"fallback","tag":"兼容分组"},{"server":123},{"type":"custom","tag":"","network":"udp"}]}
        """#
        let nodes = ConfigInspection.parseNodes(from: text)
        XCTAssertEqual(nodes.map(\.tag), ["节点二", "节点一", "兼容分组", "unknown", ""])
        XCTAssertEqual(nodes.map(\.type), ["trojan", "HYSTERIA2", "fallback", "unknown", "custom"])
        XCTAssertEqual(nodes.map(\.server), ["host.test:443", "2001:db8::1:8443", "", "123", ""])
        XCTAssertEqual(nodes.map(\.delay), Array(repeating: "未测试", count: 5))
        XCTAssertEqual(nodes.map(\.transport), ["ws", "", "", "", ""])
        XCTAssertEqual(nodes.map(\.supportsUDP), [false, true, true, true, true])
        XCTAssertEqual(nodes.map(\.tls), [true, false, false, false, false])
    }

    func testGroupsPreserveMembersDefaultsAndMissingTagPolicy() {
        let text = #"""
        {"outbounds":[{"type":"selector","tag":"manual","outbounds":["b","a","b"],"default":"missing"},
          {"type":"URL-TEST","tag":"auto","outbounds":["a","b"]},
          {"type":"fallback","tag":"fallback","outbounds":["direct"]},
          {"type":"urltest","tag":"empty"},{"type":"selector","outbounds":["a"]},
          {"type":"trojan","tag":"a"},{"type":"trojan","tag":"b"}]}
        """#
        let groups = ConfigInspection.parseNodeGroups(from: text)
        XCTAssertEqual(groups.map(\.tag), ["manual", "auto", "fallback", "empty"])
        XCTAssertEqual(groups.map(\.type), ["selector", "url-test", "fallback", "urltest"])
        XCTAssertEqual(groups.map(\.members), [["b", "a", "b"], ["a", "b"], ["direct"], []])
        XCTAssertEqual(groups.map(\.current), ["missing", "a", "direct", ""])
        let synthetic = ConfigInspection.parseNodeGroups(from: #"{"outbounds":[{"type":"trojan","tag":"b"},{"type":"vmess","tag":"a"}]}"#)
        XCTAssertEqual(synthetic.map(\.tag), ["节点选择"])
        XCTAssertEqual(synthetic.first?.members, ["b", "a"])
        XCTAssertEqual(synthetic.first?.current, "b")
        XCTAssertTrue(ConfigInspection.parseNodeGroups(from: #"{"outbounds":[{"type":"direct"}]}"#).isEmpty)
    }

    func testUnreadableAndMalformedContainersKeepEmptyOrSectionFallbacks() {
        for text in ["invalid", "[]", "null", "{}", #"{"outbounds":"bad"}"#, #"{"outbounds":[{} , 1]}"#] {
            XCTAssertTrue(ConfigInspection.parseNodes(from: text).isEmpty, text)
            XCTAssertTrue(ConfigInspection.parseNodeGroups(from: text).isEmpty, text)
        }
        let invalid = ConfigInspection.ruleRows(in: nil)
        XCTAssertEqual(invalid.count, 1)
        XCTAssertEqual(invalid[0].value, "# 当前配置不是可读取的 JSON")
        XCTAssertTrue(invalid[0].isSection)
        XCTAssertFalse(invalid[0].enabled)
        XCTAssertEqual(ConfigInspection.buildRulesSummary(from: "invalid"), "当前配置不是可读取的 JSON。")
    }

    func testSummaryPreservesExactModeGroupRouteAndDNSDescriptions() {
        let text = #"""
        {"experimental":{"clash_api":{"default_mode":"Global"}},
         "outbounds":[{"tag":"自动选择","type":"urltest","outbounds":["b","a"],"interval":"3m","tolerance":50,"idle_timeout":"10m","interrupt_exist_connections":true},
          {"tag":"节点选择","type":"selector","outbounds":["自动选择","b"],"default":"b"},
          {"type":"direct","tag":"direct"},{"type":"trojan","tag":"b","server":"host.test","server_port":443}],
         "route":{"rule_set":[{"tag":"geo","format":"binary","update_interval":"1d","download_detour":"direct"}],
           "rules":[{"action":"sniff"},{"protocol":"dns","action":"hijack-dns"},{"clash_mode":"direct","outbound":"direct"},
                    {"rule_set":["geo","other"],"outbound":"b"},{"ip_cidr":"10.0.0.0/8","outbound":"direct"}],"final":"b"},
         "dns":{"rules":[{"clash_mode":"Global","server":"remote"},{"rule_set":"geo","server":"local"}],"final":"remote"}}
        """#
        let expected = """
        当前模式
          全局

        节点分组
          自动选择
            类型: urltest
            节点数: 2
            检测间隔: 3m
            容差: 50 ms
            空闲超时: 10m
            断线切换: 开启
            成员: b, a
          节点选择
            默认: b
            可选: 自动选择, b
          直连: direct
          订阅节点: 1 个
            - b  [trojan] host.test:443

        规则集
          - geo  binary, 更新 1d, 下载出站 direct

        分流规则
          1. sniff
          2. dns -> hijack-dns
          3. 模式 直连 -> direct
          4. 规则集 geo, other -> b
          5. IP 段 10.0.0.0/8 -> direct
          final -> b

        DNS 规则
          1. 模式 全局 -> remote
          2. 规则集 geo -> local
          final -> remote
        """
        XCTAssertEqual(ConfigInspection.buildRulesSummary(from: text), expected)
        XCTAssertEqual(ConfigInspection.modeDisplayName("unknown"), "规则")
        XCTAssertEqual(ConfigInspection.modeDisplayName("DIRECT"), "直连")
    }

    func testEmptyConfigSectionsAndDNSFinalWithoutRulesRemainUnchanged() throws {
        let empty = try rows(#"{"dns":{"final":"local"}}"#)
        XCTAssertEqual(empty.filter(\.isSection).map(\.value), ["# 自定义规则", "# 当前配置规则"])
        XCTAssertEqual(records(empty), [["1", "CUSTOM", "当前订阅还没有自定义规则", "未设置", "通过上方输入框添加", "0", "off"]])
        let summary = ConfigInspection.buildRulesSummary(from: "{}")
        XCTAssertTrue(summary.contains("未找到 自动选择 urltest 分组"))
        XCTAssertTrue(summary.contains("当前配置没有 route.rules"))
        XCTAssertTrue(summary.contains("当前配置没有 dns.rules"))
        XCTAssertTrue(summary.hasSuffix("  final -> 未设置"))
    }

    func testCustomRulesKeepIdentityDisabledStateAndHideExactGeneratedDuplicates() throws {
        let custom = customRule(enabled: false)
        let set = ruleSet("分流方案", rules: [.init(type: "DOMAIN-SUFFIX", value: "set.test")])
        let generated = RuleRouting.customRouteRule(type: custom.type, value: custom.value, strategy: custom.strategy)
        let generatedSet = RuleRouting.customRouteRule(type: "DOMAIN-SUFFIX", value: "set.test", strategy: "DIRECT")
        var extra = generated
        extra["future"] = true
        let context = ConfigInspection.RuleContext(customRules: [custom], ruleSets: [.init(ruleSet: set, referenceError: nil)], ruleSetApplyStatus: "已应用")
        let rows = ConfigInspection.ruleRows(in: ["outbounds": [["tag": TungBoxConfig.tagManual]], "route": ["rules": [generated, generatedSet, extra]]], context: context)
        let actual = rows.filter { !$0.isSection }
        XCTAssertEqual(actual.count, 3)
        XCTAssertEqual(actual[0].customRuleID, custom.id)
        XCTAssertFalse(actual[0].enabled)
        XCTAssertEqual(actual[0].strategy, "Proxy")
        XCTAssertEqual(actual[0].note, "自定义规则")
        XCTAssertEqual(actual[1].ruleSetID, set.id)
        XCTAssertEqual(actual[2].type, "ACTION")
        XCTAssertEqual(actual[2].strategy, "ROUTE")
        XCTAssertEqual(actual.map(\.id), ["1", "2", "3"])
    }

    func testRuleReferenceErrorsPreserveEnabledFlagsAndRestoreWhenFixed() throws {
        // Missing node keeps enabled flag, reports error, and clears once restored.
        let customMissing = customRule(strategy: "旧节点")
        let setMissing = ruleSet("节点已改名", outbound: "旧节点")
        let missingConfig: [String: Any] = ["outbounds": [["tag": "新节点", "type": "trojan"]]]
        let missingError = try XCTUnwrap(RuleRouting.referenceError(type: "LAN", value: "", strategy: setMissing.outbound, config: missingConfig))
        XCTAssertEqual(RuleRouting.outboundReferenceError(strategy: "旧节点", config: [:]), "出站不存在：旧节点")

        let rowsWithMissing = ConfigInspection.ruleRows(
            in: missingConfig,
            context: .init(customRules: [customMissing], ruleSets: [.init(ruleSet: setMissing, referenceError: missingError)])
        )
        let customRow = try XCTUnwrap(rowsWithMissing.first { $0.customRuleID == customMissing.id })
        let setRow = try XCTUnwrap(rowsWithMissing.first { $0.ruleSetID == setMissing.id })
        XCTAssertEqual(customRow.note, missingError)
        XCTAssertTrue(customRow.enabled)
        XCTAssertTrue(setRow.enabled, "引用失效不能伪装成用户已停用")
        for row in [customRow, setRow] {
            XCTAssertEqual(row.referenceError, missingError)
            XCTAssertEqual(row.strategyReferenceError, missingError)
            XCTAssertEqual(row.strategy, "旧节点")
        }

        let restoredRows = ConfigInspection.ruleRows(
            in: ["outbounds": [["tag": "旧节点", "type": "trojan"]]],
            context: .init(customRules: [customMissing], ruleSets: [.init(ruleSet: setMissing, referenceError: nil)])
        )
        for row in restoredRows.filter({ $0.customRuleID != nil || $0.ruleSetID != nil }) {
            XCTAssertTrue(row.enabled)
            XCTAssertNil(row.referenceError)
            XCTAssertNil(row.strategyReferenceError)
        }

        // Disabled rules still surface missing-reference warnings without flipping enabled state.
        let disabledCustom = customRule(strategy: "已删除节点", enabled: false)
        let disabledSet = ruleSet("已停用规则集", outbound: "已删除节点", enabled: false)
        let disabledRows = ConfigInspection.ruleRows(
            in: [:],
            context: .init(customRules: [disabledCustom], ruleSets: [.init(ruleSet: disabledSet, referenceError: nil)])
        )
        for row in disabledRows.filter({ $0.customRuleID != nil || $0.ruleSetID != nil }) {
            XCTAssertFalse(row.enabled)
            XCTAssertNotNil(row.referenceError)
            XCTAssertNotNil(row.strategyReferenceError)
        }
    }

    func testRuleSetAndBuiltInStrategyReferenceValidation() {
        // Missing RULE-SET reference does not mark a valid outbound as invalid.
        let custom = customRule("RULE-SET", value: "removed", strategy: "有效节点")
        let validNodeConfig: [String: Any] = ["outbounds": [["tag": "有效节点"]]]
        let ruleSetError = RuleRouting.referenceError(type: custom.type, value: custom.value, strategy: custom.strategy, config: validNodeConfig)
        let set = ruleSet("丢失规则集引用", outbound: custom.strategy)
        let rows = ConfigInspection.ruleRows(
            in: validNodeConfig,
            context: .init(customRules: [custom], ruleSets: [.init(ruleSet: set, referenceError: ruleSetError)])
        )
        for row in rows.filter({ $0.customRuleID != nil || $0.ruleSetID != nil }) {
            XCTAssertTrue(row.enabled)
            XCTAssertEqual(row.referenceError, "规则集引用不存在：removed")
            XCTAssertNil(row.strategyReferenceError)
        }

        // Built-in strategies validate against mapped internal outbound tags.
        let strategyConfig: [String: Any] = ["outbounds": [["tag": TungBoxConfig.tagManual], ["tag": TungBoxConfig.tagAuto]]]
        for strategy in ["DIRECT", "REJECT", "AUTO", "Proxy"] {
            let rule = customRule(strategy: strategy)
            let row = ConfigInspection.ruleRows(in: strategyConfig, context: .init(customRules: [rule])).first { $0.customRuleID == rule.id }
            XCTAssertNotNil(row, strategy)
            XCTAssertNil(row?.referenceError, strategy)
            XCTAssertNil(row?.strategyReferenceError, strategy)
        }
    }

    func testEnableValidationRejectsMissingReferencesAndAcceptsSupportedStrategies() {
        XCTAssertEqual(RuleRouting.enableError(for: customRule(strategy: "DIRECT"), config: nil), "当前配置不是有效 JSON")
        XCTAssertEqual(RuleRouting.enableError(for: ruleSet("测试"), config: nil), "当前配置不是有效 JSON")

        for enabled in [true, false] {
            let custom = customRule(strategy: "旧节点", enabled: enabled)
            let set = ruleSet("测试", outbound: "旧节点", enabled: enabled)
            let renamedConfig: [String: Any] = ["outbounds": [["tag": "新节点"]]]
            XCTAssertEqual(RuleRouting.enableError(for: custom, config: renamedConfig), "出站不存在：旧节点")
            XCTAssertEqual(RuleRouting.enableError(for: set, config: renamedConfig), "出站不存在：旧节点")
            XCTAssertEqual(custom.enabled, enabled)
            XCTAssertEqual(set.enabled, enabled)
            let restored: [String: Any] = ["outbounds": [["tag": "旧节点"]]]
            XCTAssertNil(RuleRouting.enableError(for: custom, config: restored))
            XCTAssertNil(RuleRouting.enableError(for: set, config: restored))
        }

        let customRuleSet = customRule("RULE-SET", value: "removed", strategy: "有效节点")
        let setRuleSet = ruleSet("测试", outbound: "有效节点", rules: [.init(type: "RULE-SET", value: "removed")])
        let validOutboundOnly: [String: Any] = ["outbounds": [["tag": "有效节点"]]]
        XCTAssertEqual(RuleRouting.enableError(for: customRuleSet, config: validOutboundOnly), "规则集引用不存在：removed")
        XCTAssertEqual(RuleRouting.enableError(for: setRuleSet, config: validOutboundOnly), "规则集引用不存在：removed")
        var restoredRuleSet = validOutboundOnly
        restoredRuleSet["route"] = ["rule_set": [["tag": "removed"]]]
        XCTAssertNil(RuleRouting.enableError(for: customRuleSet, config: restoredRuleSet))
        XCTAssertNil(RuleRouting.enableError(for: setRuleSet, config: restoredRuleSet))

        let allSupported: [String: Any] = ["outbounds": [["tag": TungBoxConfig.tagManual], ["tag": TungBoxConfig.tagAuto], ["tag": "有效节点"]]]
        for strategy in ["DIRECT", "REJECT", "Proxy", "AUTO", "有效节点"] {
            XCTAssertNil(RuleRouting.enableError(for: customRule(strategy: strategy), config: allSupported))
            XCTAssertNil(RuleRouting.enableError(for: ruleSet("测试", outbound: strategy, rules: [.init(type: "DOMAIN", value: "demo.invalid")]), config: allSupported))
        }
    }

    func testRuleSetStatusesPreservePerOccurrenceErrorsAndInvalidFileIdentity() throws {
        let sharedID = UUID()
        var good = ruleSet("正常")
        var failed = ruleSet("错误")
        good.id = sharedID; failed.id = sharedID
        let disabled = ruleSet("停用", enabled: false)
        let invalid = InvalidRuleSet(fileURL: URL(fileURLWithPath: "/fixture/invalid.yaml"), name: "损坏", reason: "格式错误")
        let context = ConfigInspection.RuleContext(
            ruleSets: [.init(ruleSet: good, referenceError: nil), .init(ruleSet: failed, referenceError: "出站不存在"),
                       .init(ruleSet: disabled, referenceError: nil)],
            invalidRuleSets: [invalid], ruleSetApplyStatus: "正在应用")
        let rows = ConfigInspection.ruleRows(in: [:], context: context)
        let sets = rows.filter { $0.type == "规则集" }
        XCTAssertEqual(sets.map(\.value), ["正常", "错误", "停用", "损坏"])
        XCTAssertEqual(sets.map(\.enabled), [true, true, false, false])
        XCTAssertEqual(sets.map(\.referenceError), [nil, "出站不存在", nil, nil])
        XCTAssertEqual(sets.map(\.note), ["正在应用", "出站不存在", "已停用", "⚠️ 格式错误"])
        XCTAssertEqual(sets.map(\.count), ["0 条", "0 条", "0 条", "!"])
        XCTAssertEqual(sets[0].ruleSetID, sharedID)
        XCTAssertEqual(sets[1].ruleSetID, sharedID)
        XCTAssertEqual(sets[3].ruleSetInvalidURL, invalid.fileURL)
    }

    func testRouteRowsExpandInOriginalFieldOrderAndActionTakesPriority() throws {
        let rows = try rows(#"""
        {"route":{"rules":[{"action":"resolve","protocol":"dns","domain":"ignored.test"},
          {"outbound":"direct","clash_mode":"Global","ip_cidr":["10.0.0.0/8","::1/128"],"ip_is_private":true,
           "domain":["b.test","a.test"],"domain_suffix":"suffix.test","domain_keyword":"key","domain_regex":"^x$",
           "source_ip_cidr":"192.0.2.0/24","process_name":"app","process_path":"/app","port":[80,443],"network":"tcp"}],"final":"block"}}
        """#)
        let actual = rows.filter { !$0.isSection }
        XCTAssertEqual(actual.map(\.type), ["CUSTOM", "ACTION", "MODE", "IP-CIDR", "LAN", "DOMAIN", "DOMAIN", "DOMAIN-SUFFIX",
                                           "DOMAIN-KEYWORD", "DOMAIN-REGEX", "SRC-IP", "PROCESS-NAME", "PROCESS-PATH", "DEST-PORT", "NETWORK", "FINAL"])
        XCTAssertEqual(actual.map(\.id), (1...16).map(String.init))
        XCTAssertEqual(actual[1].value, "dns")
        XCTAssertEqual(actual[1].strategy, "RESOLVE")
        XCTAssertEqual(actual[2].value, "全局")
        XCTAssertEqual(actual[3].value, "10.0.0.0/8, ::1/128")
        XCTAssertEqual(actual[5].value, "b.test")
        XCTAssertEqual(actual[6].value, "a.test")
        XCTAssertEqual(actual[13].value, "[80,443]")
        XCTAssertEqual(actual.last?.strategy, "REJECT")
    }

    func testCachedRuleSetRowsKeepRepeatedExpansionsDownloadTextAndDNSPrefix() throws {
        let context = ConfigInspection.RuleContext(cachedRuleSetEntries: ["cached": [.init(type: "DOMAIN", value: "a.test"), .init(type: "IP-CIDR", value: "192.0.2.0/24")]], downloadingRuleSets: ["loading"])
        let rows = try rows(#"""
        {"route":{"rules":[{"rule_set":["cached","cached","loading","missing"],"outbound":"自动选择"}]},
         "dns":{"rules":[{"rule_set":"cached","clash_mode":"Direct","server":"local"}],"final":"remote"}}
        """#, context: context)
        XCTAssertEqual(rows.filter(\.isSection).map(\.value), ["# 自定义规则", "# 当前配置规则", "# 规则集内容：cached", "# 规则集内容：cached", "# DNS 规则", "# DNS内容：cached"])
        let actual = rows.filter { !$0.isSection }
        XCTAssertEqual(actual.map(\.id), (1...11).map(String.init))
        XCTAssertEqual(actual[1].strategy, "AUTO")
        XCTAssertEqual(actual[5].value, "loading")
        XCTAssertEqual(actual[5].note, "下载中")
        XCTAssertEqual(actual[6].note, "等待下载")
        XCTAssertEqual(actual[7].type, "DNS-MODE")
        XCTAssertEqual(actual[8].strategy, "local")
        XCTAssertEqual(actual[8].note, "cached")
        XCTAssertEqual(actual.last?.type, "DNS-FINAL")
        XCTAssertEqual(actual.last?.strategy, "remote")
    }

    func testRuleSetJSONDecodingKeepsSupportedKeyAndValueOrder() {
        let text = #"""
        {"rules":[{"domain":["b.test","a.test"],"domain_suffix":"suffix.test","domain_keyword":"key","domain_regex":"^x$",
          "ip_cidr":["192.0.2.0/24","2001:db8::/32"],"source_ip_cidr":"10.0.0.0/8","process_name":"app","process_path":"ignored","port":443},
          {"domain":7,"process_name":["second","third"]}]}
        """#
        let entries = ConfigInspection.ruleSetEntries(from: Data(text.utf8))
        XCTAssertEqual(entries.map(\.type), ["DOMAIN", "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "DOMAIN-REGEX", "IP-CIDR", "IP-CIDR", "SRC-IP", "PROCESS-NAME", "PROCESS-NAME", "PROCESS-NAME"])
        XCTAssertEqual(entries.map(\.value), ["b.test", "a.test", "suffix.test", "key", "^x$", "192.0.2.0/24", "2001:db8::/32", "10.0.0.0/8", "app", "second", "third"])
        for text in ["invalid", "[]", "{}", #"{"rules":"bad"}"#, #"{"rules":[1]}"#] {
            XCTAssertTrue(ConfigInspection.ruleSetEntries(from: Data(text.utf8)).isEmpty)
        }
    }

    func testReferencedCacheTagsSkipRouteActionsAndDeduplicateOnlySnapshotReads() throws {
        let config = try parseJSONObject(#"""
        {"route":{"rules":[{"action":"route","rule_set":"hidden"},{"rule_set":["b","a","b"]},{"rule_set":3},{"rule_set":"c"}]},
         "dns":{"rules":[{"action":"route","rule_set":["a","dns"]},{"rule_set":"b"}]}}
        """#)
        XCTAssertEqual(ConfigInspection.referencedRuleSetTags(in: config), ["b", "a", "c", "dns"])
    }

    func testCollapsibleRuleSetsStayCompactByDefaultAndTruncateLargeExpansion() throws {
        let config = try parseJSONObject(#"""
        {"route":{"rules":[{"rule_set":["geo-a","geo-missing"],"outbound":"direct"}]},
         "dns":{"rules":[{"rule_set":"geo-a","server":"local"}]}}
        """#)

        let collapsed = ConfigInspection.ruleRows(
            in: config,
            context: .init(
                availableRuleSetTags: ["geo-a"],
                ruleSetEntryCounts: ["geo-a": 1500],
                expandedRuleSetKeys: [],
                maxExpandedEntriesPerRuleSet: 2
            )
        )
        let ruleSetRows = collapsed.filter { $0.type == "RULE-SET" }
        XCTAssertEqual(ruleSetRows.map(\.value), ["geo-a", "geo-missing", "geo-a"])
        XCTAssertEqual(ruleSetRows.map(\.isRuleSetExpanded), [false, false, false])
        XCTAssertEqual(ruleSetRows.map(\.ruleSetExpansionKey), ["规则集:geo-a", nil, "DNS:geo-a"])
        XCTAssertEqual(ruleSetRows[0].note, "已缓存（1500 条）· 点击展开")
        XCTAssertEqual(ruleSetRows[1].note, "等待下载")
        XCTAssertEqual(ruleSetRows[2].note, "已缓存（1500 条）· 点击展开")

        let entries = (1...5).map { RuleSetEntry(type: "DOMAIN", value: "d\($0).test") }
        let expanded = ConfigInspection.ruleRows(
            in: config,
            context: .init(
                cachedRuleSetEntries: ["geo-a": entries],
                availableRuleSetTags: ["geo-a"],
                ruleSetEntryCounts: ["geo-a": 12],
                expandedRuleSetKeys: ["规则集:geo-a"],
                maxExpandedEntriesPerRuleSet: 2
            )
        )
        let expandedHeader = try XCTUnwrap(expanded.first { $0.ruleSetExpansionKey == "规则集:geo-a" })
        XCTAssertTrue(expandedHeader.isRuleSetExpanded)
        XCTAssertEqual(expandedHeader.note, "已展开（12 条）· 点击收起")
        XCTAssertEqual(expanded.filter { $0.type == "DOMAIN" }.map(\.value), ["d1.test", "d2.test"])
        let truncationRow = try XCTUnwrap(expanded.first { $0.type == "INFO" })
        XCTAssertEqual(truncationRow.value, "还有 10 条未展开")
        XCTAssertEqual(truncationRow.note, "请使用上方搜索框检索全部规则")
        let dnsRow = try XCTUnwrap(expanded.first { $0.ruleSetExpansionKey == "DNS:geo-a" })
        XCTAssertFalse(dnsRow.isRuleSetExpanded)
    }

    func testPreviewAndSearchRuleSetEntriesRespectLimitsAndCounts() throws {
        let json = #"""
        {"rules":[
          {"domain":["alpha.test","match-one.test","match-two.test"],
           "domain_suffix":["suffix.test","match-three.test"],
           "ip_cidr":["192.0.2.0/24"]}
        ]}
        """#
        let data = Data(json.utf8)

        let preview = ConfigInspection.previewRuleSetEntries(from: data, limit: 2)
        XCTAssertEqual(preview.totalCount, 6)
        XCTAssertEqual(preview.entries, [
            RuleSetEntry(type: "DOMAIN", value: "alpha.test"),
            RuleSetEntry(type: "DOMAIN", value: "match-one.test")
        ])

        let limitedSearch = ConfigInspection.searchRuleSetEntries(
            from: data, tag: "geosite-cn", strategy: "DIRECT", query: "match", limit: 2
        )
        XCTAssertTrue(limitedSearch.truncated)
        XCTAssertEqual(limitedSearch.matches, [
            RuleSetEntry(type: "DOMAIN", value: "match-one.test"),
            RuleSetEntry(type: "DOMAIN", value: "match-two.test")
        ])

        let exactSearch = ConfigInspection.searchRuleSetEntries(
            from: data, tag: "geosite-cn", strategy: "DIRECT", query: "192.0.2", limit: 5
        )
        XCTAssertFalse(exactSearch.truncated)
        XCTAssertEqual(exactSearch.matches, [RuleSetEntry(type: "IP-CIDR", value: "192.0.2.0/24")])

        let config = try parseJSONObject(#"""
        {"route":{"rules":[{"action":"route","rule_set":"skip"},{"rule_set":["a","a"],"outbound":"direct"}]},
         "dns":{"rules":[{"rule_set":"a","server":"local"}]}}
        """#)
        let refs = ConfigInspection.ruleSetReferences(in: config)
        XCTAssertEqual(refs.count, 2)
        XCTAssertEqual(refs[0].tag, "a")
        XCTAssertEqual(refs[0].strategy, "DIRECT")
        XCTAssertEqual(refs[0].notePrefix, "规则集")
        XCTAssertEqual(refs[1].tag, "a")
        XCTAssertEqual(refs[1].strategy, "local")
        XCTAssertEqual(refs[1].notePrefix, "DNS")
    }
}
