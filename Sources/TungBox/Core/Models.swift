import Foundation

struct ConfigProfile: Codable, Equatable {
    var id: UUID
    var name: String
    var fileName: String
    var updatedAt: Date
}

struct Subscription: Codable, Equatable {
    var id: UUID
    var name: String
    var url: String
    var profileID: UUID?
    var updatedAt: Date?
    var lastError: String?
    /// 标准 `subscription-userinfo` 响应头里的流量信息（字节数）。
    var upload: Int64?
    var download: Int64?
    var total: Int64?
    /// 套餐到期时间（来自 expire= unix 时间戳）。
    var expiresAt: Date?
}

struct NodeInfo {
    var tag: String
    var type: String
    var server: String
    var delay: String
    /// Stream transport (ws / grpc / http / quic / httpupgrade), empty for raw TCP.
    var transport: String = ""
    /// Whether the outbound carries UDP. Most proxy protocols relay UDP unless
    /// `network` is restricted to "tcp"; QUIC-based ones (hysteria2/tuic) are UDP.
    var supportsUDP: Bool = true
    /// Whether TLS is enabled on the outbound.
    var tls: Bool = false
}

struct NodeGroupInfo {
    var tag: String
    var type: String
    var members: [String]
    var current: String
}

enum NodeGroupType: String, Codable, Equatable, Sendable {
    case urltest
    case selector
}

enum NodeGroupMatchMode: String, Codable, Equatable, Sendable {
    case keyword
    case manual
}

/// User-defined node group persisted per subscription. Keyword-matched groups
/// automatically re-evaluate their members whenever the subscription refreshes.
struct CustomNodeGroup: Codable, Equatable, Sendable {
    var id: UUID
    var subscriptionID: UUID
    var name: String
    var type: NodeGroupType
    var matchMode: NodeGroupMatchMode
    var keywords: [String]
    var excludeKeywords: [String]
    var useRegex: Bool
    var manualNodes: [String]
    var enabled: Bool
    var createdAt: Date

