import Darwin
import Foundation

/// 通过 libproc 枚举各进程活跃 TCP/UDP Socket；单个进程权限不足或提前退出时静默跳过该进程。
final class ConnectionCollector: Sendable {
    func collect() -> [NetworkConnection] {
        let pids = listAllPids()
        var results: [NetworkConnection] = []
        results.reserveCapacity(128)

        for pid in pids where pid > 0 {
            let procName = readProcessName(pid: pid)
            let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else { continue }

            let fdStride = MemoryLayout<proc_fdinfo>.stride
            let fdCount = Int(fdBytes) / fdStride
            guard fdCount > 0 else { continue }

            var fdList = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
            let actualBytes = fdList.withUnsafeMutableBytes { raw -> Int32 in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, fdBytes)
            }
            guard actualBytes > 0 else { continue }

            let actualCount = min(fdCount, Int(actualBytes) / fdStride)
            let socketInfoSize = Int32(MemoryLayout<socket_fdinfo>.stride)

            for idx in 0..<actualCount {
                let fdInfo = fdList[idx]
                guard fdInfo.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { continue }

                var si = socket_fdinfo()
                let got = proc_pidfdinfo(pid, fdInfo.proc_fd, PROC_PIDFDSOCKETINFO, &si, socketInfoSize)
                guard got == socketInfoSize else { continue }

                if let conn = parseSocketInfo(si: si, pid: pid, fd: fdInfo.proc_fd, processName: procName) {
                    results.append(conn)
                }
            }
        }

        results.sort { lhs, rhs in
            if lhs.proto != rhs.proto { return lhs.proto.rawValue < rhs.proto.rawValue }
            if lhs.state != rhs.state { return lhs.state < rhs.state }
            if lhs.localPort != rhs.localPort { return lhs.localPort < rhs.localPort }
            return lhs.processName.localizedCaseInsensitiveCompare(rhs.processName) == .orderedAscending
        }
        return results
    }

    private func parseSocketInfo(si: socket_fdinfo, pid: Int32, fd: Int32, processName: String) -> NetworkConnection? {
        let kind = si.psi.soi_kind
        let family = si.psi.soi_family
        guard family == AF_INET || family == AF_INET6 else { return nil }

        let proto: SocketProtocol
        let localAddr: String
        let localPort: Int
        let remoteAddr: String
        let remotePort: Int
        let state: String

        if kind == SOCKINFO_TCP {
            proto = .tcp
            let tcp = si.psi.soi_proto.pri_tcp
            let ini = tcp.tcpsi_ini
            localPort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)))
            remotePort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport)))
            localAddr = formatAddress(isIPv6: family == AF_INET6, addr: ini.insi_laddr)
            remoteAddr = formatAddress(isIPv6: family == AF_INET6, addr: ini.insi_faddr)
            state = tcpStateName(Int(tcp.tcpsi_state))
        } else if kind == SOCKINFO_IN && si.psi.soi_protocol == IPPROTO_UDP {
            proto = .udp
            let ini = si.psi.soi_proto.pri_in
            localPort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)))
            remotePort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport)))
            localAddr = formatAddress(isIPv6: family == AF_INET6, addr: ini.insi_laddr)
            remoteAddr = formatAddress(isIPv6: family == AF_INET6, addr: ini.insi_faddr)
            state = remotePort > 0 ? "CONNECTED" : "BOUND"
        } else {
            return nil
        }

        guard localPort > 0 || remotePort > 0 else { return nil }
        let id = "\(pid)-\(fd)-\(proto.rawValue)-\(localAddr):\(localPort)-\(remoteAddr):\(remotePort)"
        return NetworkConnection(
            id: id,
            pid: pid,
            processName: processName,
            proto: proto,
            localAddress: localAddr,
            localPort: localPort,
            remoteAddress: remoteAddr,
            remotePort: remotePort,
            state: state
        )
    }

    private func formatAddress(isIPv6: Bool, addr: in_sockinfo.__Unnamed_union_insi_laddr) -> String {
        if isIPv6 {
            var v6 = addr.ina_6
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil else {
                return "::"
            }
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return String(decoding: bytes, as: UTF8.self)
        } else {
            var v4 = addr.ina_46.i46a_addr4
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &v4, &buffer, socklen_t(buffer.count)) != nil else {
                return "0.0.0.0"
            }
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    private func formatAddress(isIPv6: Bool, addr: in_sockinfo.__Unnamed_union_insi_faddr) -> String {
        if isIPv6 {
            var v6 = addr.ina_6
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil else {
                return "::"
            }
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return String(decoding: bytes, as: UTF8.self)
        } else {
            var v4 = addr.ina_46.i46a_addr4
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &v4, &buffer, socklen_t(buffer.count)) != nil else {
                return "0.0.0.0"
            }
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    private func tcpStateName(_ state: Int) -> String {
        switch state {
        case Int(TSI_S_CLOSED): return "CLOSED"
        case Int(TSI_S_LISTEN): return "LISTEN"
        case Int(TSI_S_SYN_SENT): return "SYN_SENT"
        case Int(TSI_S_SYN_RECEIVED): return "SYN_RECEIVED"
        case Int(TSI_S_ESTABLISHED): return "ESTABLISHED"
        case Int(TSI_S__CLOSE_WAIT): return "CLOSE_WAIT"
        case Int(TSI_S_FIN_WAIT_1): return "FIN_WAIT_1"
        case Int(TSI_S_CLOSING): return "CLOSING"
        case Int(TSI_S_LAST_ACK): return "LAST_ACK"
        case Int(TSI_S_FIN_WAIT_2): return "FIN_WAIT_2"
        case Int(TSI_S_TIME_WAIT): return "TIME_WAIT"
        default: return "UNKNOWN"
        }
    }

    private func listAllPids() -> [Int32] {
        let estimated = proc_listallpids(nil, 0)
        let capacity = max(256, Int(estimated) + 128)
        var buffer = [Int32](repeating: 0, count: capacity)
        let byteSize = Int32(buffer.count * MemoryLayout<Int32>.stride)
        let count = buffer.withUnsafeMutableBytes { raw -> Int32 in
            proc_listallpids(raw.baseAddress, byteSize)
        }
        guard count > 0 else { return [] }
        return Array(buffer.prefix(Int(count)))
    }

    private func readProcessName(pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 2)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        if len > 0 {
            let bytes = buffer.prefix(Int(len)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let path = String(decoding: bytes, as: UTF8.self)
            let name = URL(fileURLWithPath: path).lastPathComponent
            if !name.isEmpty { return name }
        }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size {
            return withUnsafeBytes(of: bsd.pbi_name) { raw in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
        }
        return "pid-\(pid)"
    }
}
