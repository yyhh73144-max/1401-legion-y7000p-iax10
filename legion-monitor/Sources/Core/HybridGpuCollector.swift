import Foundation
import IOKit

/// 采集 Intel Xe-LPG 核显运行状态与 LegionHybrid 独显电源/分流配置，供双显状态展示与切换复用。
final class HybridGpuCollector: @unchecked Sendable {
    static let dgpuListPath = "/Library/GPUBundles/nvmtl-dgpu.txt"
    static let dgpuListBackupPath = "/Library/XeGfx/desktop/nvmtl-dgpu.hybrid.txt"
    static let autoOffFlagPath = "/Library/XeGfx/desktop/hybrid-auto-off"
    static let dgpuOnlyFlagPath = "/Library/XeGfx/desktop/hybrid-dgpu-only"
    private static let fallbackIgpuName = "Intel Arrow Lake Xe-LPG"

    private let cachedIgpuInfo: (name: String, vramBytes: Int64)

    init() {
        self.cachedIgpuInfo = Self.readIgpuRegistryInfo()
    }

    func readStatus(
        nvrmPresent: Bool,
        igpuFps: Double = 0,
        igpuPowerWatts: Double? = nil,
        dgpuModelName: String = "NVIDIA GeForce RTX 5060 Laptop GPU",
        dgpuVramTotalBytes: Int64 = 8 * 1024 * 1024 * 1024
    ) -> HybridGpuStatus {
        let stage = SysctlReader.int("debug.xegfx_stage") ?? 0
        let xegfxLoaded = stage > 0
        let biosMode = BiosGraphicsMode.from(rawMuxState: SysctlReader.int("debug.legionhybrid_mux_state"))
        let armed = (SysctlReader.int("debug.legionhybrid_armed") ?? 0) != 0
        let dgpuHeadless = (SysctlReader.int("debug.nvaccel_headless") ?? 0) != 0
        let dgpuPci = Self.readDgpuPciInfo()
        let rtd3Hooked = (SysctlReader.int("debug.legionhybrid_rtd3_hooked") ?? 0) != 0
        let rtd3Enabled = (SysctlReader.int("debug.legionhybrid_rtd3_enable") ?? 1) != 0
        let rtd3OffCount = SysctlReader.int("debug.legionhybrid_rtd3_off_count") ?? 0
        let rtd3OnCount = SysctlReader.int("debug.legionhybrid_rtd3_on_count") ?? 0
        let rtd3State = SysctlReader.int("debug.legionhybrid_rtd3_state")
        let slpc = Self.parseSlpc(SysctlReader.string("debug.xegfx_slpc") ?? "")
        let xeflipEnabled = (SysctlReader.int("debug.nvaccel_xeflip") ?? 0) != 0
        let xeflipFlips = SysctlReader.uint64("debug.nvaccel_xeflip_flips") ?? 0
        let iopOk = SysctlReader.uint64("debug.xegfx_iop_ok") ?? 0
        let iopFail = SysctlReader.uint64("debug.xegfx_iop_fail") ?? 0
        let vmAlloc = SysctlReader.int64("debug.xegfx_vm_alloc_bytes") ?? 0
        let vmDealloc = SysctlReader.int64("debug.xegfx_vm_dealloc_bytes") ?? 0
        let igpuVmBytes = max(0, vmAlloc - vmDealloc)
        let copyLatencyUs = SysctlReader.int("debug.xegfx_iop_copy_us")
        let vblWaitUs = SysctlReader.int("debug.xegfx_iop_vbl_wait_us")
        let spinRaw = SysctlReader.string("debug.xegfx_spin") ?? ""
        let memRaw = SysctlReader.string("debug.xegfx_mem") ?? ""
        let extDpRaw = SysctlReader.string("debug.xegfx_extdp_status") ?? ""
        let irqCount = Self.parseUInt64Token("irqs", in: spinRaw) ?? 0
        let memMisses = Self.parseUInt64Token("misses", in: memRaw).map(Int.init) ?? 0
        let extDpActive = extDpRaw.contains("active=1")
        let fm = FileManager.default
        let autoOffExists = fm.fileExists(atPath: Self.autoOffFlagPath)
        let dgpuOnlyExists = fm.fileExists(atPath: Self.dgpuOnlyFlagPath)
        let routingMode = GpuRoutingMode.resolve(autoOffExists: autoOffExists, dgpuOnlyExists: dgpuOnlyExists)
        let autoEnabled = routingMode != .igpuOnly
        // 纯独显模式下 live nvmtl-dgpu.txt 为通配符 "*"，优先读取备份文件展示用户原有按应用名单。
        let appListPath = (routingMode == .dgpuOnly && fm.fileExists(atPath: Self.dgpuListBackupPath))
            ? Self.dgpuListBackupPath
            : Self.dgpuListPath
        let appListText = (try? String(contentsOfFile: appListPath, encoding: .utf8)) ?? ""
        let appList = Self.parseDgpuAppList(appListText)

        let dgpuState = Self.resolveDgpuPowerState(
            nvrmPresent: nvrmPresent,
            rtd3State: rtd3State,
            dgpuPciPresent: dgpuPci.present,
            armed: armed
        )
        let backend = Self.resolveBackend(
            biosMode: biosMode,
            xegfxLoaded: xegfxLoaded,
            nvrmPresent: nvrmPresent
        )

        return HybridGpuStatus(
            biosMode: biosMode,
            backend: backend,
            xegfxLoaded: xegfxLoaded,
            legionHybridArmed: armed,
            dgpuPciPresent: dgpuPci.present,
            dgpuPresent: nvrmPresent,
            dgpuHeadless: dgpuHeadless,
            dgpuProbeNote: dgpuPci.probeNote,
            rtd3Hooked: rtd3Hooked,
            rtd3Enabled: rtd3Enabled,
            rtd3OffCount: rtd3OffCount,
            rtd3OnCount: rtd3OnCount,
            dgpuPowerState: dgpuState,
            igpuModelName: cachedIgpuInfo.name,
            igpuVramBytes: cachedIgpuInfo.vramBytes,
            igpuCoreMhz: slpc.actMhz,
            igpuMinMhz: slpc.minMhz,
            igpuMaxMhz: slpc.maxMhz,
            igpuPowerWatts: igpuPowerWatts,
            xeflipEnabled: xeflipEnabled,
            xeflipFlips: xeflipFlips,
            igpuIopOk: iopOk,
            igpuIopFail: iopFail,
            igpuFps: igpuFps,
            igpuVmAllocBytes: igpuVmBytes,
            igpuCopyLatencyUs: copyLatencyUs,
            igpuVblWaitUs: vblWaitUs,
            igpuIrqCount: irqCount,
            igpuMemMisses: memMisses,
            igpuExtDpActive: extDpActive,
            dgpuModelName: dgpuModelName,
            dgpuVramTotalBytes: dgpuVramTotalBytes,
            routingMode: routingMode,
            bootAutoDgpuEnabled: autoEnabled,
            dgpuAppList: appList
        )
    }

