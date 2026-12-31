import Foundation

/// 校验并管理最小权限免密辅助脚本 `/usr/local/libexec/legion-ctl`，
/// 仅在用户主动点击「启用免密切换」时弹出一次管理员授权，通过 visudo -cf 校验后再落盘。
enum LegionCtlArgValidator {
    static func validate(action: String, value: String) -> (sysctlKey: String, value: String)? {
        switch action {
        case "mode":
            guard ["1", "2", "3", "224", "255"].contains(value) else { return nil }
            return ("debug.legionec.mode", value)
        case "epp":
            guard let intVal = Int(value), (0...255).contains(intVal), String(intVal) == value else {
                return nil
            }
            return ("debug.legioncpu.epp", value)
        case "sched":
            guard value == "0" || value == "1" else { return nil }
            return ("debug.legioncpu.sched", value)
        case "guard":
            guard value == "0" || value == "1" else { return nil }
            return ("debug.legionec.guard", value)
        case "skin":
            guard value == "0" || value == "1" else { return nil }
            return ("debug.legionec.skin_guard", value)
        case "tgp":
            guard value == "0" || value == "1" else { return nil }
            return ("debug.nvrm_tgp_enable", value)
        case "fan":
            guard ["0", "1", "2", "3"].contains(value) else { return nil }
            return ("debug.legioncpu.fan", value)
        case "fancurve":
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 10 else { return nil }
            var normalized: [String] = []
            for part in parts {
                let s = String(part)
                guard let v = Int(s), (0...255).contains(v), String(v) == s else { return nil }
                normalized.append(s)
            }
            return ("debug.legioncpu.fancurve", normalized.joined(separator: ","))
        case "custompl":
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let p1 = Int(parts[0]), String(p1) == parts[0],
                  let p2 = Int(parts[1]), String(p2) == parts[1],
                  (15...160).contains(p1),
                  (15...220).contains(p2),
                  p1 <= p2 else {
                return nil
            }
            return ("debug.legionec.custom_pl", "\(p1),\(p2)")
        case "xeflip":
            guard value == "0" || value == "1" else { return nil }
            return ("debug.nvaccel_xeflip", value)
        case "dgpu":
            guard ["on", "wake", "auto-on", "auto-off", "dgpu-only"].contains(value) else { return nil }
            return ("legion-dgpu", value)
        case "dgpu-add", "dgpu-remove":
            guard isSafeAppEntry(value) else { return nil }
            return ("legion-dgpu", value)
        default:
            return nil
        }
    }

    static func isSafeAppEntry(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 64, !raw.hasPrefix("-"), !raw.contains("..") else {
            return false
        }
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x20 || v == 0x2E || v == 0x5F || v == 0x2B || v == 0x2D
            if !ok { return false }
        }
        return true
    }
}

enum PrivilegedHelperManager {
    static let helperPath = "/usr/local/libexec/legion-ctl"
    static let sudoersPath = "/etc/sudoers.d/legion-monitor"
    static let helperVersionTag = "LEGION_CTL_V4"

