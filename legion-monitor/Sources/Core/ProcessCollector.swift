import Darwin
import Foundation

/// 通过 libproc 枚举进程、CPU/磁盘增量与父子树结构，内部使用 NSLock 保存上一轮计数器。
final class ProcessCollector: @unchecked Sendable {
    private struct PrevSample {
        let cpuTimeNs: UInt64
        let diskReadBytes: UInt64
        let diskWriteBytes: UInt64
    }

    private struct MetaCacheEntry {
        let startSec: UInt64
        let execPath: String
        let appBundlePath: String?
        let name: String
    }

    private let lock = NSLock()
    private let currentUid: UInt32
    private let logicalCores: Int
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private var previousSamples: [Int32: PrevSample] = [:]
    private var metaCache: [Int32: MetaCacheEntry] = [:]
    private var userNameCache: [UInt32: String] = [:]
    private var lastSampleTimestamp: TimeInterval = 0

    init() {
        self.currentUid = getuid()
        self.logicalCores = max(1, SysctlReader.int("hw.logicalcpu") ?? ProcessInfo.processInfo.processorCount)
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.timebaseNumer = UInt64(max(1, tb.numer))
        self.timebaseDenom = UInt64(max(1, tb.denom))
    }

    func collect(guiBundleMap: [Int32: String]) -> [ProcessEntry] {
        let now = ProcessInfo.processInfo.systemUptime
        let pids = listAllPids()
        guard !pids.isEmpty else { return [] }

        lock.lock()
        let prevMap = previousSamples
        let prevTime = lastSampleTimestamp
        var localMeta = metaCache
        var localUsers = userNameCache
        lock.unlock()

        let dt = prevTime > 0 && now > prevTime ? (now - prevTime) : 0
        var nextSamples: [Int32: PrevSample] = [:]
        nextSamples.reserveCapacity(pids.count)
        var nextMeta: [Int32: MetaCacheEntry] = [:]
        nextMeta.reserveCapacity(pids.count)

        var entries: [ProcessEntry] = []
        entries.reserveCapacity(pids.count)
        let maxCpuPct = Double(logicalCores) * 100.0

        for pid in pids where pid > 0 {
            var taskAll = proc_taskallinfo()
            let expectedSize = Int32(MemoryLayout<proc_taskallinfo>.stride)
            let got = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &taskAll, expectedSize)
            guard got == expectedSize else { continue }

            let totalTicks = taskAll.ptinfo.pti_total_user &+ taskAll.ptinfo.pti_total_system
            let cpuTimeNs = ticksToNanoseconds(totalTicks)
            let (diskRead, diskWrite) = readDiskIO(pid: pid)

            nextSamples[pid] = PrevSample(
                cpuTimeNs: cpuTimeNs,
                diskReadBytes: diskRead,
                diskWriteBytes: diskWrite
            )

            var cpuPct = 0.0
            var readBps = 0.0
            var writeBps = 0.0
            if dt > 0, let prev = prevMap[pid] {
                if cpuTimeNs >= prev.cpuTimeNs {
                    let deltaNs = Double(cpuTimeNs - prev.cpuTimeNs)
                    cpuPct = min(max((deltaNs / (dt * 1_000_000_000.0)) * 100.0, 0), maxCpuPct)
                }
                if diskRead >= prev.diskReadBytes {
                    readBps = Double(diskRead - prev.diskReadBytes) / dt
                }
                if diskWrite >= prev.diskWriteBytes {
                    writeBps = Double(diskWrite - prev.diskWriteBytes) / dt
                }
            }

            let startSec = UInt64(taskAll.pbsd.pbi_start_tvsec)
            let meta: MetaCacheEntry
            if let cached = localMeta[pid], cached.startSec == startSec {
                meta = cached
            } else {
                // 按 (pid, startSec) 缓存路径，避免每 2s 对 400+ 进程重复调用 proc_pidpath。
                let execPath = readExecutablePath(pid: pid)
                let rawName = Self.cTupleString(taskAll.pbsd.pbi_name)
                let commName = Self.cTupleString(taskAll.pbsd.pbi_comm)
                let resolvedName: String
                if !execPath.isEmpty {
                    resolvedName = (execPath as NSString).lastPathComponent
                } else if !rawName.isEmpty {
                    resolvedName = rawName
                } else if !commName.isEmpty {
                    resolvedName = commName
                } else {
                    resolvedName = "pid-\(pid)"
                }
                let appBundle = execPath.isEmpty ? nil : ProcessIconCache.extractAppBundleRoot(from: execPath)
                meta = MetaCacheEntry(startSec: startSec, execPath: execPath, appBundlePath: appBundle, name: resolvedName)
                localMeta[pid] = meta
            }
            nextMeta[pid] = meta

            let uid = taskAll.pbsd.pbi_uid
            let userName: String
            if let cachedUser = localUsers[uid] {
                userName = cachedUser
            } else {
                let resolvedUser = Self.lookupUserName(uid: uid)
                localUsers[uid] = resolvedUser
                userName = resolvedUser
            }

            let execPath = meta.execPath
            let bundleId = guiBundleMap[pid]
            let isSystem = uid < 500
                || execPath.hasPrefix("/System/")
                || execPath.hasPrefix("/usr/libexec/")
                || execPath.hasPrefix("/usr/sbin/")
                || pid == 1
            let startUsec = taskAll.pbsd.pbi_start_tvusec
            let startTime: Date? = startSec > 0
                ? Date(timeIntervalSince1970: Double(startSec) + Double(startUsec) / 1_000_000.0)
                : nil

            entries.append(
                ProcessEntry(
                    pid: pid,
                    ppid: Int32(taskAll.pbsd.pbi_ppid),
                    uid: uid,
                    userName: userName,
                    name: meta.name,
                    executablePath: execPath,
                    appBundlePath: meta.appBundlePath,
                    bundleIdentifier: bundleId,
                    cpuPercent: cpuPct,
                    memoryBytes: taskAll.ptinfo.pti_resident_size,
                    diskReadBytesPerSec: readBps,
                    diskWriteBytesPerSec: writeBps,
                    threadCount: Int(taskAll.ptinfo.pti_threadnum),
                    startTime: startTime,
                    isStopped: taskAll.pbsd.pbi_status == UInt32(SSTOP),
                    isSystem: isSystem,
                    isCurrentUser: uid == currentUid,
                    isGuiApp: bundleId != nil || meta.appBundlePath != nil && uid == currentUid,
                    niceValue: taskAll.pbsd.pbi_nice,
                    childrenCount: 0,
                    depth: 0
                )
            )
        }

