import Foundation

// MARK: - Format detection

enum SubscriptionFormat: String {
    case singBoxJSON = "sing-box JSON"
    case clashYAML = "Clash YAML"
    case unknown = "未知格式"
}

enum SubscriptionFormatParser {

    static func detectFormat(_ text: String) -> SubscriptionFormat {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // sing-box JSON
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if let data = trimmed.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return .singBoxJSON
            }
        }

        // Try base64 → sing-box JSON or Clash YAML
        if let decoded = decodeBase64(trimmed) {
            let decodedTrimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if (decodedTrimmed.hasPrefix("{") || decodedTrimmed.hasPrefix("[")),
               let data = decodedTrimmed.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return .singBoxJSON
            }
            if isClashYAML(decodedTrimmed) {
                return .clashYAML
            }
        }

        // Clash YAML
        if isClashYAML(trimmed) {
            return .clashYAML
        }

        return .unknown
    }

    // MARK: - Clash YAML detection & parsing

    private static func isClashYAML(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let markers = ["proxies:", "Proxy:", "proxy-groups:", "rules:", "mixed-port:", "port:", "socks-port:"]
        let lines = trimmed.components(separatedBy: .newlines)
        var score = 0
        for line in lines {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            for marker in markers {
                if trimmedLine.hasPrefix(marker) { score += 1 }
            }
            if trimmedLine.hasPrefix("- name:") || trimmedLine.hasPrefix("- {name:") {
                score += 1
            }
        }
        return score >= 2
    }

    static func parseClashProxies(_ text: String) throws -> [[String: Any]] {
        try parseClashProxiesWithSummary(text).proxies
    }

    /// 同 parseClashProxies，但把转换中丢弃的"非 sing-box 兼容协议"按类型计数返回。
    /// `mieru` / `xhttp` / 其他未知 type 都会 fall through `clashProxyToSingBox`
    /// 的 default → nil 分支被静默丢掉。这里把这些 raw type 收集起来给导入 UI 显示。
    static func parseClashProxiesWithSummary(_ text: String) throws -> (proxies: [[String: Any]], skippedTypes: [String: Int]) {
        guard text.utf8.count <= SecurityLimits.subscriptionBytes else {
            throw SecurityLimitError.responseTooLarge(limit: SecurityLimits.subscriptionBytes)
        }
        let resolvedText: String = {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !isClashYAML(trimmed), let decoded = decodeBase64(trimmed), isClashYAML(decoded) {
                return decoded
            }
            return text
        }()
        guard resolvedText.utf8.count <= SecurityLimits.subscriptionBytes else {
            throw SecurityLimitError.responseTooLarge(limit: SecurityLimits.subscriptionBytes)
        }
        var skipped: [String: Int] = [:]
        // Preferred path: a real (zero-dependency) YAML parse that preserves nested
        // structures — tls/reality-opts/ws-opts/grpc-opts/smux/ech-opts/alpn arrays —
        // so protocol options aren't mangled by line-based heuristics.
        if let doc = try parseYAMLDocument(resolvedText) as? [String: Any],
           let rawProxies = (doc["proxies"] as? [Any]) ?? (doc["Proxy"] as? [Any]) {
            guard rawProxies.count <= SecurityLimits.maxProxyNodes else {
                throw SecurityLimitError.tooManyProxyNodes(limit: SecurityLimits.maxProxyNodes)
            }
            let globalClientFingerprint = (doc["global-client-fingerprint"] as? String
                ?? doc["global_client_fingerprint"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var proxies: [[String: Any]] = []
            for raw in rawProxies {
                guard let dict = raw as? [String: Any] else { continue }
                if let node = clashProxyToSingBox(dict, globalClientFingerprint: globalClientFingerprint) {
                    proxies.append(node)
                } else {
                    let reason = skippedTypeLabel(for: dict)
                    skipped[reason, default: 0] += 1
                }
            }
            if !proxies.isEmpty || !skipped.isEmpty { return (proxies, skipped) }
        }

        // Legacy fallback: line-based parser (kept for odd inputs the YAML parse misses).
        let lines = resolvedText.components(separatedBy: .newlines)
        var proxies: [[String: Any]] = []
        var current: [String: Any] = [:]
        var inProxies = false
        var indentLevel = 0

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }

            let currentIndent = (line.prefix { $0 == " " || $0 == "\t" }.count)

            if trimmed.hasPrefix("proxies:") || trimmed.hasPrefix("Proxy:") {
                inProxies = true
                indentLevel = currentIndent
                continue
            }

            if inProxies && currentIndent <= indentLevel && !trimmed.hasPrefix("- ") && !trimmed.hasPrefix("-{") && trimmed != "-" && currentIndent > 0 {
                if !current.isEmpty { try appendBoundedProxy(current, to: &proxies) }
                inProxies = false
                continue
            }

            guard inProxies else { continue }

            // New proxy entry starting with a hyphen on a line by itself
            if trimmed == "-" {
                if !current.isEmpty { try appendBoundedProxy(current, to: &proxies) }
                current = [:]
                continue
            }

            // New proxy entry
            if trimmed.hasPrefix("- ") {
                if !current.isEmpty { try appendBoundedProxy(current, to: &proxies) }
                current = [:]
                let entry = String(trimmed.dropFirst(2))
                if entry.hasPrefix("{") {
                    current = parseClashInlineProxy(entry)
                } else if let colonIndex = entry.firstIndex(of: ":") {
                    let key = String(entry[..<colonIndex]).trimmingCharacters(in: .whitespaces)
                    let value = String(entry[entry.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty {
                        current[clashToSingBoxKey(key)] = normalizeClashValue(value)
                    }
                }
                continue
            }
            if trimmed.hasPrefix("-{") {
                if !current.isEmpty { try appendBoundedProxy(current, to: &proxies) }
                current = parseClashInlineProxy(String(trimmed.dropFirst()))
                continue
            }

            // Key-value within a proxy entry
            if let colonIndex = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colonIndex]).trimmingCharacters(in: .whitespaces)
                let value = String(trimmed[trimmed.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty {
                    current[clashToSingBoxKey(key)] = normalizeClashValue(value)
                }
            }
        }

        if !current.isEmpty { try appendBoundedProxy(current, to: &proxies) }

        guard !proxies.isEmpty else {
            throw NSError.user("Clash YAML 中未找到代理节点（proxies 列表为空）")
        }

        var converted: [[String: Any]] = []
        for entry in proxies {
            if let node = clashProxyToSingBox(entry, globalClientFingerprint: nil) {
                converted.append(node)
            } else {
                let reason = skippedTypeLabel(for: entry)
                skipped[reason, default: 0] += 1
            }
        }
        return (converted, skipped)
    }

    private static func parseClashInlineProxy(_ entry: String) -> [String: Any] {
        var trimmed = entry.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        var result: [String: Any] = [:]
        let pairs = trimmed.components(separatedBy: ",")
        for pair in pairs {
            let kv = pair.components(separatedBy: ":")
            if kv.count >= 2 {
                let key = kv[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
                let value = kv[1...].joined(separator: ":").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
                result[clashToSingBoxKey(key)] = normalizeClashValue(value)
            }
        }
        return result
    }

    private static func clashToSingBoxKey(_ key: String) -> String {
        switch key {
        case "name": return "tag"
        case "server": return "server"
        case "port": return "server_port"
        case "cipher": return "method"
        case "username": return "username"
        case "sni": return "sni"
        case "skip-cert-verify": return "insecure"
        default: return key
        }
    }

    private static func normalizeClashValue(_ value: String) -> Any {
        if value.lowercased() == "true" { return true }
        if value.lowercased() == "false" { return false }
        if let num = Int(value) { return num }
        return value
    }

    private static func clashProxyToSingBox(_ clash: [String: Any], globalClientFingerprint: String?) -> [String: Any]? {
        guard let type = (clash["type"] as? String)?.lowercased() else { return nil }

        // Reject transports unsupported by sing-box rather than silently degrading to raw TCP.
        let network = (clash["network"] as? String ?? "tcp").lowercased()
        let unsupportedTransports: Set<String> = ["xhttp", "splithttp"]
        if unsupportedTransports.contains(network) {
            return nil
        }

        // YAML path gives raw `name`; legacy path maps name→tag.
        let tag = clash["name"] as? String ?? clash["tag"] as? String ?? "\(type)-node"
        let server = clash["server"] as? String ?? ""

        var node: [String: Any] = ["tag": tag, "server": server]
        node["server_port"] = clash["server_port"] as? Int ?? (clash["port"] as? Int)
        if let portStr = clash["server_port"] as? String { node["server_port"] = Int(portStr) }
        if let portStr = clash["port"] as? String { node["server_port"] = Int(portStr) }

        switch type {
        case "vmess":
            node["type"] = "vmess"
            node["uuid"] = clash["uuid"] as? String ?? ""
            node["alter_id"] = clash["alterId"] as? Int ?? clash["alter_id"] as? Int ?? 0
            node["security"] = clash["cipher"] as? String ?? "auto"
            if let gp = boolValue(clash["global-padding"] ?? clash["global_padding"]) {
                node["global_padding"] = gp
            }
            if let al = boolValue(clash["authenticated-length"] ?? clash["authenticated_length"]) {
                node["authenticated_length"] = al
            }
            if let pe = nonEmptyString(clash["packet-encoding"] ?? clash["packet_encoding"]) {
                node["packet_encoding"] = pe
            }
        case "vless":
            node["type"] = "vless"
            node["uuid"] = clash["uuid"] as? String ?? ""
            if let flow = clash["flow"] as? String, !flow.isEmpty { node["flow"] = flow }
            // UDP 封装：xudp 提供全锥 UDP（游戏/语音更稳）。订阅没给就默认 xudp。
            let vlessPE = (clash["packet-encoding"] as? String ?? clash["packet_encoding"] as? String) ?? ""
            node["packet_encoding"] = vlessPE.isEmpty ? "xudp" : vlessPE
        case "trojan":
            node["type"] = "trojan"
            node["password"] = clash["password"] as? String ?? ""
        case "ss", "shadowsocks":
            node["type"] = "shadowsocks"
            node["method"] = clash["cipher"] as? String ?? clash["method"] as? String ?? "aes-256-gcm"
            node["password"] = clash["password"] as? String ?? ""
            if let rawPlugin = nonEmptyString(clash["plugin"]) {
                let pluginLower = rawPlugin.lowercased()
                let pluginOpts = clash["plugin-opts"] ?? clash["plugin_opts"]
                switch pluginLower {
                case "obfs", "obfs-local", "simple-obfs":
                    node["plugin"] = "obfs-local"
                    if let optsStr = buildShadowsocksObfsOpts(pluginOpts) {
                        node["plugin_opts"] = optsStr
                    }
                case "v2ray-plugin":
                    node["plugin"] = "v2ray-plugin"
                    if let optsStr = buildShadowsocksV2rayPluginOpts(pluginOpts) {
                        node["plugin_opts"] = optsStr
                    }
                default:
                    // Unsupported SS plugins (e.g. shadow-tls/restls) cannot be passed directly to sing-box ss plugin.
                    return nil
                }
            }
            if let uot = boolValue(clash["udp-over-tcp"] ?? clash["uot"]), uot {
                if let version = intValue(clash["udp-over-tcp-version"]) {
                    node["udp_over_tcp"] = ["enabled": true, "version": version]
                } else {
                    node["udp_over_tcp"] = true
                }
            }
        case "hysteria2", "hy2":
            node["type"] = "hysteria2"
            node["password"] = clash["password"] as? String ?? clash["auth"] as? String ?? ""
            if let obfsType = nonEmptyString(clash["obfs"]) {
                node["obfs"] = [
                    "type": obfsType,
                    "password": clash["obfs-password"] as? String ?? clash["obfs_password"] as? String ?? ""
                ]
            }
            if let up = parseMbpsValue(clash["up"] ?? clash["up_mbps"]) { node["up_mbps"] = up }
            if let down = parseMbpsValue(clash["down"] ?? clash["down_mbps"]) { node["down_mbps"] = down }
            if let ports = parsePortHoppingRanges(clash["ports"] ?? clash["server_ports"]) {
                node["server_ports"] = ports
            }
            if let hop = formatDurationSeconds(clash["hop-interval"] ?? clash["hop_interval"]) {
                node["hop_interval"] = hop
            }
        case "hysteria":
            // Hysteria v1（与 hy2 不同：auth_str/auth + 字符串 obfs + 整数 mbps）
            node["type"] = "hysteria"
            if let authStr = nonEmptyString(clash["auth-str"] ?? clash["auth_str"] ?? clash["password"]) {
                node["auth_str"] = authStr
            } else if let authB64 = nonEmptyString(clash["auth"]) {
                node["auth"] = authB64
            }
            if let obfs = nonEmptyString(clash["obfs"]) { node["obfs"] = obfs }
            if let up = parseMbpsValue(clash["up"] ?? clash["up_mbps"]) { node["up_mbps"] = up }
            if let down = parseMbpsValue(clash["down"] ?? clash["down_mbps"]) { node["down_mbps"] = down }
            if let ports = parsePortHoppingRanges(clash["ports"] ?? clash["server_ports"]) {
                node["server_ports"] = ports
            }
            if let hop = formatDurationSeconds(clash["hop-interval"] ?? clash["hop_interval"]) {
                node["hop_interval"] = hop
            }
            if let rwc = intValue(clash["recv-window-conn"] ?? clash["recv_window_conn"]) {
                node["recv_window_conn"] = rwc
            }
            if let rw = intValue(clash["recv-window"] ?? clash["recv_window"]) {
                node["recv_window"] = rw
            }
            if boolValue(clash["disable-mtu-discovery"] ?? clash["disable_mtu_discovery"]) == true {
                node["disable_mtu_discovery"] = true
            }
        case "tuic":
            node["type"] = "tuic"
            node["uuid"] = clash["uuid"] as? String ?? ""
            node["password"] = clash["password"] as? String ?? ""
            if let cc = nonEmptyString(clash["congestion-controller"] ?? clash["congestion_control"]) {
                node["congestion_control"] = cc
            }
            if let urm = nonEmptyString(clash["udp-relay-mode"] ?? clash["udp_relay_mode"]) {
                node["udp_relay_mode"] = urm
            }
            if boolValue(clash["reduce-rtt"] ?? clash["zero-rtt-handshake"] ?? clash["zero_rtt_handshake"]) == true {
                node["zero_rtt_handshake"] = true
            }
            if boolValue(clash["udp-over-stream"] ?? clash["udp_over_stream"]) == true {
                node["udp_over_stream"] = true
            }
            if let hb = formatDurationMilliseconds(clash["heartbeat-interval"] ?? clash["heartbeat"]) {
                node["heartbeat"] = hb
            }
        case "anytls":
            node["type"] = "anytls"
            node["password"] = clash["password"] as? String ?? ""
            if let check = formatDurationSeconds(clash["idle-session-check-interval"] ?? clash["idle_session_check_interval"]) {
                node["idle_session_check_interval"] = check
            }
            if let timeout = formatDurationSeconds(clash["idle-session-timeout"] ?? clash["idle_session_timeout"]) {
                node["idle_session_timeout"] = timeout
            }
            if let minIdle = intValue(clash["min-idle-session"] ?? clash["min_idle_session"]) {
                node["min_idle_session"] = minIdle
            }
        case "naive":
            node["type"] = "naive"
            if let username = nonEmptyString(clash["username"]) { node["username"] = username }
            if let password = nonEmptyString(clash["password"]) { node["password"] = password }
            if let concurrency = intValue(clash["insecure-concurrency"] ?? clash["insecure_concurrency"]), concurrency > 0 {
                node["insecure_concurrency"] = concurrency
            }
            if boolValue(clash["udp-over-tcp"] ?? clash["udp_over_tcp"]) == true {
                node["udp_over_tcp"] = true
            }
            if boolValue(clash["quic"]) == true {
                node["quic"] = true
            }
            if let qcc = nonEmptyString(clash["quic-congestion-control"] ?? clash["quic_congestion_control"]) {
                node["quic_congestion_control"] = qcc
            }
            if let headers = stringHeaders(clash["extra-headers"] ?? clash["extra_headers"] ?? clash["headers"]), !headers.isEmpty {
                node["extra_headers"] = headers
            }
        case "shadowtls":
            node["type"] = "shadowtls"
            if let version = intValue(clash["version"]) { node["version"] = version }
            if let password = nonEmptyString(clash["password"]) { node["password"] = password }
        case "http":
            node["type"] = "http"
            if let username = nonEmptyString(clash["username"]) { node["username"] = username }
            if let password = nonEmptyString(clash["password"]) { node["password"] = password }
            if let path = nonEmptyString(clash["path"]) { node["path"] = path }
            if let headers = stringHeaders(clash["headers"]), !headers.isEmpty {
                node["headers"] = headers
            }
        case "socks", "socks5":
            node["type"] = "socks"
            if let username = nonEmptyString(clash["username"]) { node["username"] = username }
            if let password = nonEmptyString(clash["password"]) { node["password"] = password }
            if let version = nonEmptyString(clash["version"]) { node["version"] = version }
            if boolValue(clash["udp-over-tcp"] ?? clash["udp_over_tcp"]) == true {
                node["udp_over_tcp"] = true
            }
        default:
            return nil
        }

        let sbType = node["type"] as? String ?? ""

        // Common dialer / network fields
        let quicTypes: Set<String> = ["hysteria", "hysteria2", "tuic"]
        if !quicTypes.contains(sbType), boolValue(clash["udp"]) == false {
            node["network"] = "tcp"
        }
        if let dialerProxy = nonEmptyString(clash["dialer-proxy"] ?? clash["dialer_proxy"]) {
            node["detour"] = dialerProxy
        }
        if boolValue(clash["tfo"] ?? clash["tcp-fast-open"] ?? clash["tcp_fast_open"]) == true {
            node["tcp_fast_open"] = true
        }
        if boolValue(clash["mptcp"] ?? clash["tcp-multi-path"] ?? clash["tcp_multi_path"]) == true {
            node["tcp_multi_path"] = true
        }

        // TLS —— trojan/tuic/hy2/hy1/anytls/naive/shadowtls 协议本身强制 TLS；
        // 配了 reality-opts 时也强制开启 TLS；socks 不支持 TLS 字段。
        let tlsMandatory: Set<String> = ["trojan", "tuic", "hysteria2", "hysteria", "anytls", "naive", "shadowtls"]
        let realityOpts = clash["reality-opts"] as? [String: Any] ?? [:]
        let realityPublicKey = (realityOpts["public-key"] as? String ?? realityOpts["public_key"] as? String
            ?? clash["public-key"] as? String ?? clash["public_key"] as? String) ?? ""
        let tlsSupported = sbType != "socks"
        let tls: Bool = {
            guard tlsSupported else { return false }
            if tlsMandatory.contains(sbType) { return true }
            if !realityPublicKey.isEmpty { return true }
            if let b = boolValue(clash["tls"]) { return b }
            return false
        }()
        if tls {
            let sni = nonEmptyString(clash["servername"] ?? clash["sni"] ?? clash["peer"]) ?? server
            var tlsConfig: [String: Any] = ["enabled": true, "server_name": sni]
            if boolValue(clash["skip-cert-verify"] ?? clash["insecure"]) == true {
                tlsConfig["insecure"] = true
            }
            if boolValue(clash["disable-sni"] ?? clash["disable_sni"]) == true {
                tlsConfig["disable_sni"] = true
            }

            // ALPN（数组 / 逗号串 / 带括号字符串都兼容；tuic 默认 h3）
            if let alpn = parseAlpn(clash["alpn"]), !alpn.isEmpty {
                tlsConfig["alpn"] = alpn
            } else if sbType == "tuic" {
                tlsConfig["alpn"] = ["h3"]   // tuic 不带 alpn 基本握手失败
            }

            // uTLS 指纹：优先节点级 client-fingerprint，其次顶层 global-client-fingerprint。
            // 注意 Clash 的 `fingerprint` 通常是 TLS 证书 SHA256 Pinning，仅当其看起来是
            // 合法 uTLS 浏览器名时才兜底，避免把 64 位 hex 哈希误写入 utls.fingerprint。
            let nodeUtlsFP = nonEmptyString(clash["client-fingerprint"] ?? clash["client_fingerprint"])
                ?? (nonEmptyString(clash["fingerprint"]).flatMap { isLikelyUtlsFingerprint($0) ? $0 : nil })
                ?? nonEmptyString(globalClientFingerprint)
            if let fingerprint = nodeUtlsFP {
                tlsConfig["utls"] = ["enabled": true, "fingerprint": fingerprint]
            }

            // Reality（Clash.Meta 用 reality-opts 嵌套；也兼容顶层 public-key）
            if !realityPublicKey.isEmpty {
                var reality: [String: Any] = ["enabled": true, "public_key": realityPublicKey]
                if let shortId = realityOpts["short-id"] as? String ?? realityOpts["short_id"] as? String
                    ?? clash["short-id"] as? String ?? clash["short_id"] as? String {
                    reality["short_id"] = shortId
                }
                tlsConfig["reality"] = reality
                // sing-box 要求 Reality 必须启用 uTLS，若节点和全局都没指定则兜底 chrome。
                if tlsConfig["utls"] == nil {
                    tlsConfig["utls"] = ["enabled": true, "fingerprint": "chrome"]
                }
            }

            // ECH（ech-opts.enable + 可选 config/query-server-name）→ 加密 ClientHello
            if let ech = clash["ech-opts"] as? [String: Any],
               boolValue(ech["enable"] ?? ech["enabled"]) == true {
                var echCfg: [String: Any] = ["enabled": true]
                if let cfg = nonEmptyString(ech["config"]) {
                    echCfg["config"] = [cfg]
                } else if let cfgArr = ech["config"] as? [Any] {
                    let arr = cfgArr.compactMap { $0 as? String }.filter { !$0.isEmpty }
                    if !arr.isEmpty { echCfg["config"] = arr }
                }
                if let qsn = nonEmptyString(ech["query-server-name"] ?? ech["query_server_name"]) {
                    echCfg["query_server_name"] = qsn
                }
                tlsConfig["ech"] = echCfg
            }

            node["tls"] = tlsConfig
        }

        // Network / transport（支持 ws / httpupgrade / http(h2) / grpc，嵌套 *-opts）
        switch network {
        case "ws":
            let opts = clash["ws-opts"] as? [String: Any] ?? [:]
            if boolValue(opts["v2ray-http-upgrade"] ?? opts["v2ray_http_upgrade"]) == true {
                // Clash Meta 常用 network: ws + ws-opts.v2ray-http-upgrade: true 表示 HTTPUpgrade
                var transport: [String: Any] = ["type": "httpupgrade"]
                transport["path"] = nonEmptyString(opts["path"] ?? clash["ws-path"] ?? clash["path"]) ?? "/"
                var headers = wsHeaders(opts: opts, clash: clash)
                if let host = headers.removeValue(forKey: "Host") ?? headers.removeValue(forKey: "host") ?? wsHost(opts: opts, clash: clash) {
                    transport["host"] = host
                }
                if !headers.isEmpty { transport["headers"] = headers }
                node["transport"] = transport
            } else {
                var transport: [String: Any] = ["type": "ws"]
                transport["path"] = nonEmptyString(opts["path"] ?? clash["ws-path"] ?? clash["path"]) ?? "/"
                let headers = wsHeaders(opts: opts, clash: clash)
                if !headers.isEmpty { transport["headers"] = headers }
                if let maxEarly = intValue(opts["max-early-data"] ?? opts["max_early_data"]) {
                    transport["max_early_data"] = maxEarly
                }
                if let edh = nonEmptyString(opts["early-data-header-name"] ?? opts["early_data_header_name"]) {
                    transport["early_data_header_name"] = edh
                }
                node["transport"] = transport
            }
        case "httpupgrade":
            let opts = clash["httpupgrade-opts"] as? [String: Any] ?? clash["ws-opts"] as? [String: Any] ?? [:]
            var transport: [String: Any] = ["type": "httpupgrade"]
            transport["path"] = nonEmptyString(opts["path"] ?? clash["path"]) ?? "/"
            var headers = wsHeaders(opts: opts, clash: clash)
            if let host = headers.removeValue(forKey: "Host") ?? headers.removeValue(forKey: "host") ?? wsHost(opts: opts, clash: clash) {
                transport["host"] = host
            }
            if !headers.isEmpty { transport["headers"] = headers }
            node["transport"] = transport
        case "h2", "http":
            let opts = clash["h2-opts"] as? [String: Any] ?? clash["http-opts"] as? [String: Any] ?? [:]
            var transport: [String: Any] = ["type": "http"]
            if let hosts = opts["host"] as? [Any] {
                let arr = hosts.compactMap { $0 as? String }.filter { !$0.isEmpty }
                if !arr.isEmpty { transport["host"] = arr }
            } else if let host = nonEmptyString(opts["host"] ?? clash["host"]) {
                transport["host"] = [host]
            }
            if let path = firstNonEmptyString(opts["path"]) {
                transport["path"] = path
            }
            if let method = nonEmptyString(opts["method"]) {
                transport["method"] = method
            }
            if let headers = stringHeaders(opts["headers"]), !headers.isEmpty {
                transport["headers"] = headers
            }
            node["transport"] = transport
        case "grpc":
            let opts = clash["grpc-opts"] as? [String: Any] ?? [:]
            let svc = opts["grpc-service-name"] as? String ?? clash["grpc-service-name"] as? String ?? clash["grpc-service"] as? String ?? ""
            var transport: [String: Any] = ["type": "grpc", "service_name": svc]
            if let idle = formatDurationSeconds(opts["idle-timeout"] ?? opts["idle_timeout"]) {
                transport["idle_timeout"] = idle
            }
            if let ping = formatDurationSeconds(opts["ping-timeout"] ?? opts["ping_timeout"]) {
                transport["ping_timeout"] = ping
            }
            if boolValue(opts["permit-without-stream"] ?? opts["permit_without_stream"]) == true {
                transport["permit_without_stream"] = true
            }
            node["transport"] = transport
        default: break
        }

        // Multiplex（smux）—— 只对流式(TCP)协议；hy2/tuic 是 QUIC 原生复用；VLESS Vision 禁止同时开 multiplex。
        let muxCapable: Set<String> = ["vmess", "vless", "trojan", "shadowsocks"]
        let isVlessVision = sbType == "vless" && ((node["flow"] as? String)?.lowercased().contains("vision") == true)
        if muxCapable.contains(sbType), !isVlessVision,
           let smux = clash["smux"] as? [String: Any],
           boolValue(smux["enabled"]) == true {
            var mux: [String: Any] = ["enabled": true]
            if let proto = nonEmptyString(smux["protocol"]) { mux["protocol"] = proto }
            if let v = intValue(smux["max-connections"] ?? smux["max_connections"]) { mux["max_connections"] = v }
            if let v = intValue(smux["min-streams"] ?? smux["min_streams"]) { mux["min_streams"] = v }
            if let v = intValue(smux["max-streams"] ?? smux["max_streams"]) { mux["max_streams"] = v }
            if boolValue(smux["padding"]) == true { mux["padding"] = true }
            if boolValue(smux["only-tcp"] ?? smux["only_tcp"]) == true { mux["only_tcp"] = true }
            if let brutal = smux["brutal-opts"] as? [String: Any] ?? smux["brutal"] as? [String: Any],
               boolValue(brutal["enabled"]) == true {
                var b: [String: Any] = ["enabled": true]
                if let up = parseMbpsValue(brutal["up"]) { b["up_mbps"] = up }
                if let down = parseMbpsValue(brutal["down"]) { b["down_mbps"] = down }
                mux["brutal"] = b
            }
            node["multiplex"] = mux
        }

        return node
    }

    // MARK: - Minimal YAML parser (Clash subset)

    /// Parse a YAML document into nested [String:Any] / [Any] / scalars. Handles the
    /// Clash subset we care about: block mappings, block sequences (incl. compact
    /// `- key: val`), flow mappings `{a: b}`, flow sequences `[a, b]`, and quoted /
    /// unquoted scalars. Zero-dependency (no Yams) so the build never needs network.
    private final class YAMLParseBudget {
        private var nodes = 0

        func visit(depth: Int) throws {
            guard depth <= SecurityLimits.yamlMaxDepth else {
                throw SecurityLimitError.yamlTooDeep(limit: SecurityLimits.yamlMaxDepth)
            }
            try consume()
        }

        func consume() throws {
            nodes += 1
            guard nodes <= SecurityLimits.yamlMaxNodes else {
                throw SecurityLimitError.yamlTooComplex(limit: SecurityLimits.yamlMaxNodes)
            }
        }
    }

    static func parseYAMLDocument(_ text: String) throws -> Any? {
        guard text.utf8.count <= SecurityLimits.subscriptionBytes else {
            throw SecurityLimitError.responseTooLarge(limit: SecurityLimits.subscriptionBytes)
        }
        var lines: [(indent: Int, content: String)] = []
        for raw in text.components(separatedBy: .newlines) {
            guard raw.utf8.count <= SecurityLimits.yamlMaxLineBytes else {
                throw SecurityLimitError.yamlLineTooLong(limit: SecurityLimits.yamlMaxLineBytes)
            }
            let noComment = stripYAMLComment(raw)
            if noComment.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let indent = noComment.prefix { $0 == " " }.count
            lines.append((indent, String(noComment.drop { $0 == " " })))
            guard lines.count <= SecurityLimits.yamlMaxNodes else {
                throw SecurityLimitError.yamlTooComplex(limit: SecurityLimits.yamlMaxNodes)
            }
        }
        guard !lines.isEmpty else { return nil }
        var i = 0
        return try parseYAMLBlock(lines, &i, parentIndent: -1, depth: 0, budget: YAMLParseBudget())
    }

    private static func stripYAMLComment(_ line: String) -> String {
        var inS = false, inD = false
        var out = ""
        var prev: Character = " "
        for ch in line {
            if ch == "'" && !inD { inS.toggle() }
            else if ch == "\"" && !inS { inD.toggle() }
            else if ch == "#" && !inS && !inD && (prev == " " || out.isEmpty) { break }
            out.append(ch)
            prev = ch
        }
        return out
    }

    private static func parseYAMLBlock(
        _ lines: [(indent: Int, content: String)],
        _ i: inout Int,
        parentIndent: Int,
        depth: Int,
        budget: YAMLParseBudget
    ) throws -> Any {
        try budget.visit(depth: depth)
        guard i < lines.count, lines[i].indent > parentIndent else { return [String: Any]() }
        let base = lines[i].indent
        let first = lines[i].content

        // A whole node that is a flow value.
        if first.hasPrefix("{") || first.hasPrefix("[") {
            let v = try parseFlow(first, depth: depth, budget: budget); i += 1; return v
        }

        // Sequence
        if first == "-" || first.hasPrefix("- ") {
            var arr: [Any] = []
            while i < lines.count, lines[i].indent == base,
                  (lines[i].content == "-" || lines[i].content.hasPrefix("- ")) {
                let head = lines[i].content == "-" ? "" : String(lines[i].content.dropFirst(2))
                // Collect this item's sub-lines: the head (at virtual indent base+2)
                // plus all following deeper lines, then recurse.
                var sub: [(indent: Int, content: String)] = []
                if !head.isEmpty { sub.append((base + 2, head)) }
                i += 1
                while i < lines.count, lines[i].indent > base {
                    sub.append(lines[i]); i += 1
                }
                if sub.isEmpty {
                    try budget.consume()
                    arr.append("")
                } else {
                    var j = 0
                    arr.append(try parseYAMLBlock(sub, &j, parentIndent: base + 1, depth: depth + 1, budget: budget))
                }
            }
            return arr
        }

        // Scalar block (e.g. sequence item like `- h2` or `- /stream`)
        if topLevelColonIndex(first) == nil {
            try budget.consume()
            i += 1
            return parseScalar(first)
        }

        // Mapping
        var map: [String: Any] = [:]
        while i < lines.count, lines[i].indent == base {
            let line = lines[i].content
            guard let colon = topLevelColonIndex(line) else { i += 1; continue }
            let key = unquoteYAML(String(line[..<colon]).trimmingCharacters(in: .whitespaces))
            let rest = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            i += 1
            if rest.isEmpty {
                if i < lines.count,
                   (lines[i].indent > base || (lines[i].indent == base && (lines[i].content == "-" || lines[i].content.hasPrefix("- ")))) {
                    let childParentIndent = lines[i].indent == base ? base - 1 : base
                    map[key] = try parseYAMLBlock(lines, &i, parentIndent: childParentIndent, depth: depth + 1, budget: budget)
                } else {
                    try budget.consume()
                    map[key] = ""
                }
            } else if rest.hasPrefix("{") || rest.hasPrefix("[") {
                map[key] = try parseFlow(rest, depth: depth + 1, budget: budget)
            } else {
                try budget.consume()
                map[key] = parseScalar(rest)
            }
        }
        return map
    }

    /// Index of the first top-level `:` (followed by space or EOL), ignoring colons
    /// inside quotes or `{}`/`[]`.
    private static func topLevelColonIndex(_ s: String) -> String.Index? {
        var inS = false, inD = false, depth = 0
        var idx = s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            if ch == "'" && !inD { inS.toggle() }
            else if ch == "\"" && !inS { inD.toggle() }
            else if !inS && !inD {
                if ch == "{" || ch == "[" { depth += 1 }
                else if ch == "}" || ch == "]" { depth -= 1 }
                else if ch == ":" && depth == 0 {
                    let next = s.index(after: idx)
                    if next == s.endIndex || s[next] == " " { return idx }
                }
            }
            idx = s.index(after: idx)
        }
        return nil
    }

    /// Parse a flow scalar/sequence/mapping (`{...}` / `[...]` / bare scalar).
    private static func parseFlow(_ raw: String, depth: Int, budget: YAMLParseBudget) throws -> Any {
        try budget.visit(depth: depth)
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("{") && s.hasSuffix("}") {
            var map: [String: Any] = [:]
            for part in splitTopLevel(String(s.dropFirst().dropLast())) {
                guard let colon = topLevelColonIndex(part) ?? part.firstIndex(of: ":") else { continue }
                let key = unquoteYAML(String(part[..<colon]).trimmingCharacters(in: .whitespaces))
                let val = String(part[part.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if key.isEmpty { continue }
                if val.hasPrefix("{") || val.hasPrefix("[") {
                    map[key] = try parseFlow(val, depth: depth + 1, budget: budget)
                } else {
                    try budget.consume()
                    map[key] = parseScalar(val)
                }
            }
            return map
        }
        if s.hasPrefix("[") && s.hasSuffix("]") {
            return try splitTopLevel(String(s.dropFirst().dropLast())).map { p -> Any in
                let t = p.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("{") || t.hasPrefix("[") {
                    return try parseFlow(t, depth: depth + 1, budget: budget)
                }
                try budget.consume()
                return parseScalar(t)
            }
        }
        return parseScalar(s)
    }

    /// Split a flow body on top-level commas (ignoring nested brackets/quotes).
    private static func splitTopLevel(_ s: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var inS = false, inD = false, depth = 0
        for ch in s {
            if ch == "'" && !inD { inS.toggle(); cur.append(ch) }
            else if ch == "\"" && !inS { inD.toggle(); cur.append(ch) }
            else if !inS && !inD && (ch == "{" || ch == "[") { depth += 1; cur.append(ch) }
            else if !inS && !inD && (ch == "}" || ch == "]") { depth -= 1; cur.append(ch) }
            else if ch == "," && !inS && !inD && depth == 0 {
                parts.append(cur); cur = ""
            } else { cur.append(ch) }
        }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(cur) }
        return parts
    }

    private static func parseScalar(_ raw: String) -> Any {
        let s = unquoteYAML(raw.trimmingCharacters(in: .whitespaces))
        let lower = s.lowercased()
        if lower == "true" { return true }
        if lower == "false" { return false }
        if lower == "null" || lower == "~" { return "" }
        if let n = Int(s) { return n }
        return s
    }

    private static func appendBoundedProxy(_ proxy: [String: Any], to proxies: inout [[String: Any]]) throws {
        guard proxies.count < SecurityLimits.maxProxyNodes else {
            throw SecurityLimitError.tooManyProxyNodes(limit: SecurityLimits.maxProxyNodes)
        }
        proxies.append(proxy)
    }

    private static func unquoteYAML(_ s: String) -> String {
        if s.count >= 2 {
            if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
                return String(s.dropFirst().dropLast())
            }
        }
        return s
    }

    // MARK: - Helpers

    private static func decodeBase64(_ text: String) -> String? {
        var s = text.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = s.count % 4
        if padding > 0 {
            s += String(repeating: "=", count: 4 - padding)
        }
        guard let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Normalize an ALPN value (array, comma string, or bracketed string) to [String].
    private static func parseAlpn(_ value: Any?) -> [String]? {
        if let arr = value as? [Any] {
            let s = arr.compactMap { $0 as? String }.filter { !$0.isEmpty }
            return s.isEmpty ? nil : s
        }
        if let str = value as? String, !str.isEmpty {
            let cleaned = str.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            let parts = cleaned.components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts
        }
        return nil
    }

    private static func skippedTypeLabel(for clash: [String: Any]) -> String {
        let rawType = ((clash["type"] as? String) ?? "unknown").lowercased()
        if let network = (clash["network"] as? String)?.lowercased(),
           ["xhttp", "splithttp"].contains(network) {
            return network
        }
        if (rawType == "ss" || rawType == "shadowsocks"),
           let plugin = nonEmptyString(clash["plugin"])?.lowercased(),
           !["obfs", "obfs-local", "simple-obfs", "v2ray-plugin"].contains(plugin) {
            return "ss+\(plugin)"
        }
        return rawType
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func firstNonEmptyString(_ value: Any?) -> String? {
        if let str = nonEmptyString(value) { return str }
        if let arr = value as? [Any] {
            for item in arr {
                if let str = nonEmptyString(item) { return str }
            }
        }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let s = value as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func isLikelyUtlsFingerprint(_ value: String) -> Bool {
        let lower = value.lowercased()
        let known: Set<String> = [
            "chrome", "firefox", "safari", "ios", "android", "edge", "360", "qq", "random", "randomized"
        ]
        if known.contains(lower) { return true }
        // Reject hex certificate pinning digests (e.g. SHA256 64-hex or colon-separated hex).
        let stripped = lower.replacingOccurrences(of: ":", with: "")
        if stripped.count >= 32, stripped.allSatisfy({ $0.isHexDigit }) {
            return false
        }
        return false
    }

    private static func stringHeaders(_ value: Any?) -> [String: String]? {
        guard let dict = value as? [String: Any] else { return nil }
        var out: [String: String] = [:]
        for (k, v) in dict {
            let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if let s = v as? String, !s.isEmpty {
                out[key] = s
            } else if let arr = v as? [Any], let first = arr.compactMap({ $0 as? String }).first, !first.isEmpty {
                out[key] = first
            }
        }
        return out.isEmpty ? nil : out
    }

    /// Resolve all ws/httpupgrade headers from nested or flat Clash fields.
    private static func wsHeaders(opts: [String: Any], clash: [String: Any]) -> [String: String] {
        var headers = stringHeaders(opts["headers"]) ?? stringHeaders(clash["ws-headers"]) ?? [:]
        let hasHost = headers.keys.contains { $0.lowercased() == "host" }
        if !hasHost, let host = wsHost(opts: opts, clash: clash) {
            headers["Host"] = host
        }
        return headers
    }

    /// Resolve the ws/httpupgrade Host header from nested or flat Clash fields.
    private static func wsHost(opts: [String: Any], clash: [String: Any]) -> String? {
        if let headers = opts["headers"] as? [String: Any],
           let h = (headers["Host"] as? String ?? headers["host"] as? String), !h.isEmpty { return h }
        if let headers = clash["ws-headers"] as? [String: Any],
           let h = (headers["Host"] as? String ?? headers["host"] as? String), !h.isEmpty { return h }
        if let host = clash["host"] as? String, !host.isEmpty { return host }
        if let headersStr = clash["headers"] as? String, let h = extractHostFromInlineMap(headersStr) { return h }
        return nil
    }

    private static func extractHostFromInlineMap(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "{} "))
        let pairs = trimmed.components(separatedBy: ",")
        for pair in pairs {
            let kv = pair.components(separatedBy: ":")
            if kv.count >= 2 {
                let key = kv[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
                if key.lowercased() == "host" {
                    return kv[1...].joined(separator: ":").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
                }
            }
        }
        return nil
    }

    private static func buildShadowsocksObfsOpts(_ raw: Any?) -> String? {
        if let str = nonEmptyString(raw) { return str }
        guard let opts = raw as? [String: Any] else { return nil }
        var parts: [String] = []
        if let mode = nonEmptyString(opts["mode"]) { parts.append("obfs=\(mode)") }
        if let host = nonEmptyString(opts["host"]) { parts.append("obfs-host=\(host)") }
        if let path = nonEmptyString(opts["path"]) { parts.append("obfs-uri=\(path)") }
        return parts.isEmpty ? nil : parts.joined(separator: ";")
    }

    private static func buildShadowsocksV2rayPluginOpts(_ raw: Any?) -> String? {
        if let str = nonEmptyString(raw) { return str }
        guard let opts = raw as? [String: Any] else { return nil }
        var parts: [String] = []
        let mode = nonEmptyString(opts["mode"]) ?? "websocket"
        parts.append("mode=\(mode)")
        if boolValue(opts["tls"]) == true { parts.append("tls") }
        if let host = nonEmptyString(opts["host"]) { parts.append("host=\(host)") }
        if let path = nonEmptyString(opts["path"]) { parts.append("path=\(path)") }
        if let mux = boolValue(opts["mux"]) { parts.append("mux=\(mux ? 1 : 0)") }
        if boolValue(opts["skip-cert-verify"]) == true { parts.append("insecure") }
        return parts.isEmpty ? nil : parts.joined(separator: ";")
    }

    /// Convert Clash port hopping syntax (e.g. "20000-30000,40000" or ["20000-30000"])
    /// into sing-box `server_ports` array (e.g. ["20000:30000", "40000:40000"]).
    private static func parsePortHoppingRanges(_ raw: Any?) -> [String]? {
        var tokens: [String] = []
        if let s = nonEmptyString(raw) {
            tokens = s.components(separatedBy: CharacterSet(charactersIn: ",/")).map { $0.trimmingCharacters(in: .whitespaces) }
        } else if let arr = raw as? [Any] {
            for item in arr {
                if let s = nonEmptyString(item) {
                    tokens.append(contentsOf: s.components(separatedBy: CharacterSet(charactersIn: ",/")).map { $0.trimmingCharacters(in: .whitespaces) })
                } else if let n = item as? Int {
                    tokens.append("\(n)")
                }
            }
        }
        var ranges: [String] = []
        for token in tokens where !token.isEmpty {
            if token.contains(":") {
                ranges.append(token)
            } else if token.contains("-") {
                let parts = token.split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]), a > 0, b >= a {
                    ranges.append("\(a):\(b)")
                }
            } else if let p = Int(token), p > 0 {
                ranges.append("\(p):\(p)")
            }
        }
        return ranges.isEmpty ? nil : ranges
    }

    private static func formatDurationSeconds(_ raw: Any?) -> String? {
        if let n = raw as? Int, n > 0 { return "\(n)s" }
        if let s = nonEmptyString(raw) {
            if let n = Int(s), n > 0 { return "\(n)s" }
            return s
        }
        return nil
    }

    private static func formatDurationMilliseconds(_ raw: Any?) -> String? {
        if let n = raw as? Int, n > 0 {
            return n % 1000 == 0 ? "\(n / 1000)s" : "\(n)ms"
        }
        if let s = nonEmptyString(raw) {
            if let n = Int(s), n > 0 {
                return n % 1000 == 0 ? "\(n / 1000)s" : "\(n)ms"
            }
            return s
        }
        return nil
    }

    private static func parseMbpsValue(_ raw: Any?) -> Int? {
        if let n = raw as? Int { return n }
        if let d = raw as? Double { return Int(d.rounded()) }
        if let s = raw as? String { return parseMbps(s) }
        return nil
    }

    private static func parseMbps(_ text: String) -> Int? {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isGbps = lower.contains("gbps") || (lower.hasSuffix("g") && !lower.contains("mbps"))
        let cleaned = lower
            .replacingOccurrences(of: "gbps", with: "")
            .replacingOccurrences(of: "mbps", with: "")
            .replacingOccurrences(of: "g", with: "")
            .replacingOccurrences(of: "m", with: "")
            .trimmingCharacters(in: .whitespaces)
        if let n = Double(cleaned) {
            return Int((isGbps ? n * 1000 : n).rounded())
        }
        return nil
    }
}

