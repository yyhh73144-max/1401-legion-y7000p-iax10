import Foundation

enum BuiltinPage: String, CaseIterable, Identifiable, Codable, Sendable {
    case overview
    case performance
    case processes
    case history
    case connections
    case services
    case power

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "概览"
        case .performance: return "性能"
        case .processes: return "进程"
        case .history: return "历史"
        case .connections: return "连接"
        case .services: return "服务与启动"
        case .power: return "电源与电池"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .performance: return "waveform.path.ecg"
        case .processes: return "list.bullet.rectangle.portrait"
        case .history: return "clock.arrow.trianglehead.counterclockwise.rotate.90"
        case .connections: return "network"
        case .services: return "gearshape.2.fill"
        case .power: return "bolt.batteryblock.fill"
        }
    }
}

enum PerformanceMetricKind: String, CaseIterable, Identifiable, Sendable {
    case cpu
    case gpu0
    case gpu1
    case memory
    case disk
    case network
    case power

    var id: String { rawValue }

    var title: String {
        displayTitle(isDualGpu: true)
    }

    func displayTitle(isDualGpu: Bool) -> String {
        switch self {
        case .cpu: return "CPU"
        case .gpu0: return "GPU 0"
        case .gpu1: return isDualGpu ? "GPU 1" : "GPU 0"
        case .memory: return "内存"
        case .disk: return "磁盘"
        case .network: return "网络"
        case .power: return "功耗与温度"
        }
    }

    /// 双显（核显加载）时同时展示 GPU 0 / GPU 1，独显直连时仅保留单卡视图。
    static func visibleCases(isDualGpu: Bool) -> [PerformanceMetricKind] {
        if isDualGpu {
            return [.cpu, .gpu0, .gpu1, .memory, .disk, .network, .power]
        }
        return [.cpu, .gpu1, .memory, .disk, .network, .power]
    }

    var symbolName: String {
        switch self {
        case .cpu: return "cpu.fill"
        case .gpu0, .gpu1: return "display"
        case .memory: return "memorychip.fill"
        case .disk: return "internaldrive.fill"
        case .network: return "antenna.radiowaves.left.and.right"
        case .power: return "flame.fill"
        }
    }
}
