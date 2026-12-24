import CryptoKit
import Darwin
import Foundation
import SystemConfiguration

enum TunServiceStatus {
    case notInstalled
    case installedRunning
    case installedIdle
    case updateRequired
    case abnormal(String)

    var displayText: String {
        switch self {
        case .notInstalled:
            return "未安装"
        case .installedRunning:
            return "已安装并运行"
        case .installedIdle:
            return "已安装，等待随代理开启"
        case .updateRequired:
            return "服务需要更新，请重新安装 TUN 服务"
        case .abnormal(let message):
            return "异常：\(message)"
        }
    }

    var isInstalled: Bool {
        switch self {
        case .notInstalled:
            return false
        default:
            return true
        }
    }

    var isRunning: Bool {
        if case .installedRunning = self { return true }
        return false
    }

    var isUsable: Bool {
        switch self {
        case .installedRunning, .installedIdle:
            return true
        default:
            return false
        }
    }

    var shouldReinstall: Bool {
        if needsUpdate { return true }
        if case .abnormal = self { return true }
        return false
    }

    var needsUpdate: Bool {
        if case .updateRequired = self { return true }
        return false
    }
}

enum TunServiceManager {
    enum HeartbeatAction {
        case refresh
        case recover
        case stop
    }

    static let label = "com.tung.tungbox.tun"
    static let installDirectoryPath = "/Library/Application Support/TungBox"
    static let plistPath = "/Library/LaunchDaemons/\(label).plist"
    static let scriptPath = "\(installDirectoryPath)/tun-service.sh"
    static let corePath = "\(installDirectoryPath)/sing-box"
    static let configPath = "\(installDirectoryPath)/tun-daemon.json"
    static let cachePath = "\(installDirectoryPath)/cache.db"
    static let flagPath = "\(installDirectoryPath)/tun-enabled"
    static let dnsBackupPath = "\(installDirectoryPath)/tun-dns-backup"
    static let gatewayAnchor = "com.apple/tungbox.gateway"
    static let gatewayForwardBackupPath = "\(installDirectoryPath)/tun-gateway-forward-backup"
    static let gatewayPFTokenPath = "\(installDirectoryPath)/tun-gateway-pf-token"
    static let pidPath = "\(installDirectoryPath)/tun-service.pid"
    static let logPath = "\(installDirectoryPath)/tun-service.log"
    static let stdoutPath = "\(installDirectoryPath)/tun-service.out.log"
    static let stderrPath = "\(installDirectoryPath)/tun-service.err.log"
    static let legacyStdoutPath = "/tmp/\(label).out.log"
    static let legacyStderrPath = "/tmp/\(label).err.log"
    static let tunInterfaceName = "utun29"
    static let tunIPv4Address = TUNAddressPlan.interfaceIPv4
    static let tunDNSIPv4Address = TUNAddressPlan.dnsIPv4
    static let legacyTunIPv4Address = "172.19.0.1"
    static let requestHeartbeatTimeout: TimeInterval = 30
    static let unexpectedChildExitShell = """
                echo "$(date '+%Y-%m-%d %H:%M:%S') sing-box TUN exited unexpectedly; preserving request for restart" >> "$LOG"
                sleep 3
    """
    private static let cachedTunProcessPID = LockedValue<(pid: Int32?, checkedAt: Date)?>(nil)

    static var logURL: URL {
        URL(fileURLWithPath: logPath)
    }

    static var hasInstalledServiceFiles: Bool {
        FileManager.default.fileExists(atPath: plistPath)
            && FileManager.default.fileExists(atPath: scriptPath)
            && FileManager.default.isExecutableFile(atPath: corePath)
    }

