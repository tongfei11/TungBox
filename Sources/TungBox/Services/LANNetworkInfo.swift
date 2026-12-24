import Darwin
import Foundation
import SystemConfiguration

enum LANFirewallState: Equatable, Sendable {
    case disabled
    case enabled
    case blockAll

    var warningTitle: String? {
        switch self {
        case .disabled: return nil
        case .enabled: return "macOS 防火墙已开启"
        case .blockAll: return "macOS 防火墙正在阻止所有传入连接"
        }
    }

    var warningSubtitle: String? {
        switch self {
        case .disabled: return nil
        case .enabled: return "如局域网设备连不上，请在系统防火墙设置中允许 sing-box / TungBox 接收传入连接"
        case .blockAll: return "当前系统防火墙会拦截所有局域网设备接入，请前往系统设置关闭「阻止所有传入连接」"
        }
    }
}

struct LANPortConflict: Equatable, Sendable {
    let processName: String
    let pid: Int
    let address: String

    var summary: String {
        "\(processName) (PID \(pid)) 正占用 \(address)"
    }
}

struct LANInterfaceAddress: Equatable, Sendable {
    let interface: String
    let displayName: String
    let ip: String
    let isPrimary: Bool
}

enum LANNetworkInfo {
    /// Enumerates active non-loopback IPv4 addresses on physical interfaces (`en*`, `bridge*`),
    /// ordering the default route interface first.
    static func activeLANAddresses(primaryInterface: String? = TunServiceManager.defaultNetworkInterface()) -> [LANInterfaceAddress] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else { return [] }
        defer { freeifaddrs(ifaddrPointer) }

        let interfaceNames = systemInterfaceDisplayNames()
        var results: [LANInterfaceAddress] = []
        var seen = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: current.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let ip = decodeNullTerminatedUTF8(hostBuffer)
            guard !ip.isEmpty, !ip.hasPrefix("169.254."), seen.insert("\(name):\(ip)").inserted else { continue }
            results.append(LANInterfaceAddress(
                interface: name,
                displayName: interfaceNames[name] ?? fallbackDisplayName(for: name),
                ip: ip,
                isPrimary: primaryInterface == name
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.isPrimary != rhs.isPrimary { return lhs.isPrimary }
            if lhs.interface != rhs.interface { return lhs.interface < rhs.interface }
            return lhs.ip < rhs.ip
        }
    }

