import Foundation

/// Identifies the active physical egress interface and network parameters bound into TUN.
struct TunPhysicalNetworkSignature: Equatable, Sendable {
    let interface: String
    let ipv4Address: String?
    let gateway: String?
    let supportsIPv6: Bool?
}

/// Candidate primary physical route extracted from macOS routing / dynamic-store state.
struct TunPhysicalRouteCandidate: Equatable, Sendable {
    let interface: String
    let gateway: String?
}

/// Pure, subprocess-free helpers for physical interface filtering, primary route selection,
/// and SCDynamicStore key filtering.
enum TunPhysicalRouteSelector {
    struct NetstatDefaultRoute: Equatable, Sendable {
        let interface: String
        let gateway: String?
        let isScoped: Bool
    }

    private static let blockedInterfacePrefixes = [
        "utun", "lo", "bridge", "awdl", "llw", "gif", "stf",
        "p2p", "feth", "vmnet", "vmenet", "vboxnet", "tap", "tun"
    ]

    static func isVirtualOrSpecialInterface(_ interface: String) -> Bool {
        guard !interface.isEmpty else { return true }
        return blockedInterfacePrefixes.contains { interface.hasPrefix($0) }
    }

    static func isUsablePhysicalIfconfig(_ ifconfig: String) -> Bool {
        ifconfig.contains("status: active")
            && ifconfig.contains("inet ")
            && !ifconfig.contains("inet 169.254.")
    }

    static func firstIPv4Address(in ifconfig: String) -> String? {
        for line in ifconfig.components(separatedBy: .newlines) {
            let parts = line.trimmingCharacters(in: .whitespaces)
                .components(separatedBy: .whitespaces)
            if let index = parts.firstIndex(of: "inet"), parts.indices.contains(index + 1) {
                return parts[index + 1]
            }
        }
        return nil
    }

    static func parseDefaultRouteOutput(_ routeOutput: String) -> TunPhysicalRouteCandidate? {
        var interface: String?
        var gateway: String?
        for line in routeOutput.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("interface:") {
                let value = trimmed.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    interface = value
                }
            } else if trimmed.hasPrefix("gateway:") {
                let value = trimmed.dropFirst("gateway:".count).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    gateway = value
                }
            }
        }
        guard let interface else { return nil }
        return TunPhysicalRouteCandidate(interface: interface, gateway: gateway)
    }

    static func parseNetstatDefaultRoutes(_ netstatOutput: String) -> [NetstatDefaultRoute] {
        var routes: [NetstatDefaultRoute] = []
        for line in netstatOutput.components(separatedBy: .newlines) {
            let parts = line
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map(String.init)
            guard parts.count >= 4,
                  parts[0] == "default",
                  !parts[1].hasPrefix("link#") else {
                continue
            }
            let gateway = parts[1]
            let flags = parts[2]
            let interface = parts[parts.count - 1]
            routes.append(NetstatDefaultRoute(
                interface: interface,
                gateway: gateway,
                isScoped: flags.contains("I")
            ))
        }
        return routes
    }

    static func selectPrimaryPhysicalRoute(
        dynamicStorePrimary: TunPhysicalRouteCandidate?,
        defaultRoute: TunPhysicalRouteCandidate?,
        netstatOutput: String,
        fallbackInterfaces: [String],
        isUsablePhysical: (String) -> Bool
    ) -> TunPhysicalRouteCandidate? {
        if let primary = dynamicStorePrimary, isUsablePhysical(primary.interface) {
            return primary
        }
        if let route = defaultRoute, isUsablePhysical(route.interface) {
            return route
        }
        let netstatRoutes = parseNetstatDefaultRoutes(netstatOutput)
        if let unscoped = netstatRoutes.first(where: { !$0.isScoped && isUsablePhysical($0.interface) }) {
            return TunPhysicalRouteCandidate(interface: unscoped.interface, gateway: unscoped.gateway)
        }
        if let scoped = netstatRoutes.first(where: { $0.isScoped && isUsablePhysical($0.interface) }) {
            return TunPhysicalRouteCandidate(interface: scoped.interface, gateway: scoped.gateway)
        }
        if let fallback = fallbackInterfaces.first(where: { isUsablePhysical($0) }) {
            return TunPhysicalRouteCandidate(interface: fallback, gateway: nil)
        }
        return nil
    }

    static func shouldNotifyDynamicStoreKeys(_ keys: [String]) -> Bool {
        for key in keys {
            if key == "State:/Network/Global/IPv4" || key == "State:/Network/Global/IPv6" {
                return true
            }
            let prefix = "State:/Network/Interface/"
            guard key.hasPrefix(prefix) else { continue }
            let suffix: String
            if key.hasSuffix("/IPv4") {
                suffix = "/IPv4"
            } else if key.hasSuffix("/IPv6") {
                suffix = "/IPv6"
            } else {
                continue
            }
            let start = key.index(key.startIndex, offsetBy: prefix.count)
            let end = key.index(key.endIndex, offsetBy: -suffix.count)
            guard start < end else { continue }
            let iface = String(key[start..<end])
            guard !iface.isEmpty, !iface.contains("/"), !isVirtualOrSpecialInterface(iface) else {
                continue
            }
            return true
        }
        return false
    }
}

/// Evaluates whether a physical network observation requires reloading TUN or updating baseline state.
enum TunNetworkChangeDecision: Equatable, Sendable {
    case noChange
    case wentOffline
    case recordBaseline(TunPhysicalNetworkSignature)
    case reload(reason: String, target: TunPhysicalNetworkSignature)

    static func evaluate(
        applied: TunPhysicalNetworkSignature?,
        configuredInterface: String?,
        current: TunPhysicalNetworkSignature?,
        observedOffline: Bool
    ) -> TunNetworkChangeDecision {
        guard let current else {
            return .wentOffline
        }
        guard let applied else {
            if observedOffline {
                return .reload(reason: "物理网络恢复（\(current.interface)）", target: current)
            }
            if let configuredInterface, !configuredInterface.isEmpty, configuredInterface != current.interface {
                return .reload(reason: "物理网卡切换（\(configuredInterface) → \(current.interface)）", target: current)
            }
            return .recordBaseline(current)
        }
        if observedOffline {
            return .reload(reason: "物理网络恢复（\(current.interface)）", target: current)
        }
        if current.interface != applied.interface {
            return .reload(reason: "物理网卡切换（\(applied.interface) → \(current.interface)）", target: current)
        }
        if current.ipv4Address != applied.ipv4Address || current.gateway != applied.gateway {
            return .reload(reason: "物理网络地址变化（\(current.interface)）", target: current)
        }
        if let currentIPv6 = current.supportsIPv6, currentIPv6 != applied.supportsIPv6 {
            return .reload(reason: "IPv6 出口状态变化（\(current.interface)）", target: current)
        }
        return .noChange
    }
}
