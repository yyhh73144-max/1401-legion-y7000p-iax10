import Foundation

enum ProcessCategory: String, CaseIterable, Identifiable, Sendable {
    case app = "应用"
    case background = "后台"
    case system = "系统"

    var id: String { rawValue }
}

enum ProcessViewMode: String, CaseIterable, Identifiable, Sendable {
    case flat = "列表"
    case tree = "进程树"
    case grouped = "分类"

    var id: String { rawValue }
}

enum ProcessSortField: String, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU"
    case memory = "内存"
    case diskIO = "磁盘 IO"
    case threads = "线程"
    case user = "用户"
    case name = "名称"
    case pid = "PID"

    var id: String { rawValue }
}

struct ProcessEntry: Identifiable, Equatable, Sendable {
    let pid: Int32
    let ppid: Int32
    let uid: UInt32
    let userName: String
    let name: String
    let executablePath: String
    let appBundlePath: String?
    let bundleIdentifier: String?
    let cpuPercent: Double
    let memoryBytes: UInt64
    let diskReadBytesPerSec: Double
    let diskWriteBytesPerSec: Double
    let threadCount: Int
    let startTime: Date?
    let isStopped: Bool
    let isSystem: Bool
    let isCurrentUser: Bool
    let isGuiApp: Bool
    let niceValue: Int32
    let childrenCount: Int
    let depth: Int

    init(
        pid: Int32,
        ppid: Int32,
        uid: UInt32,
        userName: String = "",
        name: String,
        executablePath: String,
        appBundlePath: String? = nil,
        bundleIdentifier: String?,
        cpuPercent: Double,
        memoryBytes: UInt64,
        diskReadBytesPerSec: Double,
        diskWriteBytesPerSec: Double,
        threadCount: Int,
        startTime: Date?,
        isStopped: Bool,
        isSystem: Bool,
        isCurrentUser: Bool,
        isGuiApp: Bool,
        niceValue: Int32,
        childrenCount: Int,
        depth: Int
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.userName = userName
        self.name = name
        self.executablePath = executablePath
        self.appBundlePath = appBundlePath
        self.bundleIdentifier = bundleIdentifier
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.threadCount = threadCount
        self.startTime = startTime
        self.isStopped = isStopped
        self.isSystem = isSystem
        self.isCurrentUser = isCurrentUser
        self.isGuiApp = isGuiApp
        self.niceValue = niceValue
        self.childrenCount = childrenCount
        self.depth = depth
    }

    var id: Int32 { pid }

    var category: ProcessCategory {
        if isGuiApp { return .app }
        if isSystem || uid < 500 { return .system }
        return .background
    }

    var totalDiskBytesPerSec: Double {
        diskReadBytesPerSec + diskWriteBytesPerSec
    }
}
