import Darwin
import Foundation

/// 通过 Mach host_processor_info 计算总/分核负载，并结合 LegionCpuPower 掩码标记大小核倾向。
final class CpuCollector: @unchecked Sendable {
    private struct TickSample {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
    }

    private let lock = NSLock()
    private let brandString: String
    private let physicalCores: Int
    private let logicalCores: Int
    private var previousTicks: [TickSample] = []

    init() {
        self.brandString = SysctlReader.string("machdep.cpu.brand_string") ?? "Intel Core Ultra"
        self.physicalCores = SysctlReader.int("hw.physicalcpu") ?? ProcessInfo.processInfo.processorCount
        self.logicalCores = SysctlReader.int("hw.logicalcpu") ?? ProcessInfo.processInfo.processorCount
    }

    func readSample(cpuStatus: String, freqSample: IntelFreqSample? = nil) -> CpuSnapshot {
        let parsed = EcPowerCollector.parseCpuStatus(cpuStatus)
        var loads = [Double](repeating: 0, count: 3)
        _ = getloadavg(&loads, 3)

        let currentTicks = readCoreTicks()
        var totalUserTicks: UInt64 = 0
        var totalSystemTicks: UInt64 = 0
        var totalIdleTicks: UInt64 = 0
        var coreUsages: [CpuCoreUsage] = []
        coreUsages.reserveCapacity(currentTicks.count)

        lock.lock()
        let prev = previousTicks
        previousTicks = currentTicks
        lock.unlock()

        var allMhz: [Int] = []
        var pMhz: [Int] = []
        var eMhz: [Int] = []

        for idx in 0..<currentTicks.count {
            let cur = currentTicks[idx]
            let prevTick = idx < prev.count ? prev[idx] : cur
            let dUser = UInt64(cur.user &- prevTick.user)
            let dSys = UInt64(cur.system &- prevTick.system)
            let dIdle = UInt64(cur.idle &- prevTick.idle)
            let total = dUser + dSys + dIdle

            totalUserTicks += dUser
            totalSystemTicks += dSys
            totalIdleTicks += dIdle

            let userPct = total > 0 ? Double(dUser) / Double(total) * 100.0 : 0
            let sysPct = total > 0 ? Double(dSys) / Double(total) * 100.0 : 0
            let bit: UInt64 = idx < 64 ? (1 << UInt64(idx)) : 0
            let isFavoured = bit != 0 && (parsed.favoured & bit) != 0
            let isEfficiency = bit != 0 && (parsed.avoid & bit) != 0
            let mhz = freqSample?.coreClockMhz[idx]
            if let mhz {
                allMhz.append(mhz)
                // Arrow Lake 在 avoid 未置位时为 P 核（含 favoured）。
                if isFavoured || !isEfficiency {
                    pMhz.append(mhz)
                } else {
                    eMhz.append(mhz)
                }
            }
            coreUsages.append(
                CpuCoreUsage(
                    id: idx,
                    total: min(max(userPct + sysPct, 0), 100),
                    user: min(max(userPct, 0), 100),
                    system: min(max(sysPct, 0), 100),
                    isFavoured: isFavoured,
                    isEfficiencyHint: isEfficiency,
                    clockMhz: mhz
                )
            )
        }

        let avgMhz = allMhz.isEmpty ? nil : Int((Double(allMhz.reduce(0, +)) / Double(allMhz.count)).rounded())
        let peakMhz = allMhz.max()
        let pAvgMhz = pMhz.isEmpty ? nil : Int((Double(pMhz.reduce(0, +)) / Double(pMhz.count)).rounded())
        let eAvgMhz = eMhz.isEmpty ? nil : Int((Double(eMhz.reduce(0, +)) / Double(eMhz.count)).rounded())

        let grandTotal = totalUserTicks + totalSystemTicks + totalIdleTicks
        let userUsage = grandTotal > 0 ? Double(totalUserTicks) / Double(grandTotal) * 100.0 : 0
        let systemUsage = grandTotal > 0 ? Double(totalSystemTicks) / Double(grandTotal) * 100.0 : 0
        let idleUsage = grandTotal > 0 ? Double(totalIdleTicks) / Double(grandTotal) * 100.0 : 100

        return CpuSnapshot(
            totalUsage: min(max(userUsage + systemUsage, 0), 100),
            userUsage: min(max(userUsage, 0), 100),
            systemUsage: min(max(systemUsage, 0), 100),
            idleUsage: min(max(idleUsage, 0), 100),
            cores: coreUsages,
            logicalCores: currentTicks.isEmpty ? logicalCores : currentTicks.count,
            physicalCores: physicalCores,
            loadAverage1m: loads[0],
            loadAverage5m: loads[1],
            loadAverage15m: loads[2],
            packageWatts: freqSample?.raplPackageWatts ?? parsed.watts,
            packageTempC: parsed.tempC,
            epp: parsed.epp,
            schedMode: parsed.schedMode,
            favouredMask: parsed.favoured,
            avoidMask: parsed.avoid,
            modelName: brandString,
            avgClockMhz: avgMhz,
            peakClockMhz: peakMhz,
            pCoreAvgClockMhz: pAvgMhz,
            eCoreAvgClockMhz: eAvgMhz,
            ringClockMhz: freqSample?.ringClockMhz,
            iaWatts: freqSample?.raplIaWatts
        )
    }

    private func readCoreTicks() -> [TickSample] {
        var cpuCount: natural_t = 0
        var infoArray: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &infoArray,
            &infoCount
        )
        guard kr == KERN_SUCCESS, let infoArray else { return [] }
        defer {
            let size = vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: infoArray), size)
        }

        let stride = Int(CPU_STATE_MAX)
        var samples: [TickSample] = []
        samples.reserveCapacity(Int(cpuCount))
        for i in 0..<Int(cpuCount) {
            let base = i * stride
            guard base + Int(CPU_STATE_IDLE) < Int(infoCount) else { break }
            let user = UInt32(bitPattern: infoArray[base + Int(CPU_STATE_USER)])
                &+ UInt32(bitPattern: infoArray[base + Int(CPU_STATE_NICE)])
            let system = UInt32(bitPattern: infoArray[base + Int(CPU_STATE_SYSTEM)])
            let idle = UInt32(bitPattern: infoArray[base + Int(CPU_STATE_IDLE)])
            samples.append(TickSample(user: user, system: system, idle: idle))
        }
        return samples
    }
}
