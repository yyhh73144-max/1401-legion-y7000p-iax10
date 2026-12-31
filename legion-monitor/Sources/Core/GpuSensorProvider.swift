import CoreGraphics
import Foundation
import IOKit

protocol GpuSensorProvider: Sendable {
    func readSample(deltaSeconds: Double, igpuPowerWatts: Double?) -> GpuSnapshot
}

/// 读取 NVRM / NVAccel 真实 sysctl 计数，并通过只读 NV00DE (RM_USER_SHARED_DATA) 内存映射采集 RTX 温度/功耗/频率/占用/P-State。
final class NvrmSysctlCollector: GpuSensorProvider, @unchecked Sendable {
    private static let fallbackName = "NVIDIA GeForce RTX 5060 Laptop GPU"
    private static let fallbackVramBytes: Int64 = 8 * 1024 * 1024 * 1024
    private static let rusdRetryInterval: TimeInterval = 5.0
    private static let oneshotProbeInterval: TimeInterval = 2.0
    private static let oneshotCacheTtl: TimeInterval = 3.5

    private let lock = NSLock()
    private let hybridCollector = HybridGpuCollector()
    private let gpuName: String
    private let vramTotalBytes: Int64
    private var previousGrants: Int64?
    private var previousVmAlloc: Int64?
    private var previousFlips: UInt64?
    private var previousIopOk: UInt64?
    private var previousIgFrames: UInt64?
    private var rusdClient: OpaquePointer?
    private var lastRusdOpenAttempt: TimeInterval = 0
    private var consecutiveRusdMisses = 0
    private var lastOneshotProbe: TimeInterval = 0
    private var cachedOneshotSample: LegionNvrmRusdSample?
    private var cachedOneshotTimestamp: TimeInterval = 0

    init() {
        let info = Self.readRegistryGpuInfo()
        self.gpuName = info.name
        self.vramTotalBytes = info.vramTotalBytes
    }

    deinit {
        lock.lock()
        if let rusdClient {
            legion_nvrm_rusd_close(rusdClient)
            self.rusdClient = nil
        }
        lock.unlock()
    }

