import Darwin
import Foundation

struct ProcessDetailInfo: Equatable, Sendable {
    let pid: Int32
    let commandLine: String?
    let workingDirectory: String?
    let openFdCount: Int?
    let openSocketCount: Int?
}

/// 仅对当前在右侧检视器选中的单个进程按需采集命令行、工作目录与打开句柄数，避免全表开销。
enum ProcessInspectorCollector {
    static func inspect(pid: Int32) -> ProcessDetailInfo {
        let cmdLine = readCommandLine(pid: pid)
        let cwd = readWorkingDirectory(pid: pid)
        let fdStats = readFdCounts(pid: pid)
        return ProcessDetailInfo(
            pid: pid,
            commandLine: cmdLine,
            workingDirectory: cwd,
            openFdCount: fdStats?.total,
            openSocketCount: fdStats?.sockets
        )
    }

    private static func readCommandLine(pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size < 262_144 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else {
            return nil
        }

        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0 else { return nil }

        var cursor = 4
        // 跳过 exec_path 以及其后的填充空字节。
        while cursor < size && buffer[cursor] != 0 { cursor += 1 }
        while cursor < size && buffer[cursor] == 0 { cursor += 1 }

        var args: [String] = []
        let limit = min(Int(argc), 32)
        while args.count < limit && cursor < size {
            let start = cursor
            while cursor < size && buffer[cursor] != 0 { cursor += 1 }
            if cursor > start {
                let slice = buffer[start..<cursor]
                args.append(String(decoding: slice, as: UTF8.self))
            }
            cursor += 1
        }
        let joined = args.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private static func readWorkingDirectory(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let stride = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let got = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, stride)
        guard got == stride else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    private static func readFdCounts(pid: Int32) -> (total: Int, sockets: Int)? {
        let estimated = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard estimated > 0 else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        let count = min(max(Int(estimated) / stride, 16), 2048)
        var buffer = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let got = buffer.withUnsafeMutableBytes { raw in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(count * stride))
        }
        guard got > 0 else { return nil }
        let actualCount = Int(got) / stride
        var sockets = 0
        for i in 0..<actualCount where buffer[i].proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            sockets += 1
        }
        return (total: actualCount, sockets: sockets)
    }
}
