import Foundation

enum LANDeviceAccessType: String, Codable, Equatable, Sendable {
    case proxy
    case gateway

    var displayName: String {
        switch self {
        case .proxy: return "局域网代理"
        case .gateway: return "局域网网关"
        }
    }

    var shortName: String {
        switch self {
        case .proxy: return "代理"
        case .gateway: return "网关"
        }
    }
}

enum LANDeviceIcon: String, CaseIterable, Codable, Equatable, Sendable {
    case iphone
    case ipad
    case laptop = "laptopcomputer"
    case desktop = "desktopcomputer"
    case console = "gamecontroller"
    case other = "cpu"

    var displayName: String {
        switch self {
        case .iphone: return "手机"
        case .ipad: return "平板"
        case .laptop: return "MacBook / 笔记本"
        case .desktop: return "PC"
        case .console: return "游戏主机"
        case .other: return "其他"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = LANDeviceIcon(rawValue: raw) ?? .other
    }
}

struct LANDeviceRecord: Codable, Equatable, Sendable {
    var ip: String
    var mac: String?
    var customName: String?
    var detectedName: String?
    var detectedIcon: LANDeviceIcon?
    var detectedConfidence: Int?
    var hasCustomIcon: Bool?
    var icon: LANDeviceIcon
    var lastSeenAt: Date
    var lastAccessType: LANDeviceAccessType
    var totalUpload: Int64
    var totalDownload: Int64
}

struct LANDeviceSnapshot: Equatable, Sendable {
    var ip: String
    var mac: String?
    var customName: String?
    var detectedName: String?
    var icon: LANDeviceIcon
    var isOnline: Bool
    var activeConnections: Int
    var accessType: LANDeviceAccessType
    var totalUpload: Int64
    var totalDownload: Int64
    var uploadSpeed: Int
    var downloadSpeed: Int
    var lastSeenAt: Date

    var displayName: String {
        let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !custom.isEmpty { return custom }
        let detected = detectedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !detected.isEmpty { return detected }
        return ip
    }

    var hasReadableName: Bool {
        displayName != ip
    }
}

/// Aggregates non-local LAN client connections into online and offline device views.
final class LANDeviceTracker {
    static let defaultOnlineGraceInterval: TimeInterval = 20
    static let defaultDiscoveryCacheTTL: TimeInterval = 600

    private struct CachedDiscovery {
        let identity: LANDeviceIdentity
        let observedAt: Date
    }

    private var recordsByIP: [String: LANDeviceRecord] = [:]
    private var discoveredIdentitiesByIP: [String: CachedDiscovery] = [:]
    private var activeConnectionsByIP: [String: Int] = [:]
    private var uploadSpeedByIP: [String: Int] = [:]
    private var downloadSpeedByIP: [String: Int] = [:]
    private var previousConnBytes: [String: (ip: String, upload: Int, download: Int)] = [:]
    private var forcedOfflineCutoff: [LANDeviceAccessType: Date] = [:]
    private var lastSampleAt: Date?
    private let onlineGraceInterval: TimeInterval
    private let discoveryCacheTTL: TimeInterval

    init(
        records: [LANDeviceRecord] = [],
        onlineGraceInterval: TimeInterval = defaultOnlineGraceInterval,
        discoveryCacheTTL: TimeInterval = defaultDiscoveryCacheTTL
    ) {
        self.onlineGraceInterval = onlineGraceInterval
        self.discoveryCacheTTL = discoveryCacheTTL
        for record in records {
            recordsByIP[record.ip] = record
        }
        deduplicateOfflineDuplicates()
    }

    var allRecords: [LANDeviceRecord] {
        recordsByIP.values.sorted { $0.lastSeenAt > $1.lastSeenAt }
    }

