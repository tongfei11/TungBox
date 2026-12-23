import Foundation
import Network

final class Runner: @unchecked Sendable {
    private var process: Process?
    private var coreAppSession: CoreAppSession?
    private(set) var runningConfigData: Data?
    private var outputPipe: Pipe?
    private var elevatedPID: Int32?
    private var runtimeConfigURL: URL?
    private let store: Store
    private let ruleSetRefreshQueue = DispatchQueue(label: "com.tungbox.rule-set-refresh", qos: .utility)
    
    private let testQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.tungbox.testQueue"
        q.maxConcurrentOperationCount = 4
        return q
    }()
    var onOutput: ((String) -> Void)?
    var isRunning: Bool {
        if let coreAppSession { return coreAppSession.isRunning }
        if process?.isRunning == true { return true }
        if let elevatedPID, isProcessRunning(elevatedPID) { return true }
        return false
    }
    var pid: Int32? {
        if let coreAppSession, coreAppSession.isRunning { return coreAppSession.pid }
        if let proc = process, proc.isRunning { return proc.processIdentifier }
        if let elevatedPID, isProcessRunning(elevatedPID) { return elevatedPID }
        return nil
    }

    var isElevatedRunning: Bool {
        guard let elevatedPID else { return false }
        return isProcessRunning(elevatedPID)
    }

    init(store: Store) {
        self.store = store
    }

    private func isProcessRunning(_ pid: Int32) -> Bool {
        Darwin.kill(pid, 0) == 0
    }

    private func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private func appleScriptString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    func findSingBox() -> String? {
        let optionalCandidates: [String?] = [
            store.coreBinaryURL.path,
            Bundle.main.resourceURL?.appendingPathComponent("sing-box").path,
            Bundle.main.resourceURL?.appendingPathComponent("Core/sing-box").path,
            "/opt/homebrew/bin/sing-box",
            "/usr/local/bin/sing-box",
            "/usr/bin/sing-box",
            "/opt/homebrew/bin/singbox",
            "/usr/local/bin/singbox"
        ]
        let candidates = optionalCandidates.compactMap { $0 }

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }

        let envResult = runAndWait("/usr/bin/env", ["bash", "-lc", "command -v sing-box || command -v singbox"])
        let path = envResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if envResult.status == 0, !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    func version() -> String? {
        guard let binary = findSingBox() else { return nil }
        let result = runAndWait(binary, ["version"])
        guard result.status == 0 else { return nil }
        return result.output.components(separatedBy: .newlines).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func versionResult() -> (status: Int32, output: String)? {
        guard let binary = findSingBox() else { return nil }
        return runAndWait(binary, ["version"])
    }

    func installedVersionNumber() -> String? {
        guard let text = version() else { return nil }
        return Runner.extractVersion(from: text)
    }

    static func extractVersion(from text: String) -> String? {
        let pattern = #"\d+\.\d+\.\d+(?:[-.][A-Za-z0-9]+)*"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.split(separator: "-").first?.split(separator: ".").compactMap { Int($0) } ?? []
        let right = rhs.split(separator: "-").first?.split(separator: ".").compactMap { Int($0) } ?? []
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    func check(config: URL, lanSettings: LANSharingConfig.Settings = LANSharingConfig.snapshot()) throws -> String {
        guard let binary = findSingBox() else {
            throw NSError.user("找不到 sing-box。请先安装：brew install sing-box")
        }
        let actualConfig = try preprocessConfig(at: config, lanSettings: lanSettings)
        defer { removeGeneratedRuntimeConfig(actualConfig, original: config) }
        let result = runAndWait(binary, ["check", "-c", actualConfig.path], timeoutSeconds: 15)
        if result.status != 0 {
            throw NSError.user(result.output.isEmpty ? "配置检查失败" : result.output)
        }
        return result.output.isEmpty ? "配置检查通过" : result.output
    }

    func format(config: URL) throws -> String {
        guard let binary = findSingBox() else {
            throw NSError.user("找不到 sing-box。请先安装：brew install sing-box")
        }
        let result = runAndWait(binary, ["format", "-w", "-c", config.path])
        if result.status != 0 {
            throw NSError.user(result.output.isEmpty ? "格式化失败" : result.output)
        }
        return result.output.isEmpty ? "格式化完成" : result.output
    }

    func start(
        config: URL,
        elevated: Bool = false,
        supportsIPv6Egress: Bool? = nil,
        lanSettings: LANSharingConfig.Settings = LANSharingConfig.snapshot()
    ) throws {
        if isRunning { return }
        guard let binary = findSingBox() else {
            throw NSError.user("找不到 sing-box。请先安装：brew install sing-box")
        }

        if elevated {
            try startElevated(binary: binary, config: config)
            return
        }

        let actualConfig = try preprocessConfig(
            at: config,
            allowTun: false,
            supportsIPv6Egress: supportsIPv6Egress,
            lanSettings: lanSettings
        )
        let configData = try Data(contentsOf: actualConfig)

        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 {
            var didLaunch = false
            defer { if !didLaunch { removeGeneratedRuntimeConfig(actualConfig, original: config) } }
            let session = try CoreAppSession.start(
                binary: URL(fileURLWithPath: binary), config: actualConfig,
                workingDirectory: store.baseURL, cacheDirectory: coreAppDirectory,
                onOutput: { [weak self] text in
                    DispatchQueue.main.async { self?.onOutput?(text) }
                },
                onExit: { [weak self] in
                    self?.removeGeneratedRuntimeConfig(actualConfig, original: config)
                    DispatchQueue.main.async {
                        guard let self, self.runtimeConfigURL == actualConfig else { return }
                        self.runtimeConfigURL = nil
                        self.onOutput?("[Core] 后台 Core 已退出\n")
                    }
                }
            )
            coreAppSession = session
            runtimeConfigURL = actualConfig
            runningConfigData = configData
            didLaunch = true
            DispatchQueue.main.async { [weak self] in
                self?.onOutput?("[Core] 通过后台应用启动原版 Core，兼容 macOS 27 进程识别\n")
            }
            return
        }

        let process = Process()
        process.currentDirectoryURL = store.baseURL
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["run", "-c", actualConfig.path]
        var env = ProcessInfo.processInfo.environment
        env["ENABLE_DEPRECATED_MISSING_DOMAIN_RESOLVER"] = "true"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { self?.onOutput?(text) }
        }

        process.terminationHandler = { [weak self] proc in
            self?.removeGeneratedRuntimeConfig(actualConfig, original: config)
            DispatchQueue.main.async {
                if self?.runtimeConfigURL == actualConfig {
                    self?.runtimeConfigURL = nil
                }
                self?.onOutput?("\n[sing-box exited: \(proc.terminationStatus)]\n")
            }
        }

        do {
            try process.run()
        } catch {
            removeGeneratedRuntimeConfig(actualConfig, original: config)
            throw error
        }
        self.process = process
        runtimeConfigURL = actualConfig == config ? nil : actualConfig
        runningConfigData = configData
        outputPipe = pipe
    }

    func refreshBuiltInRuleSetsInBackground(
        config: URL,
        proxyPort: Int?,
        log: @escaping @Sendable (String) -> Void
    ) {
        guard let data = try? Data(contentsOf: config),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let sources = RuleSetRuntime.localizeBuiltInRuleSets(
            in: json,
            ruleSetDirectory: store.ruleSetsURL
        ).remoteSources
        guard !sources.isEmpty else { return }

        ruleSetRefreshQueue.async { [weak self] in
            guard let self, let binary = self.findSingBox() else { return }
            for (tag, url) in sources.sorted(by: { $0.key < $1.key }) {
                let destination = RuleSetRuntime.installedURL(for: tag, in: self.store.ruleSetsURL)
                guard RuleSetRuntime.needsRefresh(tag: tag, fileURL: destination) else { continue }
                do {
                    let data = try self.downloadRuleSet(from: url, proxyPort: proxyPort)
                    try self.validateAndInstallRuleSet(data, tag: tag, destination: destination, binary: binary)
                    log("[规则集] \(tag) 已在代理启动后完成后台更新，下次启动生效\n")
                } catch {
                    log("[规则集] \(tag) 后台更新失败，继续使用内置/本地版本：\(error.localizedDescription)\n")
                }
            }
        }
    }

    private func downloadRuleSet(from url: URL, proxyPort: Int?) throws -> Data {
        guard ["http", "https"].contains(url.scheme?.lowercased()) else {
            throw SecurityLimitError.invalidRemoteURL
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        configuration.connectionProxyDictionary = StartupNetworkPolicy.postConnectionProxyDictionary(proxyPort: proxyPort)
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try BoundedRemoteDataLoader.fetch(
            request: request,
            configuration: configuration,
            maxBytes: SecurityLimits.ruleSetBytes,
            timeout: 50
        )
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !data.isEmpty else {
            throw NSError.user("规则集服务器返回无效响应")
        }
        return data
    }

    private func validateAndInstallRuleSet(_ data: Data, tag: String, destination: URL, binary: String) throws {
        let temporarySRS = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(RuleSetRuntime.safeFileName(for: tag))-\(UUID().uuidString).srs")
        let validationJSON = temporarySRS.deletingPathExtension().appendingPathExtension("json")
        defer {
            try? FileManager.default.removeItem(at: temporarySRS)
            try? FileManager.default.removeItem(at: validationJSON)
        }
        try data.write(to: temporarySRS, options: .atomic)
        let validation = runAndWait(binary, ["rule-set", "decompile", temporarySRS.path, "-o", validationJSON.path], timeoutSeconds: 20)
        guard validation.status == 0 else {
            throw NSError.user(validation.output.isEmpty ? "规则集格式校验失败" : validation.output)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporarySRS)
        } else {
            try FileManager.default.moveItem(at: temporarySRS, to: destination)
        }
        let cachedJSON = destination.deletingPathExtension().appendingPathExtension("json")
        try? FileManager.default.removeItem(at: cachedJSON)
    }

    private func startElevated(binary: String, config: URL) throws {
        let actualConfig = try preprocessConfig(at: config, allowTun: true)
        // Cap sing-box.log before the daemon starts appending — the shell `>>`
        // redirect below has no built-in rotation, so without this the file grows
        // forever across runs.
        Store.rotateIfNeeded(at: store.logURL, maxBytes: 1_048_576)
        let command = [
            "cd \(shellQuote(store.baseURL.path))",
            "nohup env ENABLE_DEPRECATED_MISSING_DOMAIN_RESOLVER=true \(shellQuote(binary)) run -c \(shellQuote(actualConfig.path)) >> \(shellQuote(store.logURL.path)) 2>&1 & echo $!"
        ].joined(separator: "; ")
        let appleScript = "do shell script \"\(appleScriptString(command))\" with administrator privileges"
        let result = runAndWait("/usr/bin/osascript", ["-e", appleScript])
        if result.status != 0 {
            removeGeneratedRuntimeConfig(actualConfig, original: config)
            throw NSError.user(result.output.isEmpty ? "管理员授权启动失败" : result.output)
        }
        let pidText = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pid = Int32(pidText) else {
            removeGeneratedRuntimeConfig(actualConfig, original: config)
            throw NSError.user("管理员启动成功但无法读取 sing-box PID：\(pidText)")
        }
        elevatedPID = pid
        runtimeConfigURL = actualConfig == config ? nil : actualConfig
        DispatchQueue.main.async { [weak self] in
            self?.onOutput?("[TUN] 已通过管理员权限启动 sing-box，PID \(pid)\n")
        }
    }

    /// Kill orphaned user-owned sing-box processes left over from a previous run
    /// (or a desynced state) that still hold the proxy port and the cache.db file
    /// lock — otherwise a freshly started instance fails with
    /// "initialize cache-file: timeout" / port already in use. Matches only our own
    /// core binary and runs as the user, so it can never touch the root TUN daemon
    /// (which runs a different binary path and is owned by root).
    func reapStrayUserProcesses() {
        let binaries = knownCoreBinaryPaths()
        for binary in binaries {
            _ = runAndWait("/usr/bin/pkill", ["-9", "-f", binary])
        }
    }

    private func knownCoreBinaryPaths() -> [String] {
        [
            store.coreBinaryURL.path,
            Bundle.main.resourceURL?.appendingPathComponent("sing-box").path,
            Bundle.main.resourceURL?.appendingPathComponent("Core/sing-box").path,
            CoreAppBundle.url(in: coreAppDirectory).appendingPathComponent("Contents/MacOS/sing-box").path
        ].compactMap { $0 }.filter { !$0.isEmpty }
    }

    func stop() {
        if let coreAppSession, !coreAppSession.stop() {
            DispatchQueue.main.async { [weak self] in
                self?.onOutput?("[Core] 后台 Core 尚未退出，保留控制句柄与日志，等待后续清理\n")
            }
            return
        }
        coreAppSession = nil
        if let process, process.isRunning {
            let pid = process.processIdentifier
            process.terminate()  // SIGTERM
            // Wait for the process to ACTUALLY exit so its listener (7890/9090) is
            // released before we return. Without this the dying instance lingers and
            // a quick TUN<->proxy switch races it for the port (bind: address already
            // in use, which SO_REUSEADDR can't get past for a live listener). SIGKILL
            // if it doesn't go quickly — sing-box state lives in cache.db, no graceful
            // drain is needed just to switch modes.
            if !waitForProcessExit(process, timeout: 0.6) {
                Darwin.kill(pid, SIGKILL)
                _ = waitForProcessExit(process, timeout: 1.5)
            }
            self.process = nil
            outputPipe?.fileHandleForReading.readabilityHandler = nil
            outputPipe = nil
        }
        if let elevatedPID, isProcessRunning(elevatedPID) {
            let command = "kill \(elevatedPID) 2>/dev/null || true"
            let appleScript = "do shell script \"\(appleScriptString(command))\" with administrator privileges"
            _ = runAndWait("/usr/bin/osascript", ["-e", appleScript])
        }
        elevatedPID = nil
        if let runtimeConfigURL {
            try? FileManager.default.removeItem(at: runtimeConfigURL)
            self.runtimeConfigURL = nil
        }
        runningConfigData = nil
    }

    private var coreAppDirectory: URL {
        store.coreURL.appendingPathComponent("runtime-app", isDirectory: true)
    }

    private func waitForProcessExit(_ process: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        return !process.isRunning
    }

    func stopStaleUserProcesses() {
        let binaries = knownCoreBinaryPaths()
        let configDirectory = store.baseURL.path
        let output = runAndWait("/bin/ps", ["-axo", "pid=,command="], timeoutSeconds: 2).output
        for line in output.components(separatedBy: .newlines) {
            guard binaries.contains(where: { line.contains($0) }),
                  line.contains(" run "),
                  line.contains(" -c "),
                  line.contains(configDirectory),
                  !line.contains(TunServiceManager.configPath) else {
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let pidText = trimmed.split(separator: " ").first,
                  let pid = Int32(pidText),
                  isProcessRunning(pid) else {
                continue
            }
            Darwin.kill(pid, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(700)) { [weak self] in
                guard let self, self.isProcessRunning(pid) else { return }
                Darwin.kill(pid, SIGKILL)
            }
        }
    }

    /// 直接 TCP 拨号测节点 server:port 的延迟（毫秒）。
    ///
    /// 关代理时这是最快的"可达性测速"方式 —— 不启动 sing-box，没有配置初始化
    /// 开销，几十 ms 就完成。竞品（NekoBox 等）关 VPN 时也是这么测的。
    ///
    /// 局限：UDP-only 协议（hy2 / tuic）的 server 端口大多不接 TCP，
    /// 这些节点会"超时"。调用方在那种情况下应回退到 sing-box fetch。
    nonisolated static func tcpDialDelayMs(serverHostPort: String, timeout: TimeInterval = 3.0) async -> Int? {
        // serverHostPort 形如 "host:port"，host 可能是 IPv6 字面量（带 []）
        guard let (host, port) = splitHostPort(serverHostPort) else { return nil }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        return await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let start = Date()
            // 防止 stateUpdateHandler 和 timeout 同时 resume continuation。
            let resumed = LockedValue<Bool>(false)
            @Sendable func finish(_ ms: Int?) {
                if resumed.get() { return }
                resumed.set(true)
                conn.cancel()
                cont.resume(returning: ms)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(Int(Date().timeIntervalSince(start) * 1000))
                case .failed, .cancelled:
                    finish(nil)
                default: break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                finish(nil)
            }
        }
    }

    private nonisolated static func splitHostPort(_ s: String) -> (host: String, port: UInt16)? {
        // IPv6 形如 [::1]:443
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            let host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s.index(after: close)
            guard rest < s.endIndex, s[rest] == ":" else { return nil }
            let portStr = String(s[s.index(after: rest)...])
            guard let p = UInt16(portStr) else { return nil }
            return (host, p)
        }
        // IPv4 / hostname:port —— 从最后一个冒号切（兼容含端口号）
        guard let colon = s.lastIndex(of: ":") else { return nil }
        let host = String(s[..<colon])
        let portStr = String(s[s.index(after: colon)...])
        guard !host.isEmpty, let p = UInt16(portStr) else { return nil }
        return (host, p)
    }

    func urlTest(config: URL, outbound: String, testURL: String) async throws -> String {
        guard let binary = findSingBox() else {
            throw NSError.user("找不到 sing-box。请先安装：brew install sing-box")
        }
        let actualConfig = preprocessTestConfig(at: config, isolatingOutbound: outbound)
        defer {
            if actualConfig.standardizedFileURL != config.standardizedFileURL {
                try? FileManager.default.removeItem(at: actualConfig)
            }
        }
        let start = Date()
        
        let result: (status: Int32, output: String) = try await withCheckedThrowingContinuation { continuation in
            testQueue.addOperation { [weak self] in
                guard let self = self else {
                    continuation.resume(throwing: NSError.user("Runner has been deallocated"))
                    return
                }
                let res = self.runAndWait(binary, [
                    "tools", "fetch",
                    "-c", actualConfig.path,
                    "-o", outbound,
                    testURL
                ], timeoutSeconds: 3)
                continuation.resume(returning: res)
            }
        }
        
        if result.status != 0 {
            let message = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError.user(message.isEmpty ? "节点延迟测试超时或失败" : message)
        }
        return "\(Int(Date().timeIntervalSince(start) * 1000)) ms"
    }


    private func runAndWait(_ binary: String, _ args: [String], timeoutSeconds: UInt32? = nil) -> (status: Int32, output: String) {
        let process = Process()
        process.currentDirectoryURL = store.baseURL
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args

        // Remove proxy environment variables to guarantee direct connection without interference
        var env = ProcessInfo.processInfo.environment
        let proxyKeys = ["http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"]
        for key in proxyKeys {
            env.removeValue(forKey: key)
        }
        env["ENABLE_DEPRECATED_MISSING_DOMAIN_RESOLVER"] = "true"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()

            if let timeout = timeoutSeconds {
                let semaphore = DispatchSemaphore(value: 0)
                let deadline = DispatchTime.now() + .seconds(Int(timeout))

                DispatchQueue.global().async {
                    process.waitUntilExit()
                    semaphore.signal()
                }

                if semaphore.wait(timeout: deadline) == .timedOut {
                    if process.isRunning {
                        process.terminate()
                        // Give it a brief moment to clean up
                        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(500)) {
                            if process.isRunning {
                                _ = Darwin.kill(process.processIdentifier, SIGKILL)
                            }
                        }
                    }
                    return (143, "操作超时 (\(timeout)s)")
                }
            } else {
                process.waitUntilExit()
            }

            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (1, error.localizedDescription)
        }
    }

    private func preprocessConfig(
        at url: URL,
        allowTun: Bool = false,
        supportsIPv6Egress: Bool? = nil,
        lanSettings: LANSharingConfig.Settings = LANSharingConfig.snapshot()
    ) throws -> URL {
        guard let data = try? Data(contentsOf: url),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return url
        }

        // Auto-fix any compatibility issues (like network: grpc) on the fly
        let (fixedJson, fixes) = ConfigCompatibilityChecker.autoFix(config: json)
        json = fixedJson

        var changed = !fixes.isEmpty
        let cachedJson = FakeIPCacheConfig.applying(to: FakeIPRoutingConfig.migratingLegacyIPv6Pool(in: json))
        if !NSDictionary(dictionary: cachedJson).isEqual(to: json) {
            json = cachedJson
            changed = true
        }
        let localizedRuleSets = RuleSetRuntime.localizeBuiltInRuleSets(
            in: json,
            ruleSetDirectory: store.ruleSetsURL
        )
        if localizedRuleSets.didChange {
            json = localizedRuleSets.config
            changed = true
        }
        let userMode = getuid() != 0 && !allowTun
        var convertedTun = false

        if userMode {
            json = ProxyModeConfig.ensuringRuntimeRuleMode(in: json)
            // The ordinary proxy also dials node servers over the physical network.
            // A remote node's IPv6 exit cannot supply a local IPv6 route to that node.
            json = TUNIPv6Egress.applying(to: json, supportsIPv6: supportsIPv6Egress)
            json = LocalAPIConfiguration.authenticated(
                json,
                listen: TungBoxConfig.clashAPIListen,
                secret: TungBoxConfig.userClashAPISecret
            )
            changed = true
        }

        // The user (non-root) instance must NEVER use the daemon's root-owned
        // cache.db (/Library/Application Support/TungBox/cache.db) — it can only read
        // it, so sing-box FATALs with "initialize cache-file: permission denied" and
        // 7890 never comes up. Drop that path so sing-box falls back to a writable
        // cache in its own working directory. (A stale TUN config can carry this path
        // into the user runner during a fast switch; sanitize defensively.)
        if userMode, var experimental = json["experimental"] as? [String: Any],
           var cacheFile = experimental["cache_file"] as? [String: Any],
           (cacheFile["path"] as? String) == TunServiceManager.cachePath {
            cacheFile.removeValue(forKey: "path")
            experimental["cache_file"] = cacheFile
            json["experimental"] = experimental
            changed = true
        }

        // Strip any TUN inbound — TUN requires root; the user instance serves a local
        // mixed proxy instead. Keep an existing local inbound if present.
        var inbounds = json["inbounds"] as? [[String: Any]] ?? []
        if userMode, inbounds.contains(where: { ($0["type"] as? String) == "tun" }) {
            inbounds = inbounds.filter { ($0["type"] as? String) != "tun" }
            let localTypes: Set<String> = ["mixed", "socks", "http"]
            if !inbounds.contains(where: { localTypes.contains(($0["type"] as? String) ?? "") }) {
                inbounds.append([
                    "type": "mixed",
                    "tag": "mixed-in",
                    "listen": "127.0.0.1",
                    "listen_port": TungBoxConfig.mixedPort
                ])
            }
            json["inbounds"] = inbounds
            changed = true
            convertedTun = true
        }

        if userMode {
            json = lanSettings.applying(to: json)
            changed = true
        }

        if !changed {
            return url
        }

        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent("run-\(UUID().uuidString).json")
        if let outData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            do {
                try outData.write(to: tempURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
                let permissions = (try FileManager.default.attributesOfItem(atPath: tempURL.path)[.posixPermissions] as? NSNumber)?.intValue
                guard let permissions, permissions & 0o077 == 0 else {
                    throw NSError.user("无法保护运行配置权限")
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw NSError.user("无法安全创建运行配置：\(error.localizedDescription)")
            }
            if convertedTun {
                DispatchQueue.main.async { [weak self] in
                    self?.onOutput?("[TungBox] 检测到当前运行非管理员权限，已自动将配置中的 TUN 模式转换为本地混合代理模式运行。\n")
                }
            }
            return tempURL
        }
        return url
    }

    private func removeGeneratedRuntimeConfig(_ candidate: URL, original: URL) {
        guard candidate.standardizedFileURL != original.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: candidate)
    }

    /// Build a SINGLE-outbound test config for `outboundTag` so `sing-box tools fetch`
    /// only initializes that one node — not the full 30+ outbound graph. The previous
    /// implementation kept ALL outbounds in the test config, so cold-starting the
    /// fetcher meant loading the entire profile (~700-1500ms overhead). NekoBox feels
    /// faster because it tests against a running core via clash API; for the cold
    /// path we make the cold itself cheap.
    private func preprocessTestConfig(at url: URL, isolatingOutbound outboundTag: String? = nil) -> URL {
        guard let data = try? Data(contentsOf: url),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return url
        }

        // Auto-fix any compatibility issues (like network: grpc) on the fly
        let (fixedJson, _) = ConfigCompatibilityChecker.autoFix(config: json)
        json = fixedJson

        json.removeValue(forKey: "experimental")
        json.removeValue(forKey: "inbounds")
        
        let dnsServerTag = "dns-direct-cn"
        
        // 1. Simplify route: force final to direct, enable auto_detect_interface to bypass virtual TUN interfaces
        let simplifiedRoute: [String: Any] = [
            "final": "direct",
            "auto_detect_interface": true,
            "default_domain_resolver": dnsServerTag
        ]
        json["route"] = simplifiedRoute
        
        // 2. Simplify dns: inject reliable direct public DNS servers and remove all detour fields
        let fallbackDNSServers: [[String: Any]] = [
            ["tag": "dns-direct-cn", "type": "udp", "server": "223.5.5.5", "server_port": 53],
            ["tag": "dns-direct-en", "type": "udp", "server": "8.8.8.8", "server_port": 53]
        ]
        
        if var dns = json["dns"] as? [String: Any] {
            dns.removeValue(forKey: "rules")
            dns.removeValue(forKey: "rule_set")
            var newServers = fallbackDNSServers
            if var servers = dns["servers"] as? [[String: Any]] {
                for i in servers.indices {
                    servers[i].removeValue(forKey: "detour")
                }
                newServers.append(contentsOf: servers)
            }
            dns["servers"] = newServers
            dns["final"] = dnsServerTag
            json["dns"] = dns
        } else {
            json["dns"] = [
                "servers": fallbackDNSServers,
                "final": dnsServerTag,
                "strategy": "prefer_ipv4"
            ]
        }
        
        // Outbounds. If a single tag is requested, keep ONLY that outbound + direct
        // (sing-box always needs direct/block). This is the big perf win on the cold
        // test path — initializing one outbound takes ~30ms vs ~1500ms for 30+.
        if var outbounds = json["outbounds"] as? [[String: Any]] {
            if let only = outboundTag {
                var matched: [String: Any]? = nil
                for o in outbounds where (o["tag"] as? String) == only {
                    matched = o; break
                }
                var kept: [[String: Any]] = []
                if var m = matched {
                    m["domain_resolver"] = dnsServerTag
                    kept.append(m)
                }
                kept.append(["type": "direct", "tag": "direct"])
                json["outbounds"] = kept
            } else {
                let virtualTypes: Set<String> = ["direct", "block", "dns", "selector", "urltest", "url-test", "fallback"]
                outbounds = outbounds.filter { outbound in
                    guard let type = outbound["type"] as? String else { return false }
                    let typeLower = type.lowercased()
                    return !["selector", "urltest", "url-test", "fallback"].contains(typeLower)
                }
                for i in outbounds.indices {
                    if let type = outbounds[i]["type"] as? String, !virtualTypes.contains(type.lowercased()) {
                        outbounds[i]["domain_resolver"] = dnsServerTag
                    }
                }
                json["outbounds"] = outbounds
            }
        }
        
        // Each concurrent probe gets a private system-temporary file. urlTest removes
        // it as soon as sing-box exits, so node names and old profiles cannot leave
        // permanent test files in Application Support.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tungbox-node-test-\(UUID().uuidString).json")
        if let outData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? outData.write(to: tempURL)
            return tempURL
        }
        return url
    }
}
