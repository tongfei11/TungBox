import Foundation
import XCTest
@testable import TungBox

final class LANSharingTests: XCTestCase {

    // MARK: - LANSharingConfig

    func testLANProxyInboundInjectionIsIdempotentAndIsolatedFromLocalMixedIn() {
        let baseConfig: [String: Any] = [
            "inbounds": [
                [
                    "type": "mixed",
                    "tag": "mixed-in",
                    "listen": "127.0.0.1",
                    "listen_port": 7890
                ]
            ]
        ]

        // Off mode keeps local listener intact and injects nothing.
        let offResult = LANSharingConfig.Settings(mode: .off).applying(to: baseConfig)
        let offInbounds = offResult["inbounds"] as? [[String: Any]] ?? []
        XCTAssertEqual(offInbounds.count, 1)
        XCTAssertEqual(offInbounds[0]["tag"] as? String, "mixed-in")
        XCTAssertNil(offInbounds[0]["users"])

        // Proxy mode without auth injects `lan-mixed-in` on 0.0.0.0:<port>.
        let noAuthSettings = LANSharingConfig.Settings(
            mode: .proxy,
            proxyPort: 7891,
            authEnabled: false,
            authUsername: "alice",
            authPassword: "secret"
        )
        let noAuthOnce = noAuthSettings.applying(to: baseConfig)
        let noAuthTwice = noAuthSettings.applying(to: noAuthOnce)
        let noAuthInbounds = noAuthTwice["inbounds"] as? [[String: Any]] ?? []
        XCTAssertEqual(noAuthInbounds.count, 2)
        let lanNoAuth = noAuthInbounds.first { ($0["tag"] as? String) == LANSharingConfig.lanProxyInboundTag }
        XCTAssertEqual(lanNoAuth?["type"] as? String, "mixed")
        XCTAssertEqual(lanNoAuth?["listen"] as? String, "0.0.0.0")
        XCTAssertEqual(lanNoAuth?["listen_port"] as? Int, 7891)
        XCTAssertNil(lanNoAuth?["users"])

        // Proxy mode with auth adds `users` ONLY to `lan-mixed-in`, leaving `mixed-in` untouched.
        let authSettings = LANSharingConfig.Settings(
            mode: .proxy,
            proxyPort: 7895,
            authEnabled: true,
            authUsername: "tungbox",
            authPassword: "p@ssword!"
        )
        let authConfig = authSettings.applying(to: noAuthTwice)
        let authInbounds = authConfig["inbounds"] as? [[String: Any]] ?? []
        XCTAssertEqual(authInbounds.count, 2)
        let localInbound = authInbounds.first { ($0["tag"] as? String) == "mixed-in" }
        XCTAssertNil(localInbound?["users"])
        let lanAuth = authInbounds.first { ($0["tag"] as? String) == LANSharingConfig.lanProxyInboundTag }
        XCTAssertEqual(lanAuth?["listen_port"] as? Int, 7895)
        let users = lanAuth?["users"] as? [[String: Any]] ?? []
        XCTAssertEqual(users.count, 1)
        XCTAssertEqual(users[0]["username"] as? String, "tungbox")
        XCTAssertEqual(users[0]["password"] as? String, "p@ssword!")

        // Turning off removes `lan-mixed-in`.
        let cleaned = LANSharingConfig.Settings(mode: .off).applying(to: authConfig)
        let cleanedInbounds = cleaned["inbounds"] as? [[String: Any]] ?? []
        XCTAssertEqual(cleanedInbounds.count, 1)
        XCTAssertEqual(cleanedInbounds[0]["tag"] as? String, "mixed-in")
    }