    /// Updates tracked devices from the latest Clash API snapshot.
    /// Returns true if the persistent record list changed (new device, MAC/identity resolved, or traffic updated).
    @discardableResult
    func update(
        connectionsByPort: [Int: [ConnectionInfo]],
        localIPs: Set<String>,
        arpTable: [String: String],
        now: Date = Date()
    ) -> Bool {
        let elapsed = max(lastSampleAt.map { now.timeIntervalSince($0) } ?? 1.0, 0.5)
        lastSampleAt = now

        var activeCounts: [String: Int] = [:]
        var accessTypeByIP: [String: LANDeviceAccessType] = [:]
        var deltaUploadByIP: [String: Int64] = [:]
        var deltaDownloadByIP: [String: Int64] = [:]
        var destinationsByIP: [String: [String]] = [:]
        var nextConnBytes: [String: (ip: String, upload: Int, download: Int)] = [:]
        var mutated = false

        for (port, list) in connectionsByPort {
            let inferredAccess: LANDeviceAccessType = (port == TungBoxConfig.tunDaemonClashPort) ? .gateway : .proxy
            for conn in list {
                let sourceIP = Self.normalizedSourceIP(conn.source)
                guard Self.isExternalLANClientIP(sourceIP, localIPs: localIPs) else { continue }

                let connKey = "\(port):\(conn.id)"
                let prev = previousConnBytes[connKey]
                let deltaUp: Int64
                let deltaDown: Int64
                if let prev {
                    deltaUp = Int64(SaturatingArithmetic.nonnegativeDifference(conn.upload, prev.upload))
                    deltaDown = Int64(SaturatingArithmetic.nonnegativeDifference(conn.download, prev.download))
                } else {
                    deltaUp = Int64(max(0, conn.upload))
                    deltaDown = Int64(max(0, conn.download))
                }
                nextConnBytes[connKey] = (sourceIP, conn.upload, conn.download)

                activeCounts[sourceIP, default: 0] += 1
                deltaUploadByIP[sourceIP] = SaturatingArithmetic.add(deltaUploadByIP[sourceIP] ?? 0, deltaUp)
                deltaDownloadByIP[sourceIP] = SaturatingArithmetic.add(deltaDownloadByIP[sourceIP] ?? 0, deltaDown)
                if !conn.destination.isEmpty {
                    destinationsByIP[sourceIP, default: []].append(conn.destination)
                }

                let access: LANDeviceAccessType
                if conn.inboundTag == LANSharingConfig.lanProxyInboundTag {
                    access = .proxy
                } else {
                    access = inferredAccess
                }
                accessTypeByIP[sourceIP] = access
            }
        }

        previousConnBytes = nextConnBytes
        activeConnectionsByIP = activeCounts
        uploadSpeedByIP = [:]
        downloadSpeedByIP = [:]

        for (ip, count) in activeCounts where count > 0 {
            let deltaUp = deltaUploadByIP[ip] ?? 0
            let deltaDown = deltaDownloadByIP[ip] ?? 0
            uploadSpeedByIP[ip] = SaturatingArithmetic.rate(bytes: deltaUp, elapsed: elapsed)
            downloadSpeedByIP[ip] = SaturatingArithmetic.rate(bytes: deltaDown, elapsed: elapsed)

            let resolvedMAC = arpTable[ip]
            let access = accessTypeByIP[ip] ?? .proxy
            let existingMAC = recordsByIP[ip]?.mac
            let macChangedToDifferentHardware = Self.isHardwareMACChange(from: existingMAC, to: resolvedMAC)
            if macChangedToDifferentHardware {
                discoveredIdentitiesByIP.removeValue(forKey: ip)
            }
            let passiveInferred = LANDeviceIdentifier.identify(
                domains: destinationsByIP[ip] ?? [],
                mac: resolvedMAC ?? existingMAC
            )
            let cachedDiscovered = validDiscoveredIdentity(forIP: ip, now: now)
            let inferred: LANDeviceIdentity?
            if let cachedDiscovered, let passiveInferred {
                inferred = cachedDiscovered.confidence >= passiveInferred.confidence ? cachedDiscovered : passiveInferred
            } else {
                inferred = cachedDiscovered ?? passiveInferred
            }

            if var existing = recordsByIP[ip] {
                if macChangedToDifferentHardware {
                    clearDetectedIdentity(in: &existing)
                    mutated = true
                }
                if let resolvedMAC, existing.mac != resolvedMAC {
                    existing.mac = resolvedMAC
                    mutated = true
                }
                if existing.lastAccessType != access {
                    existing.lastAccessType = access
                    mutated = true
                }
                if let inferred, applyDetectedIdentity(inferred, to: &existing) {
                    mutated = true
                }
                existing.lastSeenAt = now
                if deltaUp > 0 {
                    existing.totalUpload = SaturatingArithmetic.add(existing.totalUpload, deltaUp)
                    mutated = true
                }
                if deltaDown > 0 {
                    existing.totalDownload = SaturatingArithmetic.add(existing.totalDownload, deltaDown)
                    mutated = true
                }
                recordsByIP[ip] = existing
            } else {
                var record = LANDeviceRecord(
                    ip: ip,
                    mac: resolvedMAC,
                    customName: nil,
                    detectedName: inferred?.name,
                    detectedIcon: inferred?.icon,
                    detectedConfidence: inferred?.confidence,
                    hasCustomIcon: false,
                    icon: inferred?.icon ?? .other,
                    lastSeenAt: now,
                    lastAccessType: access,
                    totalUpload: deltaUp,
                    totalDownload: deltaDown
                )
                if let inferred {
                    _ = applyDetectedIdentity(inferred, to: &record)
                }
                recordsByIP[ip] = record
                mutated = true
            }
            if mergeDuplicateOfflineRecords(into: ip) {
                mutated = true
            }
        }

        return mutated
    }

