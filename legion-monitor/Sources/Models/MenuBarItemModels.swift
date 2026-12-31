import Foundation

enum MenuBarItemKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case battery
    case cpu
    case gpu
    case memory
    case network
    case sensors

    var id: String { rawValue }

    var title: String {
        switch self {
        case .battery: return "电池与百分比"
        case .cpu: return "CPU 迷你曲线"
        case .gpu: return "GPU 迷你曲线"
        case .memory: return "内存竖条指示"
        case .network: return "网络上下行速率"
        case .sensors: return "CPU / GPU 温度点"
        }
    }

    var symbolName: String {
        switch self {
        case .battery: return "battery.100percent.bolt"
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .memory: return "memorychip"
        case .network: return "arrow.up.arrow.down"
        case .sensors: return "thermometer.medium"
        }
    }
}
