import Foundation
import XCTest
@testable import TungBox

final class ClashAPIRuntimeTests: XCTestCase {
    // MARK: - Selector API

    private final class SelectorRecorder: @unchecked Sendable {
        struct Request {
            let method: String
            let path: String
            let port: Int
            let query: String?
            let fragment: String?
            let node: String?
        }

        private let lock = NSLock()
        private var recorded: [Request] = []
        private var selectedByPort: [Int: String] = [:]
        private let rejectPUT: Bool
        private let ignorePUT: Bool
        private let rejectCleanup: Bool

        init(rejectPUT: Bool = false, ignorePUT: Bool = false, rejectCleanup: Bool = false) {
            self.rejectPUT = rejectPUT
            self.ignorePUT = ignorePUT
            self.rejectCleanup = rejectCleanup
        }

        var requests: [Request] { lock.withLock { recorded } }

        func handle(_ request: URLRequest) -> (HTTPURLResponse, Data) {
            let node = request.readBodyJSON()?["name"] as? String
            let (status, body): (Int, Data) = lock.withLock {
                let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                let port = request.url!.port!
                recorded.append(Request(
                    method: request.httpMethod ?? "GET",
                    path: components.percentEncodedPath,
                    port: port,
                    query: components.query,
                    fragment: components.fragment,
                    node: node
                ))
                switch request.httpMethod {
                case "PUT":
                    if rejectPUT { return (400, Data("rejected".utf8)) }
                    if !ignorePUT, let node { selectedByPort[port] = node }
                    return (204, Data())
                case "DELETE":
                    return (rejectCleanup ? 503 : 204, Data())
                default:
                    let data = (try? JSONSerialization.data(withJSONObject: ["now": selectedByPort[port] ?? "自动选择"])) ?? Data()
                    return (200, data)
                }
            }
            return (makeHTTPResponse(url: request.url!, statusCode: status, headers: nil), body)
        }
    }

    func testSelectorConfirmsEncodedGroupOnBothPortsAndHandlesFailures() async throws {
        let happy = SelectorRecorder()
        try await URLSession.withMock(handler: { happy.handle($0) }) { session in
            let group = "全局/A ?#%&=+"
            for port in [9090, 9091] {
                try await ClashAPI.selectProxyAndCloseConnections(group: group, node: "NodeB", port: port, session: session)
            }
            XCTAssertEqual(happy.requests.map(\.method), ["PUT", "GET", "DELETE", "PUT", "GET", "DELETE"])
            XCTAssertEqual(happy.requests.map(\.port), [9090, 9090, 9090, 9091, 9091, 9091])
            let encoded = "/proxies/%E5%85%A8%E5%B1%80%2FA%20%3F%23%25%26%3D%2B"
            for request in happy.requests where request.method != "DELETE" {
                XCTAssertEqual(request.path, encoded)
                XCTAssertNil(request.query)
                XCTAssertNil(request.fragment)
            }
            XCTAssertEqual(happy.requests.filter { $0.method == "PUT" }.map(\.node), ["NodeB", "NodeB"])
        }

        let ignored = SelectorRecorder(ignorePUT: true)
        await URLSession.withMock(handler: { ignored.handle($0) }) { session in
            do {
                try await ClashAPI.selectProxyAndCloseConnections(group: "全局", node: "NodeB", port: 9091, session: session)
                XCTFail("An accepted but ignored PUT must fail confirmation")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("未应用"))
            }
            XCTAssertEqual(ignored.requests.map(\.method), ["PUT", "GET"])
        }