    @discardableResult
    func updateARPTable(_ arpTable: [String: String]) -> Bool {
        var changed = false
        for (ip, mac) in arpTable {
            guard var record = recordsByIP[ip], record.mac != mac else { continue }
            if Self.isHardwareMACChange(from: record.mac, to: mac) {
                discoveredIdentitiesByIP.removeValue(forKey: ip)
                clearDetectedIdentity(in: &record)
            }
            record.mac = mac
            if let fromMAC = LANDeviceIdentifier.identifyFromMAC(mac) {
                _ = applyDetectedIdentity(fromMAC, to: &record)
            }
            recordsByIP[ip] = record
            _ = mergeDuplicateOfflineRecords(into: ip)
            changed = true
        }
        return changed
    }

    @discardableResult
    func recordDiscoveredIdentity(ip: String, identity: LANDeviceIdentity, now: Date = Date()) -> Bool {
        if let existingCached = validDiscoveredIdentity(forIP: ip, now: now),
           existingCached.confidence > identity.confidence {
            // Keep higher-confidence non-expired cached identity.
        } else {
            discoveredIdentitiesByIP[ip] = CachedDiscovery(identity: identity, observedAt: now)
        }
        guard var record = recordsByIP[ip] else { return false }
        var changed = applyDetectedIdentity(identity, to: &record)
        if changed {
            recordsByIP[ip] = record
        }
        if mergeDuplicateOfflineRecords(into: ip) {
            changed = true
        }
        return changed
    }

    private func validDiscoveredIdentity(forIP ip: String, now: Date) -> LANDeviceIdentity? {
        guard let cached = discoveredIdentitiesByIP[ip] else { return nil }
        if now.timeIntervalSince(cached.observedAt) > discoveryCacheTTL {
            discoveredIdentitiesByIP.removeValue(forKey: ip)
            return nil
        }
        return cached.identity
    }

    private func clearDetectedIdentity(in record: inout LANDeviceRecord) {
        record.detectedName = nil
        record.detectedIcon = nil
        record.detectedConfidence = nil
        if record.hasCustomIcon != true {
            record.icon = .other
        }
    }

    private static func isHardwareMACChange(from oldMAC: String?, to newMAC: String?) -> Bool {
        guard let oldMAC, let newMAC, !oldMAC.isEmpty, !newMAC.isEmpty else { return false }
        guard oldMAC.caseInsensitiveCompare(newMAC) != .orderedSame else { return false }
        return !LANDeviceIdentifier.isRandomizedMAC(oldMAC) && !LANDeviceIdentifier.isRandomizedMAC(newMAC)
    }

