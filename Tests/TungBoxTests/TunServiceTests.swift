import XCTest
@testable import TungBox

final class TunServiceTests: XCTestCase {
    // MARK: - Daemon Service Definition & DNS

    func testServiceScriptAndPlistValidationAndShellSyntax() throws {
        try withTempStore(prefix: "TungBox-TunDef") { store, root in
            let script = TunServiceManager.serviceScript(store: store)
            let plist = TunServiceManager.launchDaemonPlist(scriptPath: TunServiceManager.scriptPath)
            let assignment = try XCTUnwrap(script.components(separatedBy: .newlines).first { $0.hasPrefix("TUN_DNS_ADDR=") })
            XCTAssertEqual(assignment, "TUN_DNS_ADDR=\"\(TUNAddressPlan.dnsIPv4)\"")
            XCTAssertTrue(TunServiceManager.serviceDefinitionIsCurrent(script: script, plist: plist))

            let staleVersion = script.replacingOccurrences(of: "2026-12-tun-recovery-v29", with: "2026-12-tun-recovery-v28")
            XCTAssertFalse(TunServiceManager.serviceDefinitionIsCurrent(script: staleVersion, plist: plist))
            XCTAssertTrue(script.contains("apply_lan_gateway"))
            XCTAssertTrue(script.contains("teardown_lan_gateway"))
            XCTAssertTrue(script.contains("(%s:network) to !(%s:network)"))
            XCTAssertTrue(script.contains(TunServiceManager.gatewayAnchor))

            let wrongDNS = script.replacingOccurrences(
                of: "TUN_DNS_ADDR=\"\(TUNAddressPlan.dnsIPv4)\"",
                with: "TUN_DNS_ADDR=\"198.18.0.2\""
            )
            XCTAssertFalse(TunServiceManager.serviceDefinitionIsCurrent(script: wrongDNS, plist: plist))

            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let scriptURL = root.appendingPathComponent("daemon.sh")
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            XCTAssertEqual(try runShell(["-n", scriptURL.path]), 0)
        }
    }

    // MARK: - Service Presentation State

    func testServicePresentationPromptLifecycleAndOperationInvalidation() {
        var state = TunServicePresentationState()
        state.accept(.updateRequired, requestID: state.beginCheck())
        XCTAssertEqual(state.homeStatusText(tunEnabled: false), "TUN 服务：需要更新")
        XCTAssertFalse(state.claimUpdatePrompt(canPresent: false))
        XCTAssertTrue(state.claimUpdatePrompt(canPresent: true))
        state.accept(.updateRequired, requestID: state.beginCheck())
        XCTAssertFalse(state.claimUpdatePrompt(canPresent: true))
        XCTAssertTrue(state.claimUpdatePrompt(canPresent: true, force: true))

        for status: TunServiceStatus in [.installedRunning, .installedIdle, .notInstalled, .abnormal("服务未加载")] {
            var s = TunServicePresentationState()
            s.accept(status, requestID: s.beginCheck())
            XCTAssertFalse(s.claimUpdatePrompt(canPresent: true))
            XCTAssertFalse(status.needsUpdate)
        }
        XCTAssertTrue(TunServiceStatus.updateRequired.shouldReinstall)
        XCTAssertFalse(TunServiceStatus.updateRequired.isUsable)
        XCTAssertTrue(TunServiceStatus.updateRequired.isInstalled)

        var checkState = TunServicePresentationState()
        let oldCheck = checkState.beginCheck()
        let freshCheck = checkState.beginCheck()
        XCTAssertTrue(checkState.accept(.installedIdle, requestID: freshCheck))
        XCTAssertFalse(checkState.accept(.updateRequired, requestID: oldCheck))
        XCTAssertFalse(checkState.claimUpdatePrompt(canPresent: true))
        XCTAssertEqual(checkState.homeStatusText(tunEnabled: true), "TUN 服务：已安装，随代理开启")

        var opState = TunServicePresentationState()
        let inFlight = opState.beginCheck()
        let opID = opState.operationID
        opState.beginOperation()
        XCTAssertNotEqual(opState.operationID, opID)
        XCTAssertFalse(opState.accept(.updateRequired, requestID: inFlight))
        let stableOpID = opState.operationID
        _ = opState.beginCheck()
        XCTAssertEqual(opState.operationID, stableOpID)
    }

    // MARK: - TUN Settings Update

