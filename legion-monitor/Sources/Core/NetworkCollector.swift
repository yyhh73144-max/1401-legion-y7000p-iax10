import Darwin
import Foundation

final class NetworkCollector: @unchecked Sendable {
    private struct InterfaceCounters {
        let rxBytes: UInt64
        let txBytes: UInt64
        let rxPackets: UInt64
        let txPackets: UInt64
        let isUp: Bool
        let isLoopback: Bool
    }

    private let lock = NSLock()
    private var previousCounters: [String: InterfaceCounters] = [:]

    func readSample(deltaSeconds: Double) -> NetworkSnapshot {
        var currentCounters: [String: InterfaceCounters] = [:]
        var ipv4Map: [String: String] = [:]

        var firstAddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&firstAddr) == 0, let head = firstAddr {
            defer { freeifaddrs(head) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = head
            while let entry = cursor {
                let ifa = entry.pointee
                let name = String(cString: ifa.ifa_name)
                if let addr = ifa.ifa_addr {
                    let family = Int32(addr.pointee.sa_family)
                    if family == AF_LINK, let dataPtr = ifa.ifa_data {
                        let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                        let flags = Int32(ifa.ifa_flags)
                        currentCounters[name] = InterfaceCounters(
                            rxBytes: UInt64(data.ifi_ibytes),
                            txBytes: UInt64(data.ifi_obytes),
                            rxPackets: UInt64(data.ifi_ipackets),
                            txPackets: UInt64(data.ifi_opackets),
                            isUp: (flags & IFF_UP) != 0,
                            isLoopback: (flags & IFF_LOOPBACK) != 0 || name == "lo0"
                        )
                    } else if family == AF_INET {
                        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(
                            addr,
                            socklen_t(addr.pointee.sa_len),
                            &hostBuffer,
                            socklen_t(hostBuffer.count),
                            nil,
                            0,
                            NI_NUMERICHOST
                        ) == 0 {
                            let bytes = hostBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                            ipv4Map[name] = String(decoding: bytes, as: UTF8.self)
                        }
                    }
                }
                cursor = ifa.ifa_next
            }
        }

        let dt = deltaSeconds > 0 ? deltaSeconds : 0
        lock.lock()
        let prevMap = previousCounters
        previousCounters = currentCounters
        lock.unlock()

        var interfaces: [NetworkInterfaceStats] = []
        var totalDownBps = 0.0
        var totalUpBps = 0.0
        var totalDownBytes: UInt64 = 0
        var totalUpBytes: UInt64 = 0

        for (name, cur) in currentCounters where !cur.isLoopback {
            var rxBps = 0.0
            var txBps = 0.0
            var rxPps = 0.0
            var txPps = 0.0

            if dt > 0, let prev = prevMap[name] {
                rxBps = Double(counterDelta(current: cur.rxBytes, previous: prev.rxBytes)) / dt
                txBps = Double(counterDelta(current: cur.txBytes, previous: prev.txBytes)) / dt
                rxPps = Double(counterDelta(current: cur.rxPackets, previous: prev.rxPackets)) / dt
                txPps = Double(counterDelta(current: cur.txPackets, previous: prev.txPackets)) / dt
            }

            totalDownBps += rxBps
            totalUpBps += txBps
            totalDownBytes &+= cur.rxBytes
            totalUpBytes &+= cur.txBytes

            interfaces.append(
                NetworkInterfaceStats(
                    id: name,
                    rxBytesPerSec: rxBps,
                    txBytesPerSec: txBps,
                    rxPacketsPerSec: rxPps,
                    txPacketsPerSec: txPps,
                    totalRxBytes: cur.rxBytes,
                    totalTxBytes: cur.txBytes,
                    ipv4Address: ipv4Map[name],
                    isUp: cur.isUp
                )
            )
        }

        interfaces.sort { lhs, rhs in
            let lScore = lhs.rxBytesPerSec + lhs.txBytesPerSec
            let rScore = rhs.rxBytesPerSec + rhs.txBytesPerSec
            if lScore != rScore { return lScore > rScore }
            return lhs.id < rhs.id
        }

        let primary = interfaces.first { $0.isUp && $0.ipv4Address != nil && $0.id.hasPrefix("en") }
            ?? interfaces.first { $0.isUp && $0.ipv4Address != nil }
            ?? interfaces.first

        return NetworkSnapshot(
            primaryInterface: primary?.id ?? "--",
            primaryIPv4: primary?.ipv4Address,
            downloadBytesPerSec: totalDownBps,
            uploadBytesPerSec: totalUpBps,
            totalDownloadBytes: totalDownBytes,
            totalUploadBytes: totalUpBytes,
            interfaces: interfaces
        )
    }

    /// if_data 在 Darwin 上为 32 位计数器，回绕时按 UInt32 空间补回差值。
    private func counterDelta(current: UInt64, previous: UInt64) -> UInt64 {
        if current >= previous {
            return current - previous
        }
        let wrapped = (UInt64(UInt32.max) + 1) - previous + current
        return wrapped <= UInt64(UInt32.max) ? wrapped : 0
    }
}
