import Foundation
import XCTest
@testable import TungBox

final class RuleSetAndProjectionTests: XCTestCase {
    private let subscriptionID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    private let otherID = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!

    private enum ValidationFailure: Error { case invalid, timedOut }

    private func config(mode: String = "Rule") -> [String: Any] {
        ["outbounds": [["type": "selector", "tag": TungBoxConfig.tagManual, "outbounds": [TungBoxConfig.tagAuto, "test-node"]],
                       ["type": "urltest", "tag": TungBoxConfig.tagAuto, "outbounds": ["test-node"]],
                       ["type": "trojan", "tag": "test-node", "server": "node.invalid"], ["type": "direct", "tag": "direct"]],
         "experimental": ["clash_api": ["default_mode": mode]],
         "route": ["final": TungBoxConfig.tagManual, "rules": [["domain": "base.invalid", "outbound": "direct"]], "vendor_route": true],
         "dns": ["servers": [["type": "udp", "tag": "dns", "server": "192.0.2.1"]]],
         "vendor": ["preserve": ["opaque", "fields"]]]
    }

    private func project(_ rules: [CustomRule], sets: [CustomRuleSet] = [], base: [[String: Any]]? = nil,
                         configuration: [String: Any]? = nil) throws -> RuleConfigProjector.Projection {
        try RuleConfigProjector.project(config: configuration ?? config(), subscriptionID: subscriptionID,
                                       base: base ?? [["domain": "base.invalid", "outbound": "direct"]],
                                       customRules: rules, ruleSets: sets, fallbackProxyTag: "test-node")
    }

    private func domains(_ rules: [[String: Any]]) -> [String] { rules.compactMap { $0["domain"] as? String } }

    private func rule(_ value: String, strategy: String = "DIRECT", subscription: UUID? = nil,
                      enabled: Bool = true, id: UUID = UUID(), time: TimeInterval = 0) -> CustomRule {
        CustomRule(id: id, subscriptionID: subscription ?? subscriptionID, type: "DOMAIN", value: value,
                   strategy: strategy, note: "fixture", enabled: enabled, createdAt: Date(timeIntervalSince1970: time))
    }

    private func set(_ name: String, strategy: String = "DIRECT", subscription: UUID? = nil,
                     enabled: Bool = true, entries: [RuleSetEntry]? = nil) -> CustomRuleSet {
        CustomRuleSet(id: UUID(), subscriptionID: subscription ?? subscriptionID, name: name, outbound: strategy,
                      rules: entries ?? [RuleSetEntry(type: "DOMAIN", value: name)], enabled: enabled,
                      createdAt: Date(timeIntervalSince1970: 0))
    }

    // MARK: - Rule Config Projection & Rollback

    func testRollbackPreservesIdentityNewerEditsAndDeletes() {
        let removed = rule("removed.invalid")
        let original = rule("original.invalid")
        var changed = original; changed.enabled = false
        XCTAssertEqual(RuleConfigProjector.restoringMutation(current: [changed], previous: [removed, original],
            attempted: [removed, changed], subscriptionExists: true), [original])

        var newer = changed; newer.note = "newer edit"
        XCTAssertEqual(RuleConfigProjector.restoringMutation(current: [newer], previous: [original],
            attempted: [changed], subscriptionExists: true), [newer])
        XCTAssertEqual(RuleConfigProjector.restoringMutation(current: [], previous: [original],
            attempted: [], subscriptionExists: false), [])

        let unrelated = rule("other.invalid", subscription: otherID)
        XCTAssertEqual(RuleConfigProjector.restoringMutation(current: [unrelated], previous: [original],
            attempted: [], subscriptionExists: true), [original, unrelated])
    }