        let rejected = SelectorRecorder(rejectPUT: true)
        await URLSession.withMock(handler: { rejected.handle($0) }) { session in
            do {
                try await ClashAPI.selectProxyAndCloseConnections(group: "节点选择", node: "NodeB", port: 9090, session: session)
                XCTFail("A rejected PUT must fail")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("rejected"))
            }
            XCTAssertEqual(rejected.requests.map(\.method), ["PUT"])
        }

        let cleanupFailed = SelectorRecorder(rejectCleanup: true)
        try await URLSession.withMock(handler: { cleanupFailed.handle($0) }) { session in
            try await ClashAPI.selectProxyAndCloseConnections(group: "节点选择", node: "NodeB", port: 9090, session: session)
            XCTAssertEqual(cleanupFailed.requests.map(\.method), ["PUT", "GET", "DELETE"])
        }
    }

    // MARK: - Mode API

    private final class ModeRecorder: @unchecked Sendable {
        struct Request {
            let method: String
            let path: String
            let port: Int
            let mode: String?
            let authenticated: Bool
        }

        private let lock = NSLock()
        private var recorded: [Request] = []
        private var currentMode = "Rule"
        private let availableModes: [String]?
        private let rejectPatch: Bool
        private let ignorePatch: Bool
        private let rejectCleanup: Bool

        init(rejectPatch: Bool = false, ignorePatch: Bool = false, rejectCleanup: Bool = false,
             config: [String: Any]? = nil, cachedMode: String? = nil) {
            if let config {
                currentMode = ProxyModeConfig.readMode(from: config)
                func ruleModes(_ rules: [[String: Any]]) -> [String] {
                    rules.flatMap { rule in
                        ((rule["clash_mode"] as? String).map { [$0] } ?? [])
                            + ruleModes(rule["rules"] as? [[String: Any]] ?? [])
                    }
                }
                let route = config["route"] as? [String: Any] ?? [:]
                let dns = config["dns"] as? [String: Any] ?? [:]
                availableModes = [currentMode] + ruleModes(route["rules"] as? [[String: Any]] ?? [])
                    + ruleModes(dns["rules"] as? [[String: Any]] ?? [])
            } else {
                availableModes = nil
            }
            if let cachedMode,
               availableModes?.contains(where: { $0.caseInsensitiveCompare(cachedMode) == .orderedSame }) != false {
                currentMode = cachedMode
            }
            self.rejectPatch = rejectPatch
            self.ignorePatch = ignorePatch
            self.rejectCleanup = rejectCleanup
        }

        var requests: [Request] { lock.withLock { recorded } }

        func handle(_ request: URLRequest) -> (HTTPURLResponse, Data) {
            let mode = request.readBodyJSON()?["mode"] as? String
            let (status, body): (Int, Data) = lock.withLock {
                recorded.append(Request(
                    method: request.httpMethod ?? "GET",
                    path: request.url!.path,
                    port: request.url!.port!,
                    mode: mode,
                    authenticated: request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true
                ))
                switch request.httpMethod {
                case "PATCH":
                    if rejectPatch { return (401, Data("rejected".utf8)) }
                    if !ignorePatch, let mode {
                        if let availableModes {
                            if let supported = availableModes.first(where: { $0.caseInsensitiveCompare(mode) == .orderedSame }) {
                                currentMode = supported
                            }
                        } else {
                            currentMode = mode
                        }
                    }
                    return (204, Data())
                case "DELETE":
                    return (rejectCleanup ? 503 : 204, Data())
                default:
                    let data = (try? JSONSerialization.data(withJSONObject: ["mode": currentMode])) ?? Data()
                    return (200, data)
                }
            }
            return (makeHTTPResponse(url: request.url!, statusCode: status, headers: nil), body)
        }
    }

    func testStartupModeReconciliationCoversCachedMatchedAndIgnoredStates() async throws {
        let saved = ProxyModeConfig.ensureModeSupport(in: [
            "outbounds": [["type": "direct", "tag": "direct"]],
            "route": ["final": "direct", "rules": [["domain_suffix": "internal.example", "outbound": "direct"]]]
        ], mode: "Rule", fallbackProxyTag: "direct")

        let mismatched = ModeRecorder(config: saved, cachedMode: "global")
        try await URLSession.withMock(handler: { mismatched.handle($0) }) { session in
            try await ClashAPI.reconcileMode(ProxyModeConfig.readMode(from: saved), port: 9090, session: session)
            XCTAssertEqual(mismatched.requests.map(\.method), ["GET", "PATCH", "GET", "DELETE"])
            XCTAssertEqual(mismatched.requests.filter { $0.method == "PATCH" }.map(\.mode), ["Rule"])
            XCTAssertTrue(mismatched.requests.allSatisfy { $0.port == 9090 && $0.authenticated })
        }

        let matched = ModeRecorder(cachedMode: "rUlE")
        try await URLSession.withMock(handler: { matched.handle($0) }) { session in
            try await ClashAPI.reconcileMode("Rule", port: 9090, session: session)
            XCTAssertEqual(matched.requests.map(\.method), ["GET"])
        }

        for mode in ["Global", "Direct"] {
            let recorder = ModeRecorder()
            try await URLSession.withMock(handler: { recorder.handle($0) }) { session in
                try await ClashAPI.reconcileMode(mode, port: 9090, session: session)
                XCTAssertEqual(recorder.requests.map(\.method), ["GET", "PATCH", "GET", "DELETE"])
                XCTAssertEqual(recorder.requests.filter { $0.method == "PATCH" }.map(\.mode), [mode])
            }
        }

        let ignored = ModeRecorder(ignorePatch: true, cachedMode: "Global")
        await URLSession.withMock(handler: { ignored.handle($0) }) { session in
            do {
                try await ClashAPI.reconcileMode("Rule", port: 9090, session: session)
                XCTFail("缓存模式修复未被 Core 应用时不能显示成功")
            } catch {}
            XCTAssertEqual(ignored.requests.map(\.method), ["GET", "PATCH", "GET"])
        }
    }

    func testModeSwitchingTransitionsBothCoresAndDetectsErrors() async throws {
        for startupMode in ["Global", "Direct"] {
            let saved = ProxyModeConfig.ensureModeSupport(in: [
                "outbounds": [["type": "direct", "tag": "direct"]],
                "route": ["final": "direct", "rules": []]
            ], mode: startupMode, fallbackProxyTag: "direct")
            let recorder = ModeRecorder(config: ProxyModeConfig.ensuringRuntimeRuleMode(in: saved))
            try await URLSession.withMock(handler: { recorder.handle($0) }) { session in
                for mode in ["Rule", "Global", "Direct", "Rule"] {
                    try await ClashAPI.setModeAndCloseConnections(mode, port: 9090, session: session)
                }
                XCTAssertTrue(recorder.requests.allSatisfy { $0.port == 9090 })
                XCTAssertEqual(recorder.requests.filter { $0.method == "PATCH" }.map(\.mode), ["Rule", "Global", "Direct", "Rule"])
                XCTAssertEqual(recorder.requests.filter { $0.method == "DELETE" }.count, 4)
            }
        }

        let legacyMissing = ModeRecorder(config: [
            "experimental": ["clash_api": ["default_mode": "Global"]],
            "route": ["rules": [["clash_mode": "direct"], ["clash_mode": "global"]]]
        ])
        await URLSession.withMock(handler: { legacyMissing.handle($0) }) { session in
            do {
                try await ClashAPI.setModeAndCloseConnections("Rule", port: 9090, session: session)
                XCTFail("Core 未声明 Rule 时不能忽略失败或清理连接")
            } catch {}
            XCTAssertEqual(legacyMissing.requests.map(\.method), ["PATCH", "GET"])
        }

        let bothPorts = ModeRecorder()
        try await URLSession.withMock(handler: { bothPorts.handle($0) }) { session in
            for port in [9090, 9091] {
                try await ClashAPI.setModeAndCloseConnections("Global", port: port, session: session)
            }
            let requests = bothPorts.requests
            XCTAssertEqual(requests.map(\.method), ["PATCH", "GET", "DELETE", "PATCH", "GET", "DELETE"])
            XCTAssertEqual(requests.map(\.path), ["/configs", "/configs", "/connections", "/configs", "/configs", "/connections"])
            XCTAssertEqual(requests.map(\.port), [9090, 9090, 9090, 9091, 9091, 9091])
            XCTAssertEqual(requests.filter { $0.method == "PATCH" }.map(\.mode), ["Global", "Global"])
            XCTAssertTrue(requests.allSatisfy(\.authenticated))
        }

        let rejected = ModeRecorder(rejectPatch: true)
        await URLSession.withMock(handler: { rejected.handle($0) }) { session in
            do {
                try await ClashAPI.setModeAndCloseConnections("Global", port: 9090, session: session)
                XCTFail("拒绝模式请求时应报错")
            } catch {}
            XCTAssertEqual(rejected.requests.map(\.method), ["PATCH"])
        }

        let ignored = ModeRecorder(ignorePatch: true)
        await URLSession.withMock(handler: { ignored.handle($0) }) { session in
            do {
                try await ClashAPI.setModeAndCloseConnections("Global", port: 9091, session: session)
                XCTFail("Core 未应用模式时不能显示成功")
            } catch {}
            XCTAssertEqual(ignored.requests.map(\.method), ["PATCH", "GET"])
        }

        let cleanupFailed = ModeRecorder(rejectCleanup: true)
        try await URLSession.withMock(handler: { cleanupFailed.handle($0) }) { session in
            try await ClashAPI.setModeAndCloseConnections("Direct", port: 9090, session: session)
            XCTAssertEqual(cleanupFailed.requests.map(\.method), ["PATCH", "GET", "DELETE"])
        }
    }

    // MARK: - Connection Snapshot API

    private enum SnapshotResponse {
        case success(id: String, upload: Int, download: Int)
        case idle
        case failure
    }

    private func mockSnapshots(_ responses: [Int: SnapshotResponse]) -> (MockURLProtocol.Handler, LockedValue<[Int]>) {
        let ports = LockedValue<[Int]>([])
        let handler: MockURLProtocol.Handler = { request in
            let port = request.url?.port ?? -1
            ports.mutate { $0.append(port) }
            guard request.httpMethod == "GET", request.url?.path == "/connections",
                  let response = responses[port] else {
                return (makeHTTPResponse(url: request.url!, statusCode: 404), Data())
            }
            switch response {
            case .failure:
                return (makeHTTPResponse(url: request.url!, statusCode: 503), Data("unavailable".utf8))
            case .idle:
                return (makeHTTPResponse(url: request.url!, statusCode: 200),
                        Data(#"{"uploadTotal":900,"downloadTotal":1800,"connections":null}"#.utf8))
            case let .success(id, upload, download):
                let object: [String: Any] = [
                    "uploadTotal": upload,
                    "downloadTotal": download,
                    "connections": [[
                        "id": id,
                        "metadata": ["network": "tcp", "host": "example.com", "destinationPort": 443, "sourceIP": "127.0.0.1"],
                        "chains": ["proxy"],
                        "rule": "domain",
                        "upload": 12,
                        "download": 34
                    ]]
                ]
                let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
                return (makeHTTPResponse(url: request.url!, statusCode: 200), data)
            }
        }
        return (handler, ports)
    }

    func testConnectionSnapshotDeduplicatesPortsHandlesPartialFailuresAndPreservesTotals() async throws {
        let userPort = TungBoxConfig.userClashAPIPort
        let tunPort = TungBoxConfig.tunDaemonClashPort
        let (multiHandler, multiPorts) = mockSnapshots([
            userPort: .success(id: "u1", upload: 120, download: 340),
            tunPort: .success(id: "c1", upload: 560, download: 780)
        ])
        try await URLSession.withMock(handler: multiHandler) { session in
            let snapshot = try await ClashAPI.connectionSnapshot(ports: [userPort, tunPort, tunPort], session: session)
            XCTAssertEqual(multiPorts.get(), [userPort, tunPort])
            XCTAssertEqual(snapshot.connections.map(\.id), ["u1", "p\(tunPort):c1"])
            XCTAssertEqual(snapshot.totals[userPort]?.upload, 120)
            XCTAssertEqual(snapshot.totals[userPort]?.download, 340)
            XCTAssertEqual(snapshot.totals[tunPort]?.upload, 560)
            XCTAssertEqual(snapshot.totals[tunPort]?.download, 780)
        }

        let (partialHandler, partialPorts) = mockSnapshots([
            userPort: .failure,
            tunPort: .success(id: "c1", upload: 56, download: 78)
        ])
        try await URLSession.withMock(handler: partialHandler) { session in
            let snapshot = try await ClashAPI.connectionSnapshot(ports: [userPort, tunPort], session: session)
            XCTAssertEqual(partialPorts.get(), [userPort, tunPort])
            XCTAssertEqual(snapshot.connections.map(\.id), ["p\(tunPort):c1"])
            XCTAssertNil(snapshot.totals[userPort])
            XCTAssertEqual(snapshot.totals[tunPort]?.upload, 56)
            XCTAssertEqual(snapshot.totals[tunPort]?.download, 78)
        }

        let (allFailHandler, failPorts) = mockSnapshots([userPort: .failure, tunPort: .failure])
        try await URLSession.withMock(handler: allFailHandler) { session in
            do {
                _ = try await ClashAPI.connectionSnapshot(ports: [userPort, tunPort], session: session)
                XCTFail("所有端口失败时应抛错")
            } catch {
                XCTAssertEqual(failPorts.get(), [userPort, tunPort])
            }
        }

        let (idleHandler, _) = mockSnapshots([9090: .idle])
        try await URLSession.withMock(handler: idleHandler) { session in
            let snapshot = try await ClashAPI.connectionSnapshot(ports: [9090], session: session)
            XCTAssertTrue(snapshot.connections.isEmpty)
            XCTAssertEqual(snapshot.totals[9090]?.upload, 900)
            XCTAssertEqual(snapshot.totals[9090]?.download, 1800)
        }
    }
}
