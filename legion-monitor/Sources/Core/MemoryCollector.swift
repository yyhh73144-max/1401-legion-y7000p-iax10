import Darwin
import Foundation

final class MemoryCollector: Sendable {
    private let totalBytes: UInt64

    init() {
        self.totalBytes = SysctlReader.uint64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory
    }

    func readSample() -> MemorySnapshot {
        var pageSize: vm_size_t = 4096
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize)

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }

        let activeBytes: UInt64
        let inactiveBytes: UInt64
        let wiredBytes: UInt64
        let compressedBytes: UInt64
        let freeBytes: UInt64

        if kr == KERN_SUCCESS {
            activeBytes = UInt64(vmStats.active_count) * page
            inactiveBytes = UInt64(vmStats.inactive_count) * page
            wiredBytes = UInt64(vmStats.wire_count) * page
            compressedBytes = UInt64(vmStats.compressor_page_count) * page
            freeBytes = UInt64(vmStats.free_count) * page
        } else {
            activeBytes = 0
            inactiveBytes = 0
            wiredBytes = 0
            compressedBytes = 0
            freeBytes = totalBytes
        }

        let usedBytes = min(activeBytes + wiredBytes + compressedBytes, totalBytes)
        let swap = readSwapUsage()
        let pressure = readPressureLevel()

        return MemorySnapshot(
            totalBytes: totalBytes,
            usedBytes: usedBytes,
            activeBytes: activeBytes,
            inactiveBytes: inactiveBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            freeBytes: freeBytes,
            swapUsedBytes: swap.used,
            swapTotalBytes: swap.total,
            pressure: pressure
        )
    }

    private func readSwapUsage() -> (used: UInt64, total: UInt64) {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else {
            return (0, 0)
        }
        return (usage.xsu_used, usage.xsu_total)
    }

    private func readPressureLevel() -> MemoryPressureLevel {
        switch SysctlReader.int("kern.memorystatus_vm_pressure_level") ?? 1 {
        case 4: return .critical
        case 2: return .warn
        default: return .normal
        }
    }
}