    /// Merges stale offline records that match the same physical device (by non-randomized MAC
    /// or unique hostname with confidence >= 100) into `targetIP`, preserving custom metadata and traffic.
    @discardableResult
    private func mergeDuplicateOfflineRecords(into targetIP: String) -> Bool {
        guard var target = recordsByIP[targetIP] else { return false }
        let duplicateIPs = recordsByIP.values.compactMap { candidate -> String? in
            guard candidate.ip != targetIP else { return nil }
            // Never merge another currently-active IP.
            guard (activeConnectionsByIP[candidate.ip] ?? 0) == 0 else { return nil }
            return Self.representsSameDevice(target, candidate) ? candidate.ip : nil
        }
        guard !duplicateIPs.isEmpty else { return false }

        for oldIP in duplicateIPs {
            guard let old = recordsByIP.removeValue(forKey: oldIP) else { continue }
            if (target.customName?.isEmpty ?? true), let oldCustom = old.customName, !oldCustom.isEmpty {
                target.customName = oldCustom
            }
            if target.hasCustomIcon != true, old.hasCustomIcon == true {
                target.icon = old.icon
                target.hasCustomIcon = true
            }
            if target.mac == nil, let oldMAC = old.mac {
                target.mac = oldMAC
            }
            target.totalUpload = SaturatingArithmetic.add(target.totalUpload, old.totalUpload)
            target.totalDownload = SaturatingArithmetic.add(target.totalDownload, old.totalDownload)
            if old.lastSeenAt > target.lastSeenAt {
                target.lastSeenAt = old.lastSeenAt
            }
        }
        recordsByIP[targetIP] = target
        return true
    }

    private func deduplicateOfflineDuplicates() {
        let orderedIPs = recordsByIP.values
            .sorted { $0.lastSeenAt > $1.lastSeenAt }
            .map(\.ip)
        for ip in orderedIPs where recordsByIP[ip] != nil {
            _ = mergeDuplicateOfflineRecords(into: ip)
        }
    }

    private static func representsSameDevice(_ lhs: LANDeviceRecord, _ rhs: LANDeviceRecord) -> Bool {
        // 1. Same non-randomized hardware MAC address.
        if let lmac = lhs.mac, let rmac = rhs.mac,
           !lmac.isEmpty, lmac.caseInsensitiveCompare(rmac) == .orderedSame,
           !LANDeviceIdentifier.isRandomizedMAC(lmac) {
            return true
        }
        // 2. Same unique hostname (Bonjour / SSDP / NetBIOS / reverse DNS, confidence >= 100).
        // Generic domain fingerprints (e.g. "iPhone", "vivo 手机", confidence < 100) are excluded
        // so two distinct phones of the same brand remain separate.
        if (lhs.detectedConfidence ?? 0) >= 100, (rhs.detectedConfidence ?? 0) >= 100,
           let lname = lhs.detectedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           let rname = rhs.detectedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lname.isEmpty, lname.caseInsensitiveCompare(rname) == .orderedSame {
            return true
        }
        return false
    }

    @discardableResult
    func updateResolvedHostname(ip: String, hostname: String, now: Date = Date()) -> Bool {
        guard let identity = LANDeviceIdentifier.identifyFromHostname(hostname) else { return false }
        return recordDiscoveredIdentity(ip: ip, identity: identity, now: now)
    }

    private func applyDetectedIdentity(_ identity: LANDeviceIdentity, to record: inout LANDeviceRecord) -> Bool {
        let currentConfidence = record.detectedConfidence ?? 0
        guard identity.confidence >= currentConfidence else { return false }
        var changed = false
        if record.detectedName != identity.name {
            record.detectedName = identity.name
            changed = true
        }
        if record.detectedIcon != identity.icon {
            record.detectedIcon = identity.icon
            changed = true
        }
        if record.detectedConfidence != identity.confidence {
            record.detectedConfidence = identity.confidence
            changed = true
        }
        if record.hasCustomIcon != true, record.icon != identity.icon {
            record.icon = identity.icon
            changed = true
        }
        return changed
    }

    func markDevicesOffline(accessType: LANDeviceAccessType? = nil, now: Date = Date()) {
        let targets: [LANDeviceAccessType] = accessType.map { [$0] } ?? [.proxy, .gateway]
        for type in targets {
            forcedOfflineCutoff[type] = now
        }
        for (ip, record) in recordsByIP where targets.contains(record.lastAccessType) {
            activeConnectionsByIP.removeValue(forKey: ip)
            uploadSpeedByIP.removeValue(forKey: ip)
            downloadSpeedByIP.removeValue(forKey: ip)
        }
        previousConnBytes = previousConnBytes.filter { _, value in
            guard let record = recordsByIP[value.ip] else { return false }
            return !targets.contains(record.lastAccessType)
        }
    }

    func resetTransientState() {
        activeConnectionsByIP.removeAll()
        uploadSpeedByIP.removeAll()
        downloadSpeedByIP.removeAll()
        previousConnBytes.removeAll()
        discoveredIdentitiesByIP.removeAll()
        lastSampleAt = nil
    }