    func testProjectionKeepsStableCustomOrderThenSetOrderThenSubscriptionBase() throws {
        let a = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let custom = [rule("tie-b.invalid", id: b, time: 2), rule("foreign.invalid", subscription: otherID),
                      rule("disabled.invalid", enabled: false), rule("tie-a.invalid", id: a, time: 2),
                      rule("earlier.invalid", time: 1)]
        let sets = [set("second.invalid"), set("disabled-set.invalid", enabled: false),
                    set("foreign-set.invalid", subscription: otherID), set("first.invalid")]
        let result = try project(custom, sets: sets)
        XCTAssertEqual(domains(result.routeRules), ["earlier.invalid", "tie-a.invalid", "tie-b.invalid",
                                                   "second.invalid", "first.invalid", "base.invalid"])
        XCTAssertEqual(result.routeRules.prefix(2).compactMap { $0["action"] as? String }, ["sniff", "hijack-dns"])
        assertJSONEqual(result.routeRules, (result.config["route"] as? [String: Any])?["rules"])
    }

    func testProjectionSkipsMissingNodeAndWholeSetWithMissingDependency() throws {
        let missingNode = rule("old-node.invalid", strategy: "renamed-node")
        let missingSet = set("valid-member.invalid", entries: [
            RuleSetEntry(type: "DOMAIN", value: "valid-member.invalid"),
            RuleSetEntry(type: "RULE-SET", value: "missing-set")
        ])
        let result = try project([missingNode, rule("valid.invalid")], sets: [missingSet, set("old-set-node.invalid", strategy: "renamed-node")])
        XCTAssertEqual(domains(result.routeRules), ["valid.invalid", "base.invalid"])
        XCTAssertTrue(missingNode.enabled)
        XCTAssertTrue(missingSet.enabled, "失效引用只从投影排除，不改变用户保存的启用偏好")
        XCTAssertNotNil(RuleRouting.enableError(for: missingNode, config: config()))
        XCTAssertNotNil(RuleRouting.enableError(for: missingSet, config: config()))
    }

    func testDisableEditAndDeletePreserveIdenticalIndependentBaseRule() throws {
        let identical = RuleRouting.customRouteRule(type: "DOMAIN", value: "duplicate.invalid", strategy: "DIRECT")
        let baseline = [identical]
        var custom = rule("duplicate.invalid")
        XCTAssertEqual(domains(try project([custom], base: baseline).routeRules), ["duplicate.invalid", "duplicate.invalid"])
        custom.enabled = false
        XCTAssertEqual(domains(try project([custom], base: baseline).routeRules), ["duplicate.invalid"])
        custom.enabled = true; custom.value = "edited.invalid"; custom.strategy = "test-node"
        let edited = try project([custom], base: baseline)
        XCTAssertEqual(domains(edited.routeRules), ["edited.invalid", "duplicate.invalid"])
        XCTAssertEqual(edited.routeRules.first { $0["domain"] as? String == "edited.invalid" }?["outbound"] as? String, "test-node")
        XCTAssertEqual(domains(try project([], base: baseline).routeRules), ["duplicate.invalid"])
    }

    func testReprojectionIsIdempotentAndPreservesModeUnknownFieldsAndDNS() throws {
        let input = config(mode: "Global")
        let custom = [rule("custom.invalid", strategy: "AUTO")]
        let first = try project(custom, configuration: input)
        let second = try project(custom, configuration: first.config)
        XCTAssertEqual(try ConfigCodec.render(first.config), try ConfigCodec.render(second.config))
        XCTAssertEqual(ProxyModeConfig.readMode(from: second.config), "Global")
        XCTAssertEqual(second.routeRules.first { $0["clash_mode"] as? String == "global" }?["outbound"] as? String, TungBoxConfig.tagGlobal)
        XCTAssertEqual((second.config["route"] as? [String: Any])?["final"] as? String, TungBoxConfig.tagManual)
        assertJSONEqual(second.config["dns"], input["dns"])
        assertJSONEqual(second.config["vendor"], input["vendor"])
        XCTAssertEqual((second.config["route"] as? [String: Any])?["vendor_route"] as? Bool, true)
    }

