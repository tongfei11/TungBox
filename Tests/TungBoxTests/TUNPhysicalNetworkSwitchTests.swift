import XCTest
@testable import TungBox

final class TUNPhysicalNetworkSwitchTests: XCTestCase {
    func testDynamicStorePrimaryPhysicalInterfaceWinsOverSecondary() {
        let netstat = """
        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            10.62.99.98        UGScIg              en0
        default            192.168.22.1       UGScg               en5
        """
        let selected = TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
            dynamicStorePrimary: .init(interface: "en5", gateway: "192.168.22.1"),
            defaultRoute: .init(interface: "en0", gateway: "10.62.99.98"),
            netstatOutput: netstat,
            fallbackInterfaces: ["en0", "en5"],
            isUsablePhysical: { $0 == "en0" || $0 == "en5" }
        )
        XCTAssertEqual(selected, .init(interface: "en5", gateway: "192.168.22.1"))
    }

    func testVirtualPrimaryAndDefaultRouteFallBackToNetstatPhysicalRoute() {
        let netstat = """
        Routing tables

        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            link#27            UCSg                utun29
        default            10.62.99.98        UGScg               en0
        """
        let usable: Set<String> = ["en0"]
        for virtual in ["utun29", "feth4963"] {
            let selected = TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
                dynamicStorePrimary: .init(interface: virtual, gateway: "10.0.0.1"),
                defaultRoute: .init(interface: virtual, gateway: "10.0.0.1"),
                netstatOutput: netstat,
                fallbackInterfaces: [virtual, "en0"],
                isUsablePhysical: { !TunPhysicalRouteSelector.isVirtualOrSpecialInterface($0) && usable.contains($0) }
            )
            XCTAssertEqual(selected, .init(interface: "en0", gateway: "10.62.99.98"))
        }
    }

    func testNetstatPrefersUnscopedDefaultRouteOverScopedEvenWhenScopedAppearsFirst() {
        let netstat = """
        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            10.62.99.98        UGScIg              en0
        default            192.168.22.1       UGScg               en5
        """
        let selected = TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
            dynamicStorePrimary: nil,
            defaultRoute: nil,
            netstatOutput: netstat,
            fallbackInterfaces: ["en0", "en5"],
            isUsablePhysical: { $0 == "en0" || $0 == "en5" }
        )
        XCTAssertEqual(selected, .init(interface: "en5", gateway: "192.168.22.1"))
    }

    func testInactiveOrLinkLocalPhysicalInterfaceFallsThroughToActiveSecondary() {
        let inactiveIfconfig = """
        en5: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
            inet6 fe80::1%en5 prefixlen 64 scopeid 0x7
            status: inactive
        """
        let linkLocalIfconfig = """
        en5: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
            inet 169.254.12.34 netmask 0xffff0000 broadcast 169.254.255.255
            status: active
        """
        let activeIfconfig = """
        en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
            inet 192.168.1.42 netmask 0xffffff00 broadcast 192.168.1.255
            status: active
        """
        XCTAssertFalse(TunPhysicalRouteSelector.isUsablePhysicalIfconfig(inactiveIfconfig))
        XCTAssertFalse(TunPhysicalRouteSelector.isUsablePhysicalIfconfig(linkLocalIfconfig))
        XCTAssertTrue(TunPhysicalRouteSelector.isUsablePhysicalIfconfig(activeIfconfig))
        XCTAssertEqual(TunPhysicalRouteSelector.firstIPv4Address(in: activeIfconfig), "192.168.1.42")

        let netstat = """
        Internet:
        default            192.168.22.1       UGScg               en5
        default            192.168.1.1        UGScIg              en0
        """
        let selected = TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
            dynamicStorePrimary: .init(interface: "en5", gateway: "192.168.22.1"),
            defaultRoute: .init(interface: "en5", gateway: "192.168.22.1"),
            netstatOutput: netstat,
            fallbackInterfaces: ["en5", "en0"],
            isUsablePhysical: { $0 == "en0" }
        )
        XCTAssertEqual(selected, .init(interface: "en0", gateway: "192.168.1.1"))
    }

    func testShouldNotifyDynamicStoreKeysFiltersVirtualInterfaces() {
        XCTAssertTrue(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Global/IPv4"]))
        XCTAssertTrue(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Global/IPv6"]))
        XCTAssertTrue(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Interface/en0/IPv4"]))
        XCTAssertTrue(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Interface/en5/IPv6"]))

        XCTAssertFalse(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Interface/utun29/IPv4"]))
        XCTAssertFalse(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Interface/awdl0/IPv6"]))
        XCTAssertFalse(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Interface/feth4963/IPv4"]))
        XCTAssertFalse(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Interface/lo0/IPv4"]))
        XCTAssertFalse(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys(["State:/Network/Global/DNS"]))
        XCTAssertFalse(TunPhysicalRouteSelector.shouldNotifyDynamicStoreKeys([]))
    }

    func testNetworkChangeDecisionCoversSwitchIPChangeIPv6OfflineAndRecovery() {
        let lan = TunPhysicalNetworkSignature(interface: "en5", ipv4Address: "192.168.22.10", gateway: "192.168.22.1", supportsIPv6: false)
        let wifi = TunPhysicalNetworkSignature(interface: "en0", ipv4Address: "10.62.99.50", gateway: "10.62.99.98", supportsIPv6: false)
        let hotspotSameIface = TunPhysicalNetworkSignature(interface: "en0", ipv4Address: "172.20.10.3", gateway: "172.20.10.1", supportsIPv6: true)
        let wifiIPv6 = TunPhysicalNetworkSignature(interface: "en0", ipv4Address: "10.62.99.50", gateway: "10.62.99.98", supportsIPv6: true)

        XCTAssertEqual(
            TunNetworkChangeDecision.evaluate(applied: lan, configuredInterface: nil, current: lan, observedOffline: false),
            .noChange
        )
        XCTAssertEqual(
            TunNetworkChangeDecision.evaluate(applied: lan, configuredInterface: nil, current: wifi, observedOffline: false),
            .reload(reason: "物理网卡切换（en5 → en0）", target: wifi)
        )
        XCTAssertEqual(
            TunNetworkChangeDecision.evaluate(applied: wifi, configuredInterface: nil, current: hotspotSameIface, observedOffline: false),
            .reload(reason: "物理网络地址变化（en0）", target: hotspotSameIface)
        )
        XCTAssertEqual(
            TunNetworkChangeDecision.evaluate(applied: wifi, configuredInterface: nil, current: wifiIPv6, observedOffline: false),
            .reload(reason: "IPv6 出口状态变化（en0）", target: wifiIPv6)
        )
        XCTAssertEqual(
            TunNetworkChangeDecision.evaluate(applied: lan, configuredInterface: nil, current: nil, observedOffline: false),
            .wentOffline
        )
        XCTAssertEqual(
            TunNetworkChangeDecision.evaluate(applied: lan, configuredInterface: nil, current: lan, observedOffline: true),
            .reload(reason: "物理网络恢复（en5）", target: lan)
        )
        XCTAssertEqual(
            TunNetworkChangeDecision.evaluate(applied: nil, configuredInterface: "en5", current: lan, observedOffline: false),
            .recordBaseline(lan)
        )
        XCTAssertEqual(
            TunNetworkChangeDecision.evaluate(applied: nil, configuredInterface: "en5", current: wifi, observedOffline: false),
            .reload(reason: "物理网卡切换（en5 → en0）", target: wifi)
        )
    }

    func testWriteRequestConfigAdvancesMtimePastActiveConfigInSameSecondAndConfiguredInterfaceParses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TungBox-SwitchTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = Store(baseURL: root)
        let activeConfigURL = root.appendingPathComponent("tun-daemon.json")
        let payload = #"{"route":{"default_interface":"en5"}}"#
        try Data(payload.utf8).write(to: activeConfigURL)
        let activeAttrs = try FileManager.default.attributesOfItem(atPath: activeConfigURL.path)
        let activeMtime = try XCTUnwrap(activeAttrs[.modificationDate] as? Date)

        try TunServiceManager.writeRequestConfig(payload, store: store, activeConfigPath: activeConfigURL.path)

        let requestAttrs = try FileManager.default.attributesOfItem(atPath: store.tunRequestConfigURL.path)
        let requestMtime = try XCTUnwrap(requestAttrs[.modificationDate] as? Date)
        XCTAssertGreaterThan(floor(requestMtime.timeIntervalSince1970), floor(activeMtime.timeIntervalSince1970))
        XCTAssertEqual(TunServiceManager.configuredPhysicalInterface(store: store), "en5")
    }
}