    init(
        id: UUID = UUID(),
        subscriptionID: UUID,
        name: String,
        type: NodeGroupType = .selector,
        matchMode: NodeGroupMatchMode = .keyword,
        keywords: [String] = [],
        excludeKeywords: [String] = [],
        useRegex: Bool = false,
        manualNodes: [String] = [],
        enabled: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.subscriptionID = subscriptionID
        self.name = name
        self.type = type
        self.matchMode = matchMode
        self.keywords = keywords
        self.excludeKeywords = excludeKeywords
        self.useRegex = useRegex
        self.manualNodes = manualNodes
        self.enabled = enabled
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, subscriptionID, name, type, matchMode, keywords, excludeKeywords, useRegex, manualNodes, enabled, createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        subscriptionID = try c.decode(UUID.self, forKey: .subscriptionID)
        name = try c.decode(String.self, forKey: .name)
        type = try c.decodeIfPresent(NodeGroupType.self, forKey: .type) ?? .urltest
        matchMode = try c.decodeIfPresent(NodeGroupMatchMode.self, forKey: .matchMode) ?? .keyword
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        excludeKeywords = try c.decodeIfPresent([String].self, forKey: .excludeKeywords) ?? []
        useRegex = try c.decodeIfPresent(Bool.self, forKey: .useRegex) ?? false
        manualNodes = try c.decodeIfPresent([String].self, forKey: .manualNodes) ?? []
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

struct RuleInfo {
    var customRuleID: UUID?
    var enabled: Bool
    var id: String
    var type: String
    var value: String
    var strategy: String
    var count: String
    var note: String
    var isSection: Bool
    /// Set when this row represents a custom rule set (managed via context menu /
    /// edit dialog, not the inline checkbox).
    var ruleSetID: UUID? = nil
    /// Set when this row represents a rule-set file that failed to load.
    var ruleSetInvalidURL: URL? = nil
    /// Validation is separate from the user's persisted enable preference.
    var referenceError: String? = nil
    var strategyReferenceError: String? = nil
    var ruleSetCacheTag: String? = nil
    var ruleSetExpansionKey: String? = nil
    var isRuleSetExpanded: Bool = false

    /// Menu actions follow actual availability, rather than the saved preference alone.
    var isEffectivelyEnabled: Bool {
        enabled && referenceError == nil && ruleSetInvalidURL == nil
    }

    var enableActionTitle: String { isEffectivelyEnabled ? "停用" : "启用" }
}

struct CustomRule: Codable, Equatable {
    var id: UUID
    var subscriptionID: UUID
    var type: String
    var value: String
    var strategy: String
    var note: String
    var enabled: Bool
    var createdAt: Date
}

/// One line of a rule set's rule list, e.g. `DOMAIN-SUFFIX, openai.com`.
struct RuleSetEntry: Codable, Equatable {
    var type: String
    var value: String
}

/// A named bundle of rules ("分流方案") that all route to one outbound. Persisted
/// per-subscription as a YAML file under custom-rulesets/<subscriptionID>/.
struct CustomRuleSet: Codable, Equatable {
    var id: UUID
    var subscriptionID: UUID
    var name: String
    var outbound: String        // strategy or node/group tag, same values as the strategy popup
    var rules: [RuleSetEntry]
    var enabled: Bool
    var createdAt: Date
}

/// A rule-set YAML file that failed to load/validate (e.g. hand-edited into an
/// invalid state). Surfaced in the UI as an error and excluded from config generation.
struct InvalidRuleSet: Equatable {
    var fileURL: URL
    var name: String
    var reason: String
}

struct ConnectionInfo: Equatable {
    var id: String
    var network: String
    var status: String
    var source: String
    var destination: String
    var rule: String
    var outbound: String
    var upload: Int
    var download: Int
    var uploadSpeed: Int = 0
    var downloadSpeed: Int = 0
    var inboundTag: String = ""
}

struct CoreRelease {
    var version: String
    var tag: String
    var assetName: String
    var downloadURL: URL
}

struct AppRelease {
    var version: String
    var tag: String
    var name: String
    var body: String
    var htmlURL: URL
    var publishedAt: Date?
}

enum AppUpdateCheckState {
    case notChecked
    case checking
    case upToDate(AppRelease)
    case available(AppRelease)
    case failed(String)
}

enum TungBoxConfig {
    static let tagAuto = "自动选择"
    static let tagFallback = "故障转移"
    static let tagManual = "节点选择"
    static let tagGlobal = "全局"
    static let tagDirect = "direct"
    static let tagBlock = "block"
    static let fallbackToleranceMs = 5000

    static let ruleSetPrivate = "geosite-private"
    static let ruleSetCN = "geosite-cn"
    static let ruleSetGeoIPCN = "geoip-cn"
    static let ruleSetGeolocationNotCN = "geosite-geolocation-!cn"

    static let defaultRuleSetURLs = [
        ruleSetPrivate: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-private.srs",
        ruleSetCN: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-cn.srs",
        ruleSetGeolocationNotCN: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-geolocation-!cn.srs",
        ruleSetGeoIPCN: "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs"
    ]

    static let customRuleSetWikiURL = "https://github.com/tongfei11/TungBox/wiki/自定义规则集"

    static let urlTestURL = "https://www.gstatic.com/generate_204"

    // urltest 组的自动测速参数。订阅刷新时把这两个值塞进生成的 outbound：
    // - interval：多久重新测一次（分钟）。sing-box 收的是 duration 字符串 "3m"。
    // - tolerance：当前节点比最快节点慢多少毫秒之内不切换（避免来回抖动）。
    // 改动只影响下次订阅刷新生成的配置，旧 profile 不动。
    static let urlTestIntervalDefaultMinutes = 3
    static let urlTestToleranceDefaultMs = 50
    static let urlTestIntervalOptionsMinutes: [Int] = [1, 3, 5, 10, 30]
    static let urlTestToleranceOptionsMs: [Int] = [0, 30, 50, 100, 150, 300]

    static var urlTestIntervalMinutes: Int {
        let stored = UserDefaults.standard.integer(forKey: "urlTestIntervalMinutes")
        return stored > 0 ? stored : urlTestIntervalDefaultMinutes
    }

    static var urlTestIntervalString: String {
        "\(urlTestIntervalMinutes)m"
    }

    static var urlTestTolerance: Int {
        // object(forKey:) so 0 is a valid stored value (默认 50，但用户选 0 也应保留)
        if let stored = UserDefaults.standard.object(forKey: "urlTestToleranceMs") as? Int {
            return stored
        }
        return urlTestToleranceDefaultMs
    }

    static let mixedPort = 17890
    static let userClashAPIPort = 19090
    // The TUN daemon runs as an independent process; it keeps a clash_api for mode
    // routing on a dedicated non-standard port so it never collides with user proxy
    // or other Clash/sing-box instances.
    static let tunDaemonClashPort = 19091
    static let clashAPIListen = "127.0.0.1:\(userClashAPIPort)"
    static let clashAPIURL = "http://127.0.0.1:\(userClashAPIPort)"
    static let legacyMixedPort = 7890
    static let legacyClashAPIPort = 9090
    static var tunDaemonConnectionPrefix: String { "p\(tunDaemonClashPort):" }
    static var userClashAPISecret: String { LocalAPISecret.userProxy }
    static var tunClashAPISecret: String { LocalAPISecret.tunDaemon }

    static func clashAPISecret(for port: Int) -> String {
        LocalAPISecret.secret(forPort: port)
    }

    static func ruleSetURLOverride(for tag: String, defaults: UserDefaults = .standard) -> String {
        let stored = defaults.string(forKey: ruleSetURLKey(tag))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return stored ?? ""
    }

    static func setRuleSetURL(_ url: String, for tag: String, defaults: UserDefaults = .standard) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: ruleSetURLKey(tag))
        } else {
            defaults.set(trimmed, forKey: ruleSetURLKey(tag))
        }
    }

    static func resolvedRuleSetURL(for tag: String, subscriptionURLs: [String: String], defaults: UserDefaults = .standard) -> String {
        let stored = defaults.string(forKey: ruleSetURLKey(tag))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let stored, !stored.isEmpty {
            return stored
        }
        if let subscriptionURL = subscriptionURLs[tag]?.trimmingCharacters(in: .whitespacesAndNewlines), !subscriptionURL.isEmpty {
            return subscriptionURL
        }
        return defaultRuleSetURLs[tag] ?? ""
    }

    private static func ruleSetURLKey(_ tag: String) -> String {
        "ruleSetURL.\(tag)"
    }
}
