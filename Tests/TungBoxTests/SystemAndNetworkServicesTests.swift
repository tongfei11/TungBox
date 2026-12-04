import Darwin
import Foundation
import XCTest
@testable import TungBox

final class SystemAndNetworkServicesTests: XCTestCase {
    // MARK: - System Proxy Manager

    private final class ProxyCommandTrace: Sendable {
        struct Call: Sendable {
            let binary: String
            let args: [String]
            let timeout: TimeInterval
        }

        private let recorded = LockedValue<[Call]>([])
        private let response: @Sendable (Call) -> String
        var calls: [Call] { recorded.get() }

        init(_ response: @escaping @Sendable (Call) -> String) { self.response = response }

        func run(_ binary: String, _ args: [String], _ timeout: TimeInterval) -> String {
            let call = Call(binary: binary, args: args, timeout: timeout)
            recorded.mutate { $0.append(call) }
            return response(call)
        }
    }

    private func proxyManager(_ trace: ProxyCommandTrace, timeout: TimeInterval = 4) -> SystemProxyManager {
        .init(commandRunner: { trace.run($0, $1, $2) }, settingsReader: { nil }, ownershipCheckTimeout: timeout)
    }

    func testNetworkServicesFilteringAndFallback() {
        let trace = ProxyCommandTrace { _ in """
        An asterisk (*) denotes that a network service is disabled.
          USB Ethernet
        *Disabled Ethernet
        Tailscale
        SURGE Bridge
        Work VPN
        Wi-Fi
        USB Ethernet

        """ }
        XCTAssertEqual(proxyManager(trace).activeNetworkServices(), ["USB Ethernet", "Wi-Fi", "USB Ethernet"])
        XCTAssertEqual(trace.calls.map(\.args), [["-listallnetworkservices"]])
        XCTAssertTrue(trace.calls.allSatisfy { $0.binary == "/usr/sbin/networksetup" && $0.timeout == 3 })

        for output in ["", "\n *Disabled\nVPN\nAn asterisk (*) denotes disabled services."] {
            XCTAssertEqual(proxyManager(ProxyCommandTrace { _ in output }).activeNetworkServices(), ["Wi-Fi"])
        }
        XCTAssertEqual(proxyManager(ProxyCommandTrace { _ in "Operation not permitted" }).activeNetworkServices(), ["Operation not permitted"])
    }

    func testEnableAndDisableCommandSequencesContinuePastErrors() {
        let enableTrace = ProxyCommandTrace { call in call.args == ["-listallnetworkservices"] ? "Ethernet\nWi-Fi\nVPN" : "" }
        proxyManager(enableTrace).apply(enabled: true, port: 8123)
        XCTAssertEqual(enableTrace.calls.map(\.args), [["-listallnetworkservices"]] + ["Ethernet", "Wi-Fi"].flatMap { service in
            [
                ["-setwebproxy", service, "127.0.0.1", "8123"],
                ["-setsecurewebproxy", service, "127.0.0.1", "8123"],
                ["-setsocksfirewallproxy", service, "127.0.0.1", "8123"],
                ["-setwebproxystate", service, "on"],
                ["-setsecurewebproxystate", service, "on"],
                ["-setsocksfirewallproxystate", service, "on"]
            ]
        })
        XCTAssertTrue(enableTrace.calls.allSatisfy { $0.binary == "/usr/sbin/networksetup" && $0.timeout == 3 })

        let failEnableTrace = ProxyCommandTrace { call in call.args == ["-listallnetworkservices"] ? "Ethernet\nWi-Fi" : "Error: permission denied" }
        proxyManager(failEnableTrace).apply(enabled: true, port: 7890)
        XCTAssertEqual(failEnableTrace.calls.count, 13)
        XCTAssertEqual(failEnableTrace.calls.last?.args, ["-setsocksfirewallproxystate", "Wi-Fi", "on"])

        let failDisableTrace = ProxyCommandTrace { call in
            if call.args == ["-listallnetworkservices"] { return "Ethernet\nWi-Fi" }
            if call.args.first?.hasPrefix("-get") == true { return "Enabled: Yes\nServer: 127.0.0.1\nPort: 7890" }
            return "Error: permission denied"
        }
        proxyManager(failDisableTrace).apply(enabled: false, port: 7890)
        XCTAssertEqual(failDisableTrace.calls.count, 13)
        for service in ["Ethernet", "Wi-Fi"] {
            XCTAssertEqual(Set(failDisableTrace.calls.filter { $0.args.last == "off" && $0.args[1] == service }.map { $0.args[0] }),
                           Set(["-setwebproxystate", "-setsecurewebproxystate", "-setsocksfirewallproxystate"]))
        }
    }