    func testLANProxyPortValidationAndPasswordFilePermissions() throws {
        XCTAssertNotNil(LANSharingConfig.validateProxyPort(80, localMixedPort: TungBoxConfig.mixedPort))
        XCTAssertNotNil(LANSharingConfig.validateProxyPort(70000, localMixedPort: TungBoxConfig.mixedPort))
        XCTAssertNotNil(LANSharingConfig.validateProxyPort(TungBoxConfig.mixedPort, localMixedPort: TungBoxConfig.mixedPort))
        XCTAssertNotNil(LANSharingConfig.validateProxyPort(TungBoxConfig.userClashAPIPort, localMixedPort: TungBoxConfig.mixedPort))
        XCTAssertNotNil(LANSharingConfig.validateProxyPort(TungBoxConfig.tunDaemonClashPort, localMixedPort: TungBoxConfig.mixedPort))
        XCTAssertNil(LANSharingConfig.validateProxyPort(LANSharingConfig.defaultProxyPort, localMixedPort: TungBoxConfig.mixedPort))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("TungBox-LANPass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let passURL = tempDir.appendingPathComponent("secrets/lan-proxy-password")

        try LANSharingConfig.savePassword("s3cr3t", to: passURL)
        XCTAssertEqual(LANSharingConfig.loadPassword(from: passURL), "s3cr3t")
        let perms = (try FileManager.default.attributesOfItem(atPath: passURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        try LANSharingConfig.savePassword("", to: passURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: passURL.path))
        XCTAssertEqual(LANSharingConfig.loadPassword(from: passURL), "")
    }

    func testShellExportCommandIncludesEncodedCredentialsOnlyWhenEnabled() {
        let plain = LANSharingConfig.Settings(mode: .proxy, proxyPort: 7891, authEnabled: false)
        XCTAssertEqual(
            plain.shellExportCommand(host: "192.168.1.10"),
            "export https_proxy=http://192.168.1.10:7891 http_proxy=http://192.168.1.10:7891 all_proxy=socks5://192.168.1.10:7891"
        )

        let authed = LANSharingConfig.Settings(
            mode: .proxy,
            proxyPort: 7892,
            authEnabled: true,
            authUsername: "user",
            authPassword: "a b"
        )
        XCTAssertEqual(
            authed.shellExportCommand(host: "192.168.1.10"),
            "export https_proxy=http://user:a%20b@192.168.1.10:7892 http_proxy=http://user:a%20b@192.168.1.10:7892 all_proxy=socks5://user:a%20b@192.168.1.10:7892"
        )
        XCTAssertEqual(
            authed.shellExportCommand(host: "192.168.1.10", masked: true),
            "export https_proxy=http://user:••••••@192.168.1.10:7892 http_proxy=http://user:••••••@192.168.1.10:7892 all_proxy=socks5://user:••••••@192.168.1.10:7892"
        )
    }

    // MARK: - ARP Parsing & Device Tracking

    func testParseARPTableNormalizesMACAndSkipsIncompleteAndBroadcast() {
        let sample = """
        ? (192.168.1.1) at 8:0:27:ab:c:1 on en0 ifscope [ethernet]
        ? (192.168.1.25) at (incomplete) on en0 ifscope [ethernet]
        ? (192.168.1.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
        ? (192.168.1.55) at AA:BB:CC:DD:EE:FF on en0 ifscope [ethernet]
        """
        let parsed = LANNetworkInfo.parseARPTable(sample)
        XCTAssertEqual(parsed["192.168.1.1"], "08:00:27:ab:0c:01")
        XCTAssertEqual(parsed["192.168.1.55"], "aa:bb:cc:dd:ee:ff")
        XCTAssertNil(parsed["192.168.1.25"])
        XCTAssertNil(parsed["192.168.1.255"])
    }

    func testLANDeviceTrackerAggregatesFiltersTransitionsAndClearsOffline() {
        let tracker = LANDeviceTracker(onlineGraceInterval: 10)
        let localIPs: Set<String> = ["127.0.0.1", "::1", "192.168.1.10"]
        let arp = [
            "192.168.1.55": "aa:bb:cc:dd:ee:ff",
            "192.168.1.88": "11:22:33:44:55:66"
        ]
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let firstBatch: [Int: [ConnectionInfo]] = [
            TungBoxConfig.userClashAPIPort: [
                ConnectionInfo(id: "local", network: "tcp", status: "成功", source: "127.0.0.1:51234", destination: "example.com:443", rule: "MATCH", outbound: "proxy", upload: 100, download: 200, inboundTag: "mixed-in"),
                ConnectionInfo(id: "self-lan", network: "tcp", status: "成功", source: "192.168.1.10:51235", destination: "example.com:443", rule: "MATCH", outbound: "proxy", upload: 100, download: 200, inboundTag: "lan-mixed-in"),
                ConnectionInfo(id: "fakeip", network: "tcp", status: "成功", source: "198.18.0.5", destination: "example.com:443", rule: "MATCH", outbound: "proxy", upload: 100, download: 200),
                ConnectionInfo(id: "phone-1", network: "tcp", status: "成功", source: "192.168.1.55:49152", destination: "apple.com:443", rule: "MATCH", outbound: "proxy", upload: 1_000, download: 4_000, inboundTag: "lan-mixed-in"),
                ConnectionInfo(id: "phone-2", network: "udp", status: "成功", source: "192.168.1.55:49153", destination: "youtube.com:443", rule: "MATCH", outbound: "proxy", upload: 500, download: 2_000, inboundTag: "lan-mixed-in")
            ],
            TungBoxConfig.tunDaemonClashPort: [
                ConnectionInfo(id: "tv-1", network: "tcp", status: "成功", source: "192.168.1.88", destination: "netflix.com:443", rule: "MATCH", outbound: "proxy", upload: 300, download: 9_000)
            ]
        ]

        XCTAssertTrue(tracker.update(connectionsByPort: firstBatch, localIPs: localIPs, arpTable: arp, now: t0))
        let snap0 = tracker.snapshots(now: t0)
        XCTAssertEqual(snap0.online.count, 2)
        XCTAssertTrue(snap0.offline.isEmpty)
        XCTAssertEqual(snap0.online[0].ip, "192.168.1.55")
        XCTAssertEqual(snap0.online[0].activeConnections, 2)
        XCTAssertEqual(snap0.online[0].accessType, .proxy)
        XCTAssertEqual(snap0.online[0].mac, "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(snap0.online[0].totalUpload, 1_500)
        XCTAssertEqual(snap0.online[0].totalDownload, 6_000)

        XCTAssertEqual(snap0.online[1].ip, "192.168.1.88")
        XCTAssertEqual(snap0.online[1].accessType, .gateway)
        XCTAssertEqual(snap0.online[1].mac, "11:22:33:44:55:66")

        // Second poll 2 seconds later: phone-1 adds traffic, tv-1 disconnects.
        let t1 = t0.addingTimeInterval(2)
        let secondBatch: [Int: [ConnectionInfo]] = [
            TungBoxConfig.userClashAPIPort: [
                ConnectionInfo(id: "phone-1", network: "tcp", status: "成功", source: "192.168.1.55:49152", destination: "apple.com:443", rule: "MATCH", outbound: "proxy", upload: 2_000, download: 8_000, inboundTag: "lan-mixed-in")
            ]
        ]
        tracker.update(connectionsByPort: secondBatch, localIPs: localIPs, arpTable: arp, now: t1)
        let phone = tracker.snapshot(forIP: "192.168.1.55", now: t1)
        XCTAssertEqual(phone?.totalUpload, 2_500)
        XCTAssertEqual(phone?.totalDownload, 10_000)
        XCTAssertEqual(phone?.uploadSpeed, 500)
        XCTAssertEqual(phone?.downloadSpeed, 2_000)

        // Rename & icon update.
        XCTAssertTrue(tracker.updateMetadata(ip: "192.168.1.55", customName: "我的 iPhone", icon: .iphone))
        XCTAssertEqual(tracker.snapshot(forIP: "192.168.1.55", now: t1)?.displayName, "我的 iPhone")
        XCTAssertEqual(tracker.snapshot(forIP: "192.168.1.55", now: t1)?.icon, .iphone)

        // After grace interval passes, tv-1 becomes offline while phone stays online with active connection.
        let t2 = t0.addingTimeInterval(25)
        let snap2 = tracker.snapshots(now: t2)
        XCTAssertEqual(snap2.online.map(\.ip), ["192.168.1.55"])
        XCTAssertEqual(snap2.offline.map(\.ip), ["192.168.1.88"])

        let cleared = tracker.clearOfflineDevices(now: t2)
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(tracker.allRecords.map(\.ip), ["192.168.1.55"])
    }

    // MARK: - RuntimeCoordinator LAN Proxy Integration

    @MainActor
    func testRuntimeCoordinatorRunsUserProxyForLANOnlyWithoutEnablingSystemProxy() async {
        let coordinator = RuntimeCoordinator()
        var running = false
        var appliedSystemProxyStates: [Bool] = []
        var stopAndClearCount = 0

        let services = RuntimeCoordinator.Services(
            tunStatus: { .notInstalled },
            discoverTunNetwork: { _ in .init(physicalInterface: nil, resolvedAddressesByHost: [:]) },
            prepareTunConfig: { text, _ in text },
            enableTun: { _ in },
            disableTun: {},
            waitForTunStop: {},
            verifyTunStartup: { Task { true } },
            userProxyIsRunning: { running },
            stopUserProxy: { running = false },
            startUserProxy: { _ in running = true },
            verifyUserAPI: {},
            applySystemProxy: { enabled in appliedSystemProxyStates.append(enabled) },
            stopUserProxyAndClearSystemProxy: {
                running = false
                stopAndClearCount += 1
            },
            restoreSelectors: {},
            currentSwitches: { .init(systemProxyEnabled: false, tunEnabled: false, lanProxyEnabled: true) }
        )

        let lanOnlyRequest = coordinator.begin(.init(
            systemProxyEnabled: false,
            tunEnabled: false,
            lanProxyEnabled: true,
            mixedProxyPort: TungBoxConfig.mixedPort,
            reason: "开启局域网代理",
            forceRestart: false,
            refreshNodeDelays: false
        ))
        let plan = RuntimeCoordinator.Plan(
            tunNeedsReconcile: false,
            userProxyURL: URL(fileURLWithPath: "/tmp/test-config.json"),
            userConfigText: "{}",
            startedAt: Date()
        )
        await coordinator.converge(lanOnlyRequest, plan: plan, services: services) { _ in }

        XCTAssertTrue(running)
        XCTAssertEqual(appliedSystemProxyStates, [false])
        XCTAssertEqual(stopAndClearCount, 0)

        // Turning LAN proxy off stops user proxy and clears system proxy.
        var offServices = services
        offServices.currentSwitches = { .init(systemProxyEnabled: false, tunEnabled: false, lanProxyEnabled: false) }
        let offRequest = coordinator.begin(.init(
            systemProxyEnabled: false,
            tunEnabled: false,
            lanProxyEnabled: false,
            mixedProxyPort: TungBoxConfig.mixedPort,
            reason: "关闭局域网代理",
            forceRestart: false,
            refreshNodeDelays: false
        ))
        await coordinator.converge(offRequest, plan: plan, services: offServices) { _ in }

        XCTAssertFalse(running)
        XCTAssertEqual(stopAndClearCount, 1)
    }

    func testHumanReadableInterfaceNamesMapWiFiAndWiredAndBridge() {
        XCTAssertEqual(
            LANNetworkInfo.humanReadableInterfaceName(bsdName: "en0", interfaceType: "IEEE80211", localizedName: "Wi-Fi"),
            "Wi-Fi"
        )
        XCTAssertEqual(
            LANNetworkInfo.humanReadableInterfaceName(bsdName: "en5", interfaceType: "Ethernet", localizedName: "USB 10/100/1000 LAN"),
            "USB 有线"
        )
        XCTAssertEqual(
            LANNetworkInfo.humanReadableInterfaceName(bsdName: "en4", interfaceType: "Ethernet", localizedName: "Thunderbolt Ethernet"),
            "雷雳有线"
        )
        XCTAssertEqual(
            LANNetworkInfo.humanReadableInterfaceName(bsdName: "en1", interfaceType: "Ethernet", localizedName: "Ethernet"),
            "有线网络"
        )
        XCTAssertEqual(
            LANNetworkInfo.humanReadableInterfaceName(bsdName: "bridge100", interfaceType: "Bridge", localizedName: "Bridge"),
            "网桥"
        )
    }

    func testDeviceIdentifierUsesHostnameDomainFingerprintsAndNonRandomMAC() throws {
        // 1. Hostname parsing & icon inference.
        let macbook = try XCTUnwrap(LANDeviceIdentifier.identifyFromHostname("Thomas-MacBook-Pro.local."))
        XCTAssertEqual(macbook.name, "Thomas-MacBook-Pro")
        XCTAssertEqual(macbook.icon, .laptop)

        let ipad = try XCTUnwrap(LANDeviceIdentifier.identifyFromHostname("iPad-Air.lan"))
        XCTAssertEqual(ipad.name, "iPad-Air")
        XCTAssertEqual(ipad.icon, .ipad)

        XCTAssertNil(LANDeviceIdentifier.identifyFromHostname("192.168.22.18"))

        // 2. Domain fingerprint identification (works even with randomized MAC).
        let xiaomi = try XCTUnwrap(LANDeviceIdentifier.identifyFromDomains(["api.miui.com:443", "cdn.example.com:443"]))
        XCTAssertEqual(xiaomi.name, "小米手机")
        XCTAssertEqual(xiaomi.icon, .iphone)

        let nintendo = try XCTUnwrap(LANDeviceIdentifier.identifyFromDomains(["e0d67c509fb203858ebcb2fe3f88c2aa.baas.nintendo.com:443"]))
        XCTAssertEqual(nintendo.name, "Nintendo Switch")
        XCTAssertEqual(nintendo.icon, .console)

        let windows = try XCTUnwrap(LANDeviceIdentifier.identifyFromDomains(["functional.events.data.microsoft.com:443", "assets.msn.cn:443"]))
        XCTAssertEqual(windows.name, "Windows PC")
        XCTAssertEqual(windows.icon, .desktop)

        let iphone = try XCTUnwrap(LANDeviceIdentifier.identifyFromDomains(["gateway.icloud.com:443"]))
        XCTAssertEqual(iphone.name, "iPhone")
        XCTAssertEqual(iphone.icon, .iphone)

        let mac = try XCTUnwrap(LANDeviceIdentifier.identifyFromDomains(["swscan.apple.com:443", "gateway.icloud.com:443"]))
        XCTAssertEqual(mac.name, "Mac")
        XCTAssertEqual(mac.icon, .laptop)

        // NetBIOS smbutil parsing for Windows laptops.
        let smbSample = """
        Using IP address of 192.168.22.13: 192.168.22.13
        Workgroup: WORKGROUP
        Server: LAPTOP-AVTGO2V6
        """
        let smbHost = try XCTUnwrap(LANNetworkInfo.parseSMBUtilHostname(smbSample))
        XCTAssertEqual(smbHost, "LAPTOP-AVTGO2V6")
        let winLaptop = try XCTUnwrap(LANDeviceIdentifier.identifyFromHostname(smbHost))
        XCTAssertEqual(winLaptop.name, "LAPTOP-AVTGO2V6")
        XCTAssertEqual(winLaptop.icon, .laptop)

        // 3. Randomized MAC vs real OUI.
        XCTAssertTrue(LANDeviceIdentifier.isRandomizedMAC("36:82:0f:9a:cd:c0"))
        XCTAssertNil(LANDeviceIdentifier.identifyFromMAC("36:82:0f:9a:cd:c0"))
        XCTAssertFalse(LANDeviceIdentifier.isRandomizedMAC("28:6c:07:11:22:33"))
        let ouiHit = try XCTUnwrap(LANDeviceIdentifier.identifyFromMAC("28:6c:07:11:22:33"))
        XCTAssertEqual(ouiHit.name, "小米设备")
        XCTAssertEqual(ouiHit.icon, .iphone)

        // 4. Backward compatibility decoding legacy icon names.
        let legacyNetwork = try JSONDecoder().decode(LANDeviceIcon.self, from: Data("\"network\"".utf8))
        let legacyTV = try JSONDecoder().decode(LANDeviceIcon.self, from: Data("\"appletv\"".utf8))
        XCTAssertEqual(legacyNetwork, .other)
        XCTAssertEqual(legacyTV, .other)
    }

    func testTrackerAutoIdentifiesDeviceAndRespectsManualOverrides() {
        let tracker = LANDeviceTracker()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        tracker.update(
            connectionsByPort: [
                TungBoxConfig.userClashAPIPort: [
                    ConnectionInfo(id: "c1", network: "tcp", status: "成功", source: "192.168.22.18:50000", destination: "api.miui.com:443", rule: "DIRECT", outbound: "direct", upload: 100, download: 500, inboundTag: "lan-mixed-in")
                ]
            ],
            localIPs: ["127.0.0.1", "192.168.22.21"],
            arpTable: ["192.168.22.18": "36:82:0f:9a:cd:c0"],
            now: t0
        )
        let detected = tracker.snapshot(forIP: "192.168.22.18", now: t0)
        XCTAssertEqual(detected?.displayName, "小米手机")
        XCTAssertEqual(detected?.icon, .iphone)
        XCTAssertEqual(detected?.hasReadableName, true)

        // Resolved hostname upgrades name and icon when user has not customized them.
        XCTAssertTrue(tracker.updateResolvedHostname(ip: "192.168.22.18", hostname: "Thomas-iPad.local"))
        let fromHost = tracker.snapshot(forIP: "192.168.22.18", now: t0)
        XCTAssertEqual(fromHost?.displayName, "Thomas-iPad")
        XCTAssertEqual(fromHost?.icon, .ipad)

        // Manual edit takes precedence and is not overwritten by later detections.
        tracker.updateMetadata(ip: "192.168.22.18", customName: "主力机", icon: .desktop)
        tracker.update(
            connectionsByPort: [
                TungBoxConfig.userClashAPIPort: [
                    ConnectionInfo(id: "c2", network: "tcp", status: "成功", source: "192.168.22.18:50001", destination: "api.miui.com:443", rule: "DIRECT", outbound: "direct", upload: 200, download: 800, inboundTag: "lan-mixed-in")
                ]
            ],
            localIPs: ["127.0.0.1", "192.168.22.21"],
            arpTable: ["192.168.22.18": "36:82:0f:9a:cd:c0"],
            now: t0.addingTimeInterval(2)
        )
        let manual = tracker.snapshot(forIP: "192.168.22.18", now: t0.addingTimeInterval(2))
        XCTAssertEqual(manual?.displayName, "主力机")
        XCTAssertEqual(manual?.icon, .desktop)
    }

    func testBonjourAndSSDPParsingAndDiscoveryCachePrecedence() throws {
        // 1. Bonjour companion-link with Apple model code.
        let iphone = try XCTUnwrap(LANBonjourDiscovery.parseIdentity(
            serviceType: "_companion-link._tcp.",
            serviceName: "Thomas的iPhone",
            txtRecords: ["rpMd": "iPhone16,2"]
        ))
        XCTAssertEqual(iphone.name, "Thomas的iPhone")
        XCTAssertEqual(iphone.icon, .iphone)
        XCTAssertEqual(iphone.confidence, 110)

        let mac = try XCTUnwrap(LANBonjourDiscovery.parseIdentity(
            serviceType: "_device-info._tcp.",
            serviceName: "MacBook-Pro",
            txtRecords: ["model": "Mac15,3"]
        ))
        XCTAssertEqual(mac.name, "MacBook-Pro")
        XCTAssertEqual(mac.icon, .laptop)

        let cast = try XCTUnwrap(LANBonjourDiscovery.parseIdentity(
            serviceType: "_googlecast._tcp.",
            serviceName: "Chromecast-1234",
            txtRecords: ["fn": "客厅电视", "md": "Chromecast"]
        ))
        XCTAssertEqual(cast.name, "客厅电视")
        XCTAssertEqual(cast.icon, .other)

        // 2. SSDP header parsing & private URL validation.
        let ssdpResponse = """
        HTTP/1.1 200 OK\r
        LOCATION: http://192.168.22.90:8060/description.xml\r
        ST: upnp:rootdevice\r
        """
        let headers = LANSSDPDiscovery.parseSSDPHeaders(ssdpResponse)
        XCTAssertEqual(headers["location"], "http://192.168.22.90:8060/description.xml")
        XCTAssertTrue(LANSSDPDiscovery.isAllowedLocationURL(URL(string: "http://192.168.22.90:8060/desc.xml")!, expectedHost: "192.168.22.90"))
        XCTAssertTrue(LANSSDPDiscovery.isAllowedLocationURL(URL(string: "http://10.0.0.5:49152/desc.xml")!, expectedHost: "10.0.0.5"))
        // Reject cross-host private IP (SSRF against another LAN device)
        XCTAssertFalse(LANSSDPDiscovery.isAllowedLocationURL(URL(string: "http://192.168.22.1:80/admin")!, expectedHost: "192.168.22.90"))
        XCTAssertFalse(LANSSDPDiscovery.isAllowedLocationURL(URL(string: "http://1.1.1.1/desc.xml")!, expectedHost: "1.1.1.1"))
        XCTAssertFalse(LANSSDPDiscovery.isAllowedLocationURL(URL(string: "file:///etc/passwd")!, expectedHost: "192.168.22.90"))

        // 3. UPnP XML parsing.
        let ps5XML = """
        <root><device><friendlyName>PlayStation 5</friendlyName><manufacturer>Sony</manufacturer><modelName>PS5</modelName></device></root>
        """
        let ps5 = try XCTUnwrap(LANSSDPDiscovery.parseUPnPDeviceXML(ps5XML))
        XCTAssertEqual(ps5.name, "PlayStation 5")
        XCTAssertEqual(ps5.icon, .console)
        XCTAssertEqual(ps5.confidence, 105)

        // 4. Pre-discovered Bonjour identity applies immediately when client first connects.
        let tracker = LANDeviceTracker()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        _ = tracker.recordDiscoveredIdentity(ip: "192.168.22.121", identity: iphone)
        tracker.update(
            connectionsByPort: [
                TungBoxConfig.userClashAPIPort: [
                    ConnectionInfo(id: "c1", network: "tcp", status: "成功", source: "192.168.22.121:55555", destination: "gateway.icloud.com:443", rule: "MATCH", outbound: "proxy", upload: 100, download: 200, inboundTag: "lan-mixed-in")
                ]
            ],
            localIPs: ["127.0.0.1", "192.168.22.21"],
            arpTable: ["192.168.22.121": "02:0d:98:b5:85:c1"],
            now: t0
        )
        let snap = tracker.snapshot(forIP: "192.168.22.121", now: t0)
        XCTAssertEqual(snap?.displayName, "Thomas的iPhone")
        XCTAssertEqual(snap?.icon, .iphone)
    }

    func testDiscoveryCacheExpiresAfterTTLAndInvalidatesOnHardwareMACChange() {
        let tracker = LANDeviceTracker(discoveryCacheTTL: 60)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let localIPs: Set<String> = ["127.0.0.1", "192.168.22.21"]
        let oldIdentity = LANDeviceIdentity(name: "旧设备-iPhone", icon: .iphone, confidence: 110)

        // 1. Hardware MAC change on the same IP invalidates cached discovery & old detected identity.
        _ = tracker.recordDiscoveredIdentity(ip: "192.168.22.50", identity: oldIdentity, now: t0)
        tracker.update(
            connectionsByPort: [
                TungBoxConfig.userClashAPIPort: [
                    ConnectionInfo(id: "c1", network: "tcp", status: "成功", source: "192.168.22.50:50001", destination: "gateway.icloud.com:443", rule: "MATCH", outbound: "proxy", upload: 100, download: 200, inboundTag: "lan-mixed-in")
                ]
            ],
            localIPs: localIPs,
            arpTable: ["192.168.22.50": "00:1a:2b:3c:4d:5e"],
            now: t0
        )
        XCTAssertEqual(tracker.snapshot(forIP: "192.168.22.50", now: t0)?.displayName, "旧设备-iPhone")

        // Same IP reassigned via DHCP to a new device with a different non-randomized hardware MAC.
        tracker.update(
            connectionsByPort: [
                TungBoxConfig.userClashAPIPort: [
                    ConnectionInfo(id: "c2", network: "tcp", status: "成功", source: "192.168.22.50:50002", destination: "api.miui.com:443", rule: "DIRECT", outbound: "direct", upload: 100, download: 200, inboundTag: "lan-mixed-in")
                ]
            ],
            localIPs: localIPs,
            arpTable: ["192.168.22.50": "00:99:88:77:66:55"],
            now: t0.addingTimeInterval(5)
        )
        let reassigned = tracker.snapshot(forIP: "192.168.22.50", now: t0.addingTimeInterval(5))
        XCTAssertEqual(reassigned?.displayName, "小米手机")
        XCTAssertEqual(reassigned?.icon, .iphone)

        // 2. TTL expiration prevents stale cached identity from being applied to a newly connecting IP.
        _ = tracker.recordDiscoveredIdentity(ip: "192.168.22.60", identity: oldIdentity, now: t0)
        tracker.update(
            connectionsByPort: [
                TungBoxConfig.userClashAPIPort: [
                    ConnectionInfo(id: "c3", network: "tcp", status: "成功", source: "192.168.22.60:50003", destination: "api.miui.com:443", rule: "DIRECT", outbound: "direct", upload: 100, download: 200, inboundTag: "lan-mixed-in")
                ]
            ],
            localIPs: localIPs,
            arpTable: ["192.168.22.60": "00:11:22:33:44:55"],
            now: t0.addingTimeInterval(120)
        )
        XCTAssertEqual(tracker.snapshot(forIP: "192.168.22.60", now: t0.addingTimeInterval(120))?.displayName, "小米手机")

        // 3. resetTransientState clears discovery cache.
        _ = tracker.recordDiscoveredIdentity(ip: "192.168.22.70", identity: oldIdentity, now: t0)
        tracker.resetTransientState()
        tracker.update(
            connectionsByPort: [
                TungBoxConfig.userClashAPIPort: [
                    ConnectionInfo(id: "c4", network: "tcp", status: "成功", source: "192.168.22.70:50004", destination: "api.miui.com:443", rule: "DIRECT", outbound: "direct", upload: 100, download: 200, inboundTag: "lan-mixed-in")
                ]
            ],
            localIPs: localIPs,
            arpTable: ["192.168.22.70": "00:aa:bb:cc:dd:ee"],
            now: t0.addingTimeInterval(1)
        )
        XCTAssertEqual(tracker.snapshot(forIP: "192.168.22.70", now: t0.addingTimeInterval(1))?.displayName, "小米手机")
    }

    func testLANGatewayTUNConfigInjectsDNSInboundDisablesStrictRouteAndDetectsPort53Conflict() throws {
        var settings = TUNConfig.Settings()
        settings.strictRoute = true

        let baseConfig: [String: Any] = [
            "inbounds": [
                ["type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": TungBoxConfig.mixedPort]
            ],
            "outbounds": [
                ["type": "direct", "tag": "direct"],
                ["type": "shadowsocks", "tag": "proxy-1", "server": "1.2.3.4", "server_port": 443]
            ],
            "route": [
                "final": "proxy-1",
                "rules": [
                    ["protocol": "dns", "action": "hijack-dns"]
                ]
            ]
        ]

        let gatewayBuilder = TUNRuntimeConfigBuilder(
            settings: settings,
            device: .init(ipv4Address: TUNAddressPlan.interfaceIPv4, interfaceName: "utun29"),
            fallbackProxyTag: "proxy-1",
            cachePath: "/tmp/test-cache.db",
            clashAPIPort: TungBoxConfig.tunDaemonClashPort,
            clashAPISecret: "secret",
            lanGatewayEnabled: true
        )
        let prepared = gatewayBuilder.prepare(baseConfig)
        let inbounds = prepared.config["inbounds"] as? [[String: Any]] ?? []
        let tunInbound = try XCTUnwrap(inbounds.first { ($0["type"] as? String) == "tun" })
        XCTAssertEqual(tunInbound["strict_route"] as? Bool, false)
        XCTAssertEqual(tunInbound["stack"] as? String, "gvisor")
        XCTAssertEqual(tunInbound["mtu"] as? Int, 1500)

        let dnsInbound = try XCTUnwrap(inbounds.first { ($0["tag"] as? String) == TUNRuntimeConfigBuilder.lanDNSInboundTag })
        XCTAssertEqual(dnsInbound["type"] as? String, "direct")
        XCTAssertEqual(dnsInbound["listen"] as? String, "0.0.0.0")
        XCTAssertEqual(dnsInbound["listen_port"] as? Int, 53)

        let route = prepared.config["route"] as? [String: Any] ?? [:]
        let rules = route["rules"] as? [[String: Any]] ?? []
        XCTAssertTrue(rules.contains { ($0["inbound"] as? [String]) == [TUNRuntimeConfigBuilder.lanDNSInboundTag] && ($0["action"] as? String) == "hijack-dns" })

        // Disabling gateway removes `lan-dns-in` and keeps `strict_route` user preference.
        let normalBuilder = TUNRuntimeConfigBuilder(
            settings: settings,
            device: .init(ipv4Address: TUNAddressPlan.interfaceIPv4, interfaceName: "utun29"),
            fallbackProxyTag: "proxy-1",
            cachePath: "/tmp/test-cache.db",
            clashAPIPort: TungBoxConfig.tunDaemonClashPort,
            clashAPISecret: "secret",
            lanGatewayEnabled: false
        )
        let normalPrepared = normalBuilder.prepare(prepared.config)
        let normalInbounds = normalPrepared.config["inbounds"] as? [[String: Any]] ?? []
        XCTAssertNil(normalInbounds.first { ($0["tag"] as? String) == TUNRuntimeConfigBuilder.lanDNSInboundTag })
        let normalTun = try XCTUnwrap(normalInbounds.first { ($0["type"] as? String) == "tun" })
        XCTAssertEqual(normalTun["strict_route"] as? Bool, true)
        XCTAssertEqual(normalTun["stack"] as? String, TUNConfig.defaultStack.rawValue)

        // Port 53 conflict parser ignores sing-box and outbound queries, catches dnsmasq.
        let lsofClean = """
        COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME
        sing-box 1234 root   12u  IPv4 0x1111      0t0  UDP *:53
        curl     5678 user    5u  IPv4 0x2222      0t0  UDP 192.168.1.10:55555->8.8.8.8:53
        """
        XCTAssertNil(LANNetworkInfo.parsePort53Conflict(lsofOutput: lsofClean))

        let lsofConflict = """
        COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME
        sing-box 1234 root   12u  IPv4 0x1111      0t0  UDP *:53
        dnsmasq  4321 root    4u  IPv4 0x3333      0t0  UDP *:53
        """
        let conflict = try XCTUnwrap(LANNetworkInfo.parsePort53Conflict(lsofOutput: lsofConflict))
        XCTAssertEqual(conflict.processName, "dnsmasq")
        XCTAssertEqual(conflict.pid, 4321)
        XCTAssertEqual(conflict.address, "*:53")

        // Gateway flag file lifecycle.
        try withTempStore(prefix: "TungBox-GatewayFlag") { store, _ in
            TunServiceManager.setGatewayRequested(true, store: store)
            XCTAssertTrue(FileManager.default.fileExists(atPath: store.tunGatewayFlagURL.path))
            try TunServiceManager.disable(store: store)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.tunGatewayFlagURL.path))
        }
    }

    func testSameDeviceChangingIPMergesByHostnameOrHardwareMACWithoutMergingSameBrandPhones() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let oldLaptop = LANDeviceRecord(
            ip: "192.168.22.13",
            mac: "00:e0:4c:36:02:10",
            customName: "我的工作本",
            detectedName: "LAPTOP-AVTGO2V6",
            detectedIcon: .laptop,
            detectedConfidence: 100,
            hasCustomIcon: true,
            icon: .laptop,
            lastSeenAt: t0,
            lastAccessType: .proxy,
            totalUpload: 1_000,
            totalDownload: 5_000
        )
        let oldPhone = LANDeviceRecord(
            ip: "192.168.22.18",
            mac: "36:82:0f:9a:cd:c0",
            customName: nil,
            detectedName: "vivo 手机",
            detectedIcon: .iphone,
            detectedConfidence: 85,
            hasCustomIcon: false,
            icon: .iphone,
            lastSeenAt: t0,
            lastAccessType: .proxy,
            totalUpload: 100,
            totalDownload: 200
        )

        let tracker = LANDeviceTracker(records: [oldLaptop, oldPhone], onlineGraceInterval: 10)
        let t1 = t0.addingTimeInterval(600)

        // Same laptop reconnects on a new IP (192.168.22.68) and resolves the same NetBIOS hostname.
        tracker.update(
            connectionsByPort: [
                TungBoxConfig.userClashAPIPort: [
                    ConnectionInfo(id: "c1", network: "tcp", status: "成功", source: "192.168.22.68:51000", destination: "example.com:443", rule: "MATCH", outbound: "proxy", upload: 400, download: 1_000, inboundTag: "lan-mixed-in"),
                    ConnectionInfo(id: "c2", network: "tcp", status: "成功", source: "192.168.22.99:52000", destination: "api.vivo.com.cn:443", rule: "DIRECT", outbound: "direct", upload: 50, download: 80, inboundTag: "lan-mixed-in")
                ]
            ],
            localIPs: ["127.0.0.1", "192.168.22.21"],
            arpTable: [:],
            now: t1
        )
        XCTAssertTrue(tracker.updateResolvedHostname(ip: "192.168.22.68", hostname: "LAPTOP-AVTGO2V6"))

        // Old 22.13 laptop merged into 22.68, inheriting custom name and accumulated traffic.
        XCTAssertNil(tracker.snapshot(forIP: "192.168.22.13", now: t1))
        let mergedLaptop = tracker.snapshot(forIP: "192.168.22.68", now: t1)
        XCTAssertEqual(mergedLaptop?.displayName, "我的工作本")
        XCTAssertEqual(mergedLaptop?.totalUpload, 1_400)
        XCTAssertEqual(mergedLaptop?.totalDownload, 6_000)

        // Second vivo phone (22.99) stays distinct from offline vivo phone (22.18) because
        // brand-only fingerprint confidence < 100 and MAC is randomized.
        XCTAssertNotNil(tracker.snapshot(forIP: "192.168.22.18", now: t1))
        XCTAssertNotNil(tracker.snapshot(forIP: "192.168.22.99", now: t1))
    }

