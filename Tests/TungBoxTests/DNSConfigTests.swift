import Foundation
import XCTest
@testable import TungBox

final class DNSConfigTests: XCTestCase {
    private func hostsConfig(_ hosts: [String: [String]], rules: [[String: Any]] = []) -> [String: Any] {
        ["dns": ["servers": [["tag": "dns-hosts", "type": "hosts", "predefined": hosts]], "strategy": "prefer_ipv4"],
         "route": ["rules": rules], "outbounds": [["type": "direct", "tag": "direct"]]]
    }

    private func applyRuleMode(_ value: [String: Any]) -> [String: Any] {
        ProxyModeConfig.ensureModeSupport(in: value, mode: "Rule", fallbackProxyTag: "direct")
    }

    // MARK: - Hosts & Routing Integration

    func testHostsParsingAndIPValidation() {
        let result = DNSConfig.parseHostsEntries(
            systemHosts: "1.2.3.4 EXAMPLE.test alias.test # comment\n1.2.3.4 alias.test\ninvalid bad.test\n::1 localhost\n",
            customHosts: "EXAMPLE.test=::1;127.0.0.2,invalid\ncustom.test=192.0.2.1"
        )
        XCTAssertEqual(result["example.test"], ["::1", "127.0.0.2"])
        XCTAssertEqual(result["alias.test"], ["1.2.3.4"])
        XCTAssertNil(result["localhost"])
        XCTAssertNil(result["bad.test"])
        XCTAssertNil(DNSConfig.parseHostsEntries(systemHosts: nil, customHosts: "custom.test=192.0.2.1")["alias.test"])

        for valid in ["127.0.0.1", "192.168.1.1", "::1", "240e:ff:e020:99b::1"] {
            XCTAssertTrue(DNSConfig.isValidIPAddress(valid), valid)
        }
        for invalid in ["not.an.ip", "999.999.999.999", ""] {
            XCTAssertFalse(DNSConfig.isValidIPAddress(invalid), invalid)
        }
    }

    func testDNSHostsSourceUsesMergedSnapshotAndStrategy() throws {
        let dns = DNSConfig.buildSingBoxDNS(hostsEntries: ["snapshot.test": ["127.0.0.1"]])
        let servers = try XCTUnwrap(dns["servers"] as? [[String: Any]])
        let hosts = try XCTUnwrap(servers.first { $0["tag"] as? String == "dns-hosts" })
        XCTAssertEqual(hosts["path"] as? [String], ["/dev/null"])
        XCTAssertEqual(hosts["predefined"] as? [String: [String]], ["snapshot.test": ["127.0.0.1"]])

        let empty = DNSConfig.buildSingBoxDNS(hostsEntries: [:])
        XCTAssertFalse((empty["servers"] as? [[String: Any]] ?? []).contains { $0["tag"] as? String == "dns-hosts" })

        let addresses = ["invalid", "::1", "127.0.0.1"]
        XCTAssertEqual(ProxyModeConfig.preferredHostsAddress(addresses, strategy: "prefer_ipv4"), "127.0.0.1")
        XCTAssertEqual(ProxyModeConfig.preferredHostsAddress(addresses, strategy: "prefer_ipv6"), "::1")
        XCTAssertNil(ProxyModeConfig.preferredHostsAddress(["::1"], strategy: "ipv4_only"))
        XCTAssertNil(ProxyModeConfig.preferredHostsAddress(["127.0.0.1"], strategy: "ipv6_only"))
    }

