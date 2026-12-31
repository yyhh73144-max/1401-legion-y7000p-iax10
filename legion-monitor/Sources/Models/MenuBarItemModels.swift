import Foundation

enum MenuBarItemKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case battery
    case cpu
    case gpu
    case memory
    case disk
    case network
    case sensors

    var id: String { rawValue }

    var title: String {
        switch self {
        case .battery: return "电池"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "内存"
        case .disk: return "存储"
        case .network: return "网络"
        case .sensors: return "传感器"
        }
    }

    var description: String {
        switch self {
        case .battery: return "电量图标、百分比与功率"
        case .cpu: return "负载曲线、占用率与温度"
        case .gpu: return "核显/独显活动与功耗"
        case .memory: return "内存占比与压力条"
        case .disk: return "容量竖条与读写速率"
        case .network: return "上下行实时速率"
        case .sensors: return "CPU/GPU 温度与风扇"
        }
    }

    var symbolName: String {
        switch self {
        case .battery: return "battery.100percent.bolt"
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "arrow.up.arrow.down"
        case .sensors: return "thermometer.medium"
        }
    }

    var secondaryMetricHint: String {
        switch self {
        case .battery: return "显示功率"
        case .cpu: return "显示温度"
        case .gpu: return "显示功耗/温"
        case .memory: return "叠加 CPU 条"
        case .disk: return "显示读写速率"
        case .network: return "双行上下行"
        case .sensors: return "同时显示 GPU"
        }
    }
}

enum MenuBarWidgetStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case sparkline
    case bar
    case compact
    case iconText

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sparkline: return "曲线"
        case .bar: return "竖条"
        case .compact: return "仅文字"
        case .iconText: return "图标"
        }
    }
}

enum MenuBarAccentMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case color
    case monochrome

    var id: String { rawValue }

    var label: String {
        switch self {
        case .color: return "彩色"
        case .monochrome: return "单色"
        }
    }
}

struct MenuBarItemConfig: Identifiable, Codable, Equatable, Sendable {
    var kind: MenuBarItemKind
    var enabled: Bool
    var style: MenuBarWidgetStyle
    var showLabel: Bool
    var showValue: Bool
    var showSecondaryMetric: Bool
    var accentMode: MenuBarAccentMode
    var historyPoints: Int

    var id: MenuBarItemKind { kind }

    init(
        kind: MenuBarItemKind,
        enabled: Bool,
        style: MenuBarWidgetStyle,
        showLabel: Bool = true,
        showValue: Bool = true,
        showSecondaryMetric: Bool = false,
        accentMode: MenuBarAccentMode = .color,
        historyPoints: Int = 24
    ) {
        self.kind = kind
        self.enabled = enabled
        self.style = style
        self.showLabel = showLabel
        self.showValue = showValue
        self.showSecondaryMetric = showSecondaryMetric
        self.accentMode = accentMode
        self.historyPoints = min(max(historyPoints, 12), 48)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(MenuBarItemKind.self, forKey: .kind)
        let fallback = Self.defaultConfig(for: kind)
        self.kind = kind
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? fallback.enabled
        self.style = try c.decodeIfPresent(MenuBarWidgetStyle.self, forKey: .style) ?? fallback.style
        self.showLabel = try c.decodeIfPresent(Bool.self, forKey: .showLabel) ?? fallback.showLabel
        self.showValue = try c.decodeIfPresent(Bool.self, forKey: .showValue) ?? fallback.showValue
        self.showSecondaryMetric = try c.decodeIfPresent(Bool.self, forKey: .showSecondaryMetric) ?? fallback.showSecondaryMetric
        self.accentMode = try c.decodeIfPresent(MenuBarAccentMode.self, forKey: .accentMode) ?? fallback.accentMode
        let pts = try c.decodeIfPresent(Int.self, forKey: .historyPoints) ?? fallback.historyPoints
        self.historyPoints = min(max(pts, 12), 48)
    }

    static func defaultConfig(for kind: MenuBarItemKind) -> MenuBarItemConfig {
        switch kind {
        case .battery:
            return MenuBarItemConfig(kind: .battery, enabled: true, style: .iconText, showLabel: false, showValue: true, showSecondaryMetric: false, accentMode: .color)
        case .cpu:
            return MenuBarItemConfig(kind: .cpu, enabled: true, style: .sparkline, showLabel: true, showValue: true, showSecondaryMetric: false, accentMode: .color)
        case .gpu:
            return MenuBarItemConfig(kind: .gpu, enabled: true, style: .sparkline, showLabel: true, showValue: true, showSecondaryMetric: false, accentMode: .color)
        case .memory:
            return MenuBarItemConfig(kind: .memory, enabled: true, style: .bar, showLabel: true, showValue: true, showSecondaryMetric: false, accentMode: .color)
        case .disk:
            return MenuBarItemConfig(kind: .disk, enabled: true, style: .bar, showLabel: true, showValue: true, showSecondaryMetric: false, accentMode: .color)
        case .network:
            return MenuBarItemConfig(kind: .network, enabled: true, style: .compact, showLabel: false, showValue: true, showSecondaryMetric: true, accentMode: .color)
        case .sensors:
            return MenuBarItemConfig(kind: .sensors, enabled: false, style: .compact, showLabel: true, showValue: true, showSecondaryMetric: true, accentMode: .color)
        }
    }

    static func makeDefaultList() -> [MenuBarItemConfig] {
        MenuBarItemKind.allCases.map { defaultConfig(for: $0) }
    }

    /// 补全新增项并去重，同时确保至少保留一个启用项以免菜单栏完全消失。
    static func normalized(_ items: [MenuBarItemConfig]) -> [MenuBarItemConfig] {
        var seen = Set<MenuBarItemKind>()
        var result: [MenuBarItemConfig] = []
        for var item in items where seen.insert(item.kind).inserted {
            item.historyPoints = min(max(item.historyPoints, 12), 48)
            result.append(item)
        }
        for kind in MenuBarItemKind.allCases where seen.insert(kind).inserted {
            var added = defaultConfig(for: kind)
            added.enabled = false
            result.append(added)
        }
        if !result.contains(where: \.enabled), let idx = result.firstIndex(where: { $0.kind == .battery }) {
            result[idx].enabled = true
        }
        return result
    }
}