    func readSample(deltaSeconds: Double, igpuPowerWatts: Double? = nil) -> GpuSnapshot {
        let tgpEnable = SysctlReader.int("debug.nvrm_tgp_enable").map { $0 != 0 }
        let tgpState = SysctlReader.int("debug.nvrm_tgp_state").map { $0 != 0 }
        let tgpAC = SysctlReader.int("debug.nvrm_tgp_ac").map { $0 != 0 }
        let grants = SysctlReader.int64("debug.nvrmfb_vram_grant_bytes") ?? 0
        let releases = SysctlReader.int64("debug.nvrmfb_vram_release_bytes") ?? 0
        let iopOk = SysctlReader.uint64("debug.nvaccel_iop_ok") ?? 0
        let iopFlips = SysctlReader.uint64("debug.nvaccel_iop_flips") ?? 0
        let vmAlloc = SysctlReader.int64("debug.nvaccel_vm_alloc_bytes") ?? 0
        let nvrmPresent = tgpEnable != nil
            || SysctlReader.int("debug.nvaccel_headless") != nil
            || SysctlReader.int("debug.nvaccel_iop") != nil
        let initialHybrid = hybridCollector.readStatus(
            nvrmPresent: nvrmPresent,
            igpuPowerWatts: igpuPowerWatts,
            dgpuModelName: gpuName,
            dgpuVramTotalBytes: vramTotalBytes
        )
        let igFrames = initialHybrid.igpuIopOk + initialHybrid.xeflipFlips

        let vramAllocated = max(0, grants - releases)
        let dt = deltaSeconds > 0 ? deltaSeconds : 0

        var grantsDelta: Int64 = 0
        var vmAllocDelta: Int64 = 0
        var flipsPerSec = 0.0
        var iopPerSec = 0.0
        var igpuFps = 0.0
        var rusd = LegionNvrmRusdSample()
        var hasRusd = false

        let isHybridHeadlessRtd3D0 = nvrmPresent
            && initialHybrid.xegfxLoaded
            && initialHybrid.dgpuHeadless
            && initialHybrid.rtd3Hooked
            && initialHybrid.rtd3Enabled
            && initialHybrid.dgpuPowerState == .d0
        let otherDgpuClients = isHybridHeadlessRtd3D0 ? HybridGpuCollector.countDgpuUserClients() : 0
        let probeStrategy = HybridGpuStatus.rusdProbeStrategy(
            nvrmPresent: nvrmPresent,
            xegfxLoaded: initialHybrid.xegfxLoaded,
            dgpuHeadless: initialHybrid.dgpuHeadless,
            rtd3Hooked: initialHybrid.rtd3Hooked,
            rtd3Enabled: initialHybrid.rtd3Enabled,
            dgpuPowerState: initialHybrid.dgpuPowerState,
            otherDgpuClientCount: otherDgpuClients
        )

        lock.lock()
        if let prev = previousGrants, grants >= prev {
            grantsDelta = grants - prev
        }
        if let prev = previousVmAlloc, vmAlloc >= prev {
            vmAllocDelta = vmAlloc - prev
        }
        if dt > 0, let prevFlips = previousFlips, iopFlips >= prevFlips {
            flipsPerSec = Double(iopFlips - prevFlips) / dt
        }
        if dt > 0, let prevOk = previousIopOk, iopOk >= prevOk {
            iopPerSec = Double(iopOk - prevOk) / dt
        }
        if initialHybrid.xegfxLoaded, dt > 0, let prevIg = previousIgFrames, igFrames >= prevIg {
            igpuFps = Double(igFrames - prevIg) / dt
        }
        previousGrants = grants
        previousVmAlloc = vmAlloc
        previousFlips = iopFlips
        previousIopOk = iopOk
        previousIgFrames = igFrames

        let now = ProcessInfo.processInfo.systemUptime
        switch probeStrategy {
        case .persistent:
            cachedOneshotSample = nil
            if rusdClient == nil && (lastRusdOpenAttempt == 0 || (now - lastRusdOpenAttempt) >= Self.rusdRetryInterval) {
                lastRusdOpenAttempt = now
                rusdClient = legion_nvrm_rusd_open(0)
            }
            if let client = rusdClient {
                if legion_nvrm_rusd_read(client, &rusd) != 0 && rusd.valid != 0 {
                    hasRusd = true
                    consecutiveRusdMisses = 0
                } else {
                    consecutiveRusdMisses += 1
                    // 休眠唤醒后映射可能失效，连续失败 5 次即释放并允许下次退避重连。
                    if consecutiveRusdMisses >= 5 {
                        legion_nvrm_rusd_close(client)
                        rusdClient = nil
                        consecutiveRusdMisses = 0
                        lastRusdOpenAttempt = now
                    }
                }
            }
        case .oneshotWhenActive:
            if let client = rusdClient {
                legion_nvrm_rusd_close(client)
                rusdClient = nil
                consecutiveRusdMisses = 0
            }
            if lastOneshotProbe == 0 || (now - lastOneshotProbe) >= Self.oneshotProbeInterval {
                lastOneshotProbe = now
                // 短读前二次确认仍处于 D0，避免与 60s RTD3 休眠转换竞态。
                let stillD0 = (SysctlReader.int("debug.legionhybrid_rtd3_state") ?? 3) < 3
                if stillD0, let tempClient = legion_nvrm_rusd_open(0) {
                    var fresh = LegionNvrmRusdSample()
                    let ok = legion_nvrm_rusd_read(tempClient, &fresh) != 0 && fresh.valid != 0
                    legion_nvrm_rusd_close(tempClient)
                    if ok {
                        cachedOneshotSample = fresh
                        cachedOneshotTimestamp = now
                    } else {
                        cachedOneshotSample = nil
                    }
                }
            }
            if let cached = cachedOneshotSample, (now - cachedOneshotTimestamp) <= Self.oneshotCacheTtl {
                rusd = cached
                hasRusd = true
            }
        case .none:
            cachedOneshotSample = nil
            lastOneshotProbe = 0
            if let client = rusdClient, initialHybrid.dgpuPowerState != .d3cold {
                // 仅在 D0 或离线态释放连接，避免在 D3cold 中调用 NV_ESC_RM_FREE 意外触发 PM-gate 唤醒。
                legion_nvrm_rusd_close(client)
                rusdClient = nil
                consecutiveRusdMisses = 0
            }
        }
        lock.unlock()

        let hybridStatus = HybridGpuStatus(
            biosMode: initialHybrid.biosMode,
            backend: initialHybrid.backend,
            xegfxLoaded: initialHybrid.xegfxLoaded,
            legionHybridArmed: initialHybrid.legionHybridArmed,
            dgpuPciPresent: initialHybrid.dgpuPciPresent,
            dgpuPresent: initialHybrid.dgpuPresent,
            dgpuHeadless: initialHybrid.dgpuHeadless,
            dgpuProbeNote: initialHybrid.dgpuProbeNote,
            rtd3Hooked: initialHybrid.rtd3Hooked,
            rtd3Enabled: initialHybrid.rtd3Enabled,
            rtd3OffCount: initialHybrid.rtd3OffCount,
            rtd3OnCount: initialHybrid.rtd3OnCount,
            dgpuPowerState: initialHybrid.dgpuPowerState,
            igpuModelName: initialHybrid.igpuModelName,
            igpuVramBytes: initialHybrid.igpuVramBytes,
            igpuCoreMhz: initialHybrid.igpuCoreMhz,
            igpuMinMhz: initialHybrid.igpuMinMhz,
            igpuMaxMhz: initialHybrid.igpuMaxMhz,
            igpuPowerWatts: igpuPowerWatts,
            xeflipEnabled: initialHybrid.xeflipEnabled,
            xeflipFlips: initialHybrid.xeflipFlips,
            igpuIopOk: initialHybrid.igpuIopOk,
            igpuIopFail: initialHybrid.igpuIopFail,
            igpuFps: igpuFps,
            igpuVmAllocBytes: initialHybrid.igpuVmAllocBytes,
            igpuCopyLatencyUs: initialHybrid.igpuCopyLatencyUs,
            igpuVblWaitUs: initialHybrid.igpuVblWaitUs,
            igpuIrqCount: initialHybrid.igpuIrqCount,
            igpuMemMisses: initialHybrid.igpuMemMisses,
            igpuExtDpActive: initialHybrid.igpuExtDpActive,
            dgpuModelName: gpuName,
            dgpuVramTotalBytes: vramTotalBytes,
            routingMode: initialHybrid.routingMode,
            bootAutoDgpuEnabled: initialHybrid.bootAutoDgpuEnabled,
            dgpuAppList: initialHybrid.dgpuAppList
        )

        let refreshHz: Double? = CGDisplayCopyDisplayMode(CGMainDisplayID()).flatMap { mode in
            mode.refreshRate > 0 ? mode.refreshRate : nil
        }

        let powerWatts: Double? = {
            if hasRusd && rusd.has_power != 0 { return rusd.power_w }
            if hybridStatus.dgpuPowerState == .d3cold || hybridStatus.dgpuPowerState == .off { return 0.0 }
            return nil
        }()
        let limitReq: Double? = (hasRusd && rusd.has_power_limit != 0 && rusd.power_limit_requested_w > 0)
            ? rusd.power_limit_requested_w
            : nil
        let limitEnf: Double? = (hasRusd && rusd.has_power_limit != 0 && rusd.power_limit_enforced_w > 0)
            ? rusd.power_limit_enforced_w
            : nil
        let tempC: Double? = (hasRusd && rusd.has_temperature != 0) ? rusd.temperature_c : nil
        let coreMhz: Int? = (hasRusd && rusd.has_clocks != 0 && rusd.clock_graphics_mhz > 0) ? Int(rusd.clock_graphics_mhz) : nil
        let targetCoreMhz: Int? = (hasRusd && rusd.has_clocks != 0 && rusd.clock_graphics_target_mhz > 0) ? Int(rusd.clock_graphics_target_mhz) : nil
        let memMhz: Int? = (hasRusd && rusd.has_clocks != 0 && rusd.clock_memory_mhz > 0) ? Int(rusd.clock_memory_mhz) : nil
        let vidMhz: Int? = (hasRusd && rusd.has_clocks != 0 && rusd.clock_video_mhz > 0) ? Int(rusd.clock_video_mhz) : nil
        let smMhz: Int? = (hasRusd && rusd.has_clocks != 0 && rusd.clock_sm_mhz > 0) ? Int(rusd.clock_sm_mhz) : nil
        let pstateRaw: UInt32? = (hasRusd && rusd.has_pstate != 0) ? rusd.pstate_raw : nil
        let utilGpu: Double? = (hasRusd && rusd.has_util != 0) ? Double(rusd.util_gpu_pct) : nil
        let utilMem: Double? = (hasRusd && rusd.has_util != 0) ? Double(rusd.util_memory_pct) : nil
        let utilNvenc: Double? = (hasRusd && rusd.has_util != 0) ? Double(rusd.util_nvenc_pct) : nil
        let utilNvdec: Double? = (hasRusd && rusd.has_util != 0) ? Double(rusd.util_nvdec_pct) : nil
        let throttleMask: UInt32? = (hasRusd && rusd.has_throttle != 0) ? rusd.throttle_reasons : nil
        let fanRpm: Int? = (hasRusd && rusd.has_fan != 0 && rusd.fan_rpm > 0) ? Int(rusd.fan_rpm) : nil

        let showIgpuFallback = hybridStatus.biosMode != .discrete && hybridStatus.xegfxLoaded && !hasRusd
        let reportedName = showIgpuFallback ? hybridStatus.igpuModelName : gpuName
        let reportedVramTotal = showIgpuFallback && hybridStatus.igpuVramBytes > 0 ? hybridStatus.igpuVramBytes : vramTotalBytes
        let reportedCoreClock = showIgpuFallback ? hybridStatus.igpuCoreMhz : coreMhz
        let reportedTargetClock = showIgpuFallback ? hybridStatus.igpuMaxMhz : targetCoreMhz
        let exposedHybrid: HybridGpuStatus? = (
            hybridStatus.xegfxLoaded
                || hybridStatus.legionHybridArmed
                || hybridStatus.biosMode != .unknown
                || hybridStatus.dgpuPowerState == .bootFallback
        ) ? hybridStatus : nil

        return GpuSnapshot(
            name: reportedName,
            vramAllocatedBytes: vramAllocated,
            vramTotalBytes: reportedVramTotal,
            vramGrantsDelta: grantsDelta,
            vmAllocBytesDelta: vmAllocDelta,
            displayRefreshHz: refreshHz,
            flipsPerSecond: flipsPerSec,
            iopFramesPerSecond: iopPerSec,
            tgpEnabled: tgpEnable,
            tgpActive: tgpState,
            tgpOnAC: tgpAC,
            powerWatts: powerWatts,
            powerLimitRequestedWatts: limitReq,
            powerLimitEnforcedWatts: limitEnf,
            temperatureC: tempC,
            coreClockMhz: reportedCoreClock,
            targetCoreClockMhz: reportedTargetClock,
            memoryClockMhz: memMhz,
            videoClockMhz: vidMhz,
            smClockMhz: smMhz,
            pstateRaw: pstateRaw,
            utilizationPercent: utilGpu,
            memoryUtilPercent: utilMem,
            nvencUtilPercent: utilNvenc,
            nvdecUtilPercent: utilNvdec,
            throttleReasonsMask: throttleMask,
            fanRpm: fanRpm,
            sensorAvailable: hasRusd,
            hybrid: exposedHybrid
        )
    }