    func testHostsModeRebuildPreservesUserRulesAndWinsInEveryMode() throws {
        let user: [String: Any] = ["action": "resolve", "domain": ["user.test"], "server": "custom"]
        let route: [String: Any] = ["domain": ["mapped.test"], "outbound": "direct"]
        let first = applyRuleMode(hostsConfig(["mapped.test": ["127.0.0.1"]], rules: [user, route]))
        let second = applyRuleMode(first)
        assertJSONEqual(first, second)
        let rules = try XCTUnwrap((second["route"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertEqual(rules[2]["override_address"] as? String, "127.0.0.1")
        XCTAssertEqual(rules[2]["ip_version"] as? Int, 4)
        XCTAssertEqual(rules[3]["ip_version"] as? Int, 6)
        XCTAssertEqual(rules[4]["action"] as? String, "resolve")
        XCTAssertEqual(rules[4]["server"] as? String, "dns-hosts")
        assertJSONEqual(rules[rules.count - 2], user)
        assertJSONEqual(rules.last, route)

        let entries = DNSConfig.parseHostsEntries(systemHosts: "124.113.85.3 ops-test.zdxlz.com", customHosts: "")
        let proxyRule: [String: Any] = ["domain_suffix": "zdxlz.com", "action": "route", "outbound": "proxy"]
        for mode in ["Rule", "Global", "Direct"] {
            for domainRules in [[proxyRule], []] {
                var source = hostsConfig(entries, rules: domainRules)
                source["outbounds"] = [["type": "direct", "tag": "direct"], ["type": "direct", "tag": "proxy"]]
                let result = ProxyModeConfig.ensureModeSupport(in: source, mode: mode, fallbackProxyTag: "proxy")
                let modeRules = try XCTUnwrap((result["route"] as? [String: Any])?["rules"] as? [[String: Any]])
                XCTAssertEqual(modeRules[2]["override_address"] as? String, "124.113.85.3")
                let firstTerminal = try XCTUnwrap(modeRules.first { $0["outbound"] != nil })
                XCTAssertEqual(firstTerminal["domain"] as? [String], ["ops-test.zdxlz.com"])
                XCTAssertEqual(firstTerminal["outbound"] as? String, "direct")
                assertJSONEqual(result, ProxyModeConfig.ensureModeSupport(in: result, mode: mode, fallbackProxyTag: "proxy"))

                let disabled = ProxyModeConfig.ensureModeSupport(
                    in: DNSConfig.replacingDNS(in: result, with: ["servers": []]),
                    mode: mode, fallbackProxyTag: "proxy"
                )
                let remaining = (disabled["route"] as? [String: Any])?["rules"] as? [[String: Any]] ?? []
                XCTAssertFalse(remaining.contains { $0["domain"] as? [String] == ["ops-test.zdxlz.com"] })
            }
        }
    }

    func testReplacingHostsRemovesOldOverridesAndMigratesLegacyRule() throws {
        let old = hostsConfig(["old.test": ["127.0.0.1"]], rules: [
            ["action": "resolve", "domain": ["old.test"]],
            ["action": "resolve", "domain": ["user.test"]]
        ])
        let newDNS: [String: Any] = ["servers": [["tag": "dns-hosts", "predefined": ["new.test": ["127.0.0.2"]]]]]
        let updated = applyRuleMode(DNSConfig.replacingDNS(in: applyRuleMode(old), with: newDNS))
        let rules = try XCTUnwrap((updated["route"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertFalse(rules.contains { ($0["domain"] as? [String]) == ["old.test"] })
        XCTAssertTrue(rules.contains { ($0["domain"] as? [String]) == ["user.test"] })
        XCTAssertTrue(rules.contains { $0["override_address"] as? String == "127.0.0.2" })

        let disabled = applyRuleMode(DNSConfig.replacingDNS(in: updated, with: ["servers": []]))
        let disabledRules = try XCTUnwrap((disabled["route"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertFalse(disabledRules.contains { $0["override_address"] != nil })
    }

    func testReadSystemHostsPreferencePersistsAcrossDefaultsReload() throws {
        try withIsolatedDefaults(prefix: "TungBox.DNSConfigTests.hostsPref") { defaults, suite in
            DNSConfig.setReadSystemHosts(true, defaults: defaults)
            XCTAssertTrue(DNSConfig.readSystemHosts(from: defaults))
            let reloaded = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertTrue(DNSConfig.readSystemHosts(from: reloaded))
            DNSConfig.setReadSystemHosts(false, defaults: reloaded)
            XCTAssertFalse(DNSConfig.readSystemHosts(from: defaults))
        }
    }

    // MARK: - Fake-IP Range & Cache Preferences

    func testFakeIPCIDRValidationAndPersistence() throws {
        for value in ["0.0.0.0/0", "255.255.255.255/32", "198.18.0.0/15", "192.168.1.42/24", DNSConfig.defaultFakeIPRange] {
            XCTAssertTrue(DNSConfig.isValidIPv4CIDR(value), value)
        }
        for value in ["abc/24", "1.2.3.4/99", "1.2.3.4/33", "1.2.3.4/-1", "1.2.3.4/+1", "1.2.3.4/",
                      "1.2.3.4/2/4", "1.2.3/24", "256.2.3.4/24", "::1/128", "::/0", "1.2.3.4", "1.2.3.4/ 24"] {
            XCTAssertFalse(DNSConfig.isValidIPv4CIDR(value), value)
        }

        try withIsolatedDefaults(prefix: "TungBox.DNSConfigTests.fakeIP") { defaults, suite in
            for invalid in ["abc/24", "198.18.0.0/99", "::/0"] {
                defaults.set(invalid, forKey: "dnsFakeIPRange")
                XCTAssertEqual(DNSConfig.readFakeIPRange(from: defaults), DNSConfig.defaultFakeIPRange)
                XCTAssertEqual(defaults.string(forKey: "dnsFakeIPRange"), invalid)
            }
            XCTAssertTrue(DNSConfig.setFakeIPRange(" 192.0.2.0/24 \n", defaults: defaults))
            XCTAssertEqual(DNSConfig.readFakeIPRange(from: defaults), "192.0.2.0/24")
            XCTAssertFalse(DNSConfig.setFakeIPRange("192.0.2.0/99", defaults: defaults))
            let reloaded = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertEqual(DNSConfig.readFakeIPRange(from: reloaded), "192.0.2.0/24")
            XCTAssertTrue(DNSConfig.setFakeIPRange(" \n", defaults: defaults))
            XCTAssertEqual(DNSConfig.readFakeIPRange(from: defaults), DNSConfig.defaultFakeIPRange)
        }
    }

    func testFakeIPCacheConfigRepairsTypedLegacyAndLeavesNonFakeIPUntouched() throws {
        let source: [String: Any] = [
            "dns": ["servers": [["type": "fakeip", "tag": "fake"]]],
            "experimental": ["future": 7, "cache_file": [
                "enabled": false, "store_fakeip": false,
                "path": "/Library/Application Support/TungBox/cache.db", "cache_id": "tun", "unknown": "retained"
            ]]
        ]
        let updated = FakeIPCacheConfig.applying(to: source)
        let experimental = try XCTUnwrap(updated["experimental"] as? [String: Any])
        let cache = try XCTUnwrap(experimental["cache_file"] as? [String: Any])
        XCTAssertEqual(cache["enabled"] as? Bool, true)
        XCTAssertEqual(cache["store_fakeip"] as? Bool, true)
        XCTAssertEqual(cache["path"] as? String, "/Library/Application Support/TungBox/cache.db")
        XCTAssertEqual(cache["cache_id"] as? String, "tun")
        XCTAssertEqual(cache["unknown"] as? String, "retained")
        XCTAssertEqual(experimental["future"] as? Int, 7)
        XCTAssertEqual(Set(cache.keys), Set(["path", "cache_id", "enabled", "store_fakeip", "unknown"]))
        XCTAssertNil(experimental["clash_api"])
        assertJSONEqual(updated, FakeIPCacheConfig.applying(to: updated))

        let legacyUpdated = FakeIPCacheConfig.applying(to: ["dns": ["fakeip": ["enabled": true]]])
        let legacyCache = try XCTUnwrap((legacyUpdated["experimental"] as? [String: Any])?["cache_file"] as? [String: Any])
        XCTAssertEqual(legacyCache["enabled"] as? Bool, true)
        XCTAssertEqual(legacyCache["store_fakeip"] as? Bool, true)

        for nonFakeIP: [String: Any] in [
            [:],
            ["dns": ["fakeip": ["enabled": false]]],
            ["dns": ["servers": [["type": "udp", "tag": "local"]]],
             "experimental": ["cache_file": ["enabled": false, "store_fakeip": false]]]
        ] {
            assertJSONEqual(nonFakeIP, FakeIPCacheConfig.applying(to: nonFakeIP))
        }
    }
}
