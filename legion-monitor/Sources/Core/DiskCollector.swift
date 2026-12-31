import Darwin
import Foundation
import IOKit

final class DiskCollector: @unchecked Sendable {
    private struct Counters {
        var readBytes: UInt64 = 0
        var writeBytes: UInt64 = 0
        var readOps: UInt64 = 0
        var writeOps: UInt64 = 0
    }

    private let lock = NSLock()
    private var previous: Counters?

    func readSample(deltaSeconds: Double) -> DiskSnapshot {
        let current = readStorageCounters()
        let dt = deltaSeconds > 0 ? deltaSeconds : 0

        var readBps = 0.0
        var writeBps = 0.0
        var readIops = 0.0
        var writeIops = 0.0

        lock.lock()
        if let prev = previous, dt > 0 {
            if current.readBytes >= prev.readBytes {
                readBps = Double(current.readBytes - prev.readBytes) / dt
            }
            if current.writeBytes >= prev.writeBytes {
                writeBps = Double(current.writeBytes - prev.writeBytes) / dt
            }
            if current.readOps >= prev.readOps {
                readIops = Double(current.readOps - prev.readOps) / dt
            }
            if current.writeOps >= prev.writeOps {
                writeIops = Double(current.writeOps - prev.writeOps) / dt
            }
        }
        previous = current
        lock.unlock()

        let rootSpace = readRootSpace()
        return DiskSnapshot(
            readBytesPerSec: readBps,
            writeBytesPerSec: writeBps,
            readOpsPerSec: readIops,
            writeOpsPerSec: writeIops,
            totalReadBytes: current.readBytes,
            totalWriteBytes: current.writeBytes,
            rootTotalBytes: rootSpace.total,
            rootFreeBytes: rootSpace.free
        )
    }

    private func readStorageCounters() -> Counters {
        var total = Counters()
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator)
        guard kr == KERN_SUCCESS, iterator != 0 else { return total }
        defer { IOObjectRelease(iterator) }

        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }

            guard let stats = IORegistryEntryCreateCFProperty(
                entry,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }
            total.readBytes &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            total.writeBytes &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            total.readOps &+= (stats["Operations (Read)"] as? NSNumber)?.uint64Value ?? 0
            total.writeOps &+= (stats["Operations (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return total
    }

    private func readRootSpace() -> (total: UInt64, free: UInt64) {
        var fs = statfs()
        guard statfs("/", &fs) == 0 else { return (0, 0) }
        let blockSize = UInt64(fs.f_bsize)
        return (UInt64(fs.f_blocks) * blockSize, UInt64(fs.f_bavail) * blockSize)
    }
}