    @MainActor
    func testTUNSettingsUpdateOutcomes() async {
        var reloadCalls = 0
        let deferred = await TUNSettingsUpdate.apply(isCurrent: { true }, isBusy: { true }, tunEnabled: { true }, reload: { reloadCalls += 1; return true })
        XCTAssertEqual(deferred, .deferred)

        let saved = await TUNSettingsUpdate.apply(isCurrent: { true }, isBusy: { false }, tunEnabled: { false }, reload: { reloadCalls += 1; return true })
        XCTAssertEqual(saved, .saved)
        XCTAssertEqual(reloadCalls, 0)

        let reloadRequested = await TUNSettingsUpdate.apply(isCurrent: { true }, isBusy: { false }, tunEnabled: { true }, reload: { reloadCalls += 1; return true })
        XCTAssertEqual(reloadRequested, .reloadRequested)
        XCTAssertEqual(reloadCalls, 1)

        var generation = 1
        let superseded = await TUNSettingsUpdate.apply(isCurrent: { generation == 1 }, isBusy: { false }, tunEnabled: { true }, reload: { generation = 2; return true })
        XCTAssertEqual(superseded, .superseded)

        let failed = await TUNSettingsUpdate.apply(isCurrent: { true }, isBusy: { false }, tunEnabled: { true }, reload: { false })
        XCTAssertEqual(failed, .failed)
    }

    // MARK: - Physical Network Selection & Auto-Rebind

