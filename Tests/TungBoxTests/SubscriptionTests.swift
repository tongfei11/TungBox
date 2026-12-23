import AppKit
import XCTest
@testable import TungBox

final class SubscriptionTests: XCTestCase {
    private let sampleYAML = """
    proxies:
      - name: Test
        type: anytls
        server: example.com
        port: 443
        password: test
    proxy-groups: []
    """

    // MARK: - Addition & Selection

    func testAdditionRejectsInvalidPayloadsAndPreparesValidConfig() throws {
        for text in [#"{"outbounds":[{"type":"direct","tag":"direct"}]}"#,
                     sampleYAML.replacingOccurrences(of: "name: Test", with: "name: 剩余流量")] {
            XCTAssertThrowsError(try SubscriptionImporter.prepareAddition(
                urlString: "https://example.com/sub", profileName: "Test",
                fetcher: { _ in (text, "test", .init()) }
            ))
        }

        let prepared = try SubscriptionImporter.prepareAddition(
            urlString: "https://example.com/sub", profileName: "Test",
            fetcher: { _ in (self.sampleYAML, "ClashMeta", .init()) }
        )
        XCTAssertEqual(prepared.nodeCount, 1)
        XCTAssertEqual(prepared.userAgent, "ClashMeta")
        XCTAssertEqual(try SubscriptionImporter.extractNodes(from: prepared.config).count, 1)

        var attempts: [String] = []
        let retried = try SubscriptionImporter.prepareAddition(
            urlString: "https://example.com/sub", profileName: "Test",
            fetcher: { url in
                try SubscriptionImporter.fetchBest(urlString: url, fetcher: { _, ua in
                    attempts.append(ua)
                    return (ua.contains("mihomo") ? self.sampleYAML : #"{"outbounds":[]}"#, nil)
                })
            }
        )
        XCTAssertEqual(attempts.count, 4)
        XCTAssertTrue(retried.userAgent.contains("mihomo"))
        XCTAssertEqual(retried.nodeCount, 1)
    }

    func testAutoSubscriptionNameParsingAndFallbackGroupGeneration() throws {
        XCTAssertEqual(
            SubscriptionImporter.parseSubscriptionName(
                contentDisposition: "attachment; filename*=UTF-8''TUNGCLOUD",
                profileTitle: nil,
                urlString: "https://tungcloud.vip/sub"
            ),
            "TUNGCLOUD"
        )
        XCTAssertEqual(
            SubscriptionImporter.parseSubscriptionName(
                contentDisposition: "attachment; filename=\"MyAirport.yaml\"",
                profileTitle: nil,
                urlString: "https://example.com/sub"
            ),
            "MyAirport"
        )
        XCTAssertEqual(
            SubscriptionImporter.parseSubscriptionName(
                contentDisposition: nil,
                profileTitle: "base64:VFVOR0NMT1VE",
                urlString: "https://tungcloud.vip/sub"
            ),
            "TUNGCLOUD"
        )
        XCTAssertEqual(
            SubscriptionImporter.parseSubscriptionName(
                contentDisposition: nil,
                profileTitle: nil,
                urlString: "https://tungcloud.vip/sub"
            ),
            "tungcloud.vip"
        )

        var info = SubscriptionImporter.SubscriptionUserInfo()
        info.suggestedName = "TUNGCLOUD"
        let prepared = try SubscriptionImporter.prepareAddition(
            urlString: "https://tungcloud.vip/sub",
            profileName: "",
            fetcher: { _ in (self.sampleYAML, "ClashMeta", info) }
        )
        XCTAssertEqual(prepared.resolvedName, "TUNGCLOUD")

        let config = try XCTUnwrap(ConfigCodec.parseObject(from: prepared.config))
        let outbounds = try XCTUnwrap(config["outbounds"] as? [[String: Any]])
        let fallback = try XCTUnwrap(outbounds.first(where: { ($0["tag"] as? String) == TungBoxConfig.tagFallback }))
        XCTAssertEqual(fallback["type"] as? String, "urltest")
        XCTAssertEqual(fallback["tolerance"] as? Int, TungBoxConfig.fallbackToleranceMs)
        let manual = try XCTUnwrap(outbounds.first(where: { ($0["tag"] as? String) == TungBoxConfig.tagManual }))
        let manualMembers = manual["outbounds"] as? [String] ?? []
        XCTAssertEqual(Array(manualMembers.prefix(2)), [TungBoxConfig.tagAuto, TungBoxConfig.tagFallback])
    }

    func testSelectionIndexPreservesActiveIdentityAndFallsBackToFirstUsable() {
        let profile = UUID()
        let first = Subscription(id: UUID(), name: "A", url: "https://example.com/a", profileID: profile)
        let second = Subscription(id: UUID(), name: "B", url: "https://example.com/b", profileID: UUID())
        let pending = Subscription(id: UUID(), name: "Pending", url: "https://example.com/c")
        let profiles = Set([profile, second.profileID!])

        XCTAssertEqual(SubscriptionSelection.index(activeID: second.id, subscriptions: [first, second], profileIDs: profiles), 1)
        XCTAssertEqual(SubscriptionSelection.index(activeID: second.id, subscriptions: [second], profileIDs: profiles), 0)
        XCTAssertEqual(SubscriptionSelection.index(activeID: UUID(), subscriptions: [pending, first], profileIDs: profiles), 1)
        XCTAssertNil(SubscriptionSelection.index(activeID: nil, subscriptions: [], profileIDs: profiles))
        XCTAssertNil(SubscriptionSelection.index(activeID: nil, subscriptions: [pending], profileIDs: profiles))
    }

    // MARK: - Refresh Batch

    func testBatchKeepsProxyAliveUntilLastDownloadCompletes() {
        let active = UUID(), second = UUID(), third = UUID(), fourth = UUID()
        var batch = SubscriptionRefreshBatch()
        XCTAssertTrue(batch.begin(subscriptionIDs: [active, second, third, fourth]))
        XCTAssertTrue(batch.deferReload(subscriptionID: active, runtimeGeneration: 7))

        var proxyRunning = true
        var reloadCount = 0
        func complete(_ id: UUID) {
            XCTAssertTrue(proxyRunning, "其他订阅下载期间不能因当前订阅完成而重启代理")
            if batch.finish(subscriptionID: id, currentSubscriptionID: active, runtimeGeneration: 7) == true {
                proxyRunning = false
                reloadCount += 1
            }
        }
        complete(active)
        complete(second)
        complete(third)
        XCTAssertEqual(reloadCount, 0)
        complete(fourth)
        XCTAssertEqual(reloadCount, 1)
        XCTAssertFalse(batch.isActive)
        XCTAssertNil(batch.finish(subscriptionID: fourth, currentSubscriptionID: active, runtimeGeneration: 7))
    }

    func testBatchReleasesSlotsAndRespectsGenerationOrSelectionChanges() {
        let active = UUID(), failed = UUID(), deleted = UUID()
        var batch = SubscriptionRefreshBatch()
        XCTAssertTrue(batch.begin(subscriptionIDs: [active, failed, deleted]))
        XCTAssertTrue(batch.deferReload(subscriptionID: active, runtimeGeneration: 1))
        XCTAssertNil(batch.finish(subscriptionID: active, currentSubscriptionID: active, runtimeGeneration: 1))
        XCTAssertNil(batch.finish(subscriptionID: failed, currentSubscriptionID: active, runtimeGeneration: 1))
        XCTAssertEqual(batch.finish(subscriptionID: deleted, currentSubscriptionID: active, runtimeGeneration: 1), true)
        XCTAssertTrue(batch.begin(subscriptionIDs: [active]), "失败不得卡住后续自动刷新")
        XCTAssertEqual(batch.finish(subscriptionID: active, currentSubscriptionID: active, runtimeGeneration: 1), false,
                       "当前订阅失败、没有成功更新时不应重启")

        // New switch intent supersedes deferred automatic reload.
        var superseded = SubscriptionRefreshBatch()
        XCTAssertTrue(superseded.begin(subscriptionIDs: [active]))
        XCTAssertTrue(superseded.deferReload(subscriptionID: active, runtimeGeneration: 4))
        XCTAssertEqual(superseded.finish(subscriptionID: active, currentSubscriptionID: active, runtimeGeneration: 5), false,
                       "用户的新开关意图优先，不执行旧自动刷新的重启请求")

        // Switching subscription or deleting selection discards deferred reload.
        for current in [UUID(), nil] as [UUID?] {
            var switched = SubscriptionRefreshBatch()
            XCTAssertTrue(switched.begin(subscriptionIDs: [active]))
            XCTAssertTrue(switched.deferReload(subscriptionID: active, runtimeGeneration: 1))
            XCTAssertEqual(switched.finish(subscriptionID: active, currentSubscriptionID: current, runtimeGeneration: 1), false)
        }
    }

    func testBatchHandlesConcurrentManualRefreshOverlappingTimerAndGenerationUpgrade() {
        let active = UUID(), other = UUID()
        var batch = SubscriptionRefreshBatch()
        XCTAssertTrue(batch.begin(subscriptionIDs: [other]))
        XCTAssertTrue(batch.deferReload(subscriptionID: active, runtimeGeneration: 3))
        XCTAssertEqual(batch.finish(subscriptionID: other, currentSubscriptionID: active, runtimeGeneration: 3), true)
        XCTAssertFalse(batch.deferReload(subscriptionID: active, runtimeGeneration: 3),
                       "没有自动下载时手动刷新仍可立即应用")

        var overlapping = SubscriptionRefreshBatch()
        XCTAssertFalse(overlapping.begin(subscriptionIDs: []))
        XCTAssertTrue(overlapping.begin(subscriptionIDs: [active]))
        XCTAssertTrue(overlapping.deferReload(subscriptionID: active, runtimeGeneration: 2))
        XCTAssertTrue(overlapping.deferReload(subscriptionID: active, runtimeGeneration: 3))
        XCTAssertFalse(overlapping.begin(subscriptionIDs: [other]))
        XCTAssertNil(overlapping.finish(subscriptionID: other, currentSubscriptionID: active, runtimeGeneration: 3))
        XCTAssertEqual(overlapping.finish(subscriptionID: active, currentSubscriptionID: active, runtimeGeneration: 3), true)
    }

    // MARK: - Refresh Tracker Security

    func testRefreshTrackerBindsResponsesToIdentityAndLatestURLGeneration() {
        let firstID = UUID()
        let secondID = UUID()
        var subscriptions = [
            (id: firstID, url: "https://example.com/a"),
            (id: secondID, url: "https://example.com/b")
        ]
        var tracker = SubscriptionRefreshTracker()
        let firstToken = tracker.begin(subscriptionID: firstID, url: subscriptions[0].url)

        subscriptions.swapAt(0, 1)
        let swappedURL = subscriptions.first(where: { $0.id == firstToken.subscriptionID })?.url
        XCTAssertTrue(tracker.isCurrent(firstToken, currentURL: swappedURL))

        subscriptions.removeAll { $0.id == firstID }
        XCTAssertEqual(subscriptions.map(\.id), [secondID])
        let removedURL = subscriptions.first(where: { $0.id == firstToken.subscriptionID })?.url
        XCTAssertFalse(tracker.isCurrent(firstToken, currentURL: removedURL))

        let targetID = UUID()
        let oldToken = tracker.begin(subscriptionID: targetID, url: "https://example.com/a")
        XCTAssertFalse(tracker.isCurrent(oldToken, currentURL: "https://example.com/b"))

        let newerToken = tracker.begin(subscriptionID: targetID, url: "https://example.com/b")
        XCTAssertFalse(tracker.isCurrent(oldToken, currentURL: "https://example.com/a"))
        XCTAssertTrue(tracker.isCurrent(newerToken, currentURL: "https://example.com/b"))

        tracker.invalidate(subscriptionID: targetID)
        XCTAssertFalse(tracker.isCurrent(newerToken, currentURL: "https://example.com/b"))
    }

    // MARK: - Refresh Schedule

    func testRefreshScheduleDefaultsPersistenceAndInvalidFallback() throws {
        try withIsolatedDefaults(prefix: "TungBoxSubscriptionRefreshTests") { defaults, suiteName in
            XCTAssertEqual(SubscriptionRefreshSchedule.minutes(defaults: defaults), 0)
            XCTAssertEqual(SubscriptionRefreshSchedule.statusText(minutes: 0), "已关闭")

            let reloaded = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            for option in SubscriptionRefreshSchedule.options {
                defaults.set(option.minutes, forKey: SubscriptionRefreshSchedule.defaultsKey)
                XCTAssertEqual(SubscriptionRefreshSchedule.minutes(defaults: reloaded), option.minutes)
            }
            for value in [-1, 1, 59, Int.max] as [Any] {
                defaults.set(value, forKey: SubscriptionRefreshSchedule.defaultsKey)
                XCTAssertEqual(SubscriptionRefreshSchedule.minutes(defaults: defaults), 0)
            }
            defaults.set("invalid", forKey: SubscriptionRefreshSchedule.defaultsKey)
            XCTAssertEqual(SubscriptionRefreshSchedule.minutes(defaults: defaults), 0)
        }
    }

    @MainActor
    func testRefreshTimerCreationAndTrackingRunLoopExecution() throws {
        XCTAssertNil(SubscriptionRefreshSchedule.makeTimer(minutes: 0) { _ in XCTFail("关闭时不应刷新") })

        let started = Date()
        let longTimer = try XCTUnwrap(SubscriptionRefreshSchedule.makeTimer(minutes: 30) { _ in })
        defer { longTimer.invalidate() }
        XCTAssertEqual(longTimer.timeInterval, 1800)
        XCTAssertEqual(longTimer.fireDate.timeIntervalSince(started), 1800, accuracy: 1)

        let fired = DispatchSemaphore(value: 0)
        let timer = try XCTUnwrap(SubscriptionRefreshSchedule.makeTimer(minutes: 30) { timer in
            timer.invalidate()
            fired.signal()
        })
        defer { timer.invalidate() }
        XCTAssertTrue(CFRunLoopContainsTimer(CFRunLoopGetMain(), timer, CFRunLoopMode.commonModes))
        let commonMode = RunLoop.Mode("TungBoxSubscriptionRefreshTestCommon")
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(rawValue: commonMode.rawValue as CFString))
        timer.fireDate = Date(timeIntervalSinceNow: 0.01)
        let deadline = Date(timeIntervalSinceNow: 0.5)
        var didFire = false
        repeat {
            RunLoop.main.run(mode: commonMode, before: deadline)
            didFire = fired.wait(timeout: .now()) == .success
        } while !didFire && Date() < deadline
        XCTAssertTrue(didFire)
    }

