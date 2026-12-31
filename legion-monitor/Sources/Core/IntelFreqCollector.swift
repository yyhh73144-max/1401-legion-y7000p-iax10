import CoreFoundation
import Darwin
import Foundation

struct IntelFreqSample: Equatable, Sendable {
    let coreClockMhz: [Int: Int]
    let ringClockMhz: Int?
    let raplPackageWatts: Double?
    let raplIaWatts: Double?
    let raplGtWatts: Double?
}

/// 通过 macOS 内建 `/usr/lib/libIOReport.dylib` 订阅 `pmtelemetry_cpu/msr`，
/// 非 root 读取每核 APERF/MPERF 真实运行频率、Ring 时钟与 RAPL 功耗，无需额外 kext。
final class IntelFreqCollector: @unchecked Sendable {
    private typealias CopyChannelsInGroupFn = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias CreateSubscriptionFn = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?) -> UnsafeMutableRawPointer?
    private typealias CreateSamplesFn = @convention(c) (UnsafeMutableRawPointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias GetChannelNameFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias GetSimpleIntFn = @convention(c) (CFDictionary, Int32) -> Int64

    private struct CounterSnapshot {
        let timestamp: TimeInterval
        let mcnt: [Int: UInt64]
        let acnt: [Int: UInt64]
        let pkgEnergy: UInt64?
        let pp0Energy: UInt64?
        let pp1Energy: UInt64?
        let energyUnitJoules: Double
        let ringClockMhz: Int?
    }

    private let lock = NSLock()
    private let tscMhz: Double
    private var dylibHandle: UnsafeMutableRawPointer?
    private var subscription: UnsafeMutableRawPointer?
    private var subscribedChannels: CFMutableDictionary?
    private var createSamplesFn: CreateSamplesFn?
    private var getChannelNameFn: GetChannelNameFn?
    private var getSimpleIntFn: GetSimpleIntFn?
    private var previous: CounterSnapshot?
    private var initAttempted = false

    init() {
        let tscHz = SysctlReader.uint64("machdep.tsc.frequency") ?? 0
        self.tscMhz = tscHz > 100_000_000 ? Double(tscHz) / 1_000_000.0 : 0
    }

    deinit {
        lock.lock()
        if let subscribedChannels {
            Unmanaged.passUnretained(subscribedChannels).release()
            self.subscribedChannels = nil
        }
        if let subscription {
            Unmanaged<AnyObject>.fromOpaque(subscription).release()
            self.subscription = nil
        }
        if let dylibHandle {
            dlclose(dylibHandle)
            self.dylibHandle = nil
        }
        lock.unlock()
    }

    func readSample() -> IntelFreqSample {
        guard tscMhz > 0 else {
            return IntelFreqSample(coreClockMhz: [:], ringClockMhz: nil, raplPackageWatts: nil, raplIaWatts: nil, raplGtWatts: nil)
        }

        lock.lock()
        defer { lock.unlock() }

        if !initAttempted {
            initAttempted = true
            setupLocked()
        }

        guard let current = captureCountersLocked() else {
            return IntelFreqSample(coreClockMhz: [:], ringClockMhz: nil, raplPackageWatts: nil, raplIaWatts: nil, raplGtWatts: nil)
        }

        defer { previous = current }
        guard let prev = previous else {
            return IntelFreqSample(
                coreClockMhz: [:],
                ringClockMhz: current.ringClockMhz,
                raplPackageWatts: nil,
                raplIaWatts: nil,
                raplGtWatts: nil
            )
        }

        let dt = current.timestamp - prev.timestamp
        guard dt > 0.05 else {
            return IntelFreqSample(
                coreClockMhz: [:],
                ringClockMhz: current.ringClockMhz,
                raplPackageWatts: nil,
                raplIaWatts: nil,
                raplGtWatts: nil
            )
        }

        var coreMhz: [Int: Int] = [:]
        for (idx, mCur) in current.mcnt {
            guard let mPrev = prev.mcnt[idx],
                  let aCur = current.acnt[idx],
                  let aPrev = prev.acnt[idx] else {
                continue
            }
            let dM = mCur &- mPrev
            let dA = aCur &- aPrev
            // 极短 C0 驻留周期会产生噪声毛刺，过滤低计数值与越界比率。
            guard dM >= 50_000 else { continue }
            let mhz = tscMhz * (Double(dA) / Double(dM))
            if mhz >= 400.0 && mhz <= 6500.0 {
                coreMhz[idx] = Int(mhz.rounded())
            }
        }

        let pkgWatts = Self.energyWatts(current: current.pkgEnergy, previous: prev.pkgEnergy, unitJoules: current.energyUnitJoules, dt: dt, maxWatts: 400.0)
        let iaWatts = Self.energyWatts(current: current.pp0Energy, previous: prev.pp0Energy, unitJoules: current.energyUnitJoules, dt: dt, maxWatts: 400.0)
        let gtWatts = Self.energyWatts(current: current.pp1Energy, previous: prev.pp1Energy, unitJoules: current.energyUnitJoules, dt: dt, maxWatts: 150.0)

        return IntelFreqSample(
            coreClockMhz: coreMhz,
            ringClockMhz: current.ringClockMhz,
            raplPackageWatts: pkgWatts,
            raplIaWatts: iaWatts,
            raplGtWatts: gtWatts
        )
    }

    private static func energyWatts(
        current: UInt64?,
        previous: UInt64?,
        unitJoules: Double,
        dt: TimeInterval,
        maxWatts: Double
    ) -> Double? {
        guard let curE = current, let prevE = previous, dt > 0 else { return nil }
        let delta = (curE &- prevE) & 0xFFFF_FFFF
        let watts = Double(delta) * unitJoules / dt
        return (watts >= 0.0 && watts <= maxWatts) ? watts : nil
    }

    private func setupLocked() {
        guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY | RTLD_LOCAL) else {
            return
        }
        guard let copySym = dlsym(handle, "IOReportCopyChannelsInGroup"),
              let subSym = dlsym(handle, "IOReportCreateSubscription"),
              let sampSym = dlsym(handle, "IOReportCreateSamples"),
              let nameSym = dlsym(handle, "IOReportChannelGetChannelName"),
              let intSym = dlsym(handle, "IOReportSimpleGetIntegerValue") else {
            dlclose(handle)
            return
        }

        let copyFn = unsafeBitCast(copySym, to: CopyChannelsInGroupFn.self)
        let subFn = unsafeBitCast(subSym, to: CreateSubscriptionFn.self)
        let sampFn = unsafeBitCast(sampSym, to: CreateSamplesFn.self)
        let nameFn = unsafeBitCast(nameSym, to: GetChannelNameFn.self)
        let intFn = unsafeBitCast(intSym, to: GetSimpleIntFn.self)

        guard let channelsDict = copyFn("pmtelemetry_cpu" as CFString, "msr" as CFString, 0, 0, 0)?.takeRetainedValue() else {
            dlclose(handle)
            return
        }
        let mutableChannels = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, channelsDict)
        guard let mutableChannels else {
            dlclose(handle)
            return
        }

        var subbedRef: Unmanaged<CFMutableDictionary>?
        guard let sub = subFn(nil, mutableChannels, &subbedRef, 0, nil),
              let subbed = subbedRef?.takeRetainedValue() else {
            dlclose(handle)
            return
        }

        self.dylibHandle = handle
        self.subscription = sub
        // 持有 CFMutableDictionary 所有权至 deinit 释放。
        self.subscribedChannels = Unmanaged.passRetained(subbed).takeUnretainedValue()
        self.createSamplesFn = sampFn
        self.getChannelNameFn = nameFn
        self.getSimpleIntFn = intFn
    }

    private func captureCountersLocked() -> CounterSnapshot? {
        guard let subscription,
              let subscribedChannels,
              let createSamplesFn,
              let getChannelNameFn,
              let getSimpleIntFn else {
            return nil
        }

        guard let sampleDict = createSamplesFn(subscription, subscribedChannels, nil)?.takeRetainedValue() else {
            return nil
        }
        let rawMap = sampleDict as NSDictionary
        guard let channels = rawMap["IOReportChannels"] as? [CFDictionary] else {
            return nil
        }

        var mcnt: [Int: UInt64] = [:]
        var acnt: [Int: UInt64] = [:]
        var pkgEnergy: UInt64?
        var pp0Energy: UInt64?
        var pp1Energy: UInt64?
        var energyUnit = 1.0 / 16384.0
        var ringMhz: Int?

        for ch in channels {
            guard let name = getChannelNameFn(ch)?.takeUnretainedValue() as String? else {
                continue
            }
            let rawVal = UInt64(bitPattern: getSimpleIntFn(ch, 0))
            if name.hasPrefix("MSR_IA32_MCNT ") {
                if let idx = Int(name.dropFirst(14)) {
                    mcnt[idx] = rawVal
                }
            } else if name.hasPrefix("MSR_IA32_ACNT ") {
                if let idx = Int(name.dropFirst(14)) {
                    acnt[idx] = rawVal
                }
            } else if name == "MSR_IA32_PKG_ENERGY_STATUS" {
                pkgEnergy = rawVal
            } else if name == "MSR_IA32_PP0_ENERGY_STATUS" {
                pp0Energy = rawVal
            } else if name == "MSR_IA32_PP1_ENERGY_STATUS" {
                pp1Energy = rawVal
            } else if name == "MSR_IA32_PKG_POWER_SKU_UNIT" {
                let shift = Int((rawVal >> 8) & 0x1F)
                if (0...20).contains(shift) {
                    energyUnit = 1.0 / Double(1 << shift)
                }
            } else if name == "MSR_IA32_RING_PERF_STATUS" {
                let ratio = Int(rawVal & 0x7F)
                let mhz = ratio * 100
                if (400...6000).contains(mhz) {
                    ringMhz = mhz
                }
            }
        }

        return CounterSnapshot(
            timestamp: ProcessInfo.processInfo.systemUptime,
            mcnt: mcnt,
            acnt: acnt,
            pkgEnergy: pkgEnergy,
            pp0Energy: pp0Energy,
            pp1Energy: pp1Energy,
            energyUnitJoules: energyUnit,
            ringClockMhz: ringMhz
        )
    }
}