        lock.lock()
        previousSamples = nextSamples
        metaCache = nextMeta
        userNameCache = localUsers
        lastSampleTimestamp = now
        lock.unlock()

        return entries
    }

    func collectTop(limit: Int) -> [SpikeProcess] {
        guard limit > 0 else { return [] }
        let entries = collect(guiBundleMap: [:])
        return entries
            .sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.memoryBytes > rhs.memoryBytes
            }
            .prefix(limit)
            .map {
                SpikeProcess(
                    pid: $0.pid,
                    name: $0.name,
                    cpuPercent: $0.cpuPercent,
                    memoryBytes: $0.memoryBytes
                )
            }
    }

    static func buildTree(_ entries: [ProcessEntry], collapsedPids: Set<Int32> = []) -> [ProcessEntry] {
        guard !entries.isEmpty else { return [] }
        var byPid: [Int32: ProcessEntry] = [:]
        byPid.reserveCapacity(entries.count)
        for entry in entries {
            byPid[entry.pid] = entry
        }

        var childrenMap: [Int32: [ProcessEntry]] = [:]
        var roots: [ProcessEntry] = []
        for entry in entries {
            if entry.ppid != entry.pid, entry.ppid > 0, byPid[entry.ppid] != nil {
                childrenMap[entry.ppid, default: []].append(entry)
            } else {
                roots.append(entry)
            }
        }

        let sortRule: (ProcessEntry, ProcessEntry) -> Bool = { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        var result: [ProcessEntry] = []
        result.reserveCapacity(entries.count)
        var visited = Set<Int32>()

        func visit(_ node: ProcessEntry, depth: Int) {
            guard visited.insert(node.pid).inserted else { return }
            let children = (childrenMap[node.pid] ?? []).sorted(by: sortRule)
            result.append(
                ProcessEntry(
                    pid: node.pid,
                    ppid: node.ppid,
                    uid: node.uid,
                    userName: node.userName,
                    name: node.name,
                    executablePath: node.executablePath,
                    appBundlePath: node.appBundlePath,
                    bundleIdentifier: node.bundleIdentifier,
                    cpuPercent: node.cpuPercent,
                    memoryBytes: node.memoryBytes,
                    diskReadBytesPerSec: node.diskReadBytesPerSec,
                    diskWriteBytesPerSec: node.diskWriteBytesPerSec,
                    threadCount: node.threadCount,
                    startTime: node.startTime,
                    isStopped: node.isStopped,
                    isSystem: node.isSystem,
                    isCurrentUser: node.isCurrentUser,
                    isGuiApp: node.isGuiApp,
                    niceValue: node.niceValue,
                    childrenCount: children.count,
                    depth: depth
                )
            )
            if !collapsedPids.contains(node.pid) {
                for child in children {
                    visit(child, depth: depth + 1)
                }
            }
        }

        for root in roots.sorted(by: sortRule) {
            visit(root, depth: 0)
        }
        // 处理极端情况下孤立环节点，避免遗漏可见进程。
        for entry in entries.sorted(by: sortRule) where !visited.contains(entry.pid) {
            visit(entry, depth: 0)
        }
        return result
    }

    private static func lookupUserName(uid: UInt32) -> String {
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 1024)
        if getpwuid_r(uid, &pwd, &buffer, buffer.count, &result) == 0,
           let res = result,
           let namePtr = res.pointee.pw_name {
            return String(cString: namePtr)
        }
        return String(uid)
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

    private func readExecutablePath(pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return "" }
        let bytes = buffer.prefix(Int(len)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func readDiskIO(pid: Int32) -> (UInt64, UInt64) {
        var usage = rusage_info_v4()
        let kr = withUnsafeMutablePointer(to: &usage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        guard kr == 0 else { return (0, 0) }
        return (usage.ri_diskio_bytesread, usage.ri_diskio_byteswritten)
    }

    private func ticksToNanoseconds(_ ticks: UInt64) -> UInt64 {
        let (hi, lo) = ticks.multipliedFullWidth(by: timebaseNumer)
        if hi == 0 {
            return lo / timebaseDenom
        }
        return (ticks / timebaseDenom) &* timebaseNumer
    }

    private static func cTupleString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}
