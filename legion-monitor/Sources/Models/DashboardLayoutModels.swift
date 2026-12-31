import Foundation

enum DashboardCardKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case cpuSummary
    case coreGrid
    case gpuSummary
    case powerBreakdown
    case memorySummary
    case diskIO
    case networkIO
    case batteryControl
    case thermalStatus
    case topProcesses

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpuSummary: return "CPU 负载曲线"
        case .coreGrid: return "20 核实时分布"
        case .gpuSummary: return "GPU 与显存"
        case .powerBreakdown: return "功耗实时趋势"
        case .memorySummary: return "内存占用分布"
        case .diskIO: return "磁盘读写吞吐"
        case .networkIO: return "网络上下行"
        case .batteryControl: return "电池保护切换"
        case .thermalStatus: return "温度与散热墙"
        case .topProcesses: return "高负载进程"
        }
    }

    var symbolName: String {
        switch self {
        case .cpuSummary: return "cpu"
        case .coreGrid: return "square.grid.3x3.fill"
        case .gpuSummary: return "display"
        case .powerBreakdown: return "bolt.fill"
        case .memorySummary: return "memorychip"
        case .diskIO: return "internaldrive"
        case .networkIO: return "network"
        case .batteryControl: return "leaf.circle.fill"
        case .thermalStatus: return "thermometer.medium"
        case .topProcesses: return "flame"
        }
    }

    var defaultSpan: DashboardCardSpan {
        switch self {
        case .cpuSummary, .coreGrid, .powerBreakdown, .topProcesses:
            return .medium
        default:
            return .small
        }
    }
}

enum DashboardCardSpan: String, CaseIterable, Identifiable, Codable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "宽"
        }
    }

    var columnSpan: Int {
        switch self {
        case .small: return 1
        case .medium: return 2
        case .large: return 3
        }
    }
}

struct DashboardCardConfig: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var kind: DashboardCardKind
    var span: DashboardCardSpan
    var isHidden: Bool

    init(id: UUID = UUID(), kind: DashboardCardKind, span: DashboardCardSpan? = nil, isHidden: Bool = false) {
        self.id = id
        self.kind = kind
        self.span = span ?? kind.defaultSpan
        self.isHidden = isHidden
    }
}

struct CustomTabGroup: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var symbolName: String
    var cards: [DashboardCardConfig]

    init(id: UUID = UUID(), name: String, symbolName: String = "rectangle.grid.2x2", cards: [DashboardCardConfig] = []) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.cards = cards
    }
}

enum NavigationMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case sidebar
    case topTabs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sidebar: return "侧边栏"
        case .topTabs: return "顶部标签栏"
        }
    }

    var symbolName: String {
        switch self {
        case .sidebar: return "sidebar.left"
        case .topTabs: return "rectangle.topthird.inset.filled"
        }
    }
}

enum ThemePreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .dark: return "深色"
        case .light: return "浅色"
        }
    }
}

enum TabDestination: Hashable, Codable, Sendable {
    case builtin(BuiltinPage)
    case custom(UUID)
}

struct AppLayoutConfig: Codable, Equatable, Sendable {
    var version: Int
    var navigationMode: NavigationMode
    var theme: ThemePreference
    var refreshIntervalSeconds: Double
    var sidebarWidth: Double
    var overviewCards: [DashboardCardConfig]
    var builtinTabOrder: [BuiltinPage]
    var hiddenBuiltinTabs: [BuiltinPage]
    var customTabs: [CustomTabGroup]
    var popoverWidgets: [PopoverWidgetConfig]
    var menuBarItems: [MenuBarItemKind]
    var menuBarItemConfigs: [MenuBarItemConfig]
    var separateMenuBarItems: Bool
    var showMenuBarPercent: Bool

    static let currentVersion = 4
    static let defaultSidebarWidth: Double = 220
    static let sidebarWidthRange: ClosedRange<Double> = 172...320

