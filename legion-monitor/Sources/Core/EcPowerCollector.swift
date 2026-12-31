import Foundation

/// 解析 LegionECMode / LegionCpuPower sysctl 输出，并提供安全的子进程与提权 Shell 调用工具。
/// 保持纯 Foundation（不引入 AppKit/SwiftUI），便于单元测试直接链接验证。
enum EcPowerCollector {
    static func parseCpuStatus(_ raw: String) -> (watts: Double?, tempC: Double?, epp: Int?, schedMode: Int?, fanMode: Int?, fanFullSpeedState: String?, fan0Rpm: Int?, fan1Rpm: Int?, favoured: UInt64, avoid: UInt64) {
        let wattsTemp = firstMatchGroups(in: raw, pattern: #"pkg\s+(-?\d+(?:\.\d+)?)\s*C\s+(-?\d+(?:\.\d+)?)\s*W"#)
        let tempC = wattsTemp.flatMap { $0.count >= 2 ? Double($0[0]) : nil }
        let watts = wattsTemp.flatMap { $0.count >= 2 ? Double($0[1]) : nil }
        let epp = firstInt(in: raw, pattern: #"\bepp\s+(\d+)"#)
        let schedMode = firstInt(in: raw, pattern: #"\bsched\s+(\d+)"#)
        let fanMode = firstInt(in: raw, pattern: #"fan\s+mode\s+(\d+)"#)
        let fanGroups = firstMatchGroups(in: raw, pattern: #"full\s+speed\s+([a-zA-Z]+)\s*\((\d+)\s*/\s*(\d+)\s*rpm\)"#)
        let fanFullSpeedState = fanGroups.flatMap { $0.count >= 1 ? $0[0] : nil }
        let fan0Rpm = fanGroups.flatMap { $0.count >= 2 ? Int($0[1]) : nil }
        let fan1Rpm = fanGroups.flatMap { $0.count >= 3 ? Int($0[2]) : nil }
        let favoured = firstUInt64(in: raw, pattern: #"favoured\s+(0x[0-9a-fA-F]+|\d+)"#) ?? 0
        let avoid = firstUInt64(in: raw, pattern: #"avoid\s+(0x[0-9a-fA-F]+|\d+)"#) ?? 0
        return (
            watts: watts,
            tempC: tempC,
            epp: epp,
            schedMode: schedMode,
            fanMode: fanMode,
            fanFullSpeedState: fanFullSpeedState,
            fan0Rpm: fan0Rpm,
            fan1Rpm: fan1Rpm,
            favoured: favoured,
            avoid: avoid
        )
    }

    static func parseIntList(_ raw: String) -> [Int] {
        raw.split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    static func parseEcStatus(_ raw: String) -> PowerSnapshot {
        let modeGroups = firstMatchGroups(in: raw, pattern: #"\bmode\s+(0x[0-9a-fA-F]+|\d+)(?:\s*\(([^)]+)\))?"#)
        let modeRaw = modeGroups.flatMap { $0.first.flatMap(parseFlexibleInt) }
        let parsedModeName = modeGroups.flatMap { groups -> String? in
            guard groups.count >= 2 else { return nil }
            let trimmed = groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let modeName = parsedModeName
            ?? modeRaw.flatMap(LegionPerformanceMode.from(rawCode:))?.displayName
            ?? "未知"

        let acInt = firstInt(in: raw, pattern: #"\bac\s+(\d+)"#)
        let targetPair = firstIntPair(in: raw, pattern: #"target\s+(\d+)/(\d+)\s*W"#)
        let activePair = firstIntPair(in: raw, pattern: #"active\s+(\d+)/(\d+)\s*W"#)
        let hwMaxPair = firstIntPair(in: raw, pattern: #"hw_max\s+(\d+)/(\d+)\s*W"#)
        let tauSeconds = firstInt(in: raw, pattern: #"\btau\s+(\d+)\s*s"#)
        let guardPair = firstIntPair(in: raw, pattern: #"\bguard\s+(\d+)\s*\(cap\s+(\d+)\s*W\)"#)
        let skinGroups = firstMatchGroups(in: raw, pattern: #"\bskin\s+(\d+)\s*\(sen\d+\s+(\d+)\s*C,\s*cap\s+(\d+)\s*W\)"#)
        let pkgPair = firstIntPair(in: raw, pattern: #"\bpkg\s+(\d+)\s*C\s+(\d+)\s*W"#)

        return PowerSnapshot(
            ecModeRaw: modeRaw,
            ecModeName: modeName,
            acConnected: acInt.map { $0 != 0 },
            targetPl1Watts: targetPair?.0,
            targetPl2Watts: targetPair?.1,
            activePl1Watts: activePair?.0,
            activePl2Watts: activePair?.1,
            hwMaxPl1Watts: hwMaxPair?.0,
            hwMaxPl2Watts: hwMaxPair?.1,
            tauSeconds: tauSeconds,
            guardEnabled: guardPair.map { $0.0 != 0 },
            guardCapWatts: guardPair?.1,
            skinGuardEnabled: skinGroups.flatMap { $0.count >= 1 ? Int($0[0]).map { $0 != 0 } : nil },
            skinSensorTempC: skinGroups.flatMap { $0.count >= 2 ? Int($0[1]) : nil },
            skinCapWatts: skinGroups.flatMap { $0.count >= 3 ? Int($0[2]) : nil },
            ecPackageTempC: pkgPair?.0,
            ecPackageWatts: pkgPair?.1,
            cpuPackageWatts: nil,
            cpuPackageTempC: nil,
            batteryWatts: nil,
            gpuPowerWatts: nil,
            rawEcStatus: raw,
            rawCpuStatus: ""
        )
    }

    static func collect(
        cpuStatus: String,
        batteryWatts: Double?,
        gpuWatts: Double?,
        raplPackageWatts: Double? = nil,
        raplIaWatts: Double? = nil,
        raplGtWatts: Double? = nil,
        smcFanRpms: [Int] = []
    ) -> PowerSnapshot {
        let rawEc = SysctlReader.string("debug.legionec.status") ?? ""
        let parsedEc = parseEcStatus(rawEc)
        let parsedCpu = parseCpuStatus(cpuStatus)
        let curveRaw = SysctlReader.string("debug.legioncpu.fancurve") ?? ""
        let curveVals = parseIntList(curveRaw)
        let customPlRaw = SysctlReader.string("debug.legionec.custom_pl") ?? ""
        let customPlVals = parseIntList(customPlRaw)
        let fanModeOverride = SysctlReader.int("debug.legioncpu.fan") ?? parsedCpu.fanMode
        return PowerSnapshot(
            ecModeRaw: parsedEc.ecModeRaw,
            ecModeName: parsedEc.ecModeName,
            acConnected: parsedEc.acConnected,
            targetPl1Watts: parsedEc.targetPl1Watts,
            targetPl2Watts: parsedEc.targetPl2Watts,
            activePl1Watts: parsedEc.activePl1Watts,
            activePl2Watts: parsedEc.activePl2Watts,
            hwMaxPl1Watts: parsedEc.hwMaxPl1Watts,
            hwMaxPl2Watts: parsedEc.hwMaxPl2Watts,
            tauSeconds: parsedEc.tauSeconds,
            guardEnabled: parsedEc.guardEnabled,
            guardCapWatts: parsedEc.guardCapWatts,
            skinGuardEnabled: parsedEc.skinGuardEnabled,
            skinSensorTempC: parsedEc.skinSensorTempC,
            skinCapWatts: parsedEc.skinCapWatts,
            ecPackageTempC: parsedEc.ecPackageTempC,
            ecPackageWatts: parsedEc.ecPackageWatts,
            cpuPackageWatts: raplPackageWatts ?? parsedCpu.watts,
            cpuPackageTempC: parsedCpu.tempC,
            iaWatts: raplIaWatts,
            igpuPowerWatts: raplGtWatts,
            batteryWatts: batteryWatts,
            gpuPowerWatts: gpuWatts,
            fanModeRaw: fanModeOverride,
            fanFullSpeedState: parsedCpu.fanFullSpeedState,
            fan0Rpm: parsedCpu.fan0Rpm,
            fan1Rpm: parsedCpu.fan1Rpm,
            smcFanRpms: smcFanRpms,
            fanCurveValues: curveVals.count == 10 ? curveVals : [],
            customPl1Watts: customPlVals.count >= 2 ? customPlVals[0] : nil,
            customPl2Watts: customPlVals.count >= 2 ? customPlVals[1] : nil,
            rawEcStatus: rawEc,
            rawCpuStatus: cpuStatus
        )
    }

    static func setPerformanceMode(_ mode: LegionPerformanceMode) throws {
        try PrivilegedHelperManager.apply(action: "mode", value: String(mode.rawValue))

        // EC 固件切换后短暂等待再回读校验，避免读到旧状态。
        for attempt in 0..<2 {
            if attempt > 0 {
                usleep(120_000)
            } else {
                usleep(80_000)
            }
            let status = SysctlReader.string("debug.legionec.status") ?? ""
            let parsed = parseEcStatus(status)
            if parsed.ecModeRaw == mode.rawValue {
                return
            }
        }
        let latest = parseEcStatus(SysctlReader.string("debug.legionec.status") ?? "")
        throw ChargeControlError.privilegedActionFailed(
            "EC 性能模式写入后回读不一致（期望 \(mode.displayName)/\(mode.rawValue)，当前 \(latest.ecModeName)/\(latest.ecModeRaw.map(String.init) ?? "nil")）。"
        )
    }

    static func shellQuote(_ arg: String) -> String {
        let escaped = arg.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    static func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func runProcess(executable: String, arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, stdout, stderr)
    }

    @discardableResult
    static func runPrivilegedShell(_ command: String) throws -> String {
        let script = "do shell script \"\(appleScriptEscape(command))\" with administrator privileges"
        let result = try runProcess(executable: "/usr/bin/osascript", arguments: ["-e", script])
        guard result.status == 0 else {
            let detail = result.stderr.isEmpty ? "退出码 \(result.status)" : result.stderr
            throw ChargeControlError.privilegedActionFailed(detail)
        }
        return result.stdout
    }

    private static func firstMatchGroups(in text: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (1..<match.numberOfRanges).compactMap { idx in
            guard let swiftRange = Range(match.range(at: idx), in: text) else { return "" }
            return String(text[swiftRange])
        }
    }

    private static func firstInt(in text: String, pattern: String) -> Int? {
        guard let groups = firstMatchGroups(in: text, pattern: pattern), let first = groups.first else {
            return nil
        }
        return parseFlexibleInt(first)
    }

    private static func firstIntPair(in text: String, pattern: String) -> (Int, Int)? {
        guard let groups = firstMatchGroups(in: text, pattern: pattern),
              groups.count >= 2,
              let first = parseFlexibleInt(groups[0]),
              let second = parseFlexibleInt(groups[1]) else {
            return nil
        }
        return (first, second)
    }

    private static func firstUInt64(in text: String, pattern: String) -> UInt64? {
        guard let groups = firstMatchGroups(in: text, pattern: pattern), let raw = groups.first else {
            return nil
        }
        if raw.hasPrefix("0x") || raw.hasPrefix("0X") {
            return UInt64(raw.dropFirst(2), radix: 16)
        }
        return UInt64(raw)
    }

    private static func parseFlexibleInt(_ raw: String) -> Int? {
        if raw.hasPrefix("0x") || raw.hasPrefix("0X") {
            return Int(raw.dropFirst(2), radix: 16)
        }
        return Int(raw)
    }
}
