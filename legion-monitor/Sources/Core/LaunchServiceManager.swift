import Darwin
import Foundation

final class LaunchServiceManager: Sendable {
    private struct LoadedInfo {
        let pid: Int32?
        let exitStatus: Int32?
    }

    private let uid: uid_t

    init() {
        self.uid = getuid()
    }

    func scanServices() -> [LaunchServiceItem] {
        let userDomain = "gui/\(uid)"
        let loadedUser = readLaunchctlList()
        let loadedSystem = readSystemServices()
        let disabledUser = readDisabledOverrides(domain: userDomain)
        let disabledSystem = readDisabledOverrides(domain: "system")

        let directories: [(String, ServiceScope)] = [
            (FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").path, .userAgent),
            ("/Library/LaunchAgents", .systemAgent),
            ("/Library/LaunchDaemons", .systemDaemon),
        ]

        var items: [LaunchServiceItem] = []
        for (dirPath, scope) in directories {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else {
                continue
            }
            for file in files.sorted() where file.hasSuffix(".plist") {
                let fullPath = (dirPath as NSString).appendingPathComponent(file)
                guard let dict = readPlist(at: fullPath),
                      let label = dict["Label"] as? String,
                      !label.isEmpty else {
                    continue
                }
                let programPath: String?
                if let program = dict["Program"] as? String, !program.isEmpty {
                    programPath = program
                } else if let args = dict["ProgramArguments"] as? [String], let first = args.first, !first.isEmpty {
                    programPath = first
                } else {
                    programPath = nil
                }

                let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
                let keepAlive: Bool
                if let boolVal = dict["KeepAlive"] as? Bool {
                    keepAlive = boolVal
                } else if let mapVal = dict["KeepAlive"] as? [String: Any] {
                    keepAlive = !mapVal.isEmpty
                } else {
                    keepAlive = false
                }

                let loaded = (scope == .systemDaemon) ? loadedSystem[label] : loadedUser[label]
                let isDisabled = (scope == .systemDaemon ? disabledSystem : disabledUser).contains(label)
                items.append(
                    LaunchServiceItem(
                        id: "\(scope.rawValue):\(label)",
                        label: label,
                        plistPath: fullPath,
                        programPath: programPath,
                        scope: scope,
                        isLoaded: loaded != nil,
                        pid: loaded?.pid,
                        runAtLoad: runAtLoad,
                        keepAlive: keepAlive,
                        lastExitStatus: loaded?.exitStatus,
                        isDisabledOverride: isDisabled
                    )
                )
            }
        }

        return items.sorted { lhs, rhs in
            if lhs.scope != rhs.scope { return lhs.scope.rawValue < rhs.scope.rawValue }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }
    }

    func setEnabled(item: LaunchServiceItem, enabled: Bool) throws {
        let domain = item.scope == .systemDaemon ? "system" : "gui/\(uid)"
        let target = "\(domain)/\(item.label)"
        let verb = enabled ? "enable" : "disable"
        let loadVerb = enabled ? "bootstrap" : "bootout"

        if item.scope == .userAgent {
            let toggleResult = try EcPowerCollector.runProcess(
                executable: "/bin/launchctl",
                arguments: [verb, target]
            )
            if toggleResult.status != 0 {
                throw ChargeControlError.privilegedActionFailed(
                    toggleResult.stderr.isEmpty ? "launchctl \(verb) 退出码 \(toggleResult.status)" : toggleResult.stderr
                )
            }
            let loadResult = try EcPowerCollector.runProcess(
                executable: "/bin/launchctl",
                arguments: [loadVerb, domain, item.plistPath]
            )
            if loadResult.status != 0 && !Self.isBenignBootstrapError(loadResult.stderr) {
                throw ChargeControlError.privilegedActionFailed(
                    loadResult.stderr.isEmpty ? "launchctl \(loadVerb) 退出码 \(loadResult.status)" : loadResult.stderr
                )
            }
            return
        }

        let cmd = "/bin/launchctl \(verb) \(EcPowerCollector.shellQuote(target)) && (/bin/launchctl \(loadVerb) \(EcPowerCollector.shellQuote(domain)) \(EcPowerCollector.shellQuote(item.plistPath)) || true)"
        _ = try EcPowerCollector.runPrivilegedShell(cmd)
    }

    func restart(item: LaunchServiceItem) throws {
        let domain = item.scope == .systemDaemon ? "system" : "gui/\(uid)"
        let target = "\(domain)/\(item.label)"
        if item.scope == .userAgent {
            let result = try EcPowerCollector.runProcess(
                executable: "/bin/launchctl",
                arguments: ["kickstart", "-k", target]
            )
            guard result.status == 0 else {
                let detail = result.stderr.isEmpty ? "launchctl kickstart 退出码 \(result.status)" : result.stderr
                throw ChargeControlError.privilegedActionFailed(detail)
            }
            return
        }
        let cmd = "/bin/launchctl kickstart -k \(EcPowerCollector.shellQuote(target))"
        _ = try EcPowerCollector.runPrivilegedShell(cmd)
    }

    private func readPlist(at path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private func readLaunchctlList() -> [String: LoadedInfo] {
        guard let result = try? EcPowerCollector.runProcess(executable: "/bin/launchctl", arguments: ["list"]),
              result.status == 0 else {
            return [:]
        }
        var map: [String: LoadedInfo] = [:]
        for line in result.stdout.split(separator: "\n").dropFirst() {
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard parts.count >= 3 else { continue }
            let pid = Int32(parts[0])
            let exitStatus = Int32(parts[1])
            let label = String(parts[2])
            map[label] = LoadedInfo(pid: pid, exitStatus: exitStatus)
        }
        return map
    }

    /// 系统守护进程不在 `launchctl list` 中，通过只读 `launchctl print system` 解析真实加载状态与 PID。
    private func readSystemServices() -> [String: LoadedInfo] {
        guard let result = try? EcPowerCollector.runProcess(executable: "/bin/launchctl", arguments: ["print", "system"]),
              result.status == 0 else {
            return [:]
        }
        var map: [String: LoadedInfo] = [:]
        var inServicesBlock = false
        for rawLine in result.stdout.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "services = {" {
                inServicesBlock = true
                continue
            }
            if inServicesBlock {
                if line == "}" { break }
                let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
                guard parts.count >= 3 else { continue }
                let pidVal = Int32(parts[0]).flatMap { $0 > 0 ? $0 : nil }
                let exitVal = Int32(parts[1])
                let label = String(parts[2])
                if !label.isEmpty {
                    map[label] = LoadedInfo(pid: pidVal, exitStatus: exitVal)
                }
            }
        }
        return map
    }

    private func readDisabledOverrides(domain: String) -> Set<String> {
        guard let result = try? EcPowerCollector.runProcess(executable: "/bin/launchctl", arguments: ["print-disabled", domain]),
              result.status == 0 else {
            return []
        }
        var disabled = Set<String>()
        for line in result.stdout.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.contains("=> disabled") || text.contains("=> true") else { continue }
            guard let firstQuote = text.firstIndex(of: "\""),
                  let secondQuote = text[text.index(after: firstQuote)...].firstIndex(of: "\"") else {
                continue
            }
            let label = String(text[text.index(after: firstQuote)..<secondQuote])
            if !label.isEmpty {
                disabled.insert(label)
            }
        }
        return disabled
    }

    private static func isBenignBootstrapError(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("service already loaded")
            || lower.contains("could not find service")
            || lower.contains("input/output error")
    }
}