    func testOwnershipValidationOnlyDisablesOwnedProtocols() {
        let fixtures: [(String, Bool)] = [
            ("Enabled: Yes\nServer: 127.0.0.1\nPort: 7890", true),
            (" enabled: yEs \nServer: localhost \nPort: 7890 ", true),
            ("Enabled: Yes\nServer: ::1\nPort: 7890", true),
            ("Enabled: No\nServer: 127.0.0.1\nPort: 7890", false),
            ("Enabled: Yes\nServer: 127.0.0.1\nPort: 7891", false),
            ("Enabled: Yes\nServer: 127.0.0.1\nPort: 07890", false),
            ("Enabled: Yes\nServer: external.test\nPort: 7890", false),
            ("Enabled: Yes\nServer: LOCALHOST\nPort: 7890", false),
            ("Enabled: Yes\n Server: localhost\nPort: 7890", false),
            ("Enabled: Yes\nServer: [::1]\nPort: 7890", false),
            ("Enabled: Yes\nServer: 127.0.0.1", false),
            ("Error: permission denied", false),
            ("", false)
        ]
        for (output, expected) in fixtures {
            let trace = ProxyCommandTrace { _ in output }
            XCTAssertEqual(proxyManager(trace).proxySettingMatches(service: "Wi-Fi", getter: "-getwebproxy", port: 7890), expected, output)
            XCTAssertEqual(trace.calls.map(\.args), [["-getwebproxy", "Wi-Fi"]])
        }

        let selective = ProxyCommandTrace { call in
            switch call.args.first {
            case "-getwebproxy": return "Enabled: Yes\nServer: localhost\nPort: 7890"
            case "-getsecurewebproxy": return "Enabled: Yes\nServer: external.test\nPort: 7890"
            case "-getsocksfirewallproxy": return "Enabled: Yes\nServer: ::1\nPort: 7890"
            default: return ""
            }
        }
        proxyManager(selective).disableIfOwned(service: "Wi-Fi", port: 7890)
        XCTAssertEqual(Set(selective.calls.filter { $0.args.first?.hasPrefix("-get") == true }.map(\.args)),
                       Set([["-getwebproxy", "Wi-Fi"], ["-getsecurewebproxy", "Wi-Fi"], ["-getsocksfirewallproxy", "Wi-Fi"]]))
        XCTAssertEqual(Set(selective.calls.filter { $0.args.last == "off" }.map(\.args)),
                       Set([["-setwebproxystate", "Wi-Fi", "off"], ["-setsocksfirewallproxystate", "Wi-Fi", "off"]]))

        let unowned = ProxyCommandTrace { call in
            switch call.args.first {
            case "-getwebproxy": return "Enabled: No\nServer: 127.0.0.1\nPort: 7890"
            case "-getsecurewebproxy": return "Enabled: Yes\nServer: 127.0.0.1\nPort: 9999"
            default: return "Error: timed out"
            }
        }
        proxyManager(unowned).disableIfOwned(service: "Wi-Fi", port: 7890)
        XCTAssertEqual(unowned.calls.count, 3)
        XCTAssertFalse(unowned.calls.contains { $0.args.last == "off" })
    }