    // MARK: - Clash YAML Parameter Fidelity

    func testClashTrojanImplicitTLSAndGlobalClientFingerprint() throws {
        let yaml = """
        global-client-fingerprint: firefox
        proxies:
          - name: Trojan-Default-TLS
            type: trojan
            server: trojan.example.com
            port: 443
            password: secret
            sni: sni.example.com
            skip-cert-verify: true
            alpn:
              - h2
              - http/1.1
            udp: false
            dialer-proxy: Relay-1
            tfo: true
            mptcp: true
          - name: Trojan-Cert-Pin
            type: trojan
            server: pin.example.com
            port: 443
            password: secret
            fingerprint: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
        """
        let nodes = try SubscriptionFormatParser.parseClashProxies(yaml)
        XCTAssertEqual(nodes.count, 2)

        let first = nodes[0]
        XCTAssertEqual(first["type"] as? String, "trojan")
        XCTAssertEqual(first["network"] as? String, "tcp")
        XCTAssertEqual(first["detour"] as? String, "Relay-1")
        XCTAssertEqual(first["tcp_fast_open"] as? Bool, true)
        XCTAssertEqual(first["tcp_multi_path"] as? Bool, true)

        let tls = try XCTUnwrap(first["tls"] as? [String: Any])
        XCTAssertEqual(tls["enabled"] as? Bool, true)
        XCTAssertEqual(tls["server_name"] as? String, "sni.example.com")
        XCTAssertEqual(tls["insecure"] as? Bool, true)
        XCTAssertEqual(tls["alpn"] as? [String], ["h2", "http/1.1"])
        let utls = try XCTUnwrap(tls["utls"] as? [String: Any])
        XCTAssertEqual(utls["enabled"] as? Bool, true)
        XCTAssertEqual(utls["fingerprint"] as? String, "firefox")

        // SHA256 certificate pinning `fingerprint` must NOT pollute `utls.fingerprint`;
        // should fall back to `global-client-fingerprint`.
        let secondTLS = try XCTUnwrap(nodes[1]["tls"] as? [String: Any])
        let secondUTLS = try XCTUnwrap(secondTLS["utls"] as? [String: Any])
        XCTAssertEqual(secondUTLS["fingerprint"] as? String, "firefox")
    }

