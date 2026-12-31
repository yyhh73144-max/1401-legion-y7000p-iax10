import Foundation

/// 解码 NV00DE `RUSD_CLK_THROTTLE_REASON_*` 位掩码与 `NV2080_CTRL_PERF_PSTATES_*` 位掩码。
struct GpuThrottleReason: Identifiable, Equatable, Sendable {
    let bit: UInt32
    let label: String
    let isThermalOrPowerAlert: Bool

    var id: UInt32 { bit }

    private static let catalog: [(bit: UInt32, label: String, alert: Bool)] = [
        (1 << 0, "空闲降频", false),
        (1 << 1, "应用限频", false),
        (1 << 2, "软件功耗墙", true),
        (1 << 3, "硬件降速", true),
        (1 << 4, "同步升频", false),
        (1 << 5, "软件温控降频", true),
        (1 << 6, "硬件温控降频", true),
        (1 << 7, "供电制动降频", true),
        (1 << 8, "显示时钟限制", false),
        (1 << 9, "主板功耗上限", true),
        (1 << 10, "电压可靠性上限", false),
    ]

    static func decode(mask: UInt32) -> [GpuThrottleReason] {
        guard mask != 0 else { return [] }
        return catalog.compactMap { entry in
            (mask & entry.bit) != 0
                ? GpuThrottleReason(bit: entry.bit, label: entry.label, isThermalOrPowerAlert: entry.alert)
                : nil
        }
    }

    /// `NV2080_CTRL_CMD_PERF_GET_CURRENT_PSTATE` 返回单比特掩码（0x1=P0, 0x2=P1, 0x100=P8）。
    static func pstateLabel(fromMask raw: UInt32) -> String? {
        guard raw != 0 else { return nil }
        if raw.nonzeroBitCount == 1 {
            let level = raw.trailingZeroBitCount
            return "P\(level)"
        }
        return String(format: "0x%x", raw)
    }
}
