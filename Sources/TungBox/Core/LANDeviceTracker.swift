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
}

enum LANDeviceIcon: String, CaseIterable, Codable, Equatable, Sendable {
    case iphone
    case ipad
    case laptop = "laptopcomputer"
    case desktop = "desktopcomputer"
    case tv = "appletv"
    case console = "gamecontroller"
    case network

    var displayName: String {
        switch self {
        case .iphone: return "手机"
        case .ipad: return "平板"
        case .laptop: return "笔记本"
        case .desktop: return "台式机"
        case .tv: return "电视 / 盒子"
        case .console: return "游戏主机"
        case .network: return "通用设备"
        }
    }
}

struct LANDeviceRecord: Codable, Equatable, Sendable {
    var ip: String
    var mac: String?
    var customName: String?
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
        let trimmed = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? ip : trimmed
    }
}

/// Aggregates non-local LAN client connections into online and offline device views.
final class LANDeviceTracker {
    static let defaultOnlineGraceInterval: TimeInterval = 20

    private var recordsByIP: [String: LANDeviceRecord] = [:]
    private var activeConnectionsByIP: [String: Int] = [:]
    private var uploadSpeedByIP: [String: Int] = [:]
    private var downloadSpeedByIP: [String: Int] = [:]
    private var previousConnBytes: [String: (ip: String, upload: Int, download: Int)] = [:]
    private var lastSampleAt: Date?
    private let onlineGraceInterval: TimeInterval

    init(records: [LANDeviceRecord] = [], onlineGraceInterval: TimeInterval = defaultOnlineGraceInterval) {
        self.onlineGraceInterval = onlineGraceInterval
        for record in records {
            recordsByIP[record.ip] = record
        }
    }

    var allRecords: [LANDeviceRecord] {
        recordsByIP.values.sorted { $0.lastSeenAt > $1.lastSeenAt }
    }

    /// Updates tracked devices from the latest Clash API snapshot.
    /// Returns true if the persistent record list changed (new device, MAC resolved, or traffic updated).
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
            if var existing = recordsByIP[ip] {
                if let resolvedMAC, existing.mac != resolvedMAC {
                    existing.mac = resolvedMAC
                    mutated = true
                }
                if existing.lastAccessType != access {
                    existing.lastAccessType = access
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
                recordsByIP[ip] = LANDeviceRecord(
                    ip: ip,
                    mac: resolvedMAC,
                    customName: nil,
                    icon: .network,
                    lastSeenAt: now,
                    lastAccessType: access,
                    totalUpload: deltaUp,
                    totalDownload: deltaDown
                )
                mutated = true
            }
        }

        return mutated
    }

    func resetTransientState() {
        activeConnectionsByIP.removeAll()
        uploadSpeedByIP.removeAll()
        downloadSpeedByIP.removeAll()
        previousConnBytes.removeAll()
        lastSampleAt = nil
    }

    func snapshots(now: Date = Date()) -> (online: [LANDeviceSnapshot], offline: [LANDeviceSnapshot]) {
        var online: [LANDeviceSnapshot] = []
        var offline: [LANDeviceSnapshot] = []

        for record in recordsByIP.values {
            let activeCount = activeConnectionsByIP[record.ip] ?? 0
            let isOnline = activeCount > 0 || now.timeIntervalSince(record.lastSeenAt) <= onlineGraceInterval
            let snapshot = LANDeviceSnapshot(
                ip: record.ip,
                mac: record.mac,
                customName: record.customName,
                icon: record.icon,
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