    func testOwnershipQueriesRunConcurrentlyAndSkipTimedOutOrLateResults() {
        let entered = DispatchGroup()
        for _ in 0..<3 { entered.enter() }
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let concurrentTrace = ProxyCommandTrace { call in
            if call.args.first?.hasPrefix("-get") == true {
                entered.leave()
                _ = release.wait(timeout: .now() + 1)
                return "Enabled: Yes\nServer: 127.0.0.1\nPort: 7890"
            }
            return ""
        }
        let concurrentSubject = proxyManager(concurrentTrace)
        DispatchQueue.global().async {
            concurrentSubject.disableIfOwned(service: "Wi-Fi", port: 7890)
            finished.signal()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 0.5), .success, "三种归属查询不能串行等待")
        XCTAssertFalse(concurrentTrace.calls.contains { $0.args.last == "off" })
        for _ in 0..<3 { release.signal() }
        XCTAssertEqual(finished.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(concurrentTrace.calls.filter { $0.args.last == "off" }.count, 3)

        let timeoutEntered = DispatchSemaphore(value: 0)
        let timeoutRelease = DispatchSemaphore(value: 0)
        let lateReturned = DispatchSemaphore(value: 0)
        let timeoutFinished = DispatchSemaphore(value: 0)
        let timeoutTrace = ProxyCommandTrace { call in
            if call.args.first == "-getwebproxy" {
                timeoutEntered.signal()
                _ = timeoutRelease.wait(timeout: .now() + 2)
                lateReturned.signal()
                return "Enabled: Yes\nServer: 127.0.0.1\nPort: 7890"
            }
            return "Enabled: No\nServer: 127.0.0.1\nPort: 7890"
        }
        let timeoutSubject = proxyManager(timeoutTrace, timeout: 0.05)
        DispatchQueue.global().async {
            timeoutSubject.disableIfOwned(service: "Wi-Fi", port: 7890)
            timeoutFinished.signal()
        }
        XCTAssertEqual(timeoutEntered.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(timeoutFinished.wait(timeout: .now() + 1), .success, "不能等待卡住的查询结束")
        XCTAssertFalse(timeoutTrace.calls.contains { $0.args.last == "off" })
        timeoutRelease.signal()
        XCTAssertEqual(lateReturned.wait(timeout: .now() + 1), .success)
        XCTAssertFalse(timeoutTrace.calls.contains { $0.args.last == "off" }, "迟到的归属结果不能触发清理")
    }

    func testProxyStatusCoversLocalHostsExternalAndMalformedDictionaries() {
        for http in ["127.0.0.1", "localhost", "::1"] {
            for https in ["127.0.0.1", "localhost", "::1"] {
                let subject = SystemProxyManager(
                    commandRunner: { _, _, _ in XCTFail("状态读取不应执行命令"); return "" },
                    settingsReader: { ["HTTPEnable": 1, "HTTPProxy": http, "HTTPPort": 7890,
                                       "HTTPSEnable": 1, "HTTPSProxy": https, "HTTPSPort": 7890] }
                )
                let status = subject.currentStatus(expectedPort: 7890)
                XCTAssertTrue(status.matches)
                XCTAssertFalse(status.hasExternalProxy)
                XCTAssertEqual(status.message, "HTTP/HTTPS 已指向 127.0.0.1:7890")
            }
        }

        let foreign = SystemProxyManager(commandRunner: { _, _, _ in "" }, settingsReader: {
            ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 9999,
             "HTTPSEnable": 1, "HTTPSProxy": "external.test", "HTTPSPort": 7890]
        }).currentStatus(expectedPort: 7890)
        XCTAssertFalse(foreign.matches)
        XCTAssertTrue(foreign.hasExternalProxy)
        XCTAssertEqual(foreign.message, "HTTP 127.0.0.1:9999 开启，HTTPS external.test:7890 开启，预期 127.0.0.1:7890")

        let partial = SystemProxyManager(commandRunner: { _, _, _ in "" }, settingsReader: {
            ["HTTPEnable": 0, "HTTPProxy": "external.test", "HTTPPort": 9999,
             "HTTPSEnable": 1, "HTTPSProxy": "localhost", "HTTPSPort": 7890,
             "SOCKSEnable": 1, "SOCKSProxy": "external.test", "ProxyAutoConfigEnable": 1]
        }).currentStatus(expectedPort: 7890)
        XCTAssertFalse(partial.matches)
        XCTAssertFalse(partial.hasExternalProxy)
        XCTAssertEqual(partial.message, "HTTP external.test:9999 关闭，HTTPS localhost:7890 开启，预期 127.0.0.1:7890")

        let unreadable = proxyManager(ProxyCommandTrace { _ in "" }).currentStatus(expectedPort: 7890)
        XCTAssertFalse(unreadable.matches)
        XCTAssertFalse(unreadable.hasExternalProxy)
        XCTAssertEqual(unreadable.message, "无法读取系统代理")

        let malformed = SystemProxyManager(commandRunner: { _, _, _ in "" }, settingsReader: {
            ["HTTPEnable": "1", "HTTPProxy": 123, "HTTPPort": "7890", "HTTPSEnable": 2]
        }).currentStatus(expectedPort: 7890)
        XCTAssertFalse(malformed.matches)
        XCTAssertFalse(malformed.hasExternalProxy)
        XCTAssertEqual(malformed.message, "HTTP -:0 关闭，HTTPS -:0 关闭，预期 127.0.0.1:7890")
        XCTAssertEqual(SystemProxyManager(commandRunner: { _, _, _ in "" }, settingsReader: { [:] }).currentStatus(expectedPort: 7890).message, malformed.message)
    }

