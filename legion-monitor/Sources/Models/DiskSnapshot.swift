import Foundation

struct DiskSnapshot: Equatable, Sendable {
    let readBytesPerSec: Double
    let writeBytesPerSec: Double
    let readOpsPerSec: Double
    let writeOpsPerSec: Double
    let totalReadBytes: UInt64
    let totalWriteBytes: UInt64
    let rootTotalBytes: UInt64
    let rootFreeBytes: UInt64

    var rootUsedBytes: UInt64 {
        rootTotalBytes > rootFreeBytes ? rootTotalBytes - rootFreeBytes : 0
    }

    var rootUsedPercent: Double {
        guard rootTotalBytes > 0 else { return 0 }
        return min(max(Double(rootUsedBytes) / Double(rootTotalBytes) * 100.0, 0), 100)
    }
}