    func testClashRealityImplicitTLSAndAutoUtlsAndVisionSmuxGuard() throws {
        let yaml = """
        proxies:
          - name: VLESS-Reality
            type: vless
            server: r.example.com
            port: 443
            uuid: 11111111-1111-1111-1111-111111111111
            flow: xtls-rprx-vision
            servername: www.microsoft.com
            reality-opts:
              public-key: pubkey123
              short-id: abcd
            smux:
              enabled: true
              protocol: h2mux
        """
        let nodes = try SubscriptionFormatParser.parseClashProxies(yaml)
        XCTAssertEqual(nodes.count, 1)
        let node = nodes[0]
        let tls = try XCTUnwrap(node["tls"] as? [String: Any])
        XCTAssertEqual(tls["enabled"] as? Bool, true)
        XCTAssertEqual(tls["server_name"] as? String, "www.microsoft.com")
        let reality = try XCTUnwrap(tls["reality"] as? [String: Any])
        XCTAssertEqual(reality["enabled"] as? Bool, true)
        XCTAssertEqual(reality["public_key"] as? String, "pubkey123")
        XCTAssertEqual(reality["short_id"] as? String, "abcd")
        let utls = try XCTUnwrap(tls["utls"] as? [String: Any])
        XCTAssertEqual(utls["fingerprint"] as? String, "chrome")
        // Vision + multiplex is invalid in sing-box and must be suppressed.
        XCTAssertNil(node["multiplex"])
    }

