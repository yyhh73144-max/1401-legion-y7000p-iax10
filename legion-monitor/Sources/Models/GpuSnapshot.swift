import Foundation

struct GpuSnapshot: Equatable, Sendable {
    let name: String
    let vramAllocatedBytes: Int64
    let vramTotalBytes: Int64
    let vramGrantsDelta: Int64
    let vmAllocBytesDelta: Int64
    let displayRefreshHz: Double?
    let flipsPerSecond: Double
    let iopFramesPerSecond: Double
    let tgpEnabled: Bool?
    let tgpActive: Bool?
    let tgpOnAC: Bool?
    let powerWatts: Double?
    let powerLimitRequestedWatts: Double?
    let powerLimitEnforcedWatts: Double?
    let temperatureC: Double?
    let coreClockMhz: Int?
    let targetCoreClockMhz: Int?
    let memoryClockMhz: Int?
    let videoClockMhz: Int?
    let smClockMhz: Int?
    let pstateRaw: UInt32?
    let utilizationPercent: Double?
    let memoryUtilPercent: Double?
    let nvencUtilPercent: Double?
    let nvdecUtilPercent: Double?
    let throttleReasonsMask: UInt32?
    let fanRpm: Int?
    let sensorAvailable: Bool
    let hybrid: HybridGpuStatus?

    init(
        name: String,
        vramAllocatedBytes: Int64,
        vramTotalBytes: Int64,
        vramGrantsDelta: Int64,
        vmAllocBytesDelta: Int64,
        displayRefreshHz: Double?,
        flipsPerSecond: Double,
        iopFramesPerSecond: Double,
        tgpEnabled: Bool?,
        tgpActive: Bool?,
        tgpOnAC: Bool?,
        powerWatts: Double? = nil,
        powerLimitRequestedWatts: Double? = nil,
        powerLimitEnforcedWatts: Double? = nil,
        temperatureC: Double? = nil,
        coreClockMhz: Int? = nil,
        targetCoreClockMhz: Int? = nil,
        memoryClockMhz: Int? = nil,
        videoClockMhz: Int? = nil,
        smClockMhz: Int? = nil,
        pstateRaw: UInt32? = nil,
        utilizationPercent: Double? = nil,
        memoryUtilPercent: Double? = nil,
        nvencUtilPercent: Double? = nil,
        nvdecUtilPercent: Double? = nil,
        throttleReasonsMask: UInt32? = nil,
        fanRpm: Int? = nil,
        sensorAvailable: Bool = false,
        hybrid: HybridGpuStatus? = nil
    ) {
        self.name = name
        self.vramAllocatedBytes = vramAllocatedBytes
        self.vramTotalBytes = vramTotalBytes
        self.vramGrantsDelta = vramGrantsDelta
        self.vmAllocBytesDelta = vmAllocBytesDelta
        self.displayRefreshHz = displayRefreshHz
        self.flipsPerSecond = flipsPerSecond
        self.iopFramesPerSecond = iopFramesPerSecond
        self.tgpEnabled = tgpEnabled
        self.tgpActive = tgpActive
        self.tgpOnAC = tgpOnAC
        self.powerWatts = powerWatts
        self.powerLimitRequestedWatts = powerLimitRequestedWatts
        self.powerLimitEnforcedWatts = powerLimitEnforcedWatts
        self.temperatureC = temperatureC
        self.coreClockMhz = coreClockMhz
        self.targetCoreClockMhz = targetCoreClockMhz
        self.memoryClockMhz = memoryClockMhz
        self.videoClockMhz = videoClockMhz
        self.smClockMhz = smClockMhz
        self.pstateRaw = pstateRaw
        self.utilizationPercent = utilizationPercent
        self.memoryUtilPercent = memoryUtilPercent
        self.nvencUtilPercent = nvencUtilPercent
        self.nvdecUtilPercent = nvdecUtilPercent
        self.throttleReasonsMask = throttleReasonsMask
        self.fanRpm = fanRpm
        self.sensorAvailable = sensorAvailable
        self.hybrid = hybrid
    }

    var pstateLabel: String? {
        pstateRaw.flatMap(GpuThrottleReason.pstateLabel(fromMask:))
    }

    var throttleReasons: [GpuThrottleReason] {
        throttleReasonsMask.map(GpuThrottleReason.decode(mask:)) ?? []
    }

    var powerLimitFraction: Double? {
        guard let powerWatts, let limit = powerLimitEnforcedWatts, limit > 0 else { return nil }
        return min(max(powerWatts / limit, 0), 1)
    }

    var vramUsedPercent: Double {
        guard vramTotalBytes > 0 else { return 0 }
        return min(max(Double(vramAllocatedBytes) / Double(vramTotalBytes) * 100.0, 0), 100)
    }
}
