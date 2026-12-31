import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let openMainWindowOnLaunch: Bool
    private var statusBarController: StatusBarController?

    init(openMainWindowOnLaunch: Bool) {
        self.openMainWindowOnLaunch = openMainWindowOnLaunch
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBarController = StatusBarController(openMainWindowOnLaunch: openMainWindowOnLaunch)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusBarController?.showMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusBarController?.shutdown()
        statusBarController = nil
    }
}

enum CLICommand: Equatable {
    case status(json: Bool)
    case set(ChargeMode)
    case toggle
    case metrics(json: Bool)
    case open
    case help

    static func parse(arguments: [String]) throws -> CLICommand? {
        guard let first = arguments.first else { return nil }
        switch first {
        case "status", "--status":
            return .status(json: arguments.contains("--json"))
        case "--json":
            return .status(json: true)
        case "protect", "conservation", "--protect", "--conservation", "on":
            return .set(.conservation)
        case "full", "--full", "off":
            return .set(.full)
        case "toggle", "--toggle":
            return .toggle
        case "metrics", "--metrics":
            return .metrics(json: arguments.contains("--json"))
        case "open", "--open":
            return .open
        case "help", "-h", "--help":
            return .help
        default:
            throw ChargeControlError.invalidArgument(first)
        }
    }
}

@main
struct LegionMonitorMain {
    @MainActor
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if !args.isEmpty {
            do {
                guard let command = try CLICommand.parse(arguments: args) else {
                    launchGUI(openMainWindow: false)
                    return
                }
                if command == .open {
                    if isAnotherInstanceRunning() {
                        postShowWindowNotification()
                        return
                    }
                    launchGUI(openMainWindow: true)
                    return
                }
                exit(runCLI(command, asJSON: args.contains("--json")))
            } catch {
                fputs("错误：\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }

        if isAnotherInstanceRunning() {
            postShowWindowNotification()
            return
        }
        launchGUI(openMainWindow: false)
    }

    @MainActor
    private static func launchGUI(openMainWindow: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate(openMainWindowOnLaunch: openMainWindow)
        app.delegate = delegate
        app.run()
    }

    private static func isAnotherInstanceRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != currentPID }
    }

