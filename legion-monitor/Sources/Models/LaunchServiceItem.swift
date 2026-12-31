import Foundation

enum ServiceScope: String, CaseIterable, Identifiable, Sendable {
    case userAgent = "用户代理"
    case systemAgent = "系统代理"
    case systemDaemon = "系统守护"

    var id: String { rawValue }
}

struct LaunchServiceItem: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let plistPath: String
    let programPath: String?
    let scope: ServiceScope
    let isLoaded: Bool
    let pid: Int32?
    let runAtLoad: Bool
    let keepAlive: Bool
    let lastExitStatus: Int32?
    let isDisabledOverride: Bool
}