    func testClashTransportsAndProtocolSpecificParams() throws {
        let yaml = """
        proxies:
          - name: SS-Obfs
            type: ss
            server: ss.example.com
            port: 8388
            cipher: aes-128-gcm
            password: pw
            plugin: obfs
            plugin-opts:
              mode: http
              host: bing.com
            udp-over-tcp: true
          - name: VMess-WS-Upgrade
            type: vmess
            server: vm.example.com
            port: 443
            uuid: 22222222-2222-2222-2222-222222222222
            alterId: 0
            cipher: auto
            tls: true
            global-padding: true
            authenticated-length: true
            packet-encoding: xudp
            network: ws
            ws-opts:
              path: /up
              v2ray-http-upgrade: true
              headers:
                Host: up.example.com
                User-Agent: CustomUA
          - name: VMess-WS-Headers
            type: vmess
            server: ws.example.com
            port: 443
            uuid: 22222222-2222-2222-2222-222222222222
            network: ws
            ws-opts:
              path: /ws
              headers:
                Host: ws.example.com
                X-Custom: abc
          - name: VMess-HTTP-ArrayPath
            type: vmess
            server: h2.example.com
            port: 443
            uuid: 22222222-2222-2222-2222-222222222222
            network: http
            http-opts:
              method: GET
              path:
                - /stream
              headers:
                X-Test: val
          - name: Hy2-Hopping
            type: hysteria2
            server: hy2.example.com
            port: 443
            ports: 20000-30000,40000
            hop-interval: 30
            password: pw
            obfs: salamander
            obfs-password: obfspw
            up: 1 Gbps
            down: 500 Mbps
          - name: TUIC-Full
            type: tuic
            server: tuic.example.com
            port: 443
            uuid: 33333333-3333-3333-3333-333333333333
            password: pw
            congestion-controller: bbr
            udp-relay-mode: quic
            udp-over-stream: true
            heartbeat-interval: 10000
            disable-sni: true
          - name: AnyTLS-Idle
            type: anytls
            server: any.example.com
            port: 443
            password: pw
            idle-session-check-interval: 30
            idle-session-timeout: 60
            min-idle-session: 2
          - name: VLESS-XHTTP-Skipped
            type: vless
            server: x.example.com
            port: 443
            uuid: 44444444-4444-4444-4444-444444444444
            network: xhttp
        """
        let result = try SubscriptionFormatParser.parseClashProxiesWithSummary(yaml)
        XCTAssertEqual(result.proxies.count, 7)
        XCTAssertEqual(result.skippedTypes["xhttp"], 1)

        let ss = result.proxies[0]
        XCTAssertEqual(ss["plugin"] as? String, "obfs-local")
        XCTAssertEqual(ss["plugin_opts"] as? String, "obfs=http;obfs-host=bing.com")
        XCTAssertEqual(ss["udp_over_tcp"] as? Bool, true)

        let vmUpgrade = result.proxies[1]
        XCTAssertEqual(vmUpgrade["global_padding"] as? Bool, true)
        XCTAssertEqual(vmUpgrade["authenticated_length"] as? Bool, true)
        XCTAssertEqual(vmUpgrade["packet_encoding"] as? String, "xudp")
        let upTr = try XCTUnwrap(vmUpgrade["transport"] as? [String: Any])
        XCTAssertEqual(upTr["type"] as? String, "httpupgrade")
        XCTAssertEqual(upTr["path"] as? String, "/up")
        XCTAssertEqual(upTr["host"] as? String, "up.example.com")
        XCTAssertEqual((upTr["headers"] as? [String: String])?["User-Agent"], "CustomUA")

        let wsTr = try XCTUnwrap(result.proxies[2]["transport"] as? [String: Any])
        XCTAssertEqual(wsTr["type"] as? String, "ws")
        let wsHeaders = try XCTUnwrap(wsTr["headers"] as? [String: String])
        XCTAssertEqual(wsHeaders["Host"], "ws.example.com")
        XCTAssertEqual(wsHeaders["X-Custom"], "abc")

        let httpTr = try XCTUnwrap(result.proxies[3]["transport"] as? [String: Any])
        XCTAssertEqual(httpTr["type"] as? String, "http")
        XCTAssertEqual(httpTr["path"] as? String, "/stream")
        XCTAssertEqual(httpTr["method"] as? String, "GET")

        let hy2 = result.proxies[4]
        XCTAssertEqual(hy2["server_ports"] as? [String], ["20000:30000", "40000:40000"])
        XCTAssertEqual(hy2["hop_interval"] as? String, "30s")
        XCTAssertEqual(hy2["up_mbps"] as? Int, 1000)
        XCTAssertEqual(hy2["down_mbps"] as? Int, 500)

        let tuic = result.proxies[5]
        XCTAssertEqual(tuic["udp_over_stream"] as? Bool, true)
        XCTAssertEqual(tuic["heartbeat"] as? String, "10s")
        XCTAssertEqual((tuic["tls"] as? [String: Any])?["disable_sni"] as? Bool, true)
        XCTAssertEqual((tuic["tls"] as? [String: Any])?["alpn"] as? [String], ["h3"])

        let anytls = result.proxies[6]
        XCTAssertEqual(anytls["idle_session_check_interval"] as? String, "30s")
        XCTAssertEqual(anytls["idle_session_timeout"] as? String, "60s")
        XCTAssertEqual(anytls["min_idle_session"] as? Int, 2)
    }

    func testBase64ClashYAMLDetectionAndParsing() throws {
        let encoded = Data(sampleYAML.utf8).base64EncodedString()
        XCTAssertEqual(SubscriptionFormatParser.detectFormat(encoded), .clashYAML)
        let nodes = try SubscriptionFormatParser.parseClashProxies(encoded)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0]["type"] as? String, "anytls")
    }

    func testSingBoxJSONDetourUpdatedWhenTargetTagCollidesWithReservedName() throws {
        let json = """
        {
          "outbounds": [
            {"type": "trojan", "tag": "direct", "server": "relay.example.com", "server_port": 443, "password": "a", "tls": {"enabled": true}},
            {"type": "trojan", "tag": "exit", "server": "exit.example.com", "server_port": 443, "password": "b", "detour": "direct", "tls": {"enabled": true}}
          ]
        }
        """
        let nodes = try SubscriptionImporter.extractNodes(from: json)
        XCTAssertEqual(nodes.count, 2)
        XCTAssertEqual(nodes[0]["tag"] as? String, "direct 2")
        XCTAssertEqual(nodes[1]["detour"] as? String, "direct 2")
    }
}