    static func status(store: Store) -> TunServiceStatus {
        guard FileManager.default.fileExists(atPath: plistPath) else {
            if hasInstalledArtifacts() {
                return .abnormal("服务文件残留，请重新安装 TUN 服务")
            }
            return .notInstalled
        }
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            return .abnormal("服务脚本缺失")
        }
        guard FileManager.default.isExecutableFile(atPath: corePath) else {
            return .abnormal("Core 路径错误")
        }
        guard installedServiceDefinitionIsCurrent() else {
            return .updateRequired
        }
        guard launchDaemonIsLoaded() else {
            return .abnormal("服务未加载，请重新安装 TUN 服务")
        }
        if let pid = activeSingBoxPID(store: store), processIsAlive(pid) {
            return .installedRunning
        }
        return .installedIdle
    }

    /// Whether a process with the given pid currently exists.
    ///
    /// In TUN mode sing-box runs as root while the GUI runs as the normal user,
    /// so `kill(pid, 0)` returns -1 with errno EPERM — the process *exists*, the
    /// caller just lacks permission to signal it. Only ESRCH means "no such
    /// process". Treating EPERM as dead made TUN-mode detection flap between the
    /// real pid and nil, which broke the home dashboard's live stats.
    static func processIsAlive(_ pid: Int32) -> Bool {
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    private static func hasInstalledArtifacts() -> Bool {
        [
            scriptPath,
            corePath,
            configPath,
            flagPath,
            pidPath,
            logPath,
            stdoutPath,
            stderrPath
        ].contains { FileManager.default.fileExists(atPath: $0) }
    }

    private static func launchDaemonIsLoaded() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "system/\(label)"]
        // `launchctl print` emits a LOT of output. If we attach a Pipe and don't
        // drain it, launchctl blocks once the 64KB pipe buffer fills — we then time
        // out and wrongly report "not loaded" (the flaky "需要装两次" symptom).
        // We only need the exit status, so discard the output to /dev/null entirely.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(3.0)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning {
                process.terminate()
                return false
            }
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// - Parameter allowScan: when false, never run the (blocking, up to ~2s) `ps`
    ///   fallback — return the throttled cache or the fast pidfile read only. UI
    ///   refreshes pass `false` so toggling a switch never freezes the main thread.
    static func activeSingBoxPID(store: Store, allowScan: Bool = true) -> Int32? {
        let now = Date()
        // Throttle to ~once per 2s. Several 2s timers and UI refreshes call this; an
        // unthrottled fallback (pidfile read + full `ps` scan) on every call spikes
        // CPU whenever the pid isn't immediately found. Cache "not found" (nil) too.
        if let cached = cachedTunProcessPID.get(), now.timeIntervalSince(cached.checkedAt) < 2.0 {
            if let pid = cached.pid {
                if processIsAlive(pid) { return pid }
                // A previously-live pid just died (e.g. the daemon is reloading
                // sing-box for a node switch): re-detect once below so the restarted
                // process is picked up promptly instead of waiting out the window.
            } else {
                return nil
            }
        }
        // Fast path: the daemon's pidfile points at a live process.
        if let text = try? String(contentsOfFile: pidPath).trimmingCharacters(in: .whitespacesAndNewlines),
           let pid = Int32(text),
           processIsAlive(pid) {
            cachedTunProcessPID.set((pid, now))
            return pid
        }
        // The `ps` scan can block ~2s; skip it on the UI path.
        guard allowScan else { return nil }
        // Fall back to a process scan (bounded by the throttle above).
        let pid = activeTunProcessPID()
        cachedTunProcessPID.set((pid, now))
        return pid
    }

    private static func activeTunProcessPID() -> Int32? {
        let output = runProcessAndGetOutput("/bin/ps", args: ["-axo", "pid=,command="])
        for line in output.components(separatedBy: .newlines) {
            guard line.contains(corePath),
                  line.contains(configPath),
                  line.contains(" run ") || line.contains("/sing-box run ") else {
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let first = trimmed.split(separator: " ").first,
                  let pid = Int32(first),
                  processIsAlive(pid) else {
                continue
            }
            return pid
        }
        return nil
    }

    static func hasEnableRequest(store: Store) -> Bool {
        FileManager.default.fileExists(atPath: store.tunRequestFlagURL.path)
            && FileManager.default.fileExists(atPath: store.tunRequestConfigURL.path)
            && requestHeartbeatIsFresh(store: store)
    }

    static func hasRequestFiles(store: Store) -> Bool {
        FileManager.default.fileExists(atPath: store.tunRequestFlagURL.path)
            || FileManager.default.fileExists(atPath: store.tunRequestConfigURL.path)
            || FileManager.default.fileExists(atPath: store.tunRequestHeartbeatURL.path)
    }

    static func heartbeatAction(isTunEnabled: Bool, store: Store) -> HeartbeatAction {
        guard isTunEnabled else { return .stop }
        let hasPayload = FileManager.default.fileExists(atPath: store.tunRequestFlagURL.path)
            && FileManager.default.fileExists(atPath: store.tunRequestConfigURL.path)
        return hasPayload ? .refresh : .recover
    }

    static func waitUntilStopped(store: Store, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !hasRequestFiles(store: store), activeSingBoxPID(store: store) == nil, !hasNetworkResidue() {
                return true
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return !hasRequestFiles(store: store) && activeSingBoxPID(store: store) == nil && !hasNetworkResidue()
    }

    static func install(store: Store) throws {
        guard FileManager.default.isExecutableFile(atPath: store.coreBinaryURL.path) else {
            throw NSError.user("请先在 Core 管理中导入或安装 sing-box Core。")
        }
        try? FileManager.default.removeItem(at: store.tunRequestFlagURL)
        try? FileManager.default.removeItem(at: store.tunRequestConfigURL)
        try? FileManager.default.removeItem(at: store.tunRequestHeartbeatURL)
        try? FileManager.default.removeItem(at: store.tunGatewayFlagURL)
        try? rotateLargeLogIfNeeded()
        let stagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TungBoxInstall-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagingDirectory.path)
        defer { try? FileManager.default.removeItem(at: stagingDirectory) }

        let script = serviceScript(store: store)
        let tempScript = stagingDirectory.appendingPathComponent("tun-service.sh")
        try script.write(to: tempScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempScript.path)
        let plist = launchDaemonPlist(scriptPath: scriptPath)
        let tempPlist = stagingDirectory.appendingPathComponent("launch-daemon.plist")
        try plist.write(to: tempPlist, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempPlist.path)

        let scriptSHA256 = sha256Hex(Data(script.utf8))
        let plistSHA256 = sha256Hex(Data(plist.utf8))
        let coreSHA256 = try sha256Hex(fileAt: store.coreBinaryURL)
        let privilegedStagingPath = "\(installDirectoryPath)/.install-\(UUID().uuidString)"
        let stagedScriptPath = "\(privilegedStagingPath)/tun-service.sh"
        let stagedCorePath = "\(privilegedStagingPath)/sing-box"
        let stagedPlistPath = "\(privilegedStagingPath)/launch-daemon.plist"
        let command = [
            // Tear down any existing instance and WAIT for launchd to fully unload it.
            // bootout is async; bootstrapping again before the old job is gone fails
            // with an I/O error — that race is why reinstall used to need a 2nd try.
            "launchctl bootout system/\(label) >/dev/null 2>&1 || true",
            "for i in $(seq 1 40); do launchctl print system/\(label) >/dev/null 2>&1 || break; launchctl bootout system/\(label) >/dev/null 2>&1 || true; sleep 0.25; done",
            "launchctl enable system/\(label) >/dev/null 2>&1 || true",
            "mkdir -p \(shellQuote(installDirectoryPath))",
            "chown root:wheel \(shellQuote(installDirectoryPath))",
            "chmod 755 \(shellQuote(installDirectoryPath))",
            "rm -rf \(shellQuote(privilegedStagingPath))",
            "mkdir \(shellQuote(privilegedStagingPath))",
            "chmod 700 \(shellQuote(privilegedStagingPath))",
            privilegedStagingPrelude(path: privilegedStagingPath),
            verifiedCopyCommand(sourcePath: tempScript.path, destinationPath: stagedScriptPath, expectedSHA256: scriptSHA256),
            verifiedCopyCommand(sourcePath: store.coreBinaryURL.path, destinationPath: stagedCorePath, expectedSHA256: coreSHA256),
            verifiedCopyCommand(sourcePath: tempPlist.path, destinationPath: stagedPlistPath, expectedSHA256: plistSHA256),
            "chown root:wheel \(shellQuote(stagedScriptPath)) \(shellQuote(stagedCorePath)) \(shellQuote(stagedPlistPath))",
            "chmod 755 \(shellQuote(stagedScriptPath)) \(shellQuote(stagedCorePath))",
            "chmod 644 \(shellQuote(stagedPlistPath))",
            "mv -f \(shellQuote(stagedScriptPath)) \(shellQuote(scriptPath))",
            "mv -f \(shellQuote(stagedCorePath)) \(shellQuote(corePath))",
            "mv -f \(shellQuote(stagedPlistPath)) \(shellQuote(plistPath))",
            "trap - EXIT HUP INT TERM",
            "rm -rf \(shellQuote(privilegedStagingPath))",
            "rm -f \(shellQuote(flagPath)) \(shellQuote(legacyStdoutPath)) \(shellQuote(legacyStderrPath))",
            // Nuke the old per-stream files (and any .old) — the new plist sends launchd
            // stdout/stderr to /dev/null and the daemon writes everything through $LOG,
            // so these are pure dead weight from prior installs.
            "rm -f \(shellQuote(stdoutPath)) \(shellQuote(stderrPath)) \(shellQuote(stdoutPath)).old \(shellQuote(stderrPath)).old \(shellQuote(logPath)).old",
            "[ -f \(shellQuote(logPath)) ] && [ $(stat -f '%z' \(shellQuote(logPath)) 2>/dev/null || echo 0) -gt 1048576 ] && mv \(shellQuote(logPath)) \(shellQuote(logPath)).old || true",
            "touch \(shellQuote(logPath))",
            "chown root:wheel \(shellQuote(installDirectoryPath)) \(shellQuote(scriptPath)) \(shellQuote(corePath)) \(shellQuote(logPath)) \(shellQuote(plistPath))",
            "chmod 755 \(shellQuote(scriptPath)) \(shellQuote(corePath))",
            "chmod 644 \(shellQuote(logPath))",
            "chmod 644 \(shellQuote(plistPath))",
            "xattr -c \(shellQuote(scriptPath)) \(shellQuote(corePath)) \(shellQuote(plistPath)) >/dev/null 2>&1 || true",
            // Retry bootstrap until the service is actually LOADED. We decide via
            // `launchctl print` (is it in the domain?), NOT bootstrap's exit code —
            // bootstrap can exit non-zero while the job actually loaded, and an
            // earlier version then booted it back out and gave up, leaving the
            // service missing (the "重装后未加载/需要装两次" symptom).
            "for i in $(seq 1 12); do launchctl bootstrap system \(shellQuote(plistPath)) >/dev/null 2>&1; if launchctl print system/\(label) >/dev/null 2>&1; then break; fi; launchctl bootout system/\(label) >/dev/null 2>&1 || true; sleep 0.5; done",
            "launchctl enable system/\(label) >/dev/null 2>&1 || true",
            "launchctl kickstart -k system/\(label) >/dev/null 2>&1 || true",
            "for i in $(seq 1 20); do launchctl print system/\(label) >/dev/null 2>&1 && break; sleep 0.3; done"
        ]
        let commandText = command.joined(separator: "\n")
        let result = runAppleScript(commandText)
        // Authoritative success check is whether the service is actually usable —
        // not the AppleScript exit status, which can be non-zero from a transient
        // `launchctl print` race even when bootstrap succeeded.
        if waitUntilServiceUsable(store: store, timeout: 6) {
            return
        }
        if result.status != 0 {
            throw NSError.user(result.output.isEmpty ? "安装 TUN 服务失败" : result.output)
        }
        throw NSError.user("TUN 服务已写入，但 launchd 尚未确认可用。请稍等几秒后重试。")
    }

    static func uninstall(store: Store) throws {
        try? FileManager.default.removeItem(at: store.tunRequestFlagURL)
        try? FileManager.default.removeItem(at: store.tunRequestConfigURL)
        try? FileManager.default.removeItem(at: store.tunRequestHeartbeatURL)
        try? FileManager.default.removeItem(at: store.tunGatewayFlagURL)
        let command = [
            "rm -f \(shellQuote(flagPath))",
            stopChildCommand(),
            restoreDnsCommand(),
            "launchctl disable system/\(label) >/dev/null 2>&1 || true",
            "launchctl bootout system/\(label) >/dev/null 2>&1 || true",
            "pkill -TERM -f \(shellQuote(scriptPath)) >/dev/null 2>&1 || true",
            "sleep 0.3",
            "pkill -KILL -f \(shellQuote(scriptPath)) >/dev/null 2>&1 || true",
            "rm -f \(shellQuote(plistPath)) \(shellQuote(scriptPath)) \(shellQuote(corePath)) \(shellQuote(configPath)) \(shellQuote(flagPath)) \(shellQuote(dnsBackupPath)) \(shellQuote(pidPath)) \(shellQuote(logPath)) \(shellQuote(stdoutPath)) \(shellQuote(stderrPath)) \(shellQuote(legacyStdoutPath)) \(shellQuote(legacyStderrPath))",
            "rmdir \(shellQuote(installDirectoryPath)) >/dev/null 2>&1 || true"
        ].joined(separator: "; ")
        let result = runAppleScript(command)
        if result.status != 0 {
            throw NSError.user(result.output.isEmpty ? "卸载 TUN 服务失败" : result.output)
        }
    }

    static func reload(store: Store) throws {
        guard status(store: store).isUsable else {
            throw NSError.user("TUN 服务未安装。请先安装 TUN 服务。")
        }
        let command = [
            "launchctl kickstart -k system/\(label) >/dev/null 2>&1",
            "launchctl bootout system/\(label) >/dev/null 2>&1 || true; for i in 1 2 3 4 5 6 7 8 9 10; do launchctl print system/\(label) >/dev/null 2>&1 || break; sleep 0.5; done; launchctl bootstrap system \(shellQuote(plistPath)); launchctl enable system/\(label)"
        ].joined(separator: " || ")
        let result = runAppleScript(command)
        if result.status != 0 {
            throw NSError.user(result.output.isEmpty ? "重载 TUN 服务失败" : result.output)
        }
        guard waitUntilServiceUsable(store: store, timeout: 3) else {
            throw NSError.user("TUN 服务已重载，但 launchd 尚未确认可用。请稍等几秒后重试。")
        }
    }

    static func waitUntilServiceUsable(store: Store, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if status(store: store).isUsable {
                return true
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return status(store: store).isUsable
    }

    static func enable(store: Store, configText: String) throws {
        guard status(store: store).isUsable else {
            throw NSError.user("TUN 服务未安装。请先到 设置 > TUN 设置 安装 TUN 服务。")
        }
        try ensureRouteIsSafeToStart(store: store)
        try writeRequestConfig(configText, store: store)
        refreshRequestHeartbeat(store: store)
        if !FileManager.default.fileExists(atPath: store.tunRequestFlagURL.path) {
            FileManager.default.createFile(atPath: store.tunRequestFlagURL.path, contents: Data())
        }
        refreshRequestHeartbeat(store: store)
        // Wake the daemon immediately so it picks up the flag without polling delay.
        // kickstart on a system daemon needs root but we only write user-owned files,
        // so the daemon polls and picks them up on its next 1s loop iteration.
        // Launchctl kickstart without admin privs will fail → just let the poll loop handle it.
    }

    static func writeRequestConfig(_ text: String, store: Store, activeConfigPath: String = configPath) throws {
        try writeRequestConfig(Data(text.utf8), store: store, activeConfigPath: activeConfigPath)
    }

    static func writeRequestConfig(_ data: Data, store: Store, activeConfigPath: String = configPath) throws {
        let fileManager = FileManager.default
        let url = store.tunRequestConfigURL
        if fileManager.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true else {
                throw NSError.user("TUN 请求配置路径不是普通文件，已拒绝写入")
            }
        }
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let permissions = (try fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        guard let permissions, permissions & 0o077 == 0 else {
            try? fileManager.removeItem(at: url)
            throw NSError.user("无法保护 TUN 请求配置权限，已拒绝启动")
        }
        ensureRequestConfigNewerThanActiveConfig(requestURL: url, activeConfigPath: activeConfigPath)
    }

    private static func ensureRequestConfigNewerThanActiveConfig(requestURL: URL, activeConfigPath: String) {
        let fileManager = FileManager.default
        guard let activeAttrs = try? fileManager.attributesOfItem(atPath: activeConfigPath),
              let activeMtime = activeAttrs[.modificationDate] as? Date,
              let requestAttrs = try? fileManager.attributesOfItem(atPath: requestURL.path),
              let requestMtime = requestAttrs[.modificationDate] as? Date else {
            return
        }
        // /bin/sh `[ -nt ]` compares whole-second st_mtime, so a rewrite within the same
        // second as the daemon's `cp "$REQUEST_CONFIG" "$CONFIG"` would be skipped.
        let activeWholeSecond = floor(activeMtime.timeIntervalSince1970)
        guard floor(requestMtime.timeIntervalSince1970) <= activeWholeSecond else { return }
        let nextWholeSecond = activeWholeSecond + 1.05
        let delta = nextWholeSecond - Date().timeIntervalSince1970
        let targetDate: Date
        if delta > 0, delta <= 1.5 {
            Thread.sleep(forTimeInterval: delta)
            targetDate = Date()
        } else {
            targetDate = Date(timeIntervalSince1970: activeWholeSecond + 1.0)
        }
        try? fileManager.setAttributes([.modificationDate: targetDate], ofItemAtPath: requestURL.path)
    }

    static func configuredPhysicalInterface(store: Store) -> String? {
        guard let data = try? Data(contentsOf: store.tunRequestConfigURL),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let route = config["route"] as? [String: Any],
              let iface = (route["default_interface"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !iface.isEmpty else {
            return nil
        }
        return iface
    }

    static func setGatewayRequested(_ enabled: Bool, store: Store) {
        let url = store.tunGatewayFlagURL
        if enabled {
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: Data())
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func disable(store: Store) throws {
        try? FileManager.default.removeItem(at: store.tunRequestFlagURL)
        try? FileManager.default.removeItem(at: store.tunRequestConfigURL)
        try? FileManager.default.removeItem(at: store.tunRequestHeartbeatURL)
        try? FileManager.default.removeItem(at: store.tunGatewayFlagURL)
    }

    static func refreshRequestHeartbeat(store: Store) {
        if !FileManager.default.fileExists(atPath: store.tunRequestHeartbeatURL.path) {
            FileManager.default.createFile(atPath: store.tunRequestHeartbeatURL.path, contents: Data())
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: store.tunRequestHeartbeatURL.path)
    }

    /// The most recent FATAL/error line from the daemon log, with ANSI color
    /// codes stripped, for surfacing a startup failure reason to the UI.
    static func lastDaemonErrorLine() -> String? {
        guard let text = recentLogText(maxBytes: 8192) else { return nil }
        let stripped = text.replacingOccurrences(
            of: "\u{1B}\\[[0-9;]*m",
            with: "",
            options: .regularExpression
        )
        let line = stripped
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { line in
                let lower = line.lowercased()
                return lower.contains("fatal") || lower.contains("error")
            }
        guard let line, !line.isEmpty else { return nil }
        return String(line.prefix(200))
    }

    static func recentLogText(maxBytes: UInt64) -> String? {
        guard FileManager.default.fileExists(atPath: logPath),
              let handle = try? FileHandle(forReadingFrom: logURL) else {
            return nil
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > maxBytes ? size - maxBytes : 0
        try? handle.seek(toOffset: start)
        let data = handle.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }

    private static func rotateLargeLogIfNeeded(maxBytes: UInt64 = 1_048_576) throws {
        for path in [logPath, stdoutPath, stderrPath] {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? UInt64,
                  size > maxBytes else {
                continue
            }
            let oldPath = "\(path).old"
            try? FileManager.default.removeItem(atPath: oldPath)
            try? FileManager.default.moveItem(atPath: path, toPath: oldPath)
        }
    }

    private static func requestHeartbeatIsFresh(store: Store) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: store.tunRequestHeartbeatURL.path),
              let modifiedAt = attrs[.modificationDate] as? Date else {
            return false
        }
        return Date().timeIntervalSince(modifiedAt) <= requestHeartbeatTimeout
    }

    static func hasNetworkResidue() -> Bool {
        networkResidueDescription() != nil
    }

    /// Whether utun29 is up and carries the TungBox address — used by the async
    /// startup health check to confirm the TUN actually came online.
    static func tunInterfaceIsActive() -> Bool {
        let ifconfig = runProcessAndGetOutput("/sbin/ifconfig", args: [tunInterfaceName])
        return ifconfig.contains("inet \(tunIPv4Address)")
    }

    static func networkResidueDescription() -> String? {
        let interface = tunInterfaceName
        let ifconfig = runProcessAndGetOutput("/sbin/ifconfig", args: [interface])
        if !ifconfig.contains("interface \(interface) does not exist") && !ifconfig.contains("device not found") {
            if ifconfig.contains("inet \(tunIPv4Address)") {
                return "\(interface) \(tunIPv4Address)"
            }
            if ifconfig.contains("inet \(legacyTunIPv4Address)") {
                return "\(interface) \(legacyTunIPv4Address)"
            }
        }

        let routes = runProcessAndGetOutput("/usr/sbin/netstat", args: ["-rn", "-f", "inet"])
        if routes.contains(tunIPv4Address) {
            return "路由表仍包含 \(tunIPv4Address)"
        }
        if routes.contains(legacyTunIPv4Address) {
            return "路由表仍包含 \(legacyTunIPv4Address)"
        }
        // DNS residue counts as ours ONLY when our daemon left a DNS backup behind
        // — i.e. it took over the system resolver via apply_tun_dns and has not
        // restored it yet. We deliberately do NOT scan `scutil --dns` for
        // 198.18.0.2: that fake-ip address is shared with other proxy tools
        // (Surge/Clash/…), and matching it unconditionally made TungBox treat
        // resolvers it does not own as residue — which kept waitUntilStopped()
        // pinned for its whole timeout and triggered needless DNS cleanups.
        if FileManager.default.fileExists(atPath: dnsBackupPath) {
            return "DNS 备份未恢复（\(dnsBackupPath)）"
        }
        return nil
    }

    private static func ensureRouteIsSafeToStart(store: Store) throws {
        if activeSingBoxPID(store: store) != nil { return }
        guard let detail = externalTunDefaultRouteDescription() else { return }
        throw NSError.user("检测到系统默认路由在 TUN/VPN 上（\(detail)），且没有找到可用的物理出口接口。TungBox 暂不启动 TUN。请检查 Wi-Fi/有线网络，或改用系统代理模式。")
    }

    static func dynamicStorePrimaryIPv4Route() -> TunPhysicalRouteCandidate? {
        guard let raw = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let iface = (raw["PrimaryInterface"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !iface.isEmpty else {
            return nil
        }
        let gateway = (raw["Router"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return TunPhysicalRouteCandidate(
            interface: iface,
            gateway: (gateway?.isEmpty == false) ? gateway : nil
        )
    }

    static func defaultNetworkInterface() -> String? {
        var ifconfigCache: [String: String] = [:]
        return primaryPhysicalRoute(ifconfigCache: &ifconfigCache)?.interface
    }

    static func currentPhysicalNetworkSignature() -> TunPhysicalNetworkSignature? {
        var ifconfigCache: [String: String] = [:]
        guard let candidate = primaryPhysicalRoute(ifconfigCache: &ifconfigCache) else {
            return nil
        }
        let ifconfig = ifconfigForInterface(candidate.interface, cache: &ifconfigCache)
        let ipv4Address = firstIPv4Address(in: ifconfig)
        let route6 = runProcessAndGetOutput(
            "/sbin/route",
            args: ["-n", "get", "-inet6", "-ifscope", candidate.interface, "default"]
        )
        let supportsIPv6 = TUNIPv6Egress.availability(
            interface: candidate.interface,
            ifconfig: ifconfig,
            route: route6
        )
        return TunPhysicalNetworkSignature(
            interface: candidate.interface,
            ipv4Address: ipv4Address,
            gateway: candidate.gateway,
            supportsIPv6: supportsIPv6
        )
    }

    private static func primaryPhysicalRoute(ifconfigCache: inout [String: String]) -> TunPhysicalRouteCandidate? {
        var localCache = ifconfigCache
        defer { ifconfigCache = localCache }

        if let dynamicPrimary = dynamicStorePrimaryIPv4Route(),
           isUsablePhysicalInterface(dynamicPrimary.interface, cache: &localCache) {
            return dynamicPrimary
        }

        let defaultRoute = defaultRouteCandidate()
        let netstatOutput = runProcessAndGetOutput("/usr/sbin/netstat", args: ["-rn", "-f", "inet"])
        if let route = TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
            dynamicStorePrimary: nil,
            defaultRoute: defaultRoute,
            netstatOutput: netstatOutput,
            fallbackInterfaces: [],
            isUsablePhysical: { isUsablePhysicalInterface($0, cache: &localCache) }
        ) {
            return route
        }

        let fallbacks = hardwarePortInterfaces() + fallbackPhysicalInterfaces()
        return TunPhysicalRouteSelector.selectPrimaryPhysicalRoute(
            dynamicStorePrimary: nil,
            defaultRoute: nil,
            netstatOutput: "",
            fallbackInterfaces: fallbacks,
            isUsablePhysical: { isUsablePhysicalInterface($0, cache: &localCache) }
        )
    }

    static func ipv4Address(for interface: String) -> String? {
        let ifconfig = runProcessAndGetOutput("/sbin/ifconfig", args: [interface])
        return firstIPv4Address(in: ifconfig)
    }

    static func supportsIPv6Egress(on interface: String?) -> Bool? {
        guard let interface, !isVirtualOrSpecialInterface(interface) else { return nil }
        return TUNIPv6Egress.availability(
            interface: interface,
            ifconfig: runProcessAndGetOutput("/sbin/ifconfig", args: [interface]),
            route: runProcessAndGetOutput("/sbin/route", args: ["-n", "get", "-inet6", "-ifscope", interface, "default"])
        )
    }

    private static func externalTunDefaultRouteDescription() -> String? {
        guard let route = defaultRouteCandidate(),
              route.interface.hasPrefix("utun") else { return nil }
        var cache: [String: String] = [:]
        let fallbacks = hardwarePortInterfaces() + fallbackPhysicalInterfaces()
        if fallbacks.contains(where: { isUsablePhysicalInterface($0, cache: &cache) }) {
            return nil
        }

        let ifconfig = runProcessAndGetOutput("/sbin/ifconfig", args: [route.interface])
        let address = firstIPv4Address(in: ifconfig)
        return [route.interface, address].compactMap { $0 }.joined(separator: " ")
    }

    private static func defaultRouteCandidate() -> TunPhysicalRouteCandidate? {
        TunPhysicalRouteSelector.parseDefaultRouteOutput(
            runProcessAndGetOutput("/sbin/route", args: ["-n", "get", "default"])
        )
    }

    private static func ifconfigForInterface(_ interface: String, cache: inout [String: String]) -> String {
        if let cached = cache[interface] {
            return cached
        }
        let output = runProcessAndGetOutput("/sbin/ifconfig", args: [interface])
        cache[interface] = output
        return output
    }

    private static func isUsablePhysicalInterface(_ interface: String, cache: inout [String: String]) -> Bool {
        guard !isVirtualOrSpecialInterface(interface) else {
            return false
        }
        return TunPhysicalRouteSelector.isUsablePhysicalIfconfig(ifconfigForInterface(interface, cache: &cache))
    }

    private static func isVirtualOrSpecialInterface(_ interface: String) -> Bool {
        TunPhysicalRouteSelector.isVirtualOrSpecialInterface(interface)
    }

    private static func hardwarePortInterfaces() -> [String] {
        let output = runProcessAndGetOutput("/usr/sbin/networksetup", args: ["-listnetworkserviceorder"])
        let pattern = #"Device:\s*([A-Za-z0-9]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(output.startIndex..<output.endIndex, in: output)
        return regex.matches(in: output, range: range).compactMap { match in
            guard let deviceRange = Range(match.range(at: 1), in: output) else { return nil }
            return String(output[deviceRange])
        }
    }

    private static func fallbackPhysicalInterfaces() -> [String] {
        runProcessAndGetOutput("/sbin/ifconfig", args: ["-l"])
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .map(String.init)
            .filter { !isVirtualOrSpecialInterface($0) }
    }

    private static func firstIPv4Address(in text: String) -> String? {
        TunPhysicalRouteSelector.firstIPv4Address(in: text)
    }

    static func serviceScript(store: Store) -> String {
        let script = """
        #!/bin/sh
        CORE=\(shellQuote(corePath))
        CONFIG=\(shellQuote(configPath))
        FLAG=\(shellQuote(flagPath))
        REQUEST_CONFIG=\(shellQuote(store.tunRequestConfigURL.path))
        REQUEST_FLAG=\(shellQuote(store.tunRequestFlagURL.path))
        REQUEST_HEARTBEAT=\(shellQuote(store.tunRequestHeartbeatURL.path))
        REQUEST_GATEWAY_FLAG=\(shellQuote(store.tunGatewayFlagURL.path))
        PIDFILE=\(shellQuote(pidPath))
        LOG=\(shellQuote(logPath))
        DNS_BACKUP=\(shellQuote(dnsBackupPath))
        GATEWAY_ANCHOR=\(shellQuote(gatewayAnchor))
        GATEWAY_FWD_BACKUP=\(shellQuote(gatewayForwardBackupPath))
        GATEWAY_PF_TOKEN=\(shellQuote(gatewayPFTokenPath))
        TUN_DNS_ADDR="\(tunDNSIPv4Address)"
        CHILD=""
        SCRIPT_VERSION="2026-12-tun-recovery-v29"
        REQUEST_MAX_AGE=30
        CLEANING_UP=0
        LOG_MAX_BYTES=1048576

        # Rotate $LOG in-place when it grows past LOG_MAX_BYTES. We use
        # `cp + : > $LOG` (NOT mv) on purpose: sing-box was started with `>> $LOG`
        # so it holds an O_APPEND fd to the original inode. A rename would silently
        # divert future writes into the .old file forever; truncating in place
        # keeps the fd valid and the next write lands at offset 0 of the cleared
        # inode. Runs as root in the daemon loop — no AppleScript prompt needed.
        rotate_log_if_big() {
          [ -f "$LOG" ] || return 0
          size="$(/usr/bin/stat -f '%z' "$LOG" 2>/dev/null || echo 0)"
          case "$size" in ''|*[!0-9]*) return 0 ;; esac
          [ "$size" -gt "$LOG_MAX_BYTES" ] || return 0
          /bin/cp "$LOG" "$LOG.old" 2>/dev/null
          : > "$LOG"
          echo "$(date '+%Y-%m-%d %H:%M:%S') log rotated ($size bytes archived to .old)" >> "$LOG"
        }

        is_safe_root_file() {
          path="$1"
          [ -L "$path" ] && return 1
          [ -f "$path" ] || return 1
          [ "$(stat -f '%Su' "$path" 2>/dev/null)" = "root" ] || return 1
          [ -z "$(find "$path" -prune \\( -perm -002 -o -perm -020 \\) -print 2>/dev/null)" ] || return 1
          return 0
        }

        has_request() {
          [ -L "$REQUEST_FLAG" ] && return 1
          [ -L "$REQUEST_CONFIG" ] && return 1
          [ -L "$REQUEST_HEARTBEAT" ] && return 1
          [ -f "$REQUEST_FLAG" ] || return 1
          [ -f "$REQUEST_CONFIG" ] || return 1
          [ -f "$REQUEST_HEARTBEAT" ] || return 1
          heartbeat_mtime="$(stat -f '%m' "$REQUEST_HEARTBEAT" 2>/dev/null || echo 0)"
          now="$(date '+%s')"
          case "$heartbeat_mtime" in ''|*[!0-9]*) return 1 ;; esac
          [ $((now - heartbeat_mtime)) -le "$REQUEST_MAX_AGE" ] || return 1
          return 0
        }

        request_is_stale() {
          [ -f "$REQUEST_FLAG" ] || [ -f "$REQUEST_CONFIG" ] || [ -f "$REQUEST_HEARTBEAT" ] || return 1
          [ -f "$REQUEST_FLAG" ] || return 0
          [ -f "$REQUEST_CONFIG" ] || return 0
          [ -f "$REQUEST_HEARTBEAT" ] || return 0
          heartbeat_mtime="$(stat -f '%m' "$REQUEST_HEARTBEAT" 2>/dev/null || echo 0)"
          now="$(date '+%s')"
          case "$heartbeat_mtime" in ''|*[!0-9]*) return 0 ;; esac
          [ $((now - heartbeat_mtime)) -gt "$REQUEST_MAX_AGE" ]
        }

        route_safe_to_start() {
          iface="$(/sbin/route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')"
          case "$iface" in
            utun*)
              if [ -z "$(active_physical_interface)" ]; then
                echo "$(date '+%Y-%m-%d %H:%M:%S') refusing TUN start: default route uses $iface and no physical egress is active" >> "$LOG"
                return 1
              fi
              ;;
          esac
          return 0
        }

        active_physical_interface() {
          for ifname in $(/usr/sbin/netstat -rn -f inet 2>/dev/null | awk '$1=="default" && $2 !~ /^link#/ {print $NF}'); do
            if is_physical_interface "$ifname"; then
              echo "$ifname"
              return 0
            fi
          done
          for ifname in $(/usr/sbin/networksetup -listnetworkserviceorder 2>/dev/null | awk -F'Device: ' '/Device:/{gsub(/\\).*/, "", $2); print $2}'); do
            if is_physical_interface "$ifname"; then
              echo "$ifname"
              return 0
            fi
          done
          for ifname in $(/sbin/ifconfig -l 2>/dev/null | tr ' ' '\\n'); do
            if is_physical_interface "$ifname"; then
              echo "$ifname"
              return 0
            fi
          done
          return 1
        }

        is_physical_interface() {
          ifname="$1"
          case "$ifname" in
            ''|utun*|lo*|bridge*|awdl*|llw*|gif*|stf*|p2p*|feth*|vmnet*|vboxnet*|tap*|tun*) return 1 ;;
          esac
          ifconfig_text="$(/sbin/ifconfig "$ifname" 2>/dev/null || true)"
          echo "$ifconfig_text" | grep -q 'status: active' || return 1
          echo "$ifconfig_text" | grep -q 'inet ' || return 1
          echo "$ifconfig_text" | grep -q 'inet 169\\.254\\.' && return 1
          return 0
        }

        is_tungbox_tun_interface() {
          [ "$1" = "\(tunInterfaceName)" ]
        }

        has_tungbox_tun_interface() {
          for ifname in $(/sbin/ifconfig -l 2>/dev/null | tr ' ' '\\n' | grep '^utun'); do
            if is_tungbox_tun_interface "$ifname"; then
              return 0
            fi
          done
          return 1
        }

        # DNS residue is ours ONLY when we left a backup behind: apply_tun_dns records
        # the service + its original resolver before taking over, so the backup's
        # existence is proof of ownership. We never match a bare 198.18.0.2 in
        # scutil --dns here — that fake-ip address is shared with other proxy tools,
        # and matching it made this daemon spin clean_dns against resolvers it does
        # not own even when no utun29 was present.
        has_tungbox_dns_residue() {
          [ -f "$DNS_BACKUP" ]
        }

        clean_dns() {
          # restore_tun_dns has already put the real resolver back; here we only
          # evict entries cached while the TUN DNS was active. Poisoned answers
          # carry long TTLs and dscacheutil alone won't drop mDNSResponder's unicast
          # cache, so we signal it too. One pass — no verify loop (the old loop
          # checked for 198.18.0.2 in scutil and could burn ~5s on foreign DNS).
          /usr/bin/dscacheutil -flushcache >/dev/null 2>&1 || true
          /usr/bin/killall -HUP mDNSResponder >/dev/null 2>&1 || true
          echo "$(date '+%Y-%m-%d %H:%M:%S') TUN DNS cache flushed" >> "$LOG"
        }

        # Map a BSD device (e.g. en5) to its macOS network service name so we can
        # drive networksetup. Prints the service name, empty if none matched.
        dns_service_for_device() {
          dev="$1"
          [ -z "$dev" ] && return 1
          /usr/sbin/networksetup -listnetworkserviceorder 2>/dev/null | awk -v dev="$dev" '
            /^\\([0-9]+\\) / { name=$0; sub(/^\\([0-9]+\\) /, "", name) }
            index($0, "Device: " dev ")") { print name; exit }
          '
        }

        # Force the active physical service to resolve through the TUN DNS
        # (the Core recognizes its subnet-derived DNS address before FakeIP lookup).
        # Without this, macOS mDNSResponder sends queries bound to the
        # physical interface, bypassing utun29, and the GFW poisons google/youtube/
        # facebook (and AAAA -> 2001::1). The original DNS is backed up so it can be
        # restored on every teardown path. This is the macOS approach used by Surge.
        apply_tun_dns() {
          dev="$(active_physical_interface)"
          svc="$(dns_service_for_device "$dev")"
          [ -z "$svc" ] && { echo "$(date '+%Y-%m-%d %H:%M:%S') apply_tun_dns: no service for '$dev'" >> "$LOG"; return 0; }
          cur="$(/usr/sbin/networksetup -getdnsservers "$svc" 2>/dev/null)"
          case "$cur" in *"$TUN_DNS_ADDR"*) return 0 ;; esac
          if [ ! -f "$DNS_BACKUP" ]; then
            printf '%s\\n%s\\n' "$svc" "$cur" > "$DNS_BACKUP"
            chown root:wheel "$DNS_BACKUP" 2>/dev/null || true
            chmod 600 "$DNS_BACKUP" 2>/dev/null || true
          fi
          /usr/sbin/networksetup -setdnsservers "$svc" "$TUN_DNS_ADDR" >/dev/null 2>&1 || true
          echo "$(date '+%Y-%m-%d %H:%M:%S') set $svc DNS -> $TUN_DNS_ADDR" >> "$LOG"
        }

        # Restore whatever DNS the service had before apply_tun_dns. Also scans all
        # services as a safety net so the TUN DNS can never be left behind (the user
        # would otherwise lose all name resolution once TUN is off).
        restore_tun_dns() {
          if [ -f "$DNS_BACKUP" ]; then
            svc="$(sed -n '1p' "$DNS_BACKUP" 2>/dev/null)"
            orig="$(sed -n '2,$p' "$DNS_BACKUP" 2>/dev/null)"
            if [ -n "$svc" ]; then
              case "$orig" in
                ''|*"aren't any"*|*"There aren"*)
                  /usr/sbin/networksetup -setdnsservers "$svc" Empty >/dev/null 2>&1 || true ;;
                *)
                  /usr/sbin/networksetup -setdnsservers "$svc" $orig >/dev/null 2>&1 || true ;;
              esac
              echo "$(date '+%Y-%m-%d %H:%M:%S') restored $svc DNS" >> "$LOG"
            fi
            rm -f "$DNS_BACKUP"
          fi
          # Backup-driven restore only: the backup names the exact service we
          # changed, so we never touch a resolver we did not set. The old "clear
          # any service whose DNS == 198.18.0.2" safety sweep was removed on
          # purpose — that fake-ip address is shared with other proxy tools, so the
          # sweep could wipe another proxy's DNS. apply_tun_dns also no-ops when
          # 198.18.0.2 is already present, so we never back up DNS we don't own.
        }

        flush_dns_after_tun_up() {
          # Wait for utun29 to appear, point the system resolver at the TUN DNS, then
          # evict DNS entries cached before TUN became active. GFW-poisoned answers
          # carry long TTLs, so names looked up before enabling TUN (e.g.
          # www.google.com -> a wrong IP) keep resolving to the stale poisoned
          # address; dscacheutil -flushcache alone does not drop the mDNSResponder
          # unicast cache, so we also signal mDNSResponder (needs root, which we have).
          # This mirrors what Surge / Clash Verge do right after the tunnel is up.
          i=0
          while [ "$i" -lt 20 ]; do
            if has_tungbox_tun_interface; then
              break
            fi
            sleep 0.25
            i=$((i + 1))
          done
          apply_tun_dns
          /usr/bin/dscacheutil -flushcache >/dev/null 2>&1 || true
          /usr/bin/killall -HUP mDNSResponder >/dev/null 2>&1 || true
          echo "$(date '+%Y-%m-%d %H:%M:%S') flushed DNS cache after TUN up" >> "$LOG"
        }

        sync_requested_config() {
          has_request || return 1
          if ! env ENABLE_DEPRECATED_MISSING_DOMAIN_RESOLVER=true "$CORE" check -c "$REQUEST_CONFIG" >> "$LOG" 2>&1; then
            echo "$(date '+%Y-%m-%d %H:%M:%S') requested TUN config check failed" >> "$LOG"
            return 1
          fi
          cp "$REQUEST_CONFIG" "$CONFIG"
          chown root:wheel "$CONFIG"
          chmod 600 "$CONFIG"
          touch "$FLAG"
          chown root:wheel "$FLAG"
          chmod 600 "$FLAG"
          return 0
        }

        has_gateway_request() {
          [ -L "$REQUEST_GATEWAY_FLAG" ] && return 1
          [ -f "$REQUEST_GATEWAY_FLAG" ] || return 1
          return 0
        }

        apply_lan_gateway() {
          if ! has_gateway_request; then
            teardown_lan_gateway
            return 0
          fi
          phys="$(active_physical_interface)"
          if [ -z "$phys" ]; then
            echo "$(date '+%Y-%m-%d %H:%M:%S') LAN gateway skipped: no active physical interface" >> "$LOG"
            return 0
          fi
          if [ ! -f "$GATEWAY_FWD_BACKUP" ]; then
            orig_fwd="$(/usr/sbin/sysctl -n net.inet.ip.forwarding 2>/dev/null || echo 0)"
            echo "$orig_fwd" > "$GATEWAY_FWD_BACKUP"
            chown root:wheel "$GATEWAY_FWD_BACKUP" 2>/dev/null || true
            chmod 600 "$GATEWAY_FWD_BACKUP" 2>/dev/null || true
          fi
          /usr/sbin/sysctl -w net.inet.ip.forwarding=1 >/dev/null 2>&1 || true

          if [ ! -f "$GATEWAY_PF_TOKEN" ]; then
            pf_out="$(/sbin/pfctl -E 2>&1 || true)"
            pf_token="$(echo "$pf_out" | awk '/Token/{print $NF; exit}')"
            if [ -n "$pf_token" ]; then
              echo "$pf_token" > "$GATEWAY_PF_TOKEN"
              chown root:wheel "$GATEWAY_PF_TOKEN" 2>/dev/null || true
              chmod 600 "$GATEWAY_PF_TOKEN" 2>/dev/null || true
            fi
          fi
          printf 'nat on %s inet from (%s:network) to !(%s:network) -> (%s)\n' "$phys" "$phys" "$phys" "$phys" | /sbin/pfctl -a "$GATEWAY_ANCHOR" -f - >/dev/null 2>&1 || true
          echo "$(date '+%Y-%m-%d %H:%M:%S') LAN gateway enabled (forwarding=1, pf anchor=$GATEWAY_ANCHOR on $phys)" >> "$LOG"
        }

        teardown_lan_gateway() {
          if [ -f "$GATEWAY_PF_TOKEN" ] || [ -f "$GATEWAY_FWD_BACKUP" ]; then
            /sbin/pfctl -a "$GATEWAY_ANCHOR" -F all >/dev/null 2>&1 || true
          fi
          if [ -f "$GATEWAY_PF_TOKEN" ]; then
            pf_token="$(cat "$GATEWAY_PF_TOKEN" 2>/dev/null || true)"
            if [ -n "$pf_token" ]; then
              /sbin/pfctl -X "$pf_token" >/dev/null 2>&1 || true
            fi
            rm -f "$GATEWAY_PF_TOKEN"
          fi
          if [ -f "$GATEWAY_FWD_BACKUP" ]; then
            orig_fwd="$(cat "$GATEWAY_FWD_BACKUP" 2>/dev/null || echo 0)"
            case "$orig_fwd" in 0|1) ;; *) orig_fwd=0 ;; esac
            /usr/sbin/sysctl -w "net.inet.ip.forwarding=$orig_fwd" >/dev/null 2>&1 || true
            rm -f "$GATEWAY_FWD_BACKUP"
            echo "$(date '+%Y-%m-%d %H:%M:%S') LAN gateway cleaned up (forwarding=$orig_fwd)" >> "$LOG"
          fi
        }

        clean_routes() {
          echo "$(date '+%Y-%m-%d %H:%M:%S') cleaning up TUN routes" >> "$LOG"
          # Always tear down LAN gateway forwarding/NAT and restore system DNS first.
          teardown_lan_gateway
          restore_tun_dns
          cleaned=0
          for ifname in $(/sbin/ifconfig -l 2>/dev/null | tr ' ' '\\n' | grep '^utun'); do
            is_tungbox_tun_interface "$ifname" || continue
            cleaned=1
            for net in 1.0.0.0/8 2.0.0.0/7 4.0.0.0/6 8.0.0.0/5 16.0.0.0/4 32.0.0.0/3 64.0.0.0/2 128.0.0.0/1 0.0.0.0/1; do
              /sbin/route -n delete -net "$net" -ifscope "$ifname" 2>/dev/null || true
              /sbin/route -n delete -net "$net" -iface "$ifname" 2>/dev/null || true
            done
            /sbin/route -n delete -inet6 -net ::/1 2>/dev/null || true
            /sbin/route -n delete -inet6 -net 8000::/1 2>/dev/null || true
            /sbin/route -n delete -inet6 default -iface "$ifname" 2>/dev/null || true
            /sbin/route -n delete -net default -iface "$ifname" 2>/dev/null || true
            /sbin/ifconfig "$ifname" down 2>/dev/null || true
          done

          if [ "$cleaned" -ne 1 ]; then
            echo "$(date '+%Y-%m-%d %H:%M:%S') route cleanup skipped: no TungBox TUN interface" >> "$LOG"
          fi

          clean_dns || true
          echo "$(date '+%Y-%m-%d %H:%M:%S') route cleanup done" >> "$LOG"
        }

        wait_for_pid_exit() {
          pid="$1"
          limit="$2"
          # Poll every 0.1s (not 1s) up to "limit" seconds so we return the instant
          # the child exits and free its port fast — the TUN→system-proxy handoff
          # waits on exactly this.
          ticks=0
          max=$((limit * 10))
          while kill -0 "$pid" >/dev/null 2>&1 && [ "$ticks" -lt "$max" ]; do
            sleep 0.1
            ticks=$((ticks + 1))
          done
          ! kill -0 "$pid" >/dev/null 2>&1
        }

        stop_pid() {
          pid="$1"
          label="$2"
          case "$pid" in ''|*[!0-9]*) return 0 ;; esac
          kill -0 "$pid" >/dev/null 2>&1 || return 0
          # Brief TERM grace, then SIGKILL — sing-box keeps its state in cache.db, so
          # we don't need a long graceful drain just to switch modes.
          kill -TERM "$pid" >/dev/null 2>&1 || true
          if ! wait_for_pid_exit "$pid" 2; then
            echo "$(date '+%Y-%m-%d %H:%M:%S') $label not exiting, force killing" >> "$LOG"
            kill -KILL "$pid" >/dev/null 2>&1 || true
            if ! wait_for_pid_exit "$pid" 3; then
              echo "$(date '+%Y-%m-%d %H:%M:%S') $label still alive after force kill" >> "$LOG"
            fi
          fi
          wait "$pid" >/dev/null 2>&1 || true
        }

        shutdown_child() {
          if [ -n "$CHILD" ]; then
            stop_pid "$CHILD" "sing-box"
          elif [ -f "$PIDFILE" ]; then
            PID="$(cat "$PIDFILE" 2>/dev/null || true)"
            stop_pid "$PID" "stale sing-box"
          fi
          /usr/bin/pkill -KILL -f "$CORE" >/dev/null 2>&1 || true
          clean_routes
          CHILD=""
          rm -f "$PIDFILE"
        }

        cleanup() {
          [ "$CLEANING_UP" = "1" ] && exit 0
          CLEANING_UP=1
          trap - EXIT TERM INT HUP QUIT
          shutdown_child
          /usr/bin/pkill -KILL -f "$CORE" >/dev/null 2>&1 || true
          exit 0
        }
        trap cleanup EXIT TERM INT HUP QUIT

        # Startup cleanup: ensure no orphaned processes or routes survive daemon restart
        if [ -f "$PIDFILE" ]; then
          PID="$(cat "$PIDFILE" 2>/dev/null || true)"
          case "$PID" in ''|*[!0-9]*) ;; *) kill -KILL "$PID" >/dev/null 2>&1 || true ;; esac
        fi
        /usr/bin/pkill -KILL -f "$CORE" >/dev/null 2>&1 || true
        sleep 0.5
        clean_routes

        echo "$(date '+%Y-%m-%d %H:%M:%S') TUN service started" >> "$LOG"
        while true; do
          if ! has_request; then
            if request_is_stale; then
              echo "$(date '+%Y-%m-%d %H:%M:%S') removing stale TUN request" >> "$LOG"
              rm -f "$REQUEST_FLAG" "$REQUEST_CONFIG" "$REQUEST_HEARTBEAT"
            fi
            if [ -f "$FLAG" ] || [ -f "$PIDFILE" ] || has_tungbox_tun_interface || has_tungbox_dns_residue; then
              shutdown_child
            fi
            rm -f "$FLAG"
            sleep 1
            continue
          fi

          if ! route_safe_to_start; then
            echo "$(date '+%Y-%m-%d %H:%M:%S') TUN route temporarily unsafe; request preserved for retry" >> "$LOG"
            rm -f "$FLAG" "$PIDFILE"
            sleep 2
            continue
          fi

          if sync_requested_config && is_safe_root_file "$FLAG" && is_safe_root_file "$CONFIG" && [ -x "$CORE" ]; then
            echo "$(date '+%Y-%m-%d %H:%M:%S') starting sing-box TUN" >> "$LOG"
            env ENABLE_DEPRECATED_MISSING_DOMAIN_RESOLVER=true "$CORE" run -c "$CONFIG" >> "$LOG" 2>&1 &
            CHILD=$!
            echo "$CHILD" > "$PIDFILE"
            flush_dns_after_tun_up
            apply_lan_gateway
            while kill -0 "$CHILD" >/dev/null 2>&1; do
              if ! has_request; then
                echo "$(date '+%Y-%m-%d %H:%M:%S') stopping sing-box TUN" >> "$LOG"
                rm -f "$FLAG"
                shutdown_child
                break
              fi
              if [ "$REQUEST_CONFIG" -nt "$CONFIG" ]; then
                echo "$(date '+%Y-%m-%d %H:%M:%S') reloading sing-box TUN config" >> "$LOG"
                if sync_requested_config; then
                  shutdown_child
                  break
                fi
              fi
              rotate_log_if_big
              sleep 1
            done
            if [ -n "$CHILD" ]; then
              wait "$CHILD" >/dev/null 2>&1
              child_status="$?"
              clean_routes
              if [ "$child_status" -ne 0 ] && has_request; then
                \(unexpectedChildExitShell)
              fi
            fi
            rm -f "$PIDFILE"
            CHILD=""
            sleep 1
          else
            rm -f "$PIDFILE"
            sleep 2
          fi
        done
        """
        return script
    }

    static func verifiedCopyCommand(sourcePath: String, destinationPath: String, expectedSHA256: String) -> String {
        let source = shellQuote(sourcePath)
        let destination = shellQuote(destinationPath)
        let expected = shellQuote(expectedSHA256.lowercased())
        return "cp \(source) \(destination) && actual=$(/usr/bin/shasum -a 256 \(destination) | /usr/bin/awk '{print $1}') && [ \"$actual\" = \(expected) ] || { echo 'TUN 安装文件完整性校验失败' >&2; exit 65; }"
    }

    static func privilegedStagingPrelude(path: String) -> String {
        "stage=\(shellQuote(path))\ntrap 'rm -rf \"$stage\"' EXIT HUP INT TERM"
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256Hex(fileAt url: URL) throws -> String {
        sha256Hex(try Data(contentsOf: url, options: [.mappedIfSafe]))
    }

    static func launchDaemonPlist(scriptPath: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(label)</string>
          <key>ProgramArguments</key>
          <array>
            <string>/bin/sh</string>
            <string>\(xmlEscape(scriptPath))</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>KeepAlive</key>
          <true/>
          <key>StandardOutPath</key>
          <string>/dev/null</string>
          <key>StandardErrorPath</key>
          <string>/dev/null</string>
        </dict>
        </plist>
        """
    }

    private static func installedServiceDefinitionIsCurrent() -> Bool {
        guard let script = try? String(contentsOfFile: scriptPath),
              let plist = try? String(contentsOfFile: plistPath) else {
            return false
        }
        return serviceDefinitionIsCurrent(script: script, plist: plist)
    }

    /// Pure validation so stale privileged scripts cannot silently keep an old DNS sink.
    static func serviceDefinitionIsCurrent(script: String, plist: String) -> Bool {
        let dnsAssignment = "TUN_DNS_ADDR=\"\(tunDNSIPv4Address)\""
        let hasCurrentDNS = script.components(separatedBy: .newlines)
            .contains { $0.trimmingCharacters(in: .whitespaces) == dnsAssignment }
        return hasCurrentDNS && script.contains(configPath)
            && script.contains(flagPath)
            && script.contains("REQUEST_CONFIG=")
            && script.contains("REQUEST_FLAG=")
            && script.contains("REQUEST_HEARTBEAT=")
            && script.contains("REQUEST_GATEWAY_FLAG=")
            && script.contains("request_is_stale")
            && script.contains("sync_requested_config")
            && script.contains("route_safe_to_start")
            && script.contains("active_physical_interface")
            && script.contains("is_tungbox_tun_interface")
            && script.contains("has_tungbox_tun_interface")
            && script.contains("shutdown_child")
            && script.contains("clean_routes")
            && script.contains("wait_for_pid_exit")
            && script.contains("stop_pid")
            && script.contains("2026-12-tun-recovery-v29")
            && script.contains("apply_lan_gateway")
            && script.contains("teardown_lan_gateway")
            && script.contains(gatewayAnchor)
            && script.contains("rotate_log_if_big")
            && script.contains("clean_dns")
            && script.contains("flush_dns_after_tun_up")
            && script.contains("apply_tun_dns")
            && script.contains("restore_tun_dns")
            && script.contains("has_tungbox_dns_residue")
            && script.contains("child_status=\"$?\"")
            && script.contains("trap cleanup EXIT TERM INT HUP QUIT")
            && script.contains("1.0.0.0/8 2.0.0.0/7")
            && script.contains("ifconfig \"$ifname\" down")
            && !script.contains("networksetup -renewdhcp")
            && plist.contains("/dev/null")
    }

    private static func stopChildCommand() -> String {
        """
        if [ -f \(shellQuote(pidPath)) ]; then PID=$(cat \(shellQuote(pidPath)) 2>/dev/null || true); case "$PID" in ''|*[!0-9]*) ;; *) kill -TERM "$PID" >/dev/null 2>&1 || true; i=0; while kill -0 "$PID" >/dev/null 2>&1 && [ "$i" -lt 4 ]; do sleep 1; i=$((i + 1)); done; if kill -0 "$PID" >/dev/null 2>&1; then kill -KILL "$PID" >/dev/null 2>&1 || true; i=0; while kill -0 "$PID" >/dev/null 2>&1 && [ "$i" -lt 3 ]; do sleep 1; i=$((i + 1)); done; fi ;; esac; fi
        for ifname in $(/sbin/ifconfig -l 2>/dev/null | tr ' ' '\\n' | grep '^utun'); do if [ "$ifname" = "\(tunInterfaceName)" ]; then for net in 1.0.0.0/8 2.0.0.0/7 4.0.0.0/6 8.0.0.0/5 16.0.0.0/4 32.0.0.0/3 64.0.0.0/2 128.0.0.0/1 0.0.0.0/1; do /sbin/route -n delete -net "$net" -ifscope "$ifname" 2>/dev/null || true; /sbin/route -n delete -net "$net" -iface "$ifname" 2>/dev/null || true; done; /sbin/route -n delete -inet6 -net ::/1 2>/dev/null || true; /sbin/route -n delete -inet6 -net 8000::/1 2>/dev/null || true; /sbin/route -n delete -inet6 default -iface "$ifname" 2>/dev/null || true; /sbin/route -n delete -net default -iface "$ifname" 2>/dev/null || true; /sbin/ifconfig "$ifname" down 2>/dev/null || true; fi; done
        /usr/bin/dscacheutil -flushcache >/dev/null 2>&1 || true; /usr/bin/killall -HUP mDNSResponder >/dev/null 2>&1 || true
        """
    }

    // Restore the system DNS our daemon may have pointed at the TUN resolver
    // (198.18.0.2). Backup-driven only: the backup names the exact service we
    // changed, so uninstall never touches another proxy tool's resolver. (The old
    // blind "clear any service whose DNS == 198.18.0.2" sweep was dropped — that
    // fake-ip address is shared with Surge/Clash/etc.)
    private static func restoreDnsCommand() -> String {
        """
        if [ -f \(shellQuote(dnsBackupPath)) ]; then SVC=$(sed -n '1p' \(shellQuote(dnsBackupPath)) 2>/dev/null); ORIG=$(sed -n '2,$p' \(shellQuote(dnsBackupPath)) 2>/dev/null); if [ -n "$SVC" ]; then case "$ORIG" in ''|*"aren't any"*|*"There aren"*) /usr/sbin/networksetup -setdnsservers "$SVC" Empty >/dev/null 2>&1 || true ;; *) /usr/sbin/networksetup -setdnsservers "$SVC" $ORIG >/dev/null 2>&1 || true ;; esac; fi; rm -f \(shellQuote(dnsBackupPath)); fi
        """
    }

    private static func runAppleScript(_ command: String) -> (status: Int32, output: String) {
        let appleScript = "do shell script \"\(appleScriptString(command))\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (1, error.localizedDescription)
        }
    }

    static func runProcessAndGetOutput(_ binary: String, args: [String], timeout: TimeInterval = 2.0) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        // Drain the read end on a background thread so a >64KB child never blocks on
        // a full pipe buffer. CRUCIAL: close OUR copy of the write end right after
        // run() — otherwise readDataToEndOfFile never reaches EOF (the live Pipe
        // still holds a write fd), the reader hangs, and we return "" for every
        // command. The child keeps its own dup of the write fd, so it still works.
        let readHandle = pipe.fileHandleForReading
        let writeHandle = pipe.fileHandleForWriting
        let collected = LockedValue<Data>(Data())
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            collected.set(readHandle.readDataToEndOfFile())
            done.signal()
        }
        do {
            try process.run()
        } catch {
            try? writeHandle.close()
            return ""
        }
        try? writeHandle.close()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.1)
            if process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        _ = done.wait(timeout: .now() + 1.5)
        return String(data: collected.get(), encoding: .utf8) ?? ""
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func appleScriptString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
