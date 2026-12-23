import Foundation

/// 模式配置转换。调用方明确传入模式与节点回退值，不读取窗口或运行状态。
enum ProxyModeConfig {
    /// sing-box only accepts modes declared by startup rules or default_mode.
    /// Add Rule to transient configs when a Global/Direct startup would omit it.
    static func ensuringRuntimeRuleMode(in config: [String: Any]) -> [String: Any] {
        guard readMode(from: config).caseInsensitiveCompare("Rule") != .orderedSame else { return config }
        var route = config["route"] as? [String: Any] ?? [:]
        var rules = route["rules"] as? [[String: Any]] ?? []
        let dns = config["dns"] as? [String: Any] ?? [:]
        guard !containsRuleMode(rules), !containsRuleMode(dns["rules"] as? [[String: Any]] ?? []) else { return config }
        let outbounds = config["outbounds"] as? [[String: Any]] ?? []
        let final = (route["final"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let fallback = final ?? outbounds.first?["tag"] as? String, !fallback.isEmpty else { return config }
        // This last rule uses the same outbound as the implicit route fallback.
        // Earlier custom rules keep their priority; saved editor configs stay intact.
        rules.append(["clash_mode": "Rule", "outbound": fallback])
        route["rules"] = rules
        var runtime = config
        runtime["route"] = route
        return runtime
    }

    private static func containsRuleMode(_ rules: [[String: Any]]) -> Bool {
        rules.contains { rule in
            (rule["clash_mode"] as? String)?.caseInsensitiveCompare("Rule") == .orderedSame
                || containsRuleMode(rule["rules"] as? [[String: Any]] ?? [])
        }
    }

    static func readMode(from config: [String: Any]) -> String {
        let experimental = config["experimental"] as? [String: Any]
        let clashAPI = experimental?["clash_api"] as? [String: Any]
        return (clashAPI?["default_mode"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Rule"
    }

    /// Repair a dangling `route.default_domain_resolver` that points at a DNS server
    /// tag no longer present in `dns.servers` (a stale reference left over from an
    /// older config, e.g. "dns-cn"). Returns the repaired config text, or nil if no
    /// change was needed.
    static func repairDefaultDomainResolver(inConfigText text: String) -> String? {
        guard var config = ConfigCodec.parseObject(from: text),
              var route = config["route"] as? [String: Any],
              let dns = config["dns"] as? [String: Any],
              let servers = dns["servers"] as? [[String: Any]],
              let firstTag = servers.first?["tag"] as? String else { return nil }
        let definedTags = Set(servers.compactMap { $0["tag"] as? String })
        let resolver = route["default_domain_resolver"]
        let resolverTag = (resolver as? String) ?? (resolver as? [String: Any])?["server"] as? String
        guard let tag = resolverTag, !definedTags.contains(tag) else { return nil }
        route["default_domain_resolver"] = firstTag
        config["route"] = route
        return try? ConfigCodec.render(config)
    }

    /// Migrates legacy standard Clash/sing-box default ports (`7890` / `9090`) in
    /// persisted profiles to TungBox's dedicated ports (`17890` / `19090`) so existing
    /// profiles seamlessly stop colliding with other Clash/sing-box instances.
    static func migrateLegacyDefaultPorts(in config: [String: Any]) -> (config: [String: Any], changed: Bool) {
        var updated = config
        var changed = false

        if var inbounds = updated["inbounds"] as? [[String: Any]] {
            var inboundsChanged = false
            for index in inbounds.indices {
                let type = (inbounds[index]["type"] as? String ?? "").lowercased()
                let listen = (inbounds[index]["listen"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let isLocal = listen.isEmpty || listen == "127.0.0.1" || listen == "localhost" || listen == "::1"
                if type == "mixed", isLocal,
                   (inbounds[index]["listen_port"] as? Int) == TungBoxConfig.legacyMixedPort {
                    inbounds[index]["listen_port"] = TungBoxConfig.mixedPort
                    inboundsChanged = true
                    changed = true
                }
            }
            if inboundsChanged {
                updated["inbounds"] = inbounds
            }
        }

        if var experimental = updated["experimental"] as? [String: Any],
           var clashAPI = experimental["clash_api"] as? [String: Any],
           let controller = clashAPI["external_controller"] as? String {
            let normalized = controller.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let legacyControllers: Set<String> = [
                "127.0.0.1:\(TungBoxConfig.legacyClashAPIPort)",
                "localhost:\(TungBoxConfig.legacyClashAPIPort)",
                ":\(TungBoxConfig.legacyClashAPIPort)"
            ]
            if legacyControllers.contains(normalized) {
                clashAPI["external_controller"] = TungBoxConfig.clashAPIListen
                experimental["clash_api"] = clashAPI
                updated["experimental"] = experimental
                changed = true
            }
        }

        return (updated, changed)
    }

    static func ensureModeSupport(in config: [String: Any], mode: String, fallbackProxyTag: String) -> [String: Any] {
        var config = config
        var experimental = config["experimental"] as? [String: Any] ?? [:]
        var clashAPI = experimental["clash_api"] as? [String: Any] ?? [:]
        if clashAPI["external_controller"] == nil {
            clashAPI["external_controller"] = TungBoxConfig.clashAPIListen
        }
        clashAPI.removeValue(forKey: "secret")
        clashAPI["default_mode"] = mode
        experimental["clash_api"] = clashAPI
        config["experimental"] = experimental

        var outbounds = config["outbounds"] as? [[String: Any]] ?? []
        if !outbounds.contains(where: { ($0["tag"] as? String) == "direct" }) {
            outbounds.append(["type": "direct", "tag": "direct"])
        }
        outbounds = ensureGlobalSelector(in: outbounds)
        config["outbounds"] = outbounds

        let proxyTag = preferredProxyTag(from: outbounds, fallback: fallbackProxyTag)
        // Global clash mode routes through the dedicated 全局 selector (manual node
        // pick) when present; otherwise fall back to the main proxy group.
        let globalTag = outbounds.contains { ($0["tag"] as? String) == TungBoxConfig.tagGlobal }
            ? TungBoxConfig.tagGlobal
            : proxyTag
        var route = config["route"] as? [String: Any] ?? [:]
        var rules = route["rules"] as? [[String: Any]] ?? []
        let dns = config["dns"] as? [String: Any] ?? [:]
        let servers = dns["servers"] as? [[String: Any]] ?? []
        let hosts = servers.first { ($0["tag"] as? String) == "dns-hosts" }?["predefined"] as? [String: Any] ?? [:]
        let hostsDomains = hosts.keys.sorted()
        let generatedHostsRules = hostsOverrideRules(in: config)
        let generatedHostsObjects = generatedHostsRules.map { NSDictionary(dictionary: $0) }
        rules.removeAll { rule in
            isManagedRuntimeRule(rule, hostsDomains: hostsDomains)
                || generatedHostsObjects.contains { $0.isEqual(to: rule) }
        }
        var prefixRules: [[String: Any]] = [
            ["action": "sniff"],
            ["protocol": "dns", "action": "hijack-dns"]
        ]
        prefixRules += generatedHostsRules
        prefixRules.append(["clash_mode": "direct", "outbound": "direct"])
        prefixRules.append(["clash_mode": "global", "outbound": globalTag])
        rules = prefixRules + rules
        route["rules"] = rules
        // sing-box 1.12+: outbound dials that chain to domain-based routing require a
        // default domain resolver pointing at a *defined* DNS server. A nil value — or
        // a dangling reference (e.g. a stale "dns-cn" no longer present in dns.servers,
        // left over from an older config) — makes sing-box FATAL. Repoint it to the
        // first available server.
        if let dns = config["dns"] as? [String: Any],
           let servers = dns["servers"] as? [[String: Any]],
           let firstTag = servers.first?["tag"] as? String {
            let definedTags = Set(servers.compactMap { $0["tag"] as? String })
            let resolver = route["default_domain_resolver"]
            let resolverTag = (resolver as? String) ?? (resolver as? [String: Any])?["server"] as? String
            if resolverTag == nil || !definedTags.contains(resolverTag!) {
                route["default_domain_resolver"] = firstTag
            }
        }
        config["route"] = route

        return config
    }

    static func hostsOverrideRules(in config: [String: Any]) -> [[String: Any]] {
        let dns = config["dns"] as? [String: Any] ?? [:]
        let servers = dns["servers"] as? [[String: Any]] ?? []
        let hosts = servers.first { ($0["tag"] as? String) == "dns-hosts" }?["predefined"] as? [String: [String]] ?? [:]
        let strategy = dns["strategy"] as? String ?? ""
        var rules: [[String: Any]] = []
        for domain in hosts.keys.sorted() {
            guard let address = preferredHostsAddress(hosts[domain] ?? [], strategy: strategy) else { continue }
            // IP destinations already carry a sniffed/reverse-mapped Domain.
            // FQDN destinations must retain their name for subsequent route rules.
            for version in [4, 6] {
                rules.append(["domain": [domain], "ip_version": version,
                              "action": "route-options", "override_address": address])
            }
        }
        if !hosts.isEmpty {
            rules.append(["domain": hosts.keys.sorted(), "action": "resolve", "server": "dns-hosts"])
            // Hosts mappings are explicit local overrides: select direct before
            // global mode and subscription/custom domain proxy rules can match.
            rules.append(["domain": hosts.keys.sorted(), "action": "route", "outbound": "direct"])
        }
        return rules
    }

    static func preferredHostsAddress(_ addresses: [String], strategy: String) -> String? {
        let valid = addresses.filter { DNSConfig.isValidIPAddress($0) }
        let v4 = valid.first { !$0.contains(":") }
        let v6 = valid.first { $0.contains(":") }
        switch strategy {
        case "ipv4_only": return v4
        case "ipv6_only": return v6
        case "prefer_ipv4": return v4 ?? v6
        case "prefer_ipv6": return v6 ?? v4
        default: return valid.first
        }
    }

    /// Remove only rules matching the old hosts snapshot before replacing DNS.
    static func removingHostsRules(in config: [String: Any]) -> [String: Any] {
        var result = config
        var route = config["route"] as? [String: Any] ?? [:]
        let domains = hostsDomains(in: config)
        let generatedHostsObjects = hostsOverrideRules(in: config).map { NSDictionary(dictionary: $0) }
        var rules = route["rules"] as? [[String: Any]] ?? []
        rules.removeAll { rule in
            if generatedHostsObjects.contains(where: { $0.isEqual(to: rule) }) { return true }
            guard rule["action"] as? String == "resolve" else { return false }
            if Set(rule.keys) == Set(["action", "domain", "server"]), rule["server"] as? String == "dns-hosts" { return true }
            return !domains.isEmpty && Set(rule.keys) == Set(["action", "domain"])
                && (rule["domain"] as? [String])?.sorted() == domains
        }
        route["rules"] = rules
        result["route"] = route
        return result
    }

    private static func hostsDomains(in config: [String: Any]) -> [String] {
        let dns = config["dns"] as? [String: Any] ?? [:]
        let servers = dns["servers"] as? [[String: Any]] ?? []
        let hosts = servers.first { ($0["tag"] as? String) == "dns-hosts" }?["predefined"] as? [String: Any] ?? [:]
        return hosts.keys.sorted()
    }

    private static func isManagedRuntimeRule(_ rule: [String: Any], hostsDomains: [String]) -> Bool {
        if let action = (rule["action"] as? String)?.lowercased() {
            if action == "sniff" { return true }
            if action == "hijack-dns",
               (rule["protocol"] as? String)?.lowercased() == "dns" {
                return true
            }
            if action == "resolve", rule["domain"] is [String] {
                let keys = Set(rule.keys)
                if keys == Set(["action", "domain", "server"]), rule["server"] as? String == "dns-hosts" {
                    return true
                }
                // Migrate only the exact legacy generated rule for this snapshot.
                if keys == Set(["action", "domain"]), !hostsDomains.isEmpty,
                   (rule["domain"] as? [String])?.sorted() == hostsDomains {
                    return true
                }
            }
        }
        guard let clashMode = (rule["clash_mode"] as? String)?.lowercased() else { return false }
        return clashMode == "direct" || clashMode == "global"
    }

    /// Ensures a built-in 故障转移 (Fallback) group exists for configs that were generated
    /// before Fallback support was added. Uses sing-box's native `urltest` with high tolerance
    /// so the active node stays sticky until it actually fails.
    static func ensureFallbackGroup(in outbounds: [[String: Any]]) -> (outbounds: [[String: Any]], changed: Bool) {
        let virtualTypes: Set<String> = ["selector", "urltest", "url-test", "fallback", "direct", "block", "dns"]
        let nodeTags = outbounds.compactMap { outbound -> String? in
            let type = (outbound["type"] as? String ?? "").lowercased()
            guard !virtualTypes.contains(type), let tag = outbound["tag"] as? String else { return nil }
            return tag
        }
        guard !nodeTags.isEmpty else { return (outbounds, false) }

        var updated = outbounds
        var changed = false

        if !updated.contains(where: { ($0["tag"] as? String) == TungBoxConfig.tagFallback }) {
            let fallbackOutbound: [String: Any] = [
                "type": "urltest",
                "tag": TungBoxConfig.tagFallback,
                "outbounds": nodeTags,
                "url": TungBoxConfig.urlTestURL,
                "interval": TungBoxConfig.urlTestIntervalString,
                "tolerance": TungBoxConfig.fallbackToleranceMs,
                "idle_timeout": "10m",
                "interrupt_exist_connections": true
            ]
            if let autoIdx = updated.firstIndex(where: { ($0["tag"] as? String) == TungBoxConfig.tagAuto }) {
                updated.insert(fallbackOutbound, at: autoIdx + 1)
            } else if let manualIdx = updated.firstIndex(where: { ($0["tag"] as? String) == TungBoxConfig.tagManual }) {
                updated.insert(fallbackOutbound, at: manualIdx)
            } else {
                updated.insert(fallbackOutbound, at: 0)
            }
            changed = true
        }

        if let manualIdx = updated.firstIndex(where: {
            ($0["tag"] as? String) == TungBoxConfig.tagManual && ($0["type"] as? String)?.lowercased() == "selector"
        }) {
            var members = updated[manualIdx]["outbounds"] as? [String] ?? []
            if !members.contains(TungBoxConfig.tagFallback) {
                let insertIdx = members.firstIndex(of: TungBoxConfig.tagAuto).map { $0 + 1 } ?? 0
                members.insert(TungBoxConfig.tagFallback, at: min(insertIdx, members.count))
                updated[manualIdx]["outbounds"] = members
                changed = true
            }
        }

        return (updated, changed)
    }

    static func ensureFallbackGroup(in config: [String: Any]) -> (config: [String: Any], changed: Bool) {
        guard let outbounds = config["outbounds"] as? [[String: Any]] else { return (config, false) }
        let result = ensureFallbackGroup(in: outbounds)
        guard result.changed else { return (config, false) }
        var updated = config
        updated["outbounds"] = result.outbounds
        return (updated, true)
    }

    /// Ensure a dedicated 全局 (Global) selector exists for clash global mode.
    /// Members are [自动选择, 故障转移] + custom groups + all subscription nodes, defaulting to 自动选择, so the
    /// user can either ride auto-select or manually pin a node for global mode. Kept
    /// in sync (members refreshed) so newly added nodes show up; never reorders the
    /// existing groups, so `preferredProxyTag` still resolves to 节点选择.
    private static func ensureGlobalSelector(in outbounds: [[String: Any]]) -> [[String: Any]] {
        let virtualTypes: Set<String> = ["selector", "urltest", "url-test", "fallback", "direct", "block", "dns"]
        let customGroupTypes: Set<String> = ["selector", "urltest"]
        let builtInGroups: Set<String> = [TungBoxConfig.tagAuto, TungBoxConfig.tagFallback, TungBoxConfig.tagManual, TungBoxConfig.tagGlobal]
        let nodeTags = outbounds.compactMap { outbound -> String? in
            let type = (outbound["type"] as? String ?? "").lowercased()
            guard !virtualTypes.contains(type), let tag = outbound["tag"] as? String else { return nil }
            return tag
        }
        guard !nodeTags.isEmpty else { return outbounds }

        let customGroupTags = outbounds.compactMap { outbound -> String? in
            let type = (outbound["type"] as? String ?? "").lowercased()
            guard customGroupTypes.contains(type),
                  let tag = outbound["tag"] as? String,
                  !builtInGroups.contains(tag),
                  !NodeGroupProjector.isCompanionAutoTag(tag) else { return nil }
            return tag
        }

        let hasAuto = outbounds.contains { ($0["tag"] as? String) == TungBoxConfig.tagAuto }
        let hasFallback = outbounds.contains { ($0["tag"] as? String) == TungBoxConfig.tagFallback }
        let members = (hasAuto ? [TungBoxConfig.tagAuto] : [])
            + (hasFallback ? [TungBoxConfig.tagFallback] : [])
            + customGroupTags
            + nodeTags
        let defaultMember = hasAuto ? TungBoxConfig.tagAuto : (nodeTags.first ?? "")

        var outbounds = outbounds
        if let index = outbounds.firstIndex(where: { ($0["tag"] as? String) == TungBoxConfig.tagGlobal }) {
            // Refresh members but preserve the user's current manual pick.
            outbounds[index]["outbounds"] = members
            if let current = outbounds[index]["default"] as? String, members.contains(current) {
                outbounds[index]["default"] = current
            } else {
                outbounds[index]["default"] = defaultMember
            }
        } else {
            outbounds.append([
                "type": "selector",
                "tag": TungBoxConfig.tagGlobal,
                "outbounds": members,
                "default": defaultMember,
                "interrupt_exist_connections": true
            ])
        }
        return outbounds
    }

    /// fallback 沿用调用方当前首个节点；不能改从 outbounds 推断，以免改变已有行为。
    static func preferredProxyTag(from outbounds: [[String: Any]], fallback: String) -> String {
        if let selector = outbounds.first(where: { ($0["type"] as? String)?.lowercased() == "selector" }),
           let tag = selector["tag"] as? String {
            return tag
        }
        if let urltest = outbounds.first(where: { ["urltest", "url-test"].contains((($0["type"] as? String) ?? "").lowercased()) }),
           let tag = urltest["tag"] as? String {
            return tag
        }
        return fallback
    }

    /// Preserves user-configured selector `default` values from an existing configuration
    /// into a newly generated configuration (e.g. from subscription refresh). If a
    /// previously selected node still exists in the new selector members, keep it.
    static func preserveSelectorDefaults(from existingConfigText: String, into newConfigText: String) -> String {
        guard let existingConfig = ConfigCodec.parseObject(from: existingConfigText),
              let existingOutbounds = existingConfig["outbounds"] as? [[String: Any]],
              var newConfig = ConfigCodec.parseObject(from: newConfigText),
              var newOutbounds = newConfig["outbounds"] as? [[String: Any]] else {
            return newConfigText
        }

        var existingDefaults: [String: String] = [:]
        for outbound in existingOutbounds {
            if (outbound["type"] as? String)?.lowercased() == "selector",
               let tag = outbound["tag"] as? String,
               let def = outbound["default"] as? String, !def.isEmpty {
                existingDefaults[tag] = def
            }
        }

        guard !existingDefaults.isEmpty else { return newConfigText }

        var changed = false
        // Importers may omit the app-managed Global selector. Recreate its
        // current members before carrying over the previous explicit choice.
        if existingDefaults[TungBoxConfig.tagGlobal] != nil {
            let supported = ensureGlobalSelector(in: newOutbounds)
            changed = !NSArray(array: supported).isEqual(to: newOutbounds)
            newOutbounds = supported
        }
        for i in newOutbounds.indices {
            if (newOutbounds[i]["type"] as? String)?.lowercased() == "selector",
               let tag = newOutbounds[i]["tag"] as? String,
               let existingDefault = existingDefaults[tag] {
                let members = newOutbounds[i]["outbounds"] as? [String] ?? []
                if members.contains(existingDefault) {
                    newOutbounds[i]["default"] = existingDefault
                    changed = true
                }
            }
        }

        guard changed else { return newConfigText }
        newConfig["outbounds"] = newOutbounds
        return (try? ConfigCodec.render(newConfig)) ?? newConfigText
    }
}
