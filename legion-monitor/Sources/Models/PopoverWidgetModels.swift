import Foundation

enum PopoverWidgetKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case battery
    case performanceMode
    case cpu
    case gpu
    case coreBars
    case memory
    case diskIO
    case networkIO
    case thermalWall
    case fan
    case topProcesses

    var id: String { rawValue }

    var title: String {
        switch self {
        case .battery: return "电池与充电切换"
        case .performanceMode: return "性能模式切换"
        case .cpu: return "CPU 负载与功耗"
        case .gpu: return "GPU 温度与功耗"
        case .coreBars: return "20 核实时分布"
        case .memory: return "内存占用"
        case .diskIO: return "磁盘读写"
        case .networkIO: return "网络速率"
        case .thermalWall: return "温度与功耗墙"
        case .fan: return "风扇转速与模式"
        case .topProcesses: return "高负载进程"
        }
    }

    var symbolName: String {
        switch self {
        case .battery: return "battery.100percent.bolt"
        case .performanceMode: return "gauge.with.needle.fill"
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .coreBars: return "square.grid.3x3.fill"
        case .memory: return "memorychip"
        case .diskIO: return "internaldrive"
        case .networkIO: return "network"
        case .thermalWall: return "thermometer.medium"
        case .fan: return "fan.fill"
        case .topProcesses: return "flame.fill"
        }
    }

    var defaultStyle: PopoverWidgetStyle {
        switch self {
        case .battery, .gpu:
            return .detailed
        default:
            return .compact
        }
    }
}

enum PopoverWidgetStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case compact
    case detailed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compact: return "精简"
        case .detailed: return "详细"
        }
    }
}

struct PopoverWidgetConfig: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var kind: PopoverWidgetKind
    var style: PopoverWidgetStyle

    init(id: UUID = UUID(), kind: PopoverWidgetKind, style: PopoverWidgetStyle? = nil) {
        self.id = id
        self.kind = kind
        self.style = style ?? kind.defaultStyle
    }

    static func makeDefaultList() -> [PopoverWidgetConfig] {
        [
            PopoverWidgetConfig(kind: .battery, style: .detailed),
            PopoverWidgetConfig(kind: .performanceMode, style: .compact),
            PopoverWidgetConfig(kind: .cpu, style: .compact),
            PopoverWidgetConfig(kind: .gpu, style: .detailed),
            PopoverWidgetConfig(kind: .memory, style: .compact),
        ]
    }
}
