import Foundation

enum ActiveGpuBackend: String, Sendable {
    case igpu
    case hybrid
    case dgpu

    var displayName: String {
        switch self {
        case .igpu: return "核显主显"
        case .hybrid: return "双显混合"
        case .dgpu: return "独显直连"
        }
    }
}

enum DgpuPowerState: String, Sendable {
    case off
    case d3cold
    case d0
    case unknown

    var displayName: String {
        switch self {
        case .off: return "已断电"
        case .d3cold: return "0W 休眠"
        case .d0: return "在线 D0"
        case .unknown: return "待就绪"
        }
    }
}

enum RusdProbeStrategy: Equatable, Sendable {
    case none
    case persistent
    case oneshotWhenActive
}

struct HybridGpuStatus: Equatable, Sendable {
    let backend: ActiveGpuBackend
    let xegfxLoaded: Bool
    let legionHybridArmed: Bool
    let dgpuPresent: Bool
    let dgpuHeadless: Bool
    let rtd3Hooked: Bool
    let rtd3OffCount: Int
    let rtd3OnCount: Int
    let dgpuPowerState: DgpuPowerState
    let igpuModelName: String
    let igpuVramBytes: Int64
    let igpuCoreMhz: Int?
    let igpuMinMhz: Int?
    let igpuMaxMhz: Int?
    let igpuPowerWatts: Double?
    let xeflipEnabled: Bool
    let xeflipFlips: UInt64
    let igpuIopOk: UInt64
    let igpuIopFail: UInt64
    let igpuFps: Double
    let igpuVmAllocBytes: Int64
    let igpuCopyLatencyUs: Int?
    let igpuVblWaitUs: Int?
    let igpuIrqCount: UInt64
    let igpuMemMisses: Int
    let igpuExtDpActive: Bool
    let dgpuModelName: String
    let dgpuVramTotalBytes: Int64
    let bootAutoDgpuEnabled: Bool
    let dgpuAppList: [String]

    init(
        backend: ActiveGpuBackend,
        xegfxLoaded: Bool,
        legionHybridArmed: Bool,
        dgpuPresent: Bool,
        dgpuHeadless: Bool,
        rtd3Hooked: Bool,
        rtd3OffCount: Int,
        rtd3OnCount: Int,
        dgpuPowerState: DgpuPowerState,
        igpuModelName: String,
        igpuVramBytes: Int64,
        igpuCoreMhz: Int?,
        igpuMinMhz: Int?,
        igpuMaxMhz: Int?,
        igpuPowerWatts: Double? = nil,
        xeflipEnabled: Bool,
        xeflipFlips: UInt64,
        igpuIopOk: UInt64,
        igpuIopFail: UInt64,
        igpuFps: Double = 0,
        igpuVmAllocBytes: Int64 = 0,
        igpuCopyLatencyUs: Int? = nil,
        igpuVblWaitUs: Int? = nil,
        igpuIrqCount: UInt64 = 0,
        igpuMemMisses: Int = 0,
        igpuExtDpActive: Bool = false,
        dgpuModelName: String = "NVIDIA GeForce RTX 5060 Laptop GPU",
        dgpuVramTotalBytes: Int64 = 8 * 1024 * 1024 * 1024,
        bootAutoDgpuEnabled: Bool,
        dgpuAppList: [String]
    ) {
        self.backend = backend
        self.xegfxLoaded = xegfxLoaded
        self.legionHybridArmed = legionHybridArmed
        self.dgpuPresent = dgpuPresent
        self.dgpuHeadless = dgpuHeadless
        self.rtd3Hooked = rtd3Hooked
        self.rtd3OffCount = rtd3OffCount
        self.rtd3OnCount = rtd3OnCount
        self.dgpuPowerState = dgpuPowerState
        self.igpuModelName = igpuModelName
        self.igpuVramBytes = igpuVramBytes
        self.igpuCoreMhz = igpuCoreMhz
        self.igpuMinMhz = igpuMinMhz
        self.igpuMaxMhz = igpuMaxMhz
        self.igpuPowerWatts = igpuPowerWatts
        self.xeflipEnabled = xeflipEnabled
        self.xeflipFlips = xeflipFlips
        self.igpuIopOk = igpuIopOk
        self.igpuIopFail = igpuIopFail
        self.igpuFps = igpuFps
        self.igpuVmAllocBytes = igpuVmAllocBytes
        self.igpuCopyLatencyUs = igpuCopyLatencyUs
        self.igpuVblWaitUs = igpuVblWaitUs
        self.igpuIrqCount = igpuIrqCount
        self.igpuMemMisses = igpuMemMisses
        self.igpuExtDpActive = igpuExtDpActive
        self.dgpuModelName = dgpuModelName
        self.dgpuVramTotalBytes = dgpuVramTotalBytes
        self.bootAutoDgpuEnabled = bootAutoDgpuEnabled
        self.dgpuAppList = dgpuAppList
    }

    /// 混合无头 RTD3 模式下禁止常驻 NVRMUserClient；仅在 D0 且已有其他活跃独显客户端时执行单次短读后立即释放。
    static func rusdProbeStrategy(
        nvrmPresent: Bool,
        xegfxLoaded: Bool,
        dgpuHeadless: Bool,
        rtd3Hooked: Bool,
        dgpuPowerState: DgpuPowerState,
        otherDgpuClientCount: Int
    ) -> RusdProbeStrategy {
        guard nvrmPresent else { return .none }
        if dgpuPowerState == .d3cold || dgpuPowerState == .off { return .none }
        if xegfxLoaded && dgpuHeadless && rtd3Hooked {
            return (dgpuPowerState == .d0 && otherDgpuClientCount > 0) ? .oneshotWhenActive : .none
        }
        return .persistent
    }
}