    func testDynamicStorePrimaryAndVirtualFallbackRouteSelection() {
        let netstatMulti = """
        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            10.62.99.98        UGScIg              en0
        default            192.168.22.1       UGScg               en5
        """
        XCTAssertEqual(
            TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
                dynamicStorePrimary: .init(interface: "en5", gateway: "192.168.22.1"),
                defaultRoute: .init(interface: "en0", gateway: "10.62.99.98"),
                netstatOutput: netstatMulti,
                fallbackInterfaces: ["en0", "en5"],
                isUsablePhysical: { $0 == "en0" || $0 == "en5" }
            ),
            .init(interface: "en5", gateway: "192.168.22.1")
        )
        XCTAssertEqual(
            TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
                dynamicStorePrimary: nil,
                defaultRoute: nil,
                netstatOutput: netstatMulti,
                fallbackInterfaces: ["en0", "en5"],
                isUsablePhysical: { $0 == "en0" || $0 == "en5" }
            ),
            .init(interface: "en5", gateway: "192.168.22.1")
        )

        let netstatVirtualFirst = """
        Routing tables

        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            link#27            UCSg                utun29
        default            10.62.99.98        UGScg               en0
        """
        for virtual in ["utun29", "feth4963"] {
            let selected = TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
                dynamicStorePrimary: .init(interface: virtual, gateway: "10.0.0.1"),
                defaultRoute: .init(interface: virtual, gateway: "10.0.0.1"),
                netstatOutput: netstatVirtualFirst,
                fallbackInterfaces: [virtual, "en0"],
                isUsablePhysical: { !TunPhysicalRouteSelector.isVirtualOrSpecialInterface($0) && $0 == "en0" }
            )
            XCTAssertEqual(selected, .init(interface: "en0", gateway: "10.62.99.98"))
        }
    }

    func testInactiveOrLinkLocalPhysicalInterfaceFallsThroughAndKeysFilterVirtuals() {
        let inactiveIfconfig = "en5: flags=8863<UP>\n\tinet6 fe80::1%en5 prefixlen 64\n\tstatus: inactive"
        let linkLocalIfconfig = "en5: flags=8863<UP>\n\tinet 169.254.12.34 netmask 0xffff0000\n\tstatus: active"
        let activeIfconfig = "en0: flags=8863<UP>\n\tinet 192.168.1.42 netmask 0xffffff00\n\tstatus: active"
        XCTAssertFalse(TunPhysicalRouteSelector.isUsablePhysicalIfconfig(inactiveIfconfig))
        XCTAssertFalse(TunPhysicalRouteSelector.isUsablePhysicalIfconfig(linkLocalIfconfig))
        XCTAssertTrue(TunPhysicalRouteSelector.isUsablePhysicalIfconfig(activeIfconfig))
        XCTAssertEqual(TunPhysicalRouteSelector.firstIPv4Address(in: activeIfconfig), "192.168.1.42")

        let netstat = "Internet:\ndefault 192.168.22.1 UGScg en5\ndefault 192.168.1.1 UGScIg en0"
        XCTAssertEqual(
            TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
                dynamicStorePrimary: .init(interface: "en5", gateway: "192.168.22.1"),
                defaultRoute: .init(interface: "en5", gateway: "192.168.22.1"),
                netstatOutput: netstat,
                fallbackInterfaces: ["en5", "en0"],
                isUsablePhysical: { $0 == "en0" }
            ),
            .init(interface: "en0", gateway: "192.168.1.1")
        )

        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "State:/Network/Interface/en0/IPv4", "State:/Network/Interface/en5/IPv6"] {
            XCTAssertTrue(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys([key]), key)
        }
        for key in ["State:/Network/Interface/utun29/IPv4", "State:/Network/Interface/awdl0/IPv6",
                    "State:/Network/Interface/feth4963/IPv4", "State:/Network/Interface/lo0/IPv4", "State:/Network/Global/DNS"] {
            XCTAssertFalse(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys([key]), key)
        }
        XCTAssertFalse(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys([]))
    }

    func testNetworkChangeDecisionCoversSwitchIPChangeIPv6OfflineAndRecovery() {
        let lan = TunPhysicalNetworkSignature(interface: "en5", ipv4Address: "192.168.22.10", gateway: "192.168.22.1", supportsIPv6: false)
        let wifi = TunPhysicalNetworkSignature(interface: "en0", ipv4Address: "10.62.99.50", gateway: "10.62.99.98", supportsIPv6: false)
        let hotspot = TunPhysicalNetworkSignature(interface: "en0", ipv4Address: "172.20.10.3", gateway: "172.20.10.1", supportsIPv6: true)
        let wifiIPv6 = TunPhysicalNetworkSignature(interface: "en0", ipv4Address: "10.62.99.50", gateway: "10.62.99.98", supportsIPv6: true)

        XCTAssertEqual(TunNetworkChangeDecision.evaluate(applied: lan, configuredInterface: nil, current: lan, observedOffline: false), .noChange)
        XCTAssertEqual(TunNetworkChangeDecision.evaluate(applied: lan, configuredInterface: nil, current: wifi, observedOffline: false), .reload(reason: "物理网卡切换（en5 → en0）", target: wifi))
        XCTAssertEqual(TunNetworkChangeDecision.evaluate(applied: wifi, configuredInterface: nil, current: hotspot, observedOffline: false), .reload(reason: "物理网络地址变化（en0）", target: hotspot))
        XCTAssertEqual(TunNetworkChangeDecision.evaluate(applied: wifi, configuredInterface: nil, current: wifiIPv6, observedOffline: false), .reload(reason: "IPv6 出口状态变化（en0）", target: wifiIPv6))
        XCTAssertEqual(TunNetworkChangeDecision.evaluate(applied: lan, configuredInterface: nil, current: nil, observedOffline: false), .wentOffline)
        XCTAssertEqual(TunNetworkChangeDecision.evaluate(applied: lan, configuredInterface: nil, current: lan, observedOffline: true), .reload(reason: "物理网络恢复（en5）", target: lan))
        XCTAssertEqual(TunNetworkChangeDecision.evaluate(applied: nil, configuredInterface: "en5", current: lan, observedOffline: false), .recordBaseline(lan))
        XCTAssertEqual(TunNetworkChangeDecision.evaluate(applied: nil, configuredInterface: "en5", current: wifi, observedOffline: false), .reload(reason: "物理网卡切换（en5 → en0）", target: wifi))
    }

    func testWriteRequestConfigAdvancesMtimePastActiveConfigInSameSecondAndConfiguredInterfaceParses() throws {
        try withTempStore(prefix: "TungBox-SwitchTest") { store, root in
            let activeConfigURL = root.appendingPathComponent("tun-daemon.json")
            let payload = #"{"route":{"default_interface":"en5"}}"#
            try Data(payload.utf8).write(to: activeConfigURL)
            let activeMtime = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: activeConfigURL.path)[.modificationDate] as? Date)

            try TunServiceManager.writeRequestConfig(payload, store: store, activeConfigPath: activeConfigURL.path)

            let requestMtime = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: store.tunRequestConfigURL.path)[.modificationDate] as? Date)
            XCTAssertGreaterThan(floor(requestMtime.timeIntervalSince1970), floor(activeMtime.timeIntervalSince1970))
            XCTAssertEqual(TunServiceManager.configuredPhysicalInterface(store: store), "en5")
        }
    }
}