    /// 统计当前挂载在 NVRM 与 NV* IOAccelerator 下的 IOUserClient 数量，用于判定是否存在其他活跃独显进程。
    static func countDgpuUserClients() -> Int {
        var total = 0
        let nvrm = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVRM"))
        if nvrm != 0 {
            total += countUserClientChildren(of: nvrm)
            IOObjectRelease(nvrm)
        }
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)
        if kr == KERN_SUCCESS, iterator != 0 {
            defer { IOObjectRelease(iterator) }
            while true {
                let entry = IOIteratorNext(iterator)
                guard entry != 0 else { break }
                defer { IOObjectRelease(entry) }
                var className = [CChar](repeating: 0, count: 128)
                if IOObjectGetClass(entry, &className) == KERN_SUCCESS {
                    let name = String(decoding: className.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
                    if name.hasPrefix("NV") {
                        total += countUserClientChildren(of: entry)
                    }
                }
            }
        }
        return total
    }

    private static func countUserClientChildren(of service: io_registry_entry_t) -> Int {
        var iter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &iter) == KERN_SUCCESS, iter != 0 else {
            return 0
        }
        defer { IOObjectRelease(iter) }
        var count = 0
        while true {
            let child = IOIteratorNext(iter)
            guard child != 0 else { break }
            if IOObjectConformsTo(child, "IOUserClient") != 0 {
                count += 1
            }
            IOObjectRelease(child)
        }
        return count
    }

    static func parseUInt64Token(_ key: String, in raw: String) -> UInt64? {
        let tokens = raw.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" })
        for idx in tokens.indices {
            if tokens[idx] == key {
                let next = tokens.index(after: idx)
                if next < tokens.endIndex, let val = UInt64(tokens[next]) {
                    return val
                }
            }
            if tokens[idx].hasPrefix("\(key)=") {
                let valStr = tokens[idx].dropFirst(key.count + 1)
                if let val = UInt64(valStr) {
                    return val
                }
            }
        }
        return nil
    }

    static func parseSlpc(_ raw: String) -> (actMhz: Int?, minMhz: Int?, maxMhz: Int?) {
        var act: Int?
        var minSoft: Int?
        var maxSoft: Int?
        for token in raw.split(separator: " ") {
            let parts = token.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, let value = Int(parts[1]) else { continue }
            switch parts[0] {
            case "act_mhz": act = value
            case "min_soft": minSoft = value
            case "max_soft": maxSoft = value
            default: break
            }
        }
        return (act, minSoft, maxSoft)
    }

    static func parseDgpuAppList(_ text: String) -> [String] {
        var result: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed == "*" { continue }
            if !result.contains(trimmed) {
                result.append(trimmed)
            }
        }
        return result
    }

    /// 独显物理在位但 NVRM 未挂载时标记为保护回退（如 NVRMBootFB），避免误报已断电。
    static func resolveDgpuPowerState(
        nvrmPresent: Bool,
        rtd3State: Int?,
        dgpuPciPresent: Bool,
        armed: Bool
    ) -> DgpuPowerState {
        if nvrmPresent {
            return (rtd3State ?? 0) >= 3 ? .d3cold : .d0
        }
        if dgpuPciPresent { return .bootFallback }
        return armed ? .off : .unknown
    }

    static func resolveBackend(
        biosMode: BiosGraphicsMode,
        xegfxLoaded: Bool,
        nvrmPresent: Bool
    ) -> ActiveGpuBackend {
        if biosMode == .discrete { return .dgpu }
        if xegfxLoaded && nvrmPresent { return .hybrid }
        if xegfxLoaded { return .igpu }
        return .dgpu
    }

    /// 扫描 PCIe 上 10de 显示控制器（兼容混合模式 PXSX@0 与 BIOS 独显模式 GFX0@0）。
    private static func readDgpuPciInfo() -> (present: Bool, probeNote: String?) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPCIDevice"), &iterator) == KERN_SUCCESS,
              iterator != 0 else {
            return (false, nil)
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }

            guard let vendorData = IORegistryEntryCreateCFProperty(entry, "vendor-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data,
                  vendorData.count >= 4,
                  vendorData.withUnsafeBytes({ $0.loadUnaligned(as: UInt32.self) }) == 0x10de else {
                continue
            }
            guard let classData = IORegistryEntryCreateCFProperty(entry, "class-code" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data,
                  classData.count >= 3,
                  classData[2] == 0x03 else {
                continue
            }
            var probeNote: String?
            if let raw = IORegistryEntryCreateCFProperty(entry, "nvrm-probe" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                if let str = raw as? String, !str.isEmpty {
                    probeNote = str
                }
            }
            return (true, probeNote)
        }
        return (false, nil)
    }

    private static func readIgpuRegistryInfo() -> (name: String, vramBytes: Int64) {
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPCIDevice"), &iterator)
        guard kr == KERN_SUCCESS, iterator != 0 else {
            return (fallbackIgpuName, 0)
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }

            guard let vendorData = IORegistryEntryCreateCFProperty(entry, "vendor-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data,
                  vendorData.count >= 4,
                  vendorData.withUnsafeBytes({ $0.loadUnaligned(as: UInt32.self) }) == 0x8086 else {
                continue
            }
            guard let vramMbRaw = IORegistryEntryCreateCFProperty(entry, "VRAM,totalMB" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
                continue
            }
            let mb = (vramMbRaw as? NSNumber)?.int64Value ?? 0
            guard mb > 0 else { continue }

            var name = fallbackIgpuName
            if let modelRaw = IORegistryEntryCreateCFProperty(entry, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                if let data = modelRaw as? Data {
                    let decoded = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !decoded.isEmpty { name = decoded }
                } else if let str = modelRaw as? String, !str.isEmpty {
                    name = str
                }
            }
            return (name, mb * 1024 * 1024)
        }
        return (fallbackIgpuName, 0)
    }
}