    private static func readRegistryGpuInfo() -> (name: String, vramTotalBytes: Int64) {
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPCIDevice"), &iterator)
        guard kr == KERN_SUCCESS, iterator != 0 else {
            return (fallbackName, fallbackVramBytes)
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }

            let vramProp = IORegistryEntryCreateCFProperty(entry, "VRAM,totalsize" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                ?? IORegistryEntryCreateCFProperty(entry, "VRAM" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            guard let vramBytes = extractInt64(vramProp), vramBytes > 0 else {
                continue
            }

            var modelName = fallbackName
            if let modelRaw = IORegistryEntryCreateCFProperty(entry, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                if let data = modelRaw as? Data {
                    let trimmed = data.prefix { $0 != 0 }
                    let decoded = String(decoding: trimmed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !decoded.isEmpty { modelName = decoded }
                } else if let str = modelRaw as? String, !str.isEmpty {
                    modelName = str
                }
            }
            return (modelName, vramBytes)
        }
        return (fallbackName, fallbackVramBytes)
    }

    private static func extractInt64(_ raw: AnyObject?) -> Int64? {
        guard let raw else { return nil }
        if let num = raw as? NSNumber {
            return num.int64Value
        }
        if let data = raw as? Data, data.count >= 8 {
            return data.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }
        }
        if let data = raw as? Data, data.count >= 4 {
            return Int64(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        }
        return nil
    }
}
