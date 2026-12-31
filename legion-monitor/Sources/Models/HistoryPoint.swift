import Foundation

struct SpikeProcess: Codable, Equatable, Identifiable, Sendable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let cpuPercent: Double
    let memoryBytes: UInt64
}

struct HistoryPoint: Identifiable, Equatable, Sendable {
    var id: TimeInterval { timestamp.timeIntervalSince1970 }
    let timestamp: Date
    let cpuPercent: Double
    let memoryPercent: Double
    let diskReadBps: Double
    let diskWriteBps: Double
    let netDownBps: Double
    let netUpBps: Double
    let cpuWatts: Double?
    let cpuTempC: Double?
    let batteryPercent: Int?
    let batteryWatts: Double?
    let gpuVramBytes: Int64
    let gpuWatts: Double?
    let igpuWatts: Double?
    let gpuTempC: Double?
    let gpuUtilPercent: Double?
    let topProcesses: [SpikeProcess]

    init(
        timestamp: Date,
        cpuPercent: Double,
        memoryPercent: Double,
        diskReadBps: Double,
        diskWriteBps: Double,
        netDownBps: Double,
        netUpBps: Double,
        cpuWatts: Double?,
        cpuTempC: Double?,
        batteryPercent: Int?,
        batteryWatts: Double?,
        gpuVramBytes: Int64,
        gpuWatts: Double?,
        igpuWatts: Double? = nil,
        gpuTempC: Double? = nil,
        gpuUtilPercent: Double? = nil,
        topProcesses: [SpikeProcess]
    ) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent
        self.memoryPercent = memoryPercent
        self.diskReadBps = diskReadBps
        self.diskWriteBps = diskWriteBps
        self.netDownBps = netDownBps
        self.netUpBps = netUpBps
        self.cpuWatts = cpuWatts
        self.cpuTempC = cpuTempC
        self.batteryPercent = batteryPercent
        self.batteryWatts = batteryWatts
        self.gpuVramBytes = gpuVramBytes
        self.gpuWatts = gpuWatts
        self.igpuWatts = igpuWatts
        self.gpuTempC = gpuTempC
        self.gpuUtilPercent = gpuUtilPercent
        self.topProcesses = topProcesses
    }
}

enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case fifteenMin = "15 分钟"
    case oneHour = "1 小时"
    case oneDay = "24 小时"
    case sevenDays = "7 天"
    case thirtyDays = "30 天"

    var id: String { rawValue }

    var durationSeconds: TimeInterval {
        switch self {
        case .fifteenMin: return 15 * 60
        case .oneHour: return 60 * 60
        case .oneDay: return 24 * 60 * 60
        case .sevenDays: return 7 * 24 * 60 * 60
        case .thirtyDays: return 30 * 24 * 60 * 60
        }
    }

    var bucketSeconds: Int {
        switch self {
        case .fifteenMin: return 2
        case .oneHour: return 10
        case .oneDay: return 180
        case .sevenDays: return 1200
        case .thirtyDays: return 5400
        }
    }
}