    // MARK: - Runtime Port Probe

    private final class PortProbeFixture: @unchecked Sendable {
        private struct State {
            var elapsed: TimeInterval = 0
            var calls: [String] = []
        }

        private let state = LockedValue(State())
        var connectResult: @Sendable (Int, TimeInterval) -> Bool = { _, _ in false }
        var bindResult: @Sendable (Int, TimeInterval) -> RuntimePortProbe.BindResult = { _, _ in .available }
        var commandResult: @Sendable (String, [String]) -> String = { _, _ in "" }

        var calls: [String] { state.get().calls }
        func clearCalls() { state.mutate { $0.calls.removeAll() } }
        private func record(_ call: String) { state.mutate { $0.calls.append(call) } }

        var probe: RuntimePortProbe {
            RuntimePortProbe(operations: .init(
                connect: { [self] port in record("connect:\(port)"); return connectResult(port, state.get().elapsed) },
                bind: { [self] port in record("bind:\(port)"); return bindResult(port, state.get().elapsed) },
                command: { [self] binary, args, timeout in
                    record("command:\(binary):\(args.joined(separator: "|")):\(timeout)")
                    return commandResult(binary, args)
                },
                signal: { [self] pid, signal in record("signal:\(pid):\(signal)"); return -1 },
                currentPID: { 999 },
                now: { [self] in Date(timeIntervalSince1970: state.get().elapsed) },
                sleep: { [self] interval in record("sleep:\(interval)"); state.mutate { $0.elapsed += interval } }
            ))
        }
    }