    static var isInstalled: Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: helperPath),
              fm.fileExists(atPath: sudoersPath) else {
            return false
        }
        guard let content = try? String(contentsOfFile: helperPath, encoding: .utf8) else {
            return false
        }
        return content.contains(helperVersionTag)
    }

    /// 检查当前会话是否可直接免密调用 helper（非交互、零弹窗）。
    static func canRunPasswordless() -> Bool {
        guard isInstalled else { return false }
        let res = try? EcPowerCollector.runProcess(
            executable: "/usr/bin/sudo",
            arguments: ["-n", helperPath, "ping"]
        )
        return res?.status == 0 && res?.stdout == "ok"
    }

    static func install() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("legion-ctl-setup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let helperStage = tmpDir.appendingPathComponent("legion-ctl")
        let sudoersStage = tmpDir.appendingPathComponent("legion-monitor")

        guard let helperData = helperScriptContent.data(using: .utf8),
              let sudoersData = sudoersRuleContent.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try helperData.write(to: helperStage, options: .atomic)
        try sudoersData.write(to: sudoersStage, options: .atomic)

        let hs = EcPowerCollector.shellQuote(helperStage.path)
        let ss = EcPowerCollector.shellQuote(sudoersStage.path)
        let hp = EcPowerCollector.shellQuote(helperPath)
        let sp = EcPowerCollector.shellQuote(sudoersPath)
        let spTmp = EcPowerCollector.shellQuote("\(sudoersPath).tmp")

        // 先用 visudo -cf 校验语法再原子替换，避免损坏 sudoers。
        let cmd = [
            "/usr/sbin/visudo -cf \(ss)",
            "/bin/mkdir -p /usr/local/libexec /etc/sudoers.d",
            "/usr/bin/install -o root -g wheel -m 0755 \(hs) \(hp)",
            "/usr/bin/install -o root -g wheel -m 0440 \(ss) \(spTmp)",
            "/bin/mv -f \(spTmp) \(sp)",
        ].joined(separator: " && ")

        _ = try EcPowerCollector.runPrivilegedShell(cmd)
    }

    static func remove() throws {
        let hp = EcPowerCollector.shellQuote(helperPath)
        let sp = EcPowerCollector.shellQuote(sudoersPath)
        _ = try EcPowerCollector.runPrivilegedShell("/bin/rm -f \(hp) \(sp)")
    }

    /// 仅当 sudo -n 因缺少免密授权而失败时回退 osascript；业务错误直接透传，避免重复弹窗。
    static func shouldFallbackToOsascript(status: Int32, stderr: String) -> Bool {
        guard status != 0 else { return false }
        let lower = stderr.lowercased()
        return lower.contains("a password is required")
            || lower.contains("a terminal is required")
            || lower.contains("no tty present")
            || lower.contains("not allowed to execute")
    }

    /// 优先免密执行白名单动作；未启用免密时自动回退单次 osascript 管理员授权。
    static func apply(action: String, value: String) throws {
        guard let validated = LegionCtlArgValidator.validate(action: action, value: value) else {
            throw ChargeControlError.invalidArgument("\(action)=\(value)")
        }

        if isInstalled {
            let result = try EcPowerCollector.runProcess(
                executable: "/usr/bin/sudo",
                arguments: ["-n", helperPath, action, value]
            )
            if result.status == 0 {
                return
            }
            if !shouldFallbackToOsascript(status: result.status, stderr: result.stderr) {
                let detail: String
                if !result.stderr.isEmpty {
                    detail = result.stderr
                } else if !result.stdout.isEmpty {
                    detail = result.stdout
                } else {
                    detail = "退出码 \(result.status)"
                }
                throw ChargeControlError.privilegedActionFailed(detail)
            }
        }

        let fallbackCmd: String
        if validated.sysctlKey == "legion-dgpu" {
            let sub = action == "dgpu-add" ? "add" : (action == "dgpu-remove" ? "remove" : value)
            if action == "dgpu-add" || action == "dgpu-remove" {
                fallbackCmd = "/usr/local/bin/legion-dgpu \(sub) \(EcPowerCollector.shellQuote(value))"
            } else {
                fallbackCmd = "/usr/local/bin/legion-dgpu \(sub)"
            }
        } else {
            fallbackCmd = "/usr/sbin/sysctl -w \(validated.sysctlKey)=\(validated.value)"
        }
        _ = try EcPowerCollector.runPrivilegedShell(fallbackCmd)
    }

    private static let helperScriptContent = """
    #!/bin/sh
    # \(helperVersionTag)
    set -eu

    ACTION="${1:-}"
    VALUE="${2:-}"

    case "${ACTION}" in
      ping)
        printf 'ok\\n'
        exit 0
        ;;
      mode)
        case "${VALUE}" in
          1|2|3|224|255) exec /usr/sbin/sysctl -w "debug.legionec.mode=${VALUE}" ;;
          *) echo "invalid mode" >&2; exit 2 ;;
        esac
        ;;
      epp)
        case "${VALUE}" in
          ''|*[!0-9]*) echo "invalid epp" >&2; exit 2 ;;
        esac
        if [ "${VALUE}" -ge 0 ] && [ "${VALUE}" -le 255 ]; then
          exec /usr/sbin/sysctl -w "debug.legioncpu.epp=${VALUE}"
        fi
        echo "epp out of range" >&2
        exit 2
        ;;
      sched)
        case "${VALUE}" in
          0|1) exec /usr/sbin/sysctl -w "debug.legioncpu.sched=${VALUE}" ;;
          *) echo "invalid sched" >&2; exit 2 ;;
        esac
        ;;
      guard)
        case "${VALUE}" in
          0|1) exec /usr/sbin/sysctl -w "debug.legionec.guard=${VALUE}" ;;
          *) echo "invalid guard" >&2; exit 2 ;;
        esac
        ;;
      skin)
        case "${VALUE}" in
          0|1) exec /usr/sbin/sysctl -w "debug.legionec.skin_guard=${VALUE}" ;;
          *) echo "invalid skin" >&2; exit 2 ;;
        esac
        ;;
      tgp)
        case "${VALUE}" in
          0|1) exec /usr/sbin/sysctl -w "debug.nvrm_tgp_enable=${VALUE}" ;;
          *) echo "invalid tgp" >&2; exit 2 ;;
        esac
        ;;
      fan)
        case "${VALUE}" in
          0|1|2|3) exec /usr/sbin/sysctl -w "debug.legioncpu.fan=${VALUE}" ;;
          *) echo "invalid fan mode" >&2; exit 2 ;;
        esac
        ;;
      fancurve)
        OLD_IFS="${IFS}"
        IFS=','
        set -f
        set -- ${VALUE}
        set +f
        IFS="${OLD_IFS}"
        [ "$#" -eq 10 ] || { echo "fancurve needs 10 values" >&2; exit 2; }
        for item in "$@"; do
          case "${item}" in
            ''|*[!0-9]*) echo "invalid fancurve entry" >&2; exit 2 ;;
          esac
          [ "${item}" -ge 0 ] && [ "${item}" -le 255 ] || { echo "fancurve out of range" >&2; exit 2; }
        done
        exec /usr/sbin/sysctl -w "debug.legioncpu.fancurve=${VALUE}"
        ;;
      custompl)
        OLD_IFS="${IFS}"
        IFS=','
        set -f
        set -- ${VALUE}
        set +f
        IFS="${OLD_IFS}"
        [ "$#" -eq 2 ] || { echo "custompl needs 2 values" >&2; exit 2; }
        for item in "$@"; do
          case "${item}" in
            ''|*[!0-9]*) echo "invalid custompl entry" >&2; exit 2 ;;
          esac
        done
        if [ "$1" -ge 15 ] && [ "$1" -le 160 ] && [ "$2" -ge 15 ] && [ "$2" -le 220 ] && [ "$1" -le "$2" ]; then
          exec /usr/sbin/sysctl -w "debug.legionec.custom_pl=${VALUE}"
        fi
        echo "custompl out of range" >&2
        exit 2
        ;;
      xeflip)
        case "${VALUE}" in
          0|1) exec /usr/sbin/sysctl -w "debug.nvaccel_xeflip=${VALUE}" ;;
          *) echo "invalid xeflip" >&2; exit 2 ;;
        esac
        ;;
      dgpu)
        case "${VALUE}" in
          on|wake|auto-on|auto-off|dgpu-only) exec /usr/local/bin/legion-dgpu "${VALUE}" ;;
          *) echo "invalid dgpu action" >&2; exit 2 ;;
        esac
        ;;
      dgpu-add|dgpu-remove)
        case "${VALUE}" in
          ''|-*|*..*) echo "invalid app name" >&2; exit 2 ;;
        esac
        if ! printf '%s' "${VALUE}" | /usr/bin/grep -Eq '^[A-Za-z0-9._+ -]{1,64}$'; then
          echo "invalid app name" >&2
          exit 2
        fi
        if [ "${ACTION}" = "dgpu-add" ]; then
          exec /usr/local/bin/legion-dgpu add "${VALUE}"
        fi
        exec /usr/local/bin/legion-dgpu remove "${VALUE}"
        ;;
      *)
        echo "unsupported action" >&2
        exit 2
        ;;
    esac
    """ + "\n"

    private static let sudoersRuleContent = """
    # LegionMonitor minimal allowlisted helper
    %admin ALL=(root) NOPASSWD: /usr/local/libexec/legion-ctl
    """ + "\n"
}