    static func systemInterfaceDisplayNames() -> [String: String] {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [:] }
        var result: [String: String] = [:]
        for iface in interfaces {
            guard let bsdName = SCNetworkInterfaceGetBSDName(iface) as String? else { continue }
            let type = SCNetworkInterfaceGetInterfaceType(iface) as String?
            let localized = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?
            result[bsdName] = humanReadableInterfaceName(bsdName: bsdName, interfaceType: type, localizedName: localized)
        }
        return result
    }

    static func humanReadableInterfaceName(
        bsdName: String,
        interfaceType: String?,
        localizedName: String?
    ) -> String {
        let lowerName = (localizedName ?? "").lowercased()
        if interfaceType == (kSCNetworkInterfaceTypeIEEE80211 as String)
            || lowerName.contains("wi-fi")
            || lowerName.contains("wifi")
            || lowerName.contains("airport") {
            return "Wi-Fi"
        }
        if bsdName.hasPrefix("bridge") || lowerName.contains("bridge") || lowerName.contains("网桥") {
            return "网桥"
        }
        if lowerName.contains("usb") {
            return "USB 有线"
        }
        if lowerName.contains("thunderbolt") || lowerName.contains("雷雳") {
            return "雷雳有线"
        }
        if interfaceType == (kSCNetworkInterfaceTypeEthernet as String)
            || lowerName.contains("ethernet")
            || lowerName.contains("lan")
            || lowerName.contains("以太网") {
            return "有线网络"
        }
        return fallbackDisplayName(for: bsdName)
    }

    private static func fallbackDisplayName(for bsdName: String) -> String {
        if bsdName.hasPrefix("bridge") { return "网桥" }
        return "有线网络"
    }

    /// Returns all IPv4/IPv6 addresses assigned to the local host for self-traffic filtering.
    static func allLocalIPAddresses() -> Set<String> {
        var ips: Set<String> = ["127.0.0.1", "::1"]
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else { return ips }
        defer { freeifaddrs(ifaddrPointer) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr else { continue }
            let family = addr.pointee.sa_family
            guard family == UInt8(AF_INET) || family == UInt8(AF_INET6) else { continue }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let raw = decodeNullTerminatedUTF8(hostBuffer)
            let stripped = raw.split(separator: "%").first.map(String.init) ?? raw
            if !stripped.isEmpty { ips.insert(stripped) }
        }
        return ips
    }

    /// Reads the macOS ARP table (`arp -an`) into an `ip -> mac` dictionary.
    static func readARPTable() -> [String: String] {
        let output = TunServiceManager.runProcessAndGetOutput("/usr/sbin/arp", args: ["-an"], timeout: 2.0)
        return parseARPTable(output)
    }

    /// Parses lines like `? (192.168.1.55) at aa:bb:cc:dd:ee:ff on en0 ifscope [ethernet]`.
    static func parseARPTable(_ output: String) -> [String: String] {
        var table: [String: String] = [:]
        for line in output.components(separatedBy: .newlines) {
            guard let open = line.firstIndex(of: "("),
                  let close = line.firstIndex(of: ")"),
                  open < close else { continue }
            let ip = String(line[line.index(after: open)..<close])
            guard !ip.isEmpty else { continue }

            let remainder = line[line.index(after: close)...]
            guard let atRange = remainder.range(of: " at ") else { continue }
            let afterAt = remainder[atRange.upperBound...]
            guard let macToken = afterAt.split(separator: " ").first.map(String.init) else { continue }
            let normalized = normalizeMAC(macToken)
            guard !normalized.isEmpty else { continue }
            table[ip] = normalized
        }
        return table
    }

    static func normalizeMAC(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lowered != "(incomplete)", lowered != "ff:ff:ff:ff:ff:ff" else { return "" }
        let parts = lowered.split(separator: ":")
        guard parts.count == 6 else { return "" }
        var normalizedParts: [String] = []
        for part in parts {
            guard part.count == 1 || part.count == 2,
                  part.allSatisfy({ $0.isHexDigit }) else { return "" }
            normalizedParts.append(part.count == 1 ? "0\(part)" : String(part))
        }
        return normalizedParts.joined(separator: ":")
    }

    /// Resolves a hostname for an IPv4 address via reverse DNS / mDNS first, then falls back
    /// to NetBIOS (`smbutil status`) for Windows laptops/PCs on the LAN.
    static func resolveHostname(forIP ip: String) -> String? {
        if let dnsHost = resolveReverseDNSHostname(forIP: ip) {
            return dnsHost
        }
        let smbOutput = TunServiceManager.runProcessAndGetOutput("/usr/bin/smbutil", args: ["status", ip], timeout: 1.5)
        return parseSMBUtilHostname(smbOutput)
    }

    static func parseSMBUtilHostname(_ output: String) -> String? {
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("server:") else { continue }
            let name = trimmed.dropFirst("server:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                return name
            }
        }
        return nil
    }

    private static func resolveReverseDNSHostname(forIP ip: String) -> String? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }

        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getnameinfo(
                    sockPtr,
                    socklen_t(MemoryLayout<sockaddr_in>.size),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NAMEREQD
                )
            }
        }
        guard result == 0 else { return nil }
        let host = decodeNullTerminatedUTF8(hostBuffer).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host != ip else { return nil }
        return host
    }

    /// Checks macOS Application Firewall global state without requiring root privileges.
    static func checkFirewallState() -> LANFirewallState {
        let output = TunServiceManager.runProcessAndGetOutput(
            "/usr/libexec/ApplicationFirewall/socketfilterfw",
            args: ["--getglobalstate"],
            timeout: 2.0
        )
        return parseFirewallState(output)
    }

    static func parseFirewallState(_ output: String) -> LANFirewallState {
        let lower = output.lowercased()
        if lower.contains("state = 2") || lower.contains("block all incoming") {
            return .blockAll
        }
        if lower.contains("state = 1") || lower.contains("firewall is enabled") {
            return .enabled
        }
        return .disabled
    }

    /// Checks whether a non-TungBox process is listening on the given TCP port.
    static func detectTCPPortConflict(port: Int) -> LANPortConflict? {
        let output = TunServiceManager.runProcessAndGetOutput(
            "/usr/sbin/lsof",
            args: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"],
            timeout: 2.0
        )
        return parsePortConflict(lsofOutput: output, port: port)
    }

    /// Checks whether a non-TungBox process is currently bound to UDP/TCP port 53.
    static func detectPort53Conflict() -> LANPortConflict? {
        let output = TunServiceManager.runProcessAndGetOutput("/usr/sbin/lsof", args: ["-nP", "-i", ":53"], timeout: 2.0)
        return parsePort53Conflict(lsofOutput: output)
    }

    static func parsePort53Conflict(lsofOutput: String) -> LANPortConflict? {
        parsePortConflict(lsofOutput: lsofOutput, port: 53)
    }

    static func parsePortConflict(lsofOutput: String, port: Int) -> LANPortConflict? {
        let portToken = ":\(port)"
        for rawLine in lsofOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("COMMAND") else { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 9 else { continue }
            let command = fields[0]
            guard let pid = Int(fields[1]) else { continue }
            // Ignore TungBox's own sing-box process.
            if command.lowercased().contains("sing-box") { continue }
            let nameField = fields[8...].joined(separator: " ")
            // Match listening TCP or bound UDP sockets (ignore outbound connections like ->8.8.8.8:53).
            if nameField.contains("->") { continue }
            let matchesPort = nameField.contains("\(portToken) ")
                || nameField.hasSuffix(portToken)
                || nameField.contains("\(portToken)(")
            guard matchesPort else { continue }
            let addr = fields[8]
            return LANPortConflict(processName: command, pid: pid, address: addr)
        }
        return nil
    }

    private static func decodeNullTerminatedUTF8(_ buffer: [CChar]) -> String {
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        let bytes = buffer[..<end].map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