    func testPortProbeListenerAndBindWaitSemantics() {
        let ready = PortProbeFixture()
        ready.connectResult = { _, _ in true }
        XCTAssertTrue(ready.probe.waitForLocalTCPPort(7890, timeout: 6))
        XCTAssertEqual(ready.calls, ["connect:7890"])

        let polled = PortProbeFixture()
        polled.connectResult = { _, elapsed in elapsed >= 0.2 }
        XCTAssertTrue(polled.probe.waitForLocalTCPPort(7890, timeout: 6))
        XCTAssertEqual(polled.calls, ["connect:7890", "sleep:0.1", "connect:7890", "sleep:0.1", "connect:7890"])

        let timedOut = PortProbeFixture()
        XCTAssertFalse(timedOut.probe.waitForLocalTCPPort(7890, timeout: 0.2))
        XCTAssertEqual(timedOut.calls, ["connect:7890", "sleep:0.1", "connect:7890", "sleep:0.1"])
        timedOut.clearCalls()
        XCTAssertFalse(timedOut.probe.waitForLocalTCPPort(7890, timeout: 0))
        XCTAssertTrue(timedOut.calls.isEmpty)

        let bindFixture = PortProbeFixture()
        bindFixture.bindResult = { _, elapsed in elapsed >= 0.2 ? .available : .bindFailure(EADDRINUSE) }
        XCTAssertTrue(bindFixture.probe.waitForLocalTCPPortFree(7890, timeout: 3))
        bindFixture.clearCalls()
        XCTAssertTrue(bindFixture.probe.waitForLocalTCPPortsFree([7890, 9090], timeout: 3))
        XCTAssertEqual(bindFixture.calls, ["bind:7890", "sleep:0.1", "bind:7890", "sleep:0.1", "bind:7890", "bind:9090"])

        let multi = PortProbeFixture()
        multi.bindResult = { port, elapsed in port == 9090 && elapsed < 0.2 ? .bindFailure(EADDRINUSE) : .available }
        XCTAssertTrue(multi.probe.waitForLocalTCPPortsFree([7890, 9090], timeout: 3))
        XCTAssertEqual(multi.calls, ["bind:7890", "bind:9090", "sleep:0.1", "bind:7890", "bind:9090", "sleep:0.1", "bind:7890", "bind:9090"])

        let recheck = PortProbeFixture()
        recheck.bindResult = { _, elapsed in elapsed >= 0.2 ? .available : .bindFailure(EADDRINUSE) }
        XCTAssertTrue(recheck.probe.waitForLocalTCPPortsFree([7890], timeout: 0.2))
        XCTAssertEqual(recheck.calls, ["bind:7890", "sleep:0.1", "bind:7890", "sleep:0.1", "bind:7890"])
        recheck.clearCalls()
        recheck.bindResult = { _, _ in .socketFailure(EMFILE) }
        XCTAssertFalse(recheck.probe.waitForLocalTCPPortsFree([7890, 9090], timeout: 0))
        XCTAssertEqual(recheck.calls, ["bind:7890"])

        let freeRecheck = PortProbeFixture()
        freeRecheck.connectResult = { _, elapsed in elapsed < 0.2 }
        XCTAssertTrue(freeRecheck.probe.waitForLocalTCPPortFree(7890, timeout: 0.2))
        XCTAssertEqual(freeRecheck.calls, ["connect:7890", "sleep:0.1", "connect:7890", "sleep:0.1", "connect:7890"])

        let empty = PortProbeFixture()
        XCTAssertTrue(empty.probe.waitForLocalTCPPortsFree([], timeout: 0))
        XCTAssertTrue(empty.probe.waitForLocalTCPPortsFree([], timeout: 3))
        XCTAssertTrue(empty.calls.isEmpty)
    }

    func testPortProbeDiagnosticsCleanupAndHolderFormatting() {
        let diag = PortProbeFixture()
        for result in [RuntimePortProbe.BindResult.available, .socketFailure(EMFILE), .bindFailure(EADDRINUSE)] {
            diag.bindResult = { _, _ in result }
            XCTAssertEqual(diag.probe.canBindLocalTCPPort(8123), result == .available)
            let expected: String = switch result {
            case .available: "8123: 可 bind"
            case .socketFailure(let code): "8123: socket() 失败 errno=\(code)(\(String(cString: strerror(code))))"
            case .bindFailure(let code): "8123: bind 失败 errno=\(code)(\(String(cString: strerror(code))))"
            }
            XCTAssertEqual(diag.probe.bindFailureReason(8123), expected)
        }

        let cleanup = PortProbeFixture()
        cleanup.commandResult = { binary, args in
            if binary == "/usr/sbin/lsof" { return args.contains("-iTCP:7890") ? "101\ninvalid\t102 101" : "103" }
            return args.contains("102") ? "/usr/bin/unrelated" : "/mock/path/sing-box run"
        }
        cleanup.probe.killSingBoxHoldersOfPorts([7890, 9090])
        XCTAssertEqual(cleanup.calls, [
            "command:/usr/sbin/lsof:-nP|-iTCP:7890|-t:2.0",
            "command:/bin/ps:-p|101|-o|command=:2.0", "signal:101:\(SIGKILL)",
            "command:/bin/ps:-p|102|-o|command=:2.0",
            "command:/bin/ps:-p|101|-o|command=:2.0", "signal:101:\(SIGKILL)",
            "command:/usr/sbin/lsof:-nP|-iTCP:9090|-t:2.0",
            "command:/bin/ps:-p|103|-o|command=:2.0", "signal:103:\(SIGKILL)"
        ])

        let unparseable = PortProbeFixture()
        unparseable.commandResult = { binary, _ in binary == "/usr/sbin/lsof" ? "Error: timed out\n104" : "" }
        unparseable.probe.killSingBoxHoldersOfPorts([7890])
        XCTAssertFalse(unparseable.calls.contains { $0.hasPrefix("signal:") })
        XCTAssertEqual(unparseable.calls.count, 2)

        let multiSignal = PortProbeFixture()
        multiSignal.commandResult = { binary, _ in binary == "/usr/sbin/lsof" ? "101\n102" : "sing-box" }
        multiSignal.probe.killSingBoxHoldersOfPorts([7890])
        XCTAssertEqual(multiSignal.calls.filter { $0.hasPrefix("signal:") }, ["signal:101:\(SIGKILL)", "signal:102:\(SIGKILL)"])

        let holders = PortProbeFixture()
        holders.commandResult = { _, args in
            if args == ["-p", "999"] { return "COMMAND PID\nfd1\nfd2\n" }
            return "COMMAND PID USER\nsing-box 101 test\nmalformed\nother 102 test\nomitted 103 test\n"
        }
        XCTAssertEqual(holders.probe.portHoldersDescription([7890]),
                       "7890:sing-box(pid 101,uid test); 7890:other(pid 102,uid test)；bind 探测=[7890: 可 bind]；本进程fd=3")
        XCTAssertEqual(holders.calls, ["command:/usr/sbin/lsof:-nP|-iTCP:7890:2.0", "bind:7890", "command:/usr/sbin/lsof:-p|999:2.0"])

        let emptyHolders = PortProbeFixture()
        emptyHolders.bindResult = { _, _ in .bindFailure(EADDRINUSE) }
        let reason = "8123: bind 失败 errno=\(EADDRINUSE)(\(String(cString: strerror(EADDRINUSE))))"
        XCTAssertEqual(emptyHolders.probe.portHoldersDescription([8123]), "无监听者；bind 探测=[\(reason)]；本进程fd=0")
    }