    func testRejectActionDoesNotCreateBlockOutboundAndInvalidValueStillThrows() throws {
        let result = try project([rule("rejected.invalid", strategy: "REJECT")])
        let rejected = try XCTUnwrap(result.routeRules.first { $0["domain"] as? String == "rejected.invalid" })
        XCTAssertEqual(rejected["action"] as? String, "reject")
        XCTAssertNil(rejected["outbound"])
        XCTAssertFalse((result.config["outbounds"] as? [[String: Any]] ?? []).contains { $0["tag"] as? String == TungBoxConfig.tagBlock })
        var invalid = rule("sctp"); invalid.type = "NETWORK"
        XCTAssertThrowsError(try project([invalid])) { error in
            XCTAssertTrue(error is RuleSetFormat.FormatError)
        }
    }

    func testLegacyMigrationRemovesOnlyExactKnownSetProjections() throws {
        let known = set("known.invalid", enabled: false)
        let generated = RuleRouting.customRouteRule(type: "DOMAIN", value: "known.invalid", strategy: "DIRECT")
        var decorated = generated; decorated["vendor_rule"] = "preserve"
        var original = config()
        var route = original["route"] as! [String: Any]
        let retained: [[String: Any]] = [["action": "sniff"], decorated, ["domain": "manual.invalid", "outbound": "direct"]]
        route["rules"] = [retained[0], generated, retained[1], retained[2]]
        original["route"] = route
        let migrated = RuleConfigProjector.legacyBase(in: original, ruleSets: [known])
        assertJSONEqual((migrated["route"] as? [String: Any])?["rules"], retained)
        assertJSONEqual(migrated["vendor"], original["vendor"])
        XCTAssertEqual(try ConfigCodec.render(RuleConfigProjector.legacyBase(in: migrated, ruleSets: [known])), try ConfigCodec.render(migrated))
    }

    func testProjectionUsesIsolatedStoreSnapshotsAndKeepsSavedBaseAndManualEditGuard() throws {
        try withTempStore(prefix: "tungbox-projector") { store, _ in
            let input = config()
            try store.saveRuleBase(ConfigCodec.render(input), for: subscriptionID)
            try store.saveRuleBase(ConfigCodec.render(config()), for: otherID)
            store.saveCustomRules([rule("mine.invalid"), rule("foreign.invalid", subscription: otherID)])
            try store.saveRuleSet(set("mine-set.invalid"))
            try store.saveRuleSet(set("foreign-set.invalid", subscription: otherID))
            let savedBase = try Data(contentsOf: store.ruleBaseURL(for: subscriptionID))
            let result = try RuleConfigProjector.project(
                config: input, subscriptionID: subscriptionID,
                base: store.baseRouteRules(for: subscriptionID),
                customRules: store.loadCustomRules(),
                ruleSets: store.loadRuleSets(for: subscriptionID).valid,
                fallbackProxyTag: "test-node"
            )
            XCTAssertEqual(domains(result.routeRules), ["mine.invalid", "mine-set.invalid", "base.invalid"])
            XCTAssertEqual(try Data(contentsOf: store.ruleBaseURL(for: subscriptionID)), savedBase)
            try store.saveRuleProjection(ConfigCodec.render(result.config), for: subscriptionID)
            try store.verifyRuleProjection(result.routeRules, for: subscriptionID)
            XCTAssertThrowsError(try store.verifyRuleProjection(result.routeRules + [["domain": "manual.invalid"]], for: subscriptionID))
            XCTAssertEqual(store.loadCustomRules().count, 2)
            XCTAssertEqual(store.loadRuleSets(for: otherID).valid.first?.name, "foreign-set.invalid")
        }
    }