    func snapshots(now: Date = Date()) -> (online: [LANDeviceSnapshot], offline: [LANDeviceSnapshot]) {
        var online: [LANDeviceSnapshot] = []
        var offline: [LANDeviceSnapshot] = []

        for record in recordsByIP.values {
            let activeCount = activeConnectionsByIP[record.ip] ?? 0
            let cutoff = forcedOfflineCutoff[record.lastAccessType]
            let withinGrace = now.timeIntervalSince(record.lastSeenAt) <= onlineGraceInterval
                && (cutoff == nil || record.lastSeenAt > cutoff!)
            let isOnline = activeCount > 0 || withinGrace
            let resolvedIcon = (record.hasCustomIcon == true) ? record.icon : (record.detectedIcon ?? record.icon)
            let snapshot = LANDeviceSnapshot(
                ip: record.ip,
                mac: record.mac,
                customName: record.customName,
                detectedName: record.detectedName,
                icon: resolvedIcon,
                isOnline: isOnline,
                activeConnections: activeCount,
                accessType: record.lastAccessType,
                totalUpload: record.totalUpload,
                totalDownload: record.totalDownload,
                uploadSpeed: isOnline ? (uploadSpeedByIP[record.ip] ?? 0) : 0,
                downloadSpeed: isOnline ? (downloadSpeedByIP[record.ip] ?? 0) : 0,
                lastSeenAt: record.lastSeenAt
            )
            if isOnline {
                online.append(snapshot)
            } else {
                offline.append(snapshot)
            }
        }

        online.sort {
            if $0.activeConnections != $1.activeConnections {
                return $0.activeConnections > $1.activeConnections
            }
            let lhsTraffic = SaturatingArithmetic.add($0.totalUpload, $0.totalDownload)
            let rhsTraffic = SaturatingArithmetic.add($1.totalUpload, $1.totalDownload)
            if lhsTraffic != rhsTraffic {
                return lhsTraffic > rhsTraffic
            }
            return $0.ip < $1.ip
        }

        offline.sort {
            if $0.lastSeenAt != $1.lastSeenAt {
                return $0.lastSeenAt > $1.lastSeenAt
            }
            return $0.ip < $1.ip
        }

        return (online, offline)
    }

    func snapshot(forIP ip: String, now: Date = Date()) -> LANDeviceSnapshot? {
        let grouped = snapshots(now: now)
        return grouped.online.first(where: { $0.ip == ip }) ?? grouped.offline.first(where: { $0.ip == ip })
    }

    @discardableResult
    func updateMetadata(ip: String, customName: String?, icon: LANDeviceIcon) -> Bool {
        guard var record = recordsByIP[ip] else { return false }
        let trimmed = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        record.customName = (trimmed?.isEmpty == false) ? trimmed : nil
        record.icon = icon
        record.hasCustomIcon = true
        recordsByIP[ip] = record
        return true
    }

    @discardableResult
    func clearOfflineDevices(now: Date = Date()) -> Int {
        let offlineIPs = snapshots(now: now).offline.map(\.ip)
        for ip in offlineIPs {
            recordsByIP.removeValue(forKey: ip)
        }
        return offlineIPs.count
    }

    static func normalizedSourceIP(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("[") {
            if let end = trimmed.firstIndex(of: "]") {
                return String(trimmed[trimmed.index(after: trimmed.startIndex)..<end])
            }
            return trimmed
        }
        // Strip `:port` from IPv4:port while preserving bare IPv6 addresses.
        let colons = trimmed.filter { $0 == ":" }.count
        if colons == 1, let colon = trimmed.firstIndex(of: ":") {
            return String(trimmed[..<colon])
        }
        return trimmed
    }

    static func isExternalLANClientIP(_ ip: String, localIPs: Set<String>) -> Bool {
        guard !ip.isEmpty else { return false }
        if ip == "127.0.0.1" || ip == "::1" || ip == "localhost" { return false }
        if localIPs.contains(ip) { return false }
        // Exclude sing-box TUN / Fake-IP ranges that originate from the host itself.
        if ip.hasPrefix("172.19.") || ip.hasPrefix("198.18.") || ip.hasPrefix("198.19.") || ip.hasPrefix("169.254.") {
            return false
        }
        if ip.hasPrefix("fe80:") || ip.hasPrefix("fc00:") || ip.hasPrefix("fd") {
            return false
        }
        return true
    }
}
