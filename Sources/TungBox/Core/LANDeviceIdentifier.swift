import Foundation

struct LANDeviceIdentity: Equatable, Sendable {
    let name: String
    let icon: LANDeviceIcon
    /// Higher score overrides lower score when multiple signals are observed.
    let confidence: Int
}

/// Passively identifies LAN client device names and categories from reverse DNS / mDNS
/// hostnames, observed destination domains (without MITM), and non-randomized MAC OUIs.
enum LANDeviceIdentifier {

    static func identify(
        hostname: String? = nil,
        domains: [String] = [],
        mac: String? = nil
    ) -> LANDeviceIdentity? {
        if let hostname, let fromHost = identifyFromHostname(hostname) {
            return fromHost
        }
        if let fromDomains = identifyFromDomains(domains) {
            return fromDomains
        }
        if let mac, let fromMAC = identifyFromMAC(mac) {
            return fromMAC
        }
        return nil
    }

    static func identifyFromHostname(_ raw: String) -> LANDeviceIdentity? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        for suffix in [".local.", ".local", ".lan.", ".lan", ".home.", ".home", ".arpa"] {
            if cleaned.lowercased().hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count))
                break
            }
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !cleaned.isEmpty else { return nil }
        // Ignore raw IP addresses returned as fallback hostnames.
        if cleaned.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) {
            return nil
        }

        let icon = inferIcon(fromText: cleaned)
        return LANDeviceIdentity(name: cleaned, icon: icon, confidence: 100)
    }

    static func identifyFromDomains(_ destinations: [String]) -> LANDeviceIdentity? {
        guard !destinations.isEmpty else { return nil }
        let hosts = destinations.compactMap { extractHost(from: $0) }
        guard !hosts.isEmpty else { return nil }

        let rules: [(suffixes: [String], name: String, icon: LANDeviceIcon, confidence: Int)] = [
            (["nintendo.net", "nintendowifi.net", "nintendo.com"], "Nintendo Switch", .console, 90),
            (["playstation.net", "playstation.com", "sonyentertainmentnetwork.com"], "PlayStation", .console, 90),
            (["xboxlive.com", "xbox.com"], "Xbox", .console, 90),
            (["miui.com", "xiaomi.com", "xiaomi.net", "mi.com"], "小米手机", .iphone, 85),
            (["heytapdl.com", "heytapmobi.com", "heytapimage.com", "heytap.com", "coloros.com", "oppomobile.com", "oneplus.com"], "OPPO / 一加手机", .iphone, 85),
            (["vivo.com.cn", "vivo.com", "vivoglobal.com"], "vivo 手机", .iphone, 85),
            (["hicloud.com", "dbankcloud.com", "dbankcloud.cn", "hihonor.com", "honor.cn", "huawei.com"], "华为 / 荣耀手机", .iphone, 85),
            (["samsungcloud.com", "samsungapps.com", "samsung.com"], "三星手机", .iphone, 85),
            (["meizu.com", "flyme.cn"], "魅族手机", .iphone, 85),
            (["swscan.apple.com", "swcdn.apple.com", "swdist.apple.com", "osxapps.itunes.apple.com"], "Mac", .laptop, 84),
            (["icloud.com", "push.apple.com", "gs-loc.apple.com", "mesu.apple.com", "apple-dns.net", "itunes.apple.com", "apple.com"], "iPhone", .iphone, 80),
            (["windowsupdate.com", "msftconnecttest.com", "msftncsi.com", "windows.com", "events.data.microsoft.com", "msn.cn", "msn.com"], "Windows PC", .desktop, 75),
            (["connectivitycheck.gstatic.com", "android.clients.google.com", "mtalk.google.com"], "Android 手机", .iphone, 60)
        ]

        var bestMatch: LANDeviceIdentity?
        var bestHitCount = 0

        for rule in rules {
            let hits = hosts.reduce(into: 0) { count, host in
                if rule.suffixes.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
                    count += 1
                }
            }
            guard hits > 0 else { continue }
            let candidate = LANDeviceIdentity(name: rule.name, icon: rule.icon, confidence: rule.confidence)
            if let existing = bestMatch {
                if candidate.confidence > existing.confidence
                    || (candidate.confidence == existing.confidence && hits > bestHitCount) {
                    bestMatch = candidate
                    bestHitCount = hits
                }
            } else {
                bestMatch = candidate
                bestHitCount = hits
            }
        }
        return bestMatch
    }

    static func isRandomizedMAC(_ mac: String) -> Bool {
        let parts = mac.lowercased().split(separator: ":")
        guard parts.count == 6, let firstByte = UInt8(parts[0], radix: 16) else { return false }
        // Bit 1 (0x02) set means Locally Administered Address (randomized MAC).
        return (firstByte & 0x02) != 0
    }

    static func identifyFromMAC(_ mac: String) -> LANDeviceIdentity? {
        let normalized = LANNetworkInfo.normalizeMAC(mac)
        guard !normalized.isEmpty, !isRandomizedMAC(normalized) else { return nil }
        let prefix = String(normalized.prefix(8))

        let ouiTable: [String: (String, LANDeviceIcon)] = [
            // Apple
            "00:1c:b3": ("iPhone", .iphone),
            "28:cf:e9": ("iPhone", .iphone),
            "3c:15:c2": ("Mac", .laptop),
            "a4:83:e7": ("Mac", .laptop),
            "dc:a9:04": ("Mac", .laptop),
            "f0:18:98": ("Mac", .laptop),
            // Nintendo
            "00:09:bf": ("Nintendo Switch", .console),
            "00:17:ab": ("Nintendo Switch", .console),
            "40:f4:07": ("Nintendo Switch", .console),
            "7c:bb:8a": ("Nintendo Switch", .console),
            "98:b6:e9": ("Nintendo Switch", .console),
            "e8:4e:ce": ("Nintendo Switch", .console),
            // Sony PlayStation
            "00:04:1f": ("PlayStation", .console),
            "28:0d:fc": ("PlayStation", .console),
            "70:9e:29": ("PlayStation", .console),
            "f8:46:1c": ("PlayStation", .console),
            // Xiaomi
            "28:6c:07": ("小米设备", .iphone),
            "64:09:80": ("小米设备", .iphone),
            "78:11:dc": ("小米设备", .iphone),
            "f8:a4:5f": ("小米设备", .iphone),
            // Huawei
            "00:e0:fc": ("华为设备", .iphone),
            "48:46:fb": ("华为设备", .iphone),
            "70:72:3c": ("华为设备", .iphone),
            // Microsoft / Xbox
            "28:18:78": ("Xbox", .console),
            "50:1a:c5": ("Microsoft 设备", .desktop),
            "7c:1e:52": ("Microsoft 设备", .desktop),
            // Synology NAS
            "00:11:32": ("Synology NAS", .other),
            "90:09:d0": ("Synology NAS", .other),
            // Samsung
            "00:1a:8a": ("三星设备", .iphone),
            "50:01:bb": ("三星设备", .iphone),
            "8c:77:12": ("三星设备", .iphone)
        ]

        if let hit = ouiTable[prefix] {
            return LANDeviceIdentity(name: hit.0, icon: hit.1, confidence: 50)
        }
        return nil
    }

    static func inferIcon(fromText text: String) -> LANDeviceIcon {
        let lower = text.lowercased()
        if lower.contains("ipad") || lower.contains("tablet") || lower.contains("matepad") || lower.contains("mipad") {
            return .ipad
        }
        if lower.contains("iphone") || lower.contains("phone") || lower.contains("pixel")
            || lower.contains("xiaomi") || lower.contains("redmi") || lower.contains("oppo")
            || lower.contains("oneplus") || lower.contains("vivo") || lower.contains("huawei")
            || lower.contains("honor") || lower.contains("galaxy") || lower.contains("android") {
            return .iphone
        }
        if lower.contains("macbook") || lower.contains("laptop") || lower.contains("thinkpad") || lower.contains("notebook") {
            return .laptop
        }
        if lower.contains("imac") || lower.contains("mac-mini") || lower.contains("macmini")
            || lower.contains("mac-studio") || lower.contains("mac-pro") || lower.contains("desktop")
            || lower.contains("windows") || lower.hasPrefix("pc-") || lower.hasSuffix("-pc") || lower == "pc" {
            return .desktop
        }
        if lower.contains("switch") || lower.contains("nintendo") || lower.contains("playstation")
            || lower.contains("ps5") || lower.contains("ps4") || lower.contains("xbox") || lower.contains("steamdeck") {
            return .console
        }
        return .other
    }

    private static func extractHost(from destination: String) -> String? {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let host: String
        if trimmed.hasPrefix("[") {
            guard let end = trimmed.firstIndex(of: "]") else { return nil }
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<end])
        } else if let colon = trimmed.lastIndex(of: ":"), trimmed.filter({ $0 == ":" }).count == 1 {
            host = String(trimmed[..<colon])
        } else {
            host = trimmed
        }
        guard !host.isEmpty, host.contains("."), !host.allSatisfy({ $0.isNumber || $0 == "." }) else {
            return nil
        }
        return host
    }
}