    func testRuleRebuildingPreservesCurrentModeAndInvalidatesIdentityOnlyOnChange() throws {
        let base: [[String: Any]] = [
            ["action": "sniff"], ["protocol": "dns", "action": "hijack-dns"],
            ["clash_mode": "direct", "outbound": "direct"],
            ["clash_mode": "global", "outbound": TungBoxConfig.tagManual],
            ["ip_is_private": true, "outbound": "direct"]
        ]
        let generated = [RuleRouting.customRouteRule(type: "DOMAIN", value: "example.invalid", strategy: "DIRECT")]
        let original: [String: Any] = [
            "route": ["rules": RuleRouting.rebuild(base: base, generated: generated), "final": TungBoxConfig.tagManual],
            "outbounds": [["type": "selector", "tag": TungBoxConfig.tagManual, "outbounds": ["node"]],
                          ["type": "trojan", "tag": "node", "server": "node.invalid"]]
        ]
        for mode in ["Direct", "Global", "Rule"] {
            let running = ProxyModeConfig.ensureModeSupport(in: original, mode: mode, fallbackProxyTag: "node")
            let projected = RuleRouting.rebuildingRules(in: running, base: base, generated: generated, fallbackProxyTag: "node")
            XCTAssertEqual(try ConfigCodec.render(projected), try ConfigCodec.render(running))
            XCTAssertEqual(NodeDelayTestPolicy.configurationIdentity(try ConfigCodec.render(projected)),
                           NodeDelayTestPolicy.configurationIdentity(try ConfigCodec.render(running)))
        }
        let added = RuleRouting.customRouteRule(type: "DOMAIN", value: "added.invalid", strategy: "DIRECT")
        let changed = RuleRouting.rebuildingRules(in: ProxyModeConfig.ensureModeSupport(in: original, mode: "Global", fallbackProxyTag: "node"),
                                                  base: base, generated: generated + [added], fallbackProxyTag: "node")
        XCTAssertNotEqual(NodeDelayTestPolicy.configurationIdentity(try ConfigCodec.render(changed)),
                          NodeDelayTestPolicy.configurationIdentity(try ConfigCodec.render(original)))
    }

    // MARK: - Rule Set Runtime, Preferences & Validation

