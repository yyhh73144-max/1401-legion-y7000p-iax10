import Foundation

enum MemoryPressureLevel: String, Sendable {
    case normal = "正常"
    case warn = "偏紧"
    case critical = "吃紧"
}

struct MemorySnapshot: Equatable, Sendable {
    let totalBytes: UInt64
    let usedBytes: UInt64
    let activeBytes: UInt64
    let inactiveBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let freeBytes: UInt64
    let swapUsedBytes: UInt64
    let swapTotalBytes: UInt64
    let pressure: MemoryPressureLevel

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes) * 100.0, 0), 100)
    }

    var swapPercent: Double {
        guard swapTotalBytes > 0 else { return 0 }
        return min(max(Double(swapUsedBytes) / Double(swapTotalBytes) * 100.0, 0), 100)
    }
}
