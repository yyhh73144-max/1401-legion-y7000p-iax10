import Foundation

struct TelemetrySample: Equatable, Sendable {
    let timestamp: Date
    let cpu: CpuSnapshot
    let gpu: GpuSnapshot
    let memory: MemorySnapshot
    let disk: DiskSnapshot
    let network: NetworkSnapshot
    let power: PowerSnapshot
    let battery: BatterySnapshot?
}