    func testConnectionSourceFilterAndFirewallAndTCPPortConflictDetection() throws {
        let localIPs: Set<String> = ["127.0.0.1", "::1", "192.168.22.21"]
        XCTAssertTrue(ConnectionSourceFilter.all.matches(source: "127.0.0.1:50000", localIPs: localIPs))
        XCTAssertTrue(ConnectionSourceFilter.all.matches(source: "192.168.22.18:50001", localIPs: localIPs))

        XCTAssertTrue(ConnectionSourceFilter.local.matches(source: "127.0.0.1:50000", localIPs: localIPs))
        XCTAssertTrue(ConnectionSourceFilter.local.matches(source: "192.168.22.21:50000", localIPs: localIPs))
        XCTAssertTrue(ConnectionSourceFilter.local.matches(source: "198.18.0.5", localIPs: localIPs))
        XCTAssertFalse(ConnectionSourceFilter.local.matches(source: "192.168.22.18:50001", localIPs: localIPs))

        XCTAssertFalse(ConnectionSourceFilter.lan.matches(source: "127.0.0.1:50000", localIPs: localIPs))
        XCTAssertFalse(ConnectionSourceFilter.lan.matches(source: "192.168.22.21:50000", localIPs: localIPs))
        XCTAssertTrue(ConnectionSourceFilter.lan.matches(source: "192.168.22.18:50001", localIPs: localIPs))

        XCTAssertEqual(LANNetworkInfo.parseFirewallState("Firewall is disabled. (State = 0)"), .disabled)
        XCTAssertEqual(LANNetworkInfo.parseFirewallState("Firewall is enabled. (State = 1)"), .enabled)
        XCTAssertEqual(LANNetworkInfo.parseFirewallState("Firewall is enabled. (State = 2)\nBlock all incoming connections"), .blockAll)
        XCTAssertNil(LANFirewallState.disabled.warningTitle)
        XCTAssertNotNil(LANFirewallState.enabled.warningTitle)
        XCTAssertNotNil(LANFirewallState.blockAll.warningTitle)

        let tcpConflict = try XCTUnwrap(LANNetworkInfo.parsePortConflict(
            lsofOutput: """
            COMMAND  PID USER FD TYPE DEVICE SIZE/OFF NODE NAME
            clash   9001 user 9u IPv4 0x9999      0t0  TCP *:17891 (LISTEN)
            """,
            port: 17891
        ))
        XCTAssertEqual(tcpConflict.processName, "clash")
        XCTAssertEqual(tcpConflict.pid, 9001)
    }

    func testTrayActiveStateIncludesLANProxyAndConsolePagesAreContiguous() {
        XCTAssertTrue(TrayPresentationState.isActive(systemProxyEnabled: false, tunEnabled: false, lanProxyEnabled: true))
        XCTAssertFalse(TrayPresentationState.isActive(systemProxyEnabled: false, tunEnabled: false, lanProxyEnabled: false))
        XCTAssertEqual(ConsolePage.allCases.map(\.rawValue), Array(0..<ConsolePage.allCases.count))
    }
}
