import Foundation

struct NetworkInterfaceStats: Identifiable, Equatable, Sendable {
    let id: String
    let rxBytesPerSec: Double
    let txBytesPerSec: Double
    let rxPacketsPerSec: Double
    let txPacketsPerSec: Double
    let totalRxBytes: UInt64
    let totalTxBytes: UInt64
    let ipv4Address: String?
    let isUp: Bool
}

struct NetworkSnapshot: Equatable, Sendable {
    let primaryInterface: String
    let primaryIPv4: String?
    let downloadBytesPerSec: Double
    let uploadBytesPerSec: Double
    let totalDownloadBytes: UInt64
    let totalUploadBytes: UInt64
    let interfaces: [NetworkInterfaceStats]
}