    private static func postShowWindowNotification() {
        DistributedNotificationCenter.default().postNotificationName(
            ShellNotifications.showWindow,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private static func runCLI(_ command: CLICommand, asJSON: Bool) -> Int32 {
        do {
            let controller = ChargeController()
            switch command {
            case .help:
                printHelp()
                return 0
            case .open:
                return 0
            case .status(let json):
                let snap = try controller.readSnapshot(forceECUpdate: true)
                printBatterySnapshot(snap, asJSON: json)
                return 0
            case .set(let mode):
                let snap = try controller.setMode(mode)
                ChargeController.broadcastModeChanged(snap.mode)
                printBatterySnapshot(snap, asJSON: asJSON)
                return 0
            case .toggle:
                let snap = try controller.toggleMode()
                ChargeController.broadcastModeChanged(snap.mode)
                printBatterySnapshot(snap, asJSON: asJSON)
                return 0
            case .metrics(let json):
                printMetrics(controller: controller, asJSON: json)
                return 0
            }
        } catch {
            fputs("错误：\(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func printBatterySnapshot(_ snap: BatterySnapshot, asJSON: Bool) {
        if asJSON {
            var dict: [String: Any] = [
                "mode": snap.mode.rawValue,
                "modeName": snap.mode.displayName,
                "percentage": snap.percentage,
                "rawPercentage": snap.rawPercentage,
                "currentCapacityMah": snap.currentCapacityMah,
                "maxCapacityMah": snap.maxCapacityMah,
                "designCapacityMah": snap.designCapacityMah,
                "externalConnected": snap.isExternalConnected,
                "isCharging": snap.isCharging,
                "isFullyCharged": snap.isFullyCharged,
                "voltageMv": snap.voltageMv,
                "amperageMa": snap.amperageMa,
                "cycleCount": snap.cycleCount,
                "status": snap.statusText,
            ]
            if let display = snap.displayPercent { dict["displayPercent"] = display }
            if let health = snap.healthPercent { dict["healthPercent"] = health }
            if let label = snap.healthLabel { dict["healthLabel"] = label }
            if let watts = snap.watts { dict["watts"] = watts }
            if let temp = snap.temperatureCelsius { dict["temperatureCelsius"] = temp }
            if let ttf = snap.timeToFullMinutes { dict["timeToFullMinutes"] = ttf }
            if let tte = snap.timeToEmptyMinutes { dict["timeToEmptyMinutes"] = tte }
            printJSON(dict)
            return
        }
        var lines = [
            "模式：\(snap.mode.shortName)",
            "状态：\(snap.statusText)",
            "电量：\(snap.percentage)% (\(snap.currentCapacityMah) / \(snap.maxCapacityMah) mAh)",
        ]
        if let watts = snap.watts, let volts = snap.voltageVolts {
            lines.append(String(format: "电参：%.2f V · %d mA · %.1f W", volts, snap.amperageMa, watts))
        }
        if let health = snap.healthPercent {
            lines.append("健康：\(health)% · 循环 \(snap.cycleCount) 次")
        }
        if let temp = snap.temperatureCelsius {
            lines.append(String(format: "温度：%.1f℃", temp))
        }
        print(lines.joined(separator: "\n"))
    }

    private static func printMetrics(controller: ChargeController, asJSON: Bool) {
        let cpuCollector = CpuCollector()
        let intelFreqCollector = IntelFreqCollector()
        let smcFanReader = SmcFanReader()
        let gpuCollector = NvrmSysctlCollector()
        let memoryCollector = MemoryCollector()
        let diskCollector = DiskCollector()
        let networkCollector = NetworkCollector()

        let initialCpuStatus = SysctlReader.string("debug.legioncpu.status") ?? ""
        // 先预热一次计数器，间隔 350ms 后采集有效 CPU/频率/IO 速率差值。
        _ = intelFreqCollector.readSample()
        _ = cpuCollector.readSample(cpuStatus: initialCpuStatus)
        _ = gpuCollector.readSample(deltaSeconds: 1.0, igpuPowerWatts: nil)
        _ = diskCollector.readSample(deltaSeconds: 1.0)
        _ = networkCollector.readSample(deltaSeconds: 1.0)
        Thread.sleep(forTimeInterval: 0.35)

        let cpuStatus = SysctlReader.string("debug.legioncpu.status") ?? ""
        let freqSample = intelFreqCollector.readSample()
        let cpu = cpuCollector.readSample(cpuStatus: cpuStatus, freqSample: freqSample)
        let gpu = gpuCollector.readSample(deltaSeconds: 0.35, igpuPowerWatts: freqSample.raplGtWatts)
        let memory = memoryCollector.readSample()
        let disk = diskCollector.readSample(deltaSeconds: 0.35)
        let network = networkCollector.readSample(deltaSeconds: 0.35)
        let smcFans = smcFanReader.readFanRpms()
        let battery = try? controller.readSnapshot(forceECUpdate: false)
        let power = EcPowerCollector.collect(
            cpuStatus: cpuStatus,
            batteryWatts: battery?.watts,
            gpuWatts: gpu.powerWatts,
            raplPackageWatts: freqSample.raplPackageWatts,
            raplIaWatts: freqSample.raplIaWatts,
            raplGtWatts: freqSample.raplGtWatts,
            smcFanRpms: smcFans
        )

        if asJSON {
            var dict: [String: Any] = [
                "cpu": [
                    "model": cpu.modelName,
                    "totalPercent": cpu.totalUsage,
                    "userPercent": cpu.userUsage,
                    "systemPercent": cpu.systemUsage,
                    "load1m": cpu.loadAverage1m,
                    "logicalCores": cpu.logicalCores,
                    "schedMode": cpu.schedMode as Any,
                    "epp": cpu.epp as Any,
                    "avgClockMhz": cpu.avgClockMhz as Any,
                    "peakClockMhz": cpu.peakClockMhz as Any,
                    "pCoreAvgClockMhz": cpu.pCoreAvgClockMhz as Any,
                    "eCoreAvgClockMhz": cpu.eCoreAvgClockMhz as Any,
                    "ringClockMhz": cpu.ringClockMhz as Any,
                    "iaWatts": cpu.iaWatts as Any,
                    "perCoreMhz": cpu.cores.compactMap { $0.clockMhz },
                ],
                "gpu": [
                    "name": gpu.name,
                    "vramAllocatedBytes": gpu.vramAllocatedBytes,
                    "vramTotalBytes": gpu.vramTotalBytes,
                    "flipsPerSecond": gpu.flipsPerSecond,
                    "iopFramesPerSecond": gpu.iopFramesPerSecond,
                    "tgpEnabled": gpu.tgpEnabled as Any,
                    "tgpActive": gpu.tgpActive as Any,
                    "sensorAvailable": gpu.sensorAvailable,
                    "temperatureC": gpu.temperatureC as Any,
                    "powerWatts": gpu.powerWatts as Any,
                    "igpuWatts": gpu.hybrid?.igpuPowerWatts as Any,
                    "powerLimitEnforcedWatts": gpu.powerLimitEnforcedWatts as Any,
                    "coreClockMhz": gpu.coreClockMhz as Any,
                    "memoryClockMhz": gpu.memoryClockMhz as Any,
                    "videoClockMhz": gpu.videoClockMhz as Any,
                    "utilizationPercent": gpu.utilizationPercent as Any,
                    "memoryUtilPercent": gpu.memoryUtilPercent as Any,
                    "nvencUtilPercent": gpu.nvencUtilPercent as Any,
                    "nvdecUtilPercent": gpu.nvdecUtilPercent as Any,
                    "pstate": gpu.pstateLabel as Any,
                    "throttleReasons": gpu.throttleReasons.map(\.label),
                ],
                "memory": [
                    "usedBytes": memory.usedBytes,
                    "totalBytes": memory.totalBytes,
                    "usedPercent": memory.usedPercent,
                    "swapUsedBytes": memory.swapUsedBytes,
                    "pressure": memory.pressure.rawValue,
                ],
                "disk": [
                    "readBytesPerSec": disk.readBytesPerSec,
                    "writeBytesPerSec": disk.writeBytesPerSec,
                    "rootFreeBytes": disk.rootFreeBytes,
                    "rootTotalBytes": disk.rootTotalBytes,
                ],
                "network": [
                    "interface": network.primaryInterface,
                    "ipv4": network.primaryIPv4 as Any,
                    "downloadBytesPerSec": network.downloadBytesPerSec,
                    "uploadBytesPerSec": network.uploadBytesPerSec,
                ],
                "power": [
                    "ecMode": power.ecModeName,
                    "cpuWatts": power.effectiveCpuWatts as Any,
                    "iaWatts": power.iaWatts as Any,
                    "igpuWatts": power.igpuPowerWatts as Any,
                    "dgpuWatts": gpu.powerWatts as Any,
                    "uncoreEstimatedWatts": power.uncoreEstimatedWatts as Any,
                    "cpuTempC": power.effectiveCpuTempC as Any,
                    "activePl1Watts": power.activePl1Watts as Any,
                    "activePl2Watts": power.activePl2Watts as Any,
                    "skinTempC": power.skinSensorTempC as Any,
                    "fanMode": power.fanMode?.displayName as Any,
                    "fanFullSpeedState": power.fanFullSpeedState as Any,
                    "fan0Rpm": power.fan0Rpm as Any,
                    "fan1Rpm": power.fan1Rpm as Any,
                    "smcFanRpms": power.smcFanRpms,
                    "customPl1Watts": power.customPl1Watts as Any,
                    "customPl2Watts": power.customPl2Watts as Any,
                ],
            ]
            if let battery {
                dict["battery"] = [
                    "mode": battery.mode.rawValue,
                    "percentage": battery.percentage,
                    "status": battery.statusText,
                    "watts": battery.watts as Any,
                ]
            }
            printJSON(dict)
            return
        }

        var lines = [
            "CPU：\(Formatters.percent(cpu.totalUsage)) · \(Formatters.ghz(cpu.avgClockMhz)) (峰值 \(Formatters.ghz(cpu.peakClockMhz)) · P \(Formatters.ghz(cpu.pCoreAvgClockMhz)) / E \(Formatters.ghz(cpu.eCoreAvgClockMhz)) · Ring \(Formatters.ghz(cpu.ringClockMhz))) · \(Formatters.watts(power.effectiveCpuWatts)) · \(Formatters.tempC(power.effectiveCpuTempC))",
            "GPU：\(gpu.name) · \(Formatters.tempC(gpu.temperatureC)) · 核显 \(Formatters.watts(power.igpuPowerWatts)) · 独显 \(Formatters.watts(gpu.powerWatts)) · \(gpu.utilizationPercent.map { Formatters.percent($0) } ?? "--") · \(gpu.coreClockMhz.map { "\($0) MHz" } ?? "--") · \(gpu.pstateLabel ?? "--") · VRAM \(Formatters.bytes(UInt64(max(0, gpu.vramAllocatedBytes)))) / \(Formatters.bytes(UInt64(max(0, gpu.vramTotalBytes))))",
            "风扇：\(power.fanMode?.displayName ?? "--") · \(power.hasLiveFanRpm ? power.effectiveFanRpms.map { "\($0) RPM" }.joined(separator: " / ") : "0 / 0 RPM (EC/SMC 未上报)")",
            "内存：\(Formatters.percent(memory.usedPercent)) (\(Formatters.bytes(memory.usedBytes)) / \(Formatters.bytes(memory.totalBytes))) · 压力 \(memory.pressure.rawValue)",
            "磁盘：读 \(Formatters.rate(disk.readBytesPerSec)) · 写 \(Formatters.rate(disk.writeBytesPerSec))",
            "网络（\(network.primaryInterface)）：↓ \(Formatters.rate(network.downloadBytesPerSec)) · ↑ \(Formatters.rate(network.uploadBytesPerSec))",
            "EC 模式：\(power.ecModeName) · PL \(power.activePl1Watts.map(String.init) ?? "--")/\(power.activePl2Watts.map(String.init) ?? "--") W",
        ]
        if let battery {
            lines.append("电池：\(battery.percentage)% · \(battery.mode.shortName) · \(battery.statusText) · \(Formatters.watts(battery.watts))")
        }
        print(lines.joined(separator: "\n"))
    }

    private static func printJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            fputs("错误：JSON 序列化失败\n", stderr)
            return
        }
        print(text)
    }

    private static func printHelp() {
        print("""
        用法：legion-charge [命令] [选项]

        无参数启动菜单栏应用（若已在运行则唤起主任务管理器窗口）。

        命令：
          status [--json]   查看当前充电模式与电池状态
          protect           切换至保护电池模式（约 80%）
          full              切换至充满电模式（100%）
          toggle            在保护电池与充满电之间快速切换
          metrics [--json]  采集并输出当前 CPU/GPU/内存/磁盘/网络/功耗快照
          open              唤起或启动 LegionMonitor 主任务管理器窗口
          help              显示本帮助信息
        """)
    }
}