    init(
        version: Int,
        navigationMode: NavigationMode,
        theme: ThemePreference,
        refreshIntervalSeconds: Double,
        sidebarWidth: Double = AppLayoutConfig.defaultSidebarWidth,
        overviewCards: [DashboardCardConfig],
        builtinTabOrder: [BuiltinPage],
        hiddenBuiltinTabs: [BuiltinPage],
        customTabs: [CustomTabGroup],
        popoverWidgets: [PopoverWidgetConfig] = PopoverWidgetConfig.makeDefaultList(),
        menuBarItems: [MenuBarItemKind]? = nil,
        menuBarItemConfigs: [MenuBarItemConfig] = MenuBarItemConfig.makeDefaultList(),
        separateMenuBarItems: Bool = false,
        showMenuBarPercent: Bool
    ) {
        self.version = version
        self.navigationMode = navigationMode
        self.theme = theme
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.sidebarWidth = min(max(sidebarWidth, Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound)
        self.overviewCards = overviewCards
        self.builtinTabOrder = builtinTabOrder
        self.hiddenBuiltinTabs = hiddenBuiltinTabs
        self.customTabs = customTabs
        self.popoverWidgets = popoverWidgets
        let normalizedConfigs = MenuBarItemConfig.normalized(menuBarItemConfigs)
        self.menuBarItemConfigs = normalizedConfigs
        let derived = normalizedConfigs.filter(\.enabled).map(\.kind)
        self.menuBarItems = (menuBarItems.flatMap { $0.isEmpty ? nil : $0 }) ?? (derived.isEmpty ? [.battery] : derived)
        self.separateMenuBarItems = separateMenuBarItems
        self.showMenuBarPercent = showMenuBarPercent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.makeDefault()
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        navigationMode = try container.decodeIfPresent(NavigationMode.self, forKey: .navigationMode) ?? defaults.navigationMode
        theme = try container.decodeIfPresent(ThemePreference.self, forKey: .theme) ?? defaults.theme
        refreshIntervalSeconds = try container.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds) ?? defaults.refreshIntervalSeconds
        let decodedWidth = try container.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? Self.defaultSidebarWidth
        sidebarWidth = min(max(decodedWidth, Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound)
        overviewCards = try container.decodeIfPresent([DashboardCardConfig].self, forKey: .overviewCards) ?? defaults.overviewCards
        builtinTabOrder = try container.decodeIfPresent([BuiltinPage].self, forKey: .builtinTabOrder) ?? defaults.builtinTabOrder
        hiddenBuiltinTabs = try container.decodeIfPresent([BuiltinPage].self, forKey: .hiddenBuiltinTabs) ?? defaults.hiddenBuiltinTabs
        customTabs = try container.decodeIfPresent([CustomTabGroup].self, forKey: .customTabs) ?? defaults.customTabs
        popoverWidgets = try container.decodeIfPresent([PopoverWidgetConfig].self, forKey: .popoverWidgets) ?? defaults.popoverWidgets
        // v4 引入独立可定制菜单栏项；旧版无 menuBarItemConfigs 时默认启用常用指标 suite。
        if let decodedConfigs = try container.decodeIfPresent([MenuBarItemConfig].self, forKey: .menuBarItemConfigs) {
            let normalizedConfigs = MenuBarItemConfig.normalized(decodedConfigs)
            menuBarItemConfigs = normalizedConfigs
            let enabledKinds = normalizedConfigs.filter(\.enabled).map(\.kind)
            menuBarItems = enabledKinds.isEmpty ? [.battery] : enabledKinds
        } else {
            menuBarItemConfigs = MenuBarItemConfig.makeDefaultList()
            menuBarItems = menuBarItemConfigs.filter(\.enabled).map(\.kind)
        }
        separateMenuBarItems = try container.decodeIfPresent(Bool.self, forKey: .separateMenuBarItems) ?? false
        showMenuBarPercent = try container.decodeIfPresent(Bool.self, forKey: .showMenuBarPercent) ?? defaults.showMenuBarPercent
    }

    static func makeDefault() -> AppLayoutConfig {
        AppLayoutConfig(
            version: currentVersion,
            navigationMode: .sidebar,
            theme: .system,
            refreshIntervalSeconds: 1.0,
            sidebarWidth: defaultSidebarWidth,
            overviewCards: [
                DashboardCardConfig(kind: .cpuSummary, span: .medium),
                DashboardCardConfig(kind: .batteryControl, span: .small),
                DashboardCardConfig(kind: .gpuSummary, span: .medium),
                DashboardCardConfig(kind: .thermalStatus, span: .small),
                DashboardCardConfig(kind: .powerBreakdown, span: .medium),
                DashboardCardConfig(kind: .memorySummary, span: .small),
                DashboardCardConfig(kind: .coreGrid, span: .medium),
                DashboardCardConfig(kind: .diskIO, span: .small),
                DashboardCardConfig(kind: .networkIO, span: .small),
                DashboardCardConfig(kind: .topProcesses, span: .medium),
            ],
            builtinTabOrder: BuiltinPage.allCases,
            hiddenBuiltinTabs: [],
            customTabs: [],
            popoverWidgets: PopoverWidgetConfig.makeDefaultList(),
            menuBarItemConfigs: MenuBarItemConfig.makeDefaultList(),
            separateMenuBarItems: false,
            showMenuBarPercent: true
        )
    }
}
