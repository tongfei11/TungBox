import Foundation

/// Mutually exclusive LAN sharing modes.
enum LANSharingMode: String, CaseIterable, Codable, Sendable {
    case off
    case proxy
    case gateway

    var displayName: String {
        switch self {
        case .off: return "已关闭"
        case .proxy: return "局域网代理"
        case .gateway: return "局域网网关"
        }
    }
}

/// Persistent configuration and sing-box inbound projection for LAN sharing.
enum LANSharingConfig {
    static let lanProxyInboundTag = "lan-mixed-in"
    static let defaultProxyPort = 17891
    static let defaultAuthUsername = "tungbox"
    static let validPortRange = 1024...65535

    private static let kMode = "lanSharingMode"
    private static let kProxyPort = "lanProxyPort"
    private static let kAuthEnabled = "lanProxyAuthEnabled"
    private static let kAuthUsername = "lanProxyAuthUsername"
    private static let kKeepAwake = "lanGatewayKeepAwake"

    private static let defaultPasswordURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TungBox/secrets/lan-proxy-password")
    }()

    struct Settings: Equatable, Sendable {
        var mode: LANSharingMode = .off
        var proxyPort: Int = defaultProxyPort
        var authEnabled: Bool = false
        var authUsername: String = defaultAuthUsername
        var authPassword: String = ""
        var keepAwakeEnabled: Bool = false

        var isLANProxyEnabled: Bool { mode == .proxy }
        var isLANGatewayEnabled: Bool { mode == .gateway }

        var hasValidCredentials: Bool {
            !authUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !authPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        /// Injects or removes the dedicated `lan-mixed-in` inbound without touching
        /// the loopback `127.0.0.1:7890` listener used by macOS system proxy.
        func applying(to config: [String: Any]) -> [String: Any] {
            var out = config
            var inbounds = out["inbounds"] as? [[String: Any]] ?? []
            inbounds.removeAll { ($0["tag"] as? String) == LANSharingConfig.lanProxyInboundTag }

            if mode == .proxy {
                var inbound: [String: Any] = [
                    "type": "mixed",
                    "tag": LANSharingConfig.lanProxyInboundTag,
                    "listen": "0.0.0.0",
                    "listen_port": proxyPort
                ]
                let trimmedUser = authUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedPass = authPassword.trimmingCharacters(in: .whitespacesAndNewlines)
                if authEnabled, !trimmedUser.isEmpty, !trimmedPass.isEmpty {
                    inbound["users"] = [
                        [
                            "username": trimmedUser,
                            "password": trimmedPass
                        ]
                    ]
                }
                inbounds.append(inbound)
            }

            out["inbounds"] = inbounds
            return out
        }

        func shellExportCommand(host: String, masked: Bool = false) -> String {
            let trimmedUser = authUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedPass = authPassword.trimmingCharacters(in: .whitespacesAndNewlines)
            let authPrefix: String
            if authEnabled, !trimmedUser.isEmpty, !trimmedPass.isEmpty {
                let encodedUser = trimmedUser.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? trimmedUser
                let passDisplay = masked
                    ? "••••••"
                    : (trimmedPass.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? trimmedPass)
                authPrefix = "\(encodedUser):\(passDisplay)@"
            } else {
                authPrefix = ""
            }
            return "export https_proxy=http://\(authPrefix)\(host):\(proxyPort) http_proxy=http://\(authPrefix)\(host):\(proxyPort) all_proxy=socks5://\(authPrefix)\(host):\(proxyPort)"
        }
    }

    static var mode: LANSharingMode {
        get { readMode(from: .standard) }
        set {
            if newValue == .off {
                UserDefaults.standard.removeObject(forKey: kMode)
            } else {
                UserDefaults.standard.set(newValue.rawValue, forKey: kMode)
            }
        }
    }

    static var proxyPort: Int {
        get { readProxyPort(from: .standard) }
        set {
            let clamped = validPortRange.contains(newValue) ? newValue : defaultProxyPort
            if clamped == defaultProxyPort {
                UserDefaults.standard.removeObject(forKey: kProxyPort)
            } else {
                UserDefaults.standard.set(clamped, forKey: kProxyPort)
            }
        }
    }

    static var authEnabled: Bool {
        get { readAuthEnabled(from: .standard) }
        set {
            if !newValue {
                UserDefaults.standard.removeObject(forKey: kAuthEnabled)
            } else {
                UserDefaults.standard.set(true, forKey: kAuthEnabled)
            }
        }
    }

    static var authUsername: String {
        get { readAuthUsername(from: .standard) }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == defaultAuthUsername {
                UserDefaults.standard.removeObject(forKey: kAuthUsername)
            } else {
                UserDefaults.standard.set(trimmed, forKey: kAuthUsername)
            }
        }
    }

    static var keepAwakeEnabled: Bool {
        get { readKeepAwake(from: .standard) }
        set {
            if !newValue {
                UserDefaults.standard.removeObject(forKey: kKeepAwake)
            } else {
                UserDefaults.standard.set(true, forKey: kKeepAwake)
            }
        }
    }

    static func loadPassword(from url: URL = defaultPasswordURL) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func savePassword(_ password: String, to url: URL = defaultPasswordURL) throws {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        if trimmed.isEmpty {
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
            return
        }
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try Data((trimmed + "\n").utf8).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func snapshot(
        from defaults: UserDefaults = .standard,
        passwordURL: URL = defaultPasswordURL
    ) -> Settings {
        Settings(
            mode: readMode(from: defaults),
            proxyPort: readProxyPort(from: defaults),
            authEnabled: readAuthEnabled(from: defaults),
            authUsername: readAuthUsername(from: defaults),
            authPassword: loadPassword(from: passwordURL),
            keepAwakeEnabled: readKeepAwake(from: defaults)
        )
    }

    static func validateProxyPort(_ port: Int, localMixedPort: Int) -> String? {
        guard validPortRange.contains(port) else {
            return "局域网代理端口必须在 \(validPortRange.lowerBound)–\(validPortRange.upperBound) 之间"
        }
        let reserved = Set([localMixedPort, TungBoxConfig.userClashAPIPort, TungBoxConfig.tunDaemonClashPort])
        if reserved.contains(port) {
            return "端口 \(port) 与 TungBox 本机服务端口冲突，请换用其他端口（如 \(defaultProxyPort)）"
        }
        return nil
    }

    static func generateRandomPassword(length: Int = 12) -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return String(bytes.map { alphabet[Int($0) % alphabet.count] })
        }
        return String((0..<length).map { _ in alphabet.randomElement()! })
    }

    private static func readMode(from defaults: UserDefaults) -> LANSharingMode {
        guard let raw = defaults.string(forKey: kMode),
              let mode = LANSharingMode(rawValue: raw) else { return .off }
        return mode
    }

    private static func readProxyPort(from defaults: UserDefaults) -> Int {
        let value = defaults.integer(forKey: kProxyPort)
        return validPortRange.contains(value) ? value : defaultProxyPort
    }

    private static func readAuthEnabled(from defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: kAuthEnabled)
    }

    private static func readAuthUsername(from defaults: UserDefaults) -> String {
        let value = defaults.string(forKey: kAuthUsername)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultAuthUsername : value
    }

    private static func readKeepAwake(from defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: kKeepAwake)
    }
}