    // MARK: - External IP Service

    private actor IPFetchStub {
        private(set) var count = 0
        private var pending: [Int: CheckedContinuation<String?, Never>] = [:]
        private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

        func fetch() async -> String? {
            count += 1
            let request = count
            return await withCheckedContinuation { continuation in
                pending[request] = continuation
                let ready = waiters.filter { $0.0 <= count }
                waiters.removeAll { $0.0 <= count }
                ready.forEach { $0.1.resume() }
            }
        }

        func waitForRequest(_ target: Int) async {
            guard count < target else { return }
            await withCheckedContinuation { waiters.append((target, $0)) }
        }

        func complete(_ request: Int, with value: String?) {
            pending.removeValue(forKey: request)?.resume(returning: value)
        }
    }

    private final class IPTestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1000)
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
    }

    func testExternalIPCachingConcurrencyCancellationAndFailureCooldown() async {
        // Caches until forced refresh.
        let cacheStub = IPFetchStub()
        let cacheService = ExternalIPService(fetch: { await cacheStub.fetch() })
        let first = Task { await cacheService.getExternalIP() }
        await cacheStub.waitForRequest(1)
        await cacheStub.complete(1, with: "192.0.2.1")
        let firstIP = await first.value
        let cachedIP = await cacheService.getExternalIP()
        let fetchCount = await cacheStub.count
        XCTAssertEqual(firstIP, "192.0.2.1")
        XCTAssertEqual(cachedIP, "192.0.2.1")
        XCTAssertEqual(fetchCount, 1)
        let forced = Task { await cacheService.getExternalIP(force: true) }
        await cacheStub.waitForRequest(2)
        await cacheStub.complete(2, with: "192.0.2.2")
        let forcedIP = await forced.value
        XCTAssertEqual(forcedIP, "192.0.2.2")

        // Late old route cannot overwrite latest route.
        let raceStub = IPFetchStub()
        let raceService = ExternalIPService(fetch: { await raceStub.fetch() })
        let old = Task { await raceService.getExternalIP(force: true) }
        await raceStub.waitForRequest(1)
        let latest = Task { await raceService.getExternalIP(force: true) }
        await raceStub.waitForRequest(2)
        await raceStub.complete(2, with: "192.0.2.2")
        let latestIP = await latest.value
        await raceStub.complete(1, with: "192.0.2.1")
        let oldIP = await old.value
        let raceCached = await raceService.getExternalIP()
        XCTAssertEqual(latestIP, "192.0.2.2")
        XCTAssertNil(oldIP)
        XCTAssertEqual(raceCached, "192.0.2.2")

        // Cancelled caller does not populate cache.
        let cancelStub = IPFetchStub()
        let cancelService = ExternalIPService(fetch: { await cancelStub.fetch() })
        let cancelled = Task { await cancelService.getExternalIP() }
        await cancelStub.waitForRequest(1)
        cancelled.cancel()
        await cancelStub.complete(1, with: "192.0.2.1")
        let cancelResult = await cancelled.value
        let cachedAfterCancel = await cancelService.cachedIP
        XCTAssertNil(cancelResult)
        XCTAssertNil(cachedAfterCancel)
        let next = Task { await cancelService.getExternalIP() }
        await cancelStub.waitForRequest(2)
        await cancelStub.complete(2, with: "192.0.2.2")
        let nextIP = await next.value
        XCTAssertEqual(nextIP, "192.0.2.2")

        // Failure cooldown suppresses automatic retries without blocking forced refresh.
        let clock = IPTestClock()
        let cooldownStub = IPFetchStub()
        let cooldownService = ExternalIPService(fetch: { await cooldownStub.fetch() }, now: { clock.now })
        let initial = Task { await cooldownService.getExternalIP() }
        await cooldownStub.waitForRequest(1)
        await cooldownStub.complete(1, with: nil)
        let initialIP = await initial.value
        XCTAssertNil(initialIP)

        clock.advance(10)
        let cooledDown = await cooldownService.getExternalIP()
        let cooledCount = await cooldownStub.count
        XCTAssertNil(cooledDown)
        XCTAssertEqual(cooledCount, 1)

        let manual = Task { await cooldownService.getExternalIP(force: true) }
        await cooldownStub.waitForRequest(2)
        await cooldownStub.complete(2, with: nil)
        _ = await manual.value
        clock.advance(31)
        let retry = Task { await cooldownService.getExternalIP() }
        await cooldownStub.waitForRequest(3)
        await cooldownStub.complete(3, with: "192.0.2.3")
        let retryIP = await retry.value
        XCTAssertEqual(retryIP, "192.0.2.3")
    }

    // MARK: - Startup Network Policy & First Connection Gate

    func testFirstConnectionGateAndStartupNetworkPolicy() {
        var gate = FirstConnectionGate()
        XCTAssertFalse(gate.hasConnected)
        XCTAssertTrue(gate.markConnected())
        XCTAssertTrue(gate.hasConnected)
        XCTAssertFalse(gate.markConnected())

        XCTAssertTrue(StartupNetworkPolicy.systemProxyConfigured(in: ["HTTPEnable": 1]))
        XCTAssertTrue(StartupNetworkPolicy.systemProxyConfigured(in: ["ProxyAutoConfigEnable": 1]))
        XCTAssertFalse(StartupNetworkPolicy.systemProxyConfigured(in: [:]))
        XCTAssertEqual(StartupNetworkPolicy.subscriptionRoutes(systemProxyConfigured: true), [.systemProxy, .direct])
        XCTAssertEqual(StartupNetworkPolicy.subscriptionRoutes(systemProxyConfigured: false), [.systemProxy])

        let directFallback = StartupNetworkPolicy.proxyDictionary(for: .direct)
        XCTAssertEqual(directFallback?["HTTPEnable"] as? Int, 0)
        XCTAssertEqual(directFallback?["HTTPSEnable"] as? Int, 0)
        XCTAssertEqual(directFallback?["SOCKSEnable"] as? Int, 0)
        XCTAssertNil(StartupNetworkPolicy.proxyDictionary(for: .systemProxy))

        let proxy = StartupNetworkPolicy.postConnectionProxyDictionary(proxyPort: 7890)
        XCTAssertEqual(proxy["HTTPEnable"] as? Int, 1)
        XCTAssertEqual(proxy["HTTPPort"] as? Int, 7890)

        let tun = StartupNetworkPolicy.postConnectionProxyDictionary(proxyPort: nil)
        XCTAssertEqual(tun["HTTPEnable"] as? Int, 0)
        XCTAssertEqual(tun["HTTPSEnable"] as? Int, 0)
    }
}
