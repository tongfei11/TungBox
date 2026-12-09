import Foundation

/// Top-level pages shown in the console sidebar and tab view.
enum ConsolePage: Int, CaseIterable, Sendable {
    case home = 0
    case nodes = 1
    case rules = 2
    case subscriptions = 3
    case lan = 4
    case connections = 5
    case logs = 6
    case settings = 7

    var identifier: String {
        switch self {
        case .home: return "dashboard"
        case .nodes: return "nodes"
        case .rules: return "rules"
        case .subscriptions: return "subscriptions"
        case .lan: return "lan"
        case .connections: return "connections"
        case .logs: return "logs"
        case .settings: return "settings"
        }
    }

    var sidebarTitle: String {
        switch self {
        case .home: return "首页"
        case .nodes: return "节点"
        case .rules: return "规则"
        case .subscriptions: return "订阅"
        case .lan: return "局域网"
        case .connections: return "连接"
        case .logs: return "日志"
        case .settings: return "设置"
        }
    }

    var tabLabel: String {
        switch self {
        case .home: return "仪表盘"
        default: return sidebarTitle
        }
    }

    var iconName: String {
        switch self {
        case .home: return "house"
        case .nodes: return "network"
        case .rules: return "point.3.connected.trianglepath.dotted"
        case .subscriptions: return "link"
        case .lan: return "antenna.radiowaves.left.and.right"
        case .connections: return "arrow.left.arrow.right"
        case .logs: return "terminal"
        case .settings: return "gearshape"
        }
    }
}
