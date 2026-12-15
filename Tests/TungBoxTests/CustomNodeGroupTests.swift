import Foundation
import XCTest
@testable import TungBox

final class CustomNodeGroupTests: XCTestCase {
    private let subscriptionID = UUID(uuidString: "30000000-0000-0000-0000-000000000001")!

    private func baseConfig(nodes: [String] = [
        "🇭🇰 香港 01",
        "🇭🇰 香港 02 倍率",
        "🇯🇵 日本 东京 01",
        "🇯🇵 JP Osaka 02",
        "🇺🇸 美国 洛杉矶 01",
        "🇺🇸 US Silicon Valley 02"
    ]) -> [String: Any] {
        var outbounds: [[String: Any]] = [
            [
                "type": "urltest",
                "tag": TungBoxConfig.tagAuto,
                "outbounds": nodes,
                "url": TungBoxConfig.urlTestURL,
                "interval": "3m",
                "tolerance": 50
            ],
            [
                "type": "selector",
                "tag": TungBoxConfig.tagManual,
                "outbounds": [TungBoxConfig.tagAuto] + nodes,
                "default": TungBoxConfig.tagAuto
            ]
        ]
        for tag in nodes {
            outbounds.append(["type": "trojan", "tag": tag, "server": "node.invalid", "server_port": 443])
        }
        outbounds.append(["type": "direct", "tag": TungBoxConfig.tagDirect])
        outbounds.append(["type": "block", "tag": TungBoxConfig.tagBlock])

        return [
            "outbounds": outbounds,
            "experimental": ["clash_api": ["default_mode": "Rule"]],
            "route": [
                "final": TungBoxConfig.tagManual,
                "rules": [["domain": "base.invalid", "outbound": "direct"]]
            ],
            "dns": ["servers": [["type": "udp", "tag": "dns", "server": "192.0.2.1"]]]
        ]
    }

    private func outbound(named tag: String, in config: [String: Any]) -> [String: Any]? {
        (config["outbounds"] as? [[String: Any]])?.first { ($0["tag"] as? String) == tag }
    }

    // MARK: - Keyword Parsing & Matching

    func testParseKeywordsSplitsAndDeduplicates() {
        let parsed = NodeGroupProjector.parseKeywords(" 美国, US，united states; us\nAmerica ")
        XCTAssertEqual(parsed, ["美国", "US", "united states", "America"])
    }

    func testKeywordMatchingIsCaseInsensitiveAndRespectsExcludes() {
        let nodeTags = [
            "🇭🇰 香港 01",
            "🇭🇰 香港 02 倍率",
            "🇯🇵 日本 东京 01",
            "🇯🇵 jp osaka 02",
            "🇺🇸 美国 01"
        ]
        let jpGroup = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇯🇵 日本",
            matchMode: .keyword,
            keywords: ["日本", "JP"]
        )
        XCTAssertEqual(
            NodeGroupProjector.matchingNodeTags(for: jpGroup, in: nodeTags),
            ["🇯🇵 日本 东京 01", "🇯🇵 jp osaka 02"]
        )

