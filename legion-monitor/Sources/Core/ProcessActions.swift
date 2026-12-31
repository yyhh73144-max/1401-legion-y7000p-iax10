import AppKit
import Darwin
import Foundation

enum ProcessActions {
    static func terminate(pid: Int32) throws {
        try sendSignal(pid: pid, signal: SIGTERM, signalName: "TERM")
    }

    static func forceKill(pid: Int32) throws {
        try sendSignal(pid: pid, signal: SIGKILL, signalName: "KILL")
    }

    static func toggleSuspend(pid: Int32, currentlyStopped: Bool) throws {
        let sig = currentlyStopped ? SIGCONT : SIGSTOP
        let name = currentlyStopped ? "CONT" : "STOP"
        try sendSignal(pid: pid, signal: sig, signalName: name)
    }

    static func setNice(pid: Int32, nice: Int32) throws {
        let clamped = min(max(nice, -20), 20)
        errno = 0
        if setpriority(PRIO_PROCESS, id_t(pid), clamped) == 0 {
            return
        }
        let code = errno
        if code == EPERM || code == EACCES {
            _ = try EcPowerCollector.runPrivilegedShell("/usr/bin/renice \(clamped) -p \(pid)")
            return
        }
        throw ChargeControlError.privilegedActionFailed(
            "调整进程 \(pid) 优先级失败：\(String(cString: strerror(code)))"
        )
    }

    @MainActor
    static func revealInFinder(path: String) {
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let parent = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                NSWorkspace.shared.open(parent)
            }
        }
    }

    private static func sendSignal(pid: Int32, signal: Int32, signalName: String) throws {
        guard pid > 1 else {
            throw ChargeControlError.invalidArgument("不允许向 PID \(pid) 发送信号")
        }
        errno = 0
        if kill(pid, signal) == 0 {
            return
        }
        let code = errno
        if code == EPERM {
            _ = try EcPowerCollector.runPrivilegedShell("/bin/kill -\(signalName) \(pid)")
            return
        }
        throw ChargeControlError.privilegedActionFailed(
            "向 PID \(pid) 发送 SIG\(signalName) 失败：\(String(cString: strerror(code)))"
        )
    }
}