    func testRuleSetBundledInstallLocalizationRefreshAndSearch() throws {
        try withTemporaryDirectory(prefix: "TungBox-RuleSets") { root in
            let bundled = root.appendingPathComponent("bundled")
            let installed = root.appendingPathComponent("installed")
            try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)

            try Data("bundled-private".utf8).write(to: bundled.appendingPathComponent("geosite-private.srs"))
            try Data("bundled-cn".utf8).write(to: bundled.appendingPathComponent("geosite-cn.srs"))
            try Data("updated-private".utf8).write(to: installed.appendingPathComponent("geosite-private.srs"))

            try RuleSetRuntime.installBundledRuleSets(from: bundled, to: installed)
            XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent("geosite-private.srs")), Data("updated-private".utf8))
            XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent("geosite-cn.srs")), Data("bundled-cn".utf8))

            let localFile = installed.appendingPathComponent("geosite-private.srs")
            let config: [String: Any] = ["route": ["rule_set": [
                ["type": "remote", "tag": "geosite-private", "format": "binary",
                 "url": "https://example.com/private.srs", "download_detour": "direct", "update_interval": "7d"],
                ["type": "remote", "tag": "third-party", "format": "binary", "url": "https://example.com/third-party.srs"]
            ]]]
            let localized = RuleSetRuntime.localizeBuiltInRuleSets(in: config, ruleSetDirectory: installed)
            let sets = try XCTUnwrap((localized.config["route"] as? [String: Any])?["rule_set"] as? [[String: Any]])
            XCTAssertTrue(localized.didChange)
            XCTAssertEqual(sets[0]["type"] as? String, "local")
            XCTAssertEqual(sets[0]["path"] as? String, localFile.path)
            XCTAssertNil(sets[0]["url"])
            XCTAssertNil(sets[0]["download_detour"])
            XCTAssertNil(sets[0]["update_interval"])
            XCTAssertEqual(localized.remoteSources["geosite-private"]?.absoluteString, "https://example.com/private.srs")
            XCTAssertEqual(sets[1]["type"] as? String, "remote")

            let now = Date(timeIntervalSince1970: 2_000_000)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 86_400)], ofItemAtPath: localFile.path)
            XCTAssertTrue(RuleSetRuntime.needsRefresh(tag: "geosite-private", fileURL: localFile, now: now))
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-6 * 86_400)], ofItemAtPath: localFile.path)
            XCTAssertFalse(RuleSetRuntime.needsRefresh(tag: "geosite-private", fileURL: localFile, now: now))
            XCTAssertTrue(RuleSetRuntime.needsRefresh(tag: "geoip-cn", fileURL: installed.appendingPathComponent("missing.srs"), now: now))
        }

        let rows = [
            RuleInfo(customRuleID: nil, enabled: false, id: "", type: "", value: "# 当前配置规则", strategy: "", count: "", note: "", isSection: true),
            RuleInfo(customRuleID: nil, enabled: true, id: "1", type: "DOMAIN", value: "example.com", strategy: "代理", count: "0", note: "示例", isSection: false),
            RuleInfo(customRuleID: nil, enabled: true, id: "2", type: "IP-CIDR", value: "192.0.2.0/24", strategy: "直连", count: "0", note: "测试网段", isSection: false)
        ]
        let filtered = rows.filter {
            RuleSearch.matches(type: $0.type, value: $0.value, strategy: $0.strategy, note: $0.note, isSection: $0.isSection, query: "example")
        }
        XCTAssertEqual(filtered.count, 2)
        XCTAssertTrue(filtered[0].isSection)
        XCTAssertEqual(filtered[1].value, "example.com")

        XCTAssertEqual(RuleSetRuntime.cachePreparationAction(hasLocalSRS: true, hasConnected: false), .decompileLocal)
        XCTAssertEqual(RuleSetRuntime.cachePreparationAction(hasLocalSRS: false, hasConnected: false), .waitForConnection)
        XCTAssertEqual(RuleSetRuntime.cachePreparationAction(hasLocalSRS: false, hasConnected: true), .download)
    }

    func testRuleSetURLPreferencesOverrideAndFallback() throws {
        try withIsolatedDefaults(prefix: "TungBox.RuleSetURLPreferencesTests") { defaults, suite in
            let tag = TungBoxConfig.ruleSetCN
            let builtIn = try XCTUnwrap(TungBoxConfig.defaultRuleSetURLs[tag])
            let subscription = "https://example.com/subscription.srs"
            XCTAssertEqual(TungBoxConfig.ruleSetURLOverride(for: tag, defaults: defaults), "")
            XCTAssertEqual(TungBoxConfig.resolvedRuleSetURL(for: tag, subscriptionURLs: [tag: subscription], defaults: defaults), subscription)

            TungBoxConfig.setRuleSetURL(builtIn, for: tag, defaults: defaults)
            let reloaded = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertEqual(TungBoxConfig.ruleSetURLOverride(for: tag, defaults: reloaded), builtIn)
            XCTAssertEqual(TungBoxConfig.resolvedRuleSetURL(for: tag, subscriptionURLs: [tag: subscription], defaults: reloaded), builtIn)

            TungBoxConfig.setRuleSetURL("", for: tag, defaults: reloaded)
            XCTAssertEqual(TungBoxConfig.resolvedRuleSetURL(for: tag, subscriptionURLs: [tag: subscription], defaults: reloaded), subscription)
            XCTAssertEqual(TungBoxConfig.resolvedRuleSetURL(for: tag, subscriptionURLs: [:], defaults: reloaded), builtIn)
        }
    }

    @MainActor
    func testRuleSetCacheRequestsTokenLifecycleAndAtomicPublish() throws {
        let state = RuleSetCacheRequests()
        let rows = state.beginRows()
        XCTAssertTrue(state.isCurrentRows(rows))
        _ = state.beginRows()
        XCTAssertFalse(state.isCurrentRows(rows))
        let old = state.begin(tag: "cn")
        let latest = state.begin(tag: "cn")
        XCTAssertFalse(state.finish(tag: "cn", request: old))
        XCTAssertTrue(state.finish(tag: "cn", request: latest))
        let pending = state.begin(tag: "cn")
        let pendingRows = state.beginRows()
        state.invalidate()
        XCTAssertFalse(state.isCurrentRows(pendingRows))
        XCTAssertFalse(state.finish(tag: "cn", request: pending))

        state.beginManualRefresh()
        let staleManual = UUID()
        state.trackManual(staleManual)
        state.beginManualRefresh()
        let first = UUID(), second = UUID(), stale = UUID()
        for request in [first, second, stale] { state.trackManual(request) }
        XCTAssertNil(state.completeManual(staleManual, succeeded: true))
        XCTAssertNil(state.completeManual(first, succeeded: true))
        XCTAssertNil(state.completeManual(second, succeeded: false))
        XCTAssertEqual(state.completeManual(stale, succeeded: false, discarded: true),
                       .init(succeeded: 1, failed: 1, discarded: 1))
        XCTAssertNil(state.completeManual(first, succeeded: true))
        state.beginManualRefresh(); state.trackManual(staleManual); state.invalidate()
        XCTAssertNil(state.completeManual(staleManual, succeeded: true))

        try withTemporaryDirectory(prefix: "TungBox-CachePublish") { root in
            let srs = root.appendingPathComponent("cn.srs"), json = root.appendingPathComponent("cn.json")
            let downloaded = root.appendingPathComponent("new.srs"), extracted = root.appendingPathComponent("new.json")
            try Data("old-srs".utf8).write(to: srs); try Data("old-json".utf8).write(to: json)
            try Data("new-srs".utf8).write(to: downloaded)
            XCTAssertThrowsError(try RuleSetCacheRequests.publish(srs: downloaded, json: root.appendingPathComponent("missing.json"), toSRS: srs, toJSON: json))
            XCTAssertEqual(try Data(contentsOf: srs), Data("old-srs".utf8))
            XCTAssertEqual(try Data(contentsOf: json), Data("old-json".utf8))
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".backup-") })

            try Data("new-srs".utf8).write(to: downloaded); try Data("new-json".utf8).write(to: extracted)
            try RuleSetCacheRequests.publish(srs: downloaded, json: extracted, toSRS: srs, toJSON: json)
            XCTAssertEqual(try Data(contentsOf: srs), Data("new-srs".utf8))
            XCTAssertEqual(try Data(contentsOf: json), Data("new-json".utf8))
        }
    }

    @MainActor
    func testRuleConfigValidatorOffMainQueueAndCleanup() async throws {
        try await withTemporaryDirectory(prefix: "TungBox-Validator") { directory in
            let validator = RuleConfigValidator()
            let started = AsyncGate()
            let release = DispatchSemaphore(value: 0)
            let validation = Task {
                try await validator.validate("{}", directory: directory) { url in
                    XCTAssertFalse(Thread.isMainThread)
                    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{}")
                    started.signal()
                    guard release.wait(timeout: .now() + 3) == .success else { throw ValidationFailure.timedOut }
                }
            }
            defer { release.signal() }
            await started.wait()
            let coordinator = RuntimeCoordinator()
            let request = coordinator.begin(.init(systemProxyEnabled: false, tunEnabled: false,
                mixedProxyPort: 7890, reason: "mock off", forceRestart: false, refreshNodeDelays: false))
            let switchFinished = try await coordinator.performBlocking(for: request) { true }
            XCTAssertTrue(switchFinished)
            release.signal()
            try await validation.value
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

            do {
                try await validator.validate("{}", directory: directory) { _ in throw ValidationFailure.invalid }
                XCTFail("校验失败应阻止提交候选配置")
            } catch ValidationFailure.invalid { }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }
}