        let hkNoMultiplier = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇭🇰 香港",
            matchMode: .keyword,
            keywords: ["香港", "HK"],
            excludeKeywords: ["倍率"]
        )
        XCTAssertEqual(
            NodeGroupProjector.matchingNodeTags(for: hkNoMultiplier, in: nodeTags),
            ["🇭🇰 香港 01"]
        )
    }

    func testManualMatchingFiltersMissingAndDeduplicates() {
        let group = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "AI 专用",
            type: .selector,
            matchMode: .manual,
            manualNodes: ["🇺🇸 美国 洛杉矶 01", "已下线节点", "🇺🇸 美国 洛杉矶 01", "🇯🇵 日本 东京 01"]
        )
        let available = ["🇭🇰 香港 01", "🇯🇵 日本 东京 01", "🇺🇸 美国 洛杉矶 01"]
        XCTAssertEqual(
            NodeGroupProjector.matchingNodeTags(for: group, in: available),
            ["🇺🇸 美国 洛杉矶 01", "🇯🇵 日本 东京 01"]
        )
    }

    // MARK: - Validation

    func testValidationRejectsInvalidGroups() {
        let existing = [
            CustomNodeGroup(subscriptionID: subscriptionID, name: "🇺🇸 美国", keywords: ["美国"])
        ]
        let nodeTags = ["🇺🇸 美国 01"]

        XCTAssertThrowsError(try NodeGroupProjector.validate(
            CustomNodeGroup(subscriptionID: subscriptionID, name: "   ", keywords: ["美国"]),
            existing: existing, nodeTags: nodeTags
        ))
        XCTAssertThrowsError(try NodeGroupProjector.validate(
            CustomNodeGroup(subscriptionID: subscriptionID, name: TungBoxConfig.tagAuto, keywords: ["美国"]),
            existing: existing, nodeTags: nodeTags
        ))
        XCTAssertThrowsError(try NodeGroupProjector.validate(
            CustomNodeGroup(subscriptionID: subscriptionID, name: "🇺🇸 美国", keywords: ["US"]),
            existing: existing, nodeTags: nodeTags
        ))
        XCTAssertThrowsError(try NodeGroupProjector.validate(
            CustomNodeGroup(subscriptionID: subscriptionID, name: "🇺🇸 美国 01", keywords: ["US"]),
            existing: existing, nodeTags: nodeTags
        ))
        XCTAssertThrowsError(try NodeGroupProjector.validate(
            CustomNodeGroup(subscriptionID: subscriptionID, name: "🇯🇵 日本", matchMode: .keyword, keywords: []),
            existing: existing, nodeTags: nodeTags
        ))
        XCTAssertThrowsError(try NodeGroupProjector.validate(
            CustomNodeGroup(subscriptionID: subscriptionID, name: "手动组", matchMode: .manual, manualNodes: []),
            existing: existing, nodeTags: nodeTags
        ))
        XCTAssertNoThrow(try NodeGroupProjector.validate(
            CustomNodeGroup(subscriptionID: subscriptionID, name: "🇯🇵 日本", matchMode: .keyword, keywords: ["日本"]),
            existing: existing, nodeTags: nodeTags
        ))
    }

    // MARK: - Projection & Parent Selectors

    func testProjectionEmitsUrlTestAndSelectorAndUpdatesParentSelectors() {
        let us = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇺🇸 美国",
            type: .urltest,
            matchMode: .keyword,
            keywords: ["美国", "US"],
            createdAt: Date(timeIntervalSince1970: 1)
        )
        let jp = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇯🇵 日本",
            type: .selector,
            matchMode: .keyword,
            keywords: ["日本", "JP"],
            createdAt: Date(timeIntervalSince1970: 2)
        )
        let uk = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇬🇧 英国",
            type: .urltest,
            matchMode: .keyword,
            keywords: ["英国", "UK"],
            createdAt: Date(timeIntervalSince1970: 3)
        )

        let result = NodeGroupProjector.project(
            config: baseConfig(),
            customGroups: [uk, jp, us],
            urlTestInterval: "5m",
            urlTestTolerance: 80
        )

        XCTAssertEqual(result.activeGroupTags, ["🇺🇸 美国", "🇯🇵 日本"])
        XCTAssertEqual(result.unmatchedGroupNames, ["🇬🇧 英国"])

        // 节点选择 remains the first selector (preferredProxyTag invariant).
        let outbounds = result.config["outbounds"] as? [[String: Any]] ?? []
        XCTAssertEqual(ProxyModeConfig.preferredProxyTag(from: outbounds, fallback: "direct"), TungBoxConfig.tagManual)

        // Check custom groups: both project as Selector paired with a companion auto urltest.
        let usAutoTag = NodeGroupProjector.companionAutoTag(for: "🇺🇸 美国")
        let usOutbound = outbound(named: "🇺🇸 美国", in: result.config)
        XCTAssertEqual(usOutbound?["type"] as? String, "selector")
        XCTAssertEqual(usOutbound?["outbounds"] as? [String], [usAutoTag, "🇺🇸 美国 洛杉矶 01", "🇺🇸 US Silicon Valley 02"])
        XCTAssertEqual(usOutbound?["default"] as? String, usAutoTag)

        let usAutoOutbound = outbound(named: usAutoTag, in: result.config)
        XCTAssertEqual(usAutoOutbound?["type"] as? String, "urltest")
        XCTAssertEqual(usAutoOutbound?["outbounds"] as? [String], ["🇺🇸 美国 洛杉矶 01", "🇺🇸 US Silicon Valley 02"])
        XCTAssertEqual(usAutoOutbound?["interval"] as? String, "5m")
        XCTAssertEqual(usAutoOutbound?["tolerance"] as? Int, 80)

        let jpAutoTag = NodeGroupProjector.companionAutoTag(for: "🇯🇵 日本")
        let jpOutbound = outbound(named: "🇯🇵 日本", in: result.config)
        XCTAssertEqual(jpOutbound?["type"] as? String, "selector")
        XCTAssertEqual(jpOutbound?["outbounds"] as? [String], [jpAutoTag, "🇯🇵 日本 东京 01", "🇯🇵 JP Osaka 02"])
        XCTAssertEqual(jpOutbound?["default"] as? String, jpAutoTag)

        let jpAutoOutbound = outbound(named: jpAutoTag, in: result.config)
        XCTAssertEqual(jpAutoOutbound?["type"] as? String, "urltest")
        XCTAssertEqual(jpAutoOutbound?["outbounds"] as? [String], ["🇯🇵 日本 东京 01", "🇯🇵 JP Osaka 02"])

        // Unmatched group must not be emitted into outbounds.
        XCTAssertNil(outbound(named: "🇬🇧 英国", in: result.config))
        XCTAssertNil(outbound(named: NodeGroupProjector.companionAutoTag(for: "🇬🇧 英国"), in: result.config))

        // 节点选择 includes active custom groups (not their companion auto outbounds) right after 自动选择.
        let manualMembers = outbound(named: TungBoxConfig.tagManual, in: result.config)?["outbounds"] as? [String] ?? []
        XCTAssertEqual(Array(manualMembers.prefix(3)), [TungBoxConfig.tagAuto, "🇺🇸 美国", "🇯🇵 日本"])
        XCTAssertFalse(manualMembers.contains(usAutoTag))
        XCTAssertFalse(manualMembers.contains(jpAutoTag))

        // ensureModeSupport keeps custom groups (and excludes companion auto outbounds) inside 全局 as well.
        let withGlobal = ProxyModeConfig.ensureModeSupport(in: result.config, mode: "Global", fallbackProxyTag: "direct")
        let globalMembers = outbound(named: TungBoxConfig.tagGlobal, in: withGlobal)?["outbounds"] as? [String] ?? []
        XCTAssertEqual(Array(globalMembers.prefix(3)), [TungBoxConfig.tagAuto, "🇺🇸 美国", "🇯🇵 日本"])
        XCTAssertFalse(globalMembers.contains(usAutoTag))
        XCTAssertFalse(globalMembers.contains(jpAutoTag))
    }

    func testProjectionCleansUpDeletedOrDisabledGroupsAndPreservesSelectorDefault() throws {
        let jp = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇯🇵 日本",
            type: .selector,
            matchMode: .keyword,
            keywords: ["日本", "JP"]
        )
        let first = NodeGroupProjector.project(config: baseConfig(), customGroups: [jp])
        var editedConfig = first.config
        var outbounds = editedConfig["outbounds"] as? [[String: Any]] ?? []
        if let idx = outbounds.firstIndex(where: { ($0["tag"] as? String) == "🇯🇵 日本" }) {
            outbounds[idx]["default"] = "🇯🇵 JP Osaka 02"
        }
        if let idx = outbounds.firstIndex(where: { ($0["tag"] as? String) == TungBoxConfig.tagManual }) {
            outbounds[idx]["default"] = "🇯🇵 日本"
        }
        editedConfig["outbounds"] = outbounds

        // Re-projecting preserves both 节点选择 -> 🇯🇵 日本 and 🇯🇵 日本 -> 🇯🇵 JP Osaka 02.
        let kept = NodeGroupProjector.project(config: editedConfig, customGroups: [jp], managedTags: ["🇯🇵 日本"])
        XCTAssertEqual(outbound(named: "🇯🇵 日本", in: kept.config)?["default"] as? String, "🇯🇵 JP Osaka 02")
        XCTAssertEqual(outbound(named: TungBoxConfig.tagManual, in: kept.config)?["default"] as? String, "🇯🇵 日本")

        // Deleting removes both the selector and its companion auto outbound, resetting 节点选择.default safely to 自动选择.
        let removed = NodeGroupProjector.project(config: kept.config, customGroups: [], managedTags: ["🇯🇵 日本"])
        XCTAssertNil(outbound(named: "🇯🇵 日本", in: removed.config))
        XCTAssertNil(outbound(named: NodeGroupProjector.companionAutoTag(for: "🇯🇵 日本"), in: removed.config))
        let manualMembers = outbound(named: TungBoxConfig.tagManual, in: removed.config)?["outbounds"] as? [String] ?? []
        XCTAssertFalse(manualMembers.contains("🇯🇵 日本"))
        XCTAssertEqual(outbound(named: TungBoxConfig.tagManual, in: removed.config)?["default"] as? String, TungBoxConfig.tagAuto)
    }

    func testSubscriptionRefreshRematchesKeywordGroupAndPreservesDefaults() throws {
        let us = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇺🇸 美国",
            type: .urltest,
            matchMode: .keyword,
            keywords: ["美国", "US"]
        )
        let oldProjected = NodeGroupProjector.project(config: baseConfig(), customGroups: [us])
        var oldConfig = oldProjected.config
        var oldOutbounds = oldConfig["outbounds"] as? [[String: Any]] ?? []
        if let idx = oldOutbounds.firstIndex(where: { ($0["tag"] as? String) == TungBoxConfig.tagManual }) {
            oldOutbounds[idx]["default"] = "🇺🇸 美国"
        }
        oldConfig["outbounds"] = oldOutbounds
        let oldText = try ConfigCodec.render(oldConfig)

        // Subscription refreshes with a new set of US nodes.
        let refreshedBase = baseConfig(nodes: ["🇭🇰 香港 01", "🇺🇸 US New York 03", "🇺🇸 美国 圣何塞 04"])
        let refreshedProjected = NodeGroupProjector.project(config: refreshedBase, customGroups: [us])
        let refreshedText = try ConfigCodec.render(refreshedProjected.config)
        let preservedText = ProxyModeConfig.preserveSelectorDefaults(from: oldText, into: refreshedText)
        let preserved = try XCTUnwrap(ConfigCodec.parseObject(from: preservedText))

        let usAutoTag = NodeGroupProjector.companionAutoTag(for: "🇺🇸 美国")
        XCTAssertEqual(
            outbound(named: "🇺🇸 美国", in: preserved)?["outbounds"] as? [String],
            [usAutoTag, "🇺🇸 US New York 03", "🇺🇸 美国 圣何塞 04"]
        )
        XCTAssertEqual(
            outbound(named: usAutoTag, in: preserved)?["outbounds"] as? [String],
            ["🇺🇸 US New York 03", "🇺🇸 美国 圣何塞 04"]
        )
        XCTAssertEqual(
            outbound(named: "🇺🇸 美国", in: preserved)?["default"] as? String,
            usAutoTag
        )
        XCTAssertEqual(
            outbound(named: TungBoxConfig.tagManual, in: preserved)?["default"] as? String,
            "🇺🇸 美国"
        )
    }

    func testRuleSetCanRouteToCustomNodeGroup() throws {
        let us = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇺🇸 美国",
            type: .urltest,
            matchMode: .keyword,
            keywords: ["美国", "US"]
        )
        let groupProjected = NodeGroupProjector.project(config: baseConfig(), customGroups: [us])
        let aiSet = CustomRuleSet(
            id: UUID(),
            subscriptionID: subscriptionID,
            name: "AI",
            outbound: "🇺🇸 美国",
            rules: [RuleSetEntry(type: "DOMAIN-SUFFIX", value: "openai.com")],
            enabled: true,
            createdAt: Date(timeIntervalSince1970: 1)
        )

        XCTAssertNil(RuleRouting.referenceError(for: aiSet, config: groupProjected.config))
        let ruleProjection = try RuleConfigProjector.project(
            config: groupProjected.config,
            subscriptionID: subscriptionID,
            base: [["domain": "base.invalid", "outbound": "direct"]],
            customRules: [],
            ruleSets: [aiSet],
            fallbackProxyTag: "🇭🇰 香港 01"
        )
        let aiRule = ruleProjection.routeRules.first { ($0["domain_suffix"] as? String) == "openai.com" }
        XCTAssertEqual(aiRule?["outbound"] as? String, "🇺🇸 美国")
    }

    // MARK: - Store Persistence

    func testStorePersistsCustomNodeGroupsPerSubscription() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tungbox-nodegroups-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = Store(baseURL: tmp)

        let g1 = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇺🇸 美国",
            type: .urltest,
            matchMode: .keyword,
            keywords: ["美国", "US"],
            excludeKeywords: ["倍率"],
            createdAt: Date(timeIntervalSince1970: 10)
        )
        let g2 = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇯🇵 日本",
            type: .selector,
            matchMode: .manual,
            manualNodes: ["🇯🇵 日本 东京 01"],
            createdAt: Date(timeIntervalSince1970: 20)
        )

        try store.saveCustomNodeGroups([g2, g1], for: subscriptionID)
        let loaded = store.loadCustomNodeGroups(for: subscriptionID)
        XCTAssertEqual(loaded, [g1, g2])

        try store.saveCustomNodeGroups([], for: subscriptionID)
        XCTAssertEqual(store.loadCustomNodeGroups(for: subscriptionID), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.customNodeGroupsURL(for: subscriptionID).path))
    }

    // MARK: - Regex Matching, Validation & Backward-Compatible Decoding

    func testParsePatternsPreservesCommasInRegexMode() {
        let parsed = NodeGroupProjector.parsePatterns("HK\\s*\\d{1,3}\n(US|美国)(?!.*倍率)\nHK\\s*\\d{1,3}", useRegex: true)
        XCTAssertEqual(parsed, ["HK\\s*\\d{1,3}", "(US|美国)(?!.*倍率)"])
    }

    func testAutoRegexDetectionAndMatchingWithoutCheckbox() throws {
        XCTAssertFalse(NodeGroupProjector.isRegexPattern("美国"))
        XCTAssertFalse(NodeGroupProjector.isRegexPattern("HK-01"))
        XCTAssertFalse(NodeGroupProjector.isRegexPattern("1.5x"))
        XCTAssertTrue(NodeGroupProjector.isRegexPattern("HK|香港"))
        XCTAssertTrue(NodeGroupProjector.isRegexPattern("(HK|香港)(?!.*倍率)"))
        XCTAssertTrue(NodeGroupProjector.isRegexPattern(#"HK\s*\d{1,3}"#))
        XCTAssertTrue(NodeGroupProjector.isRegexPattern("/香港 01/"))

        // parseAutoPatterns preserves {1,3} commas while splitting plain comma-separated keywords.
        XCTAssertEqual(NodeGroupProjector.parseAutoPatterns("美国, US, HK|香港"), ["美国", "US", "HK|香港"])
        XCTAssertEqual(NodeGroupProjector.parseAutoPatterns(#"HK\s*\d{1,3}"#), [#"HK\s*\d{1,3}"#])

        let nodeTags = [
            "🇭🇰 香港 01",
            "🇭🇰 HK 02 倍率",
            "🇭🇰 HK 12",
            "🇺🇸 US 01"
        ]
        // Even with useRegex == false, regex syntax is auto-detected and applied.
        let autoGroup = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇭🇰 自动正则",
            keywords: ["(HK|香港)(?!.*倍率)"],
            useRegex: false
        )
        XCTAssertTrue(NodeGroupProjector.usesRegexMatching(autoGroup))
        XCTAssertNoThrow(try NodeGroupProjector.validate(autoGroup, existing: [], nodeTags: nodeTags))
        XCTAssertEqual(
            try NodeGroupProjector.matchingNodeTagsOrThrow(for: autoGroup, in: nodeTags),
            ["🇭🇰 香港 01", "🇭🇰 HK 12"]
        )

        // Explicit /.../ wrapper also matches via regex.
        let slashGroup = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "斜杠正则",
            keywords: ["/香港 01/"],
            useRegex: false
        )
        XCTAssertEqual(
            try NodeGroupProjector.matchingNodeTagsOrThrow(for: slashGroup, in: nodeTags),
            ["🇭🇰 香港 01"]
        )

        // Invalid auto-detected regex is rejected during validation.
        let badAuto = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "坏自动正则",
            keywords: ["[unclosed"],
            useRegex: false
        )
        XCTAssertThrowsError(try NodeGroupProjector.validate(badAuto, existing: [], nodeTags: nodeTags))
    }

    func testRegexMatchingAndValidation() throws {
        let nodeTags = [
            "🇭🇰 香港 01",
            "🇭🇰 HK 02 倍率",
            "🇭🇰 HK 12",
            "🇯🇵 日本 东京 01",
            "🇺🇸 US 01 官网"
        ]
        let hkRegex = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇭🇰 香港正则",
            matchMode: .keyword,
            keywords: ["(HK|香港)(?!.*倍率)"],
            useRegex: true
        )
        XCTAssertNoThrow(try NodeGroupProjector.validate(hkRegex, existing: [], nodeTags: nodeTags))
        XCTAssertEqual(
            try NodeGroupProjector.matchingNodeTagsOrThrow(for: hkRegex, in: nodeTags),
            ["🇭🇰 香港 01", "🇭🇰 HK 12"]
        )

        let withExcludeRegex = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "美港正则",
            matchMode: .keyword,
            keywords: ["(HK|US)\\s*\\d{1,2}"],
            excludeKeywords: ["(倍率|官网)"],
            useRegex: true
        )
        XCTAssertEqual(
            try NodeGroupProjector.matchingNodeTagsOrThrow(for: withExcludeRegex, in: nodeTags),
            ["🇭🇰 HK 12"]
        )

        let invalidInclude = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "坏正则",
            matchMode: .keyword,
            keywords: ["[unclosed"],
            useRegex: true
        )
        XCTAssertThrowsError(try NodeGroupProjector.validate(invalidInclude, existing: [], nodeTags: nodeTags))
        XCTAssertThrowsError(try NodeGroupProjector.matchingNodeTagsOrThrow(for: invalidInclude, in: nodeTags))

        let invalidExclude = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "坏排除正则",
            matchMode: .keyword,
            keywords: ["HK"],
            excludeKeywords: ["(unclosed"],
            useRegex: true
        )
        XCTAssertThrowsError(try NodeGroupProjector.validate(invalidExclude, existing: [], nodeTags: nodeTags))
    }

    func testCustomNodeGroupDecodingDefaultsUseRegexToFalseAndPersistsTrue() throws {
        let legacyJSON = """
        {
          "id": "30000000-0000-0000-0000-000000000010",
          "subscriptionID": "30000000-0000-0000-0000-000000000001",
          "name": "🇭🇰 香港",
          "type": "urltest",
          "matchMode": "keyword",
          "keywords": ["香港", "HK"]
        }
        """
        let decoded = try JSONDecoder().decode(CustomNodeGroup.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.useRegex)

        let regexGroup = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇭🇰 香港正则",
            keywords: ["(HK|香港)(?!.*倍率)"],
            useRegex: true
        )
        let encoded = try JSONEncoder().encode(regexGroup)
        let roundTripped = try JSONDecoder().decode(CustomNodeGroup.self, from: encoded)
        XCTAssertTrue(roundTripped.useRegex)
        XCTAssertEqual(roundTripped, regexGroup)
    }

    // MARK: - Rename Reference Propagation & Selector Defaults

    func testRenameRewritesCustomRulesAndRuleSetsForSameSubscriptionOnly() {
        let otherSubID = UUID(uuidString: "30000000-0000-0000-0000-000000000099")!
        let rules = [
            CustomRule(
                id: UUID(), subscriptionID: subscriptionID,
                type: "DOMAIN-SUFFIX", value: "openai.com", strategy: "🇺🇸 美国",
                note: "", enabled: true, createdAt: Date(timeIntervalSince1970: 1)
            ),
            CustomRule(
                id: UUID(), subscriptionID: subscriptionID,
                type: "DOMAIN-SUFFIX", value: "example.com", strategy: "Proxy",
                note: "", enabled: true, createdAt: Date(timeIntervalSince1970: 2)
            ),
            CustomRule(
                id: UUID(), subscriptionID: otherSubID,
                type: "DOMAIN-SUFFIX", value: "claude.ai", strategy: "🇺🇸 美国",
                note: "", enabled: true, createdAt: Date(timeIntervalSince1970: 3)
            )
        ]
        let ruleSets = [
            CustomRuleSet(
                id: UUID(), subscriptionID: subscriptionID,
                name: "AI", outbound: "🇺🇸 美国",
                rules: [RuleSetEntry(type: "DOMAIN-SUFFIX", value: "openai.com")],
                enabled: true, createdAt: Date(timeIntervalSince1970: 1)
            ),
            CustomRuleSet(
                id: UUID(), subscriptionID: otherSubID,
                name: "OtherAI", outbound: "🇺🇸 美国",
                rules: [RuleSetEntry(type: "DOMAIN-SUFFIX", value: "anthropic.com")],
                enabled: true, createdAt: Date(timeIntervalSince1970: 2)
            )
        ]

        let result = NodeGroupProjector.rewriteReferences(
            renamedTags: ["🇺🇸 美国": "🇺🇸 美国专线"],
            subscriptionID: subscriptionID,
            customRules: rules,
            ruleSets: ruleSets
        )

        XCTAssertEqual(result.updatedRuleCount, 1)
        XCTAssertEqual(result.updatedRuleSetCount, 1)
        XCTAssertEqual(result.customRules[0].strategy, "🇺🇸 美国专线")
        XCTAssertEqual(result.customRules[1].strategy, "Proxy")
        XCTAssertEqual(result.customRules[2].strategy, "🇺🇸 美国")
        XCTAssertEqual(result.ruleSets[0].outbound, "🇺🇸 美国专线")
        XCTAssertEqual(result.ruleSets[1].outbound, "🇺🇸 美国")
    }

    func testProjectionPreservesParentAndCustomSelectorDefaultsAcrossRename() {
        let jp = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇯🇵 日本",
            type: .selector,
            matchMode: .keyword,
            keywords: ["日本", "JP"]
        )
        let first = NodeGroupProjector.project(config: baseConfig(), customGroups: [jp])
        var editedConfig = first.config
        var outbounds = editedConfig["outbounds"] as? [[String: Any]] ?? []
        if let idx = outbounds.firstIndex(where: { ($0["tag"] as? String) == "🇯🇵 日本" }) {
            outbounds[idx]["default"] = "🇯🇵 JP Osaka 02"
        }
        if let idx = outbounds.firstIndex(where: { ($0["tag"] as? String) == TungBoxConfig.tagManual }) {
            outbounds[idx]["default"] = "🇯🇵 日本"
        }
        editedConfig["outbounds"] = outbounds

        var renamed = jp
        renamed.name = "🇯🇵 日本专线"
        let projected = NodeGroupProjector.project(
            config: editedConfig,
            customGroups: [renamed],
            managedTags: ["🇯🇵 日本"],
            renamedTags: ["🇯🇵 日本": "🇯🇵 日本专线"]
        )

        XCTAssertNil(outbound(named: "🇯🇵 日本", in: projected.config))
        XCTAssertNil(outbound(named: NodeGroupProjector.companionAutoTag(for: "🇯🇵 日本"), in: projected.config))
        XCTAssertEqual(outbound(named: "🇯🇵 日本专线", in: projected.config)?["default"] as? String, "🇯🇵 JP Osaka 02")
        XCTAssertEqual(outbound(named: TungBoxConfig.tagManual, in: projected.config)?["default"] as? String, "🇯🇵 日本专线")
        XCTAssertNotNil(outbound(named: NodeGroupProjector.companionAutoTag(for: "🇯🇵 日本专线"), in: projected.config))
    }

    func testNeedsSelectorMigrationAndCompanionAutoRename() throws {
        // Legacy config where 日本 was projected as urltest instead of selector + companion auto.
        var legacy = baseConfig()
        var outbounds = legacy["outbounds"] as? [[String: Any]] ?? []
        outbounds.insert([
            "type": "urltest",
            "tag": "🇯🇵 日本",
            "outbounds": ["🇯🇵 日本 东京 01", "🇯🇵 JP Osaka 02"]
        ], at: 2)
        legacy["outbounds"] = outbounds

        let legacyGroup = CustomNodeGroup(
            subscriptionID: subscriptionID,
            name: "🇯🇵 日本",
            type: .urltest,
            matchMode: .keyword,
            keywords: ["日本", "JP"]
        )
        XCTAssertTrue(NodeGroupProjector.needsSelectorMigration(config: legacy, customGroups: [legacyGroup]))

        var migratedGroup = legacyGroup
        migratedGroup.type = .selector
        let migrated = NodeGroupProjector.project(
            config: legacy,
            customGroups: [migratedGroup],
            managedTags: ["🇯🇵 日本"]
        )
        XCTAssertFalse(NodeGroupProjector.needsSelectorMigration(config: migrated.config, customGroups: [migratedGroup]))
        XCTAssertEqual(outbound(named: "🇯🇵 日本", in: migrated.config)?["type"] as? String, "selector")
        XCTAssertEqual(
            outbound(named: "🇯🇵 日本", in: migrated.config)?["default"] as? String,
            NodeGroupProjector.companionAutoTag(for: "🇯🇵 日本")
        )

        // Renaming while on companion auto migrates default to the new companion auto tag.
        var renamed = migratedGroup
        renamed.name = "🇯🇵 东京组"
        let afterRename = NodeGroupProjector.project(
            config: migrated.config,
            customGroups: [renamed],
            managedTags: ["🇯🇵 日本"],
            renamedTags: ["🇯🇵 日本": "🇯🇵 东京组"]
        )
        XCTAssertEqual(
            outbound(named: "🇯🇵 东京组", in: afterRename.config)?["default"] as? String,
            NodeGroupProjector.companionAutoTag(for: "🇯🇵 东京组")
        )

        // Nested OutboundSelection resolution handles 节点选择 -> custom selector -> companion auto -> leaf node.
        let jpAuto = NodeGroupProjector.companionAutoTag(for: "🇯🇵 东京组")
        let proxiesObj: [String: Any] = [
            "proxies": [
                TungBoxConfig.tagManual: ["type": "Selector", "now": "🇯🇵 东京组"],
                "🇯🇵 东京组": ["type": "Selector", "now": jpAuto],
                jpAuto: ["type": "URLTest", "now": "🇯🇵 JP Osaka 02"]
            ]
        ]
        let configText = try ConfigCodec.render(afterRename.config)
        let groups = ConfigInspection.parseNodeGroups(from: configText)
        let resolvedAuto = OutboundSelection.resolve(
            group: TungBoxConfig.tagManual,
            proxiesObject: proxiesObj,
            groups: groups,
            configText: configText
        )
        XCTAssertEqual(resolvedAuto.name, "🇯🇵 JP Osaka 02")
        XCTAssertTrue(resolvedAuto.isAuto)
    }

    @MainActor
    func testOptimisticSelectionStateUpdatesCustomAndPrimarySelectorsTogether() {
        let groups = [
            NodeGroupInfo(tag: TungBoxConfig.tagManual, type: "selector", members: [TungBoxConfig.tagAuto, "🇯🇵 日本", "🇺🇸 美国"], current: TungBoxConfig.tagAuto),
            NodeGroupInfo(tag: "🇯🇵 日本", type: "selector", members: [NodeGroupProjector.companionAutoTag(for: "🇯🇵 日本"), "🇯🇵 日本 东京 01"], current: NodeGroupProjector.companionAutoTag(for: "🇯🇵 日本"))
        ]
        let proxiesObj: [String: Any] = [
            "proxies": [
                TungBoxConfig.tagManual: ["type": "Selector", "now": TungBoxConfig.tagAuto],
                "🇯🇵 日本": ["type": "Selector", "now": NodeGroupProjector.companionAutoTag(for: "🇯🇵 日本")]
            ]
        ]
        let updated = MainWindowController.optimisticSelectionState(
            nodeGroups: groups,
            proxiesObj: proxiesObj,
            updates: [
                (group: "🇯🇵 日本", node: "🇯🇵 日本 东京 01"),
                (group: TungBoxConfig.tagManual, node: "🇯🇵 日本")
            ]
        )
        XCTAssertEqual(updated.nodeGroups.first(where: { $0.tag == "🇯🇵 日本" })?.current, "🇯🇵 日本 东京 01")
        XCTAssertEqual(updated.nodeGroups.first(where: { $0.tag == TungBoxConfig.tagManual })?.current, "🇯🇵 日本")
        let runtimeProxies = updated.proxiesObj?["proxies"] as? [String: Any]
        XCTAssertEqual((runtimeProxies?["🇯🇵 日本"] as? [String: Any])?["now"] as? String, "🇯🇵 日本 东京 01")
        XCTAssertEqual((runtimeProxies?[TungBoxConfig.tagManual] as? [String: Any])?["now"] as? String, "🇯🇵 日本")
    }
}
