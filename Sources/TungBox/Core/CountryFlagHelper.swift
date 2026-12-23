import Foundation

/// Pure string matching helper for converting proxy node tags/names into country/region flag Emojis.
enum CountryFlagHelper {
    struct RegionPreset: Equatable, Sendable {
        let name: String
        let keywords: [String]
    }

    /// Common country/region templates for one-click filling when creating a custom node group.
    static let regionPresets: [RegionPreset] = [
        RegionPreset(name: "🇭🇰 香港", keywords: ["香港", "HK", "Hong Kong", "HongKong"]),
        RegionPreset(name: "🇹🇼 台湾", keywords: ["台湾", "TW", "Taiwan", "台北"]),
        RegionPreset(name: "🇯🇵 日本", keywords: ["日本", "JP", "Japan", "东京", "大阪"]),
        RegionPreset(name: "🇸🇬 新加坡", keywords: ["新加坡", "SG", "Singapore", "狮城"]),
        RegionPreset(name: "🇺🇸 美国", keywords: ["美国", "US", "United States", "America"]),
        RegionPreset(name: "🇬🇧 英国", keywords: ["英国", "UK", "GB", "Britain", "London", "伦敦"]),
        RegionPreset(name: "🇩🇪 德国", keywords: ["德国", "DE", "Germany", "Frankfurt", "法兰克福"]),
        RegionPreset(name: "🇰🇷 韩国", keywords: ["韩国", "KR", "Korea", "Seoul", "首尔"]),
        RegionPreset(name: "🇨🇦 加拿大", keywords: ["加拿大", "CA", "Canada"]),
        RegionPreset(name: "🇦🇺 澳大利亚", keywords: ["澳大利亚", "澳洲", "AU", "Australia", "Sydney", "悉尼"]),
        RegionPreset(name: "🇫🇷 法国", keywords: ["法国", "FR", "France", "Paris", "巴黎"]),
        RegionPreset(name: "🇳🇱 荷兰", keywords: ["荷兰", "NL", "Netherlands", "Amsterdam"])
    ]

    private static let flagRules: [(keywords: [String], flag: String)] = [
        (["香港", "hk", "hongkong", "hong kong"], "🇭🇰"),
        (["台湾", "tw", "taiwan", "台北"], "🇹🇼"),
        (["日本", "jp", "japan", "东京", "大阪"], "🇯🇵"),
        (["新加坡", "sg", "singapore", "狮城"], "🇸🇬"),
        (["美国", "us", "united states", "america"], "🇺🇸"),
        (["英国", "uk", "gb", "britain", "london", "伦敦"], "🇬🇧"),
        (["土耳其", "tr", "turkey", "istanbul", "伊斯坦布尔"], "🇹🇷"),
        (["德国", "de", "germany", "frankfurt", "法兰克福"], "🇩🇪"),
        (["法国", "fr", "france", "paris", "巴黎"], "🇫🇷"),
        (["韩国", "kr", "korea", "seoul", "首尔"], "🇰🇷"),
        (["加拿大", "ca", "canada"], "🇨🇦"),
        (["澳大利亚", "au", "australia", "sydney", "悉尼", "墨尔本"], "🇦🇺"),
        (["俄罗斯", "ru", "russia", "moscow", "莫斯科"], "🇷🇺"),
        (["印度", "in", "india", "mumbai"], "🇮🇳"),
        (["荷兰", "nl", "netherlands", "amsterdam"], "🇳🇱"),
        (["阿根廷", "ar", "argentina"], "🇦🇷"),
        (["巴西", "br", "brazil"], "🇧🇷"),
        (["马来西亚", "my", "malaysia"], "🇲🇾"),
        (["泰国", "th", "thailand", "bangkok"], "🇹🇭"),
        (["越南", "vn", "vietnam"], "🇻🇳"),
        (["菲律宾", "ph", "philippines"], "🇵🇭"),
        (["瑞士", "ch", "switzerland"], "🇨🇭"),
        (["意大利", "it", "italy"], "🇮🇹"),
        (["西班牙", "es", "spain"], "🇪🇸"),
        (["中国", "cn", "china"], "🇨🇳")
    ]

    static func flag(for nodeName: String) -> String {
        let lower = nodeName.lowercased()
        for rule in flagRules {
            for keyword in rule.keywords {
                if lower.contains(keyword) {
                    return rule.flag
                }
            }
        }
        return "🌐"
    }
}