// Extension point in the main subscription parser
extension SubscriptionImporter {
    struct ExtractionSummary {
        var nodes: [[String: Any]]
        var format: SubscriptionFormat
        /// 转换时按类型计数被丢弃的"非 sing-box 兼容"节点
        /// （目前仅 Clash YAML 路径会填充——sing-box JSON 路径未做协议白名单）。
        var skippedTypes: [String: Int]

        var skippedTotal: Int { skippedTypes.values.reduce(0, +) }

        /// "mieru 2, xhttp 1" 这种紧凑文案，用于日志/Toast。
        var skippedTypesDescription: String {
            skippedTypes
                .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .map { "\($0.key) \($0.value)" }
                .joined(separator: ", ")
        }
    }

    static func extractNodesFromAnyFormat(_ text: String) throws -> [[String: Any]] {
        try extractWithSummary(text).nodes
    }

    static func extractWithSummary(_ text: String) throws -> ExtractionSummary {
        guard text.utf8.count <= SecurityLimits.subscriptionBytes else {
            throw SecurityLimitError.responseTooLarge(limit: SecurityLimits.subscriptionBytes)
        }
        let format = SubscriptionFormatParser.detectFormat(text)
        switch format {
        case .singBoxJSON:
            // sing-box JSON 路径目前不主动过滤协议（透传给 Core，由 Core 校验失败时报错）。
            let nodes = try extractNodes(from: text)
            guard nodes.count <= SecurityLimits.maxProxyNodes else {
                throw SecurityLimitError.tooManyProxyNodes(limit: SecurityLimits.maxProxyNodes)
            }
            return ExtractionSummary(nodes: nodes, format: format, skippedTypes: [:])
        case .clashYAML:
            let result = try SubscriptionFormatParser.parseClashProxiesWithSummary(text)
            return ExtractionSummary(nodes: result.proxies, format: format, skippedTypes: result.skippedTypes)
        case .unknown:
            throw NSError.user("无法识别订阅格式。支持：\n• sing-box JSON（Xboard 面板模板输出）\n• Clash YAML（机场通用订阅格式）\n\n当前内容预览：\(text.prefix(300))")
        }
    }
}
