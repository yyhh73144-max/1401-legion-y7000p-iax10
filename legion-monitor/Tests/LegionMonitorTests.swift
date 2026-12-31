import Foundation

private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    if actual != expected {
        fputs("FAIL [\(label)]: actual=\(actual), expected=\(expected)\n", stderr)
        exit(1)
    }
}

private func assertTrue(_ condition: Bool, _ label: String) {
    if !condition {
        fputs("FAIL [\(label)]: expected true\n", stderr)
        exit(1)
    }
}

private func assertNear(_ actual: Double?, _ expected: Double, _ tol: Double, _ label: String) {
    guard let actual, abs(actual - expected) <= tol else {
        fputs("FAIL [\(label)]: actual=\(String(describing: actual)), expected=\(expected)\n", stderr)
        exit(1)
    }
}

@main
struct LegionMonitorTests {
    static func main() throws {
        testChargeMode()
        testBatterySnapshot()
        testGpuThrottleReason()
        testLegionCtlValidator()
        testEcPowerCollector()
        testSmcFanReaderLayout()
        testHybridGpuParsing()
        testFormatters()
        try testLayoutStore()
        try testHistoryStore()
        print("PASS: LegionMonitorTests")
    }

    private static func testChargeMode() {
        assertEqual(ChargeMode.conservation.opposite, .full, "opposite conservation")
        assertEqual(ChargeMode.full.opposite, .conservation, "opposite full")
        assertEqual(ChargeMode.conservation.conservationEnabled, true, "conservation flag")
        assertEqual(ChargeMode.full.conservationEnabled, false, "full flag")
    }

    private static func testBatterySnapshot() {
        let aligned = BatterySnapshot(
            mode: .conservation,
            displayPercent: 80,
            currentCapacityMah: 4160,
            maxCapacityMah: 5154,
            designCapacityMah: 5390,
            rawStateOfChargePercent: 84,
            isExternalConnected: true,
            isCharging: false,
            isFullyCharged: false,
            timeToFullMinutes: nil,
            timeToEmptyMinutes: nil,
            voltageMv: 15298,
            amperageMa: 0,
            cycleCount: 25,
            rawTemperatureDeciKelvin: 2931,
            healthLabel: "Good",
            updatedAt: Date()
        )
        assertEqual(aligned.percentage, 80, "displayPercent takes precedence over raw SoC")
        assertEqual(aligned.rawPercentage, 84, "rawPercentage preserves hardware SoC")
        assertEqual(aligned.healthPercent, 96, "health rounded")
        assertNear(aligned.voltageVolts, 15.298, 0.001, "voltage volts")
        assertNear(aligned.watts, 0.0, 0.001, "watts zero")
        assertNear(aligned.temperatureCelsius, 19.95, 0.05, "temp celsius")
        assertEqual(aligned.statusText, "已接电 · 保护暂停", "status conserving")

        let fallback = BatterySnapshot(
            mode: .full,
            displayPercent: nil,
            currentCapacityMah: 5200,
            maxCapacityMah: 5000,
            designCapacityMah: 0,
            rawStateOfChargePercent: nil,
            isExternalConnected: true,
            isCharging: true,
            isFullyCharged: false,
            timeToFullMinutes: 35,
            timeToEmptyMinutes: nil,
            voltageMv: 16000,
            amperageMa: 2500,
            cycleCount: 1,
            rawTemperatureDeciKelvin: 0,
            healthLabel: nil,
            updatedAt: Date()
        )
        assertEqual(fallback.percentage, 100, "percentage clamped when displayPercent nil")
        assertEqual(fallback.healthPercent, nil, "zero design capacity returns nil")
        assertEqual(fallback.temperatureCelsius, nil, "zero temp returns nil")
        assertNear(fallback.watts, 40.0, 0.01, "watts charging")
        assertEqual(fallback.statusText, "正在充电", "status charging")

        let unplugged = BatterySnapshot(
            mode: .conservation,
            displayPercent: nil,
            currentCapacityMah: 2500,
            maxCapacityMah: 5000,
            designCapacityMah: 5000,
            rawStateOfChargePercent: nil,
            isExternalConnected: false,
            isCharging: false,
            isFullyCharged: false,
            timeToFullMinutes: nil,
            timeToEmptyMinutes: 180,
            voltageMv: 15000,
            amperageMa: -1000,
            cycleCount: 10,
            rawTemperatureDeciKelvin: nil,
            healthLabel: nil,
            updatedAt: Date()
        )
        assertEqual(unplugged.percentage, 50, "computed percentage fallback")
        assertEqual(unplugged.statusText, "电池供电", "status unplugged")
        assertNear(unplugged.watts, -15.0, 0.01, "negative discharge watts")

        let fullIdle = BatterySnapshot(
            mode: .full,
            displayPercent: 100,
            currentCapacityMah: 5154,
            maxCapacityMah: 5154,
            designCapacityMah: 5390,
            rawStateOfChargePercent: 100,
            isExternalConnected: true,
            isCharging: false,
            isFullyCharged: true,
            timeToFullMinutes: nil,
            timeToEmptyMinutes: nil,
            voltageMv: 16500,
            amperageMa: 3915,
            cycleCount: 25,
            rawTemperatureDeciKelvin: 2950,
            healthLabel: "Good",
            updatedAt: Date()
        )
        assertNear(fullIdle.watts, 0.0, 0.001, "full idle suppresses stale SMC amperage")
        assertNear(fullIdle.rawWatts, 64.5975, 0.05, "rawWatts retains hardware value")
    }

    private static func testGpuThrottleReason() {
        assertEqual(GpuThrottleReason.pstateLabel(fromMask: 0x1), "P0", "pstate P0 bitmask")
        assertEqual(GpuThrottleReason.pstateLabel(fromMask: 0x2), "P1", "pstate P1 bitmask")
        assertEqual(GpuThrottleReason.pstateLabel(fromMask: 0x100), "P8", "pstate P8 bitmask")
        assertEqual(GpuThrottleReason.pstateLabel(fromMask: 0), nil, "pstate zero nil")

        let decoded = GpuThrottleReason.decode(mask: (1 << 2) | (1 << 10))
        assertEqual(decoded.count, 2, "throttle reason count")
        assertEqual(decoded[0].label, "软件功耗墙", "throttle bit 2")
        assertEqual(decoded[0].isThermalOrPowerAlert, true, "throttle bit 2 alert")
        assertEqual(decoded[1].label, "电压可靠性上限", "throttle bit 10")
        assertEqual(decoded[1].isThermalOrPowerAlert, false, "throttle bit 10 normal")
    }

    private static func testLegionCtlValidator() {
        assertEqual(LegionCtlArgValidator.validate(action: "mode", value: "3")?.sysctlKey, "debug.legionec.mode", "valid mode 3")
        assertEqual(LegionCtlArgValidator.validate(action: "mode", value: "224")?.value, "224", "valid mode 224")
        assertTrue(LegionCtlArgValidator.validate(action: "mode", value: "99") == nil, "invalid mode rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "epp", value: "0") != nil, "epp 0 valid")
        assertTrue(LegionCtlArgValidator.validate(action: "epp", value: "255") != nil, "epp 255 valid")
        assertTrue(LegionCtlArgValidator.validate(action: "epp", value: "256") == nil, "epp 256 rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "epp", value: "0;id") == nil, "injection rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "sched", value: "1") != nil, "sched 1 valid")
        assertTrue(LegionCtlArgValidator.validate(action: "sched", value: "2") == nil, "sched 2 rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "tgp", value: "1") != nil, "tgp 1 valid")
        assertTrue(LegionCtlArgValidator.validate(action: "mode", value: "255") != nil, "custom mode 255 valid")
        assertTrue(LegionCtlArgValidator.validate(action: "fan", value: "2") != nil, "fan 2 valid")
        assertTrue(LegionCtlArgValidator.validate(action: "fan", value: "4") == nil, "fan 4 rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "fancurve", value: "10,20,30,40,50,60,70,80,90,100") != nil, "fancurve 10 valid")
        assertTrue(LegionCtlArgValidator.validate(action: "fancurve", value: "10,20,30") == nil, "fancurve short rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "fancurve", value: "10,20,30,40,50,60,70,80,90,256") == nil, "fancurve out of range rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "custompl", value: "70,125") != nil, "custompl valid")
        assertTrue(LegionCtlArgValidator.validate(action: "custompl", value: "140,80") == nil, "custompl pl1>pl2 rejected")
        assertEqual(LegionCtlArgValidator.validate(action: "xeflip", value: "1")?.sysctlKey, "debug.nvaccel_xeflip", "xeflip 1")
        assertTrue(LegionCtlArgValidator.validate(action: "xeflip", value: "2") == nil, "xeflip invalid")
        assertEqual(LegionCtlArgValidator.validate(action: "dgpu", value: "wake")?.value, "wake", "dgpu wake")
        assertEqual(LegionCtlArgValidator.validate(action: "dgpu", value: "dgpu-only")?.value, "dgpu-only", "dgpu-only allowed")
        assertTrue(PrivilegedHelperManager.shouldFallbackToOsascript(status: 1, stderr: "sudo: a password is required"), "sudo password prompt triggers fallback")
        assertTrue(PrivilegedHelperManager.shouldFallbackToOsascript(status: 1, stderr: "sudo: a terminal is required to read the password"), "sudo tty prompt triggers fallback")
        assertTrue(!PrivilegedHelperManager.shouldFallbackToOsascript(status: 5, stderr: "ABORT: DLLA already set"), "domain error does not re-prompt via osascript")
        assertTrue(!PrivilegedHelperManager.shouldFallbackToOsascript(status: 0, stderr: "sudo: a password is required"), "exit 0 never falls back")
        assertTrue(LegionCtlArgValidator.validate(action: "dgpu", value: "rm -rf /") == nil, "dgpu injection rejected")
        assertEqual(LegionCtlArgValidator.validate(action: "dgpu-add", value: "DaVinci Resolve")?.value, "DaVinci Resolve", "dgpu-add safe app")
        assertTrue(LegionCtlArgValidator.validate(action: "dgpu-add", value: "Blender;id") == nil, "dgpu-add semicolon rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "dgpu-remove", value: "../bad") == nil, "dgpu-remove traversal rejected")
        assertTrue(LegionCtlArgValidator.validate(action: "rm", value: "/") == nil, "unknown action rejected")
    }

    private static func testHybridGpuParsing() {
        let slpc = HybridGpuCollector.parseSlpc("waitboost=1 boosts=3 min_soft=550 max_soft=1850 act_mhz=900")
        assertEqual(slpc.actMhz, 900, "slpc act_mhz")
        assertEqual(slpc.minMhz, 550, "slpc min_soft")
        assertEqual(slpc.maxMhz, 1850, "slpc max_soft")
        assertEqual(HybridGpuCollector.parseSlpc("").actMhz, nil, "empty slpc act_mhz")

        let apps = HybridGpuCollector.parseDgpuAppList("# comment\n*\n\nBlender\nFinal Cut Pro\nBlender\n  DaVinci Resolve  \n")
        assertEqual(apps, ["Blender", "Final Cut Pro", "DaVinci Resolve"], "dgpu app list parse/dedup/filter wildcard")
        assertEqual(GpuRoutingMode.resolve(autoOffExists: false, dgpuOnlyExists: false), .hybrid, "routing hybrid")
        assertEqual(GpuRoutingMode.resolve(autoOffExists: true, dgpuOnlyExists: false), .igpuOnly, "routing igpuOnly")
        assertEqual(GpuRoutingMode.resolve(autoOffExists: false, dgpuOnlyExists: true), .dgpuOnly, "routing dgpuOnly")
        assertEqual(GpuRoutingMode.resolve(autoOffExists: true, dgpuOnlyExists: true), .dgpuOnly, "routing dgpuOnly precedence")
        assertEqual(HybridGpuCollector.parseUInt64Token("irqs", in: "max_us 765 long 0 panic 1 irqs 353307 handled 353307"), 353307, "parse spin irqs")
        assertEqual(HybridGpuCollector.parseUInt64Token("misses", in: "nowait reserve 64:2048, misses 0"), 0, "parse mem misses")
        assertEqual(HybridGpuCollector.parseUInt64Token("active", in: "extdp mode=desktop(3) active=1 err=0"), 1, "parse extdp active=1")

        assertEqual(PerformanceMetricKind.visibleCases(isDualGpu: true), [.cpu, .gpu0, .gpu1, .memory, .disk, .network, .power], "dual GPU metric rail order")
        assertEqual(PerformanceMetricKind.visibleCases(isDualGpu: false), [.cpu, .gpu1, .memory, .disk, .network, .power], "single GPU metric rail order")
        assertEqual(PerformanceMetricKind.gpu0.displayTitle(isDualGpu: true), "GPU 0", "dual GPU 0 label")
        assertEqual(PerformanceMetricKind.gpu1.displayTitle(isDualGpu: true), "GPU 1", "dual GPU 1 label")
        assertEqual(PerformanceMetricKind.gpu1.displayTitle(isDualGpu: false), "GPU 0", "single dGPU label")

        // 核显/独显 RUSD 探测策略：D3cold/离线永不探测；混合无头 RTD3 仅在 D0 且存在其他活跃客户端时执行短读。
        assertEqual(
            HybridGpuStatus.rusdProbeStrategy(nvrmPresent: true, xegfxLoaded: false, dgpuHeadless: false, rtd3Hooked: false, dgpuPowerState: .d0, otherDgpuClientCount: 0),
            .persistent,
            "discrete mode probes RUSD persistently"
        )
        assertEqual(
            HybridGpuStatus.rusdProbeStrategy(nvrmPresent: true, xegfxLoaded: true, dgpuHeadless: false, rtd3Hooked: true, dgpuPowerState: .d0, otherDgpuClientCount: 0),
            .persistent,
            "hybrid external display probes RUSD persistently"
        )
        assertEqual(
            HybridGpuStatus.rusdProbeStrategy(nvrmPresent: true, xegfxLoaded: true, dgpuHeadless: true, rtd3Hooked: true, dgpuPowerState: .d0, otherDgpuClientCount: 0),
            .none,
            "hybrid headless RTD3 idle D0 skips RUSD to avoid sleep race"
        )
        assertEqual(
            HybridGpuStatus.rusdProbeStrategy(nvrmPresent: true, xegfxLoaded: true, dgpuHeadless: true, rtd3Hooked: true, dgpuPowerState: .d0, otherDgpuClientCount: 1),
            .oneshotWhenActive,
            "hybrid headless RTD3 active D0 uses oneshot RUSD"
        )
        assertEqual(
            HybridGpuStatus.rusdProbeStrategy(nvrmPresent: true, xegfxLoaded: true, dgpuHeadless: true, rtd3Hooked: true, rtd3Enabled: false, dgpuPowerState: .d0, otherDgpuClientCount: 0),
            .persistent,
            "hybrid dgpu-only with RTD3 disabled probes RUSD persistently"
        )
        assertEqual(
            HybridGpuStatus.rusdProbeStrategy(nvrmPresent: true, xegfxLoaded: true, dgpuHeadless: true, rtd3Hooked: true, dgpuPowerState: .d3cold, otherDgpuClientCount: 2),
            .none,
            "D3cold never probes RUSD"
        )
        assertEqual(
            HybridGpuStatus.rusdProbeStrategy(nvrmPresent: false, xegfxLoaded: true, dgpuHeadless: false, rtd3Hooked: false, dgpuPowerState: .off, otherDgpuClientCount: 0),
            .none,
            "pure iGPU never probes RUSD"
        )
        assertEqual(
            HybridGpuStatus.rusdProbeStrategy(nvrmPresent: true, xegfxLoaded: false, dgpuHeadless: false, rtd3Hooked: false, dgpuPowerState: .bootFallback, otherDgpuClientCount: 0),
            .none,
            "bootFallback never probes RUSD"
        )
        assertEqual(BiosGraphicsMode.from(rawMuxState: 2), .discrete, "MXDS=2 maps to BIOS discrete")
        assertEqual(BiosGraphicsMode.from(rawMuxState: 1), .hybrid, "MXDS=1 maps to BIOS hybrid")
        assertEqual(BiosGraphicsMode.from(rawMuxState: nil), .unknown, "missing MXDS maps to unknown")
        assertEqual(
            HybridGpuCollector.resolveDgpuPowerState(nvrmPresent: false, rtd3State: 0, dgpuPciPresent: true, armed: true),
            .bootFallback,
            "PCI-present RTX without NVRM reports bootFallback instead of off"
        )
        assertEqual(
            HybridGpuCollector.resolveDgpuPowerState(nvrmPresent: false, rtd3State: 0, dgpuPciPresent: false, armed: true),
            .off,
            "PCI-absent RTX when armed reports off"
        )
        assertEqual(
            HybridGpuCollector.resolveBackend(biosMode: .discrete, xegfxLoaded: true, nvrmPresent: false),
            .dgpu,
            "BIOS discrete mode always resolves backend to dgpu"
        )
    }

    private static func testEcPowerCollector() {
        let cpuRaw = "debug.legioncpu.status: cpu arrow lake, xcpm hwp flag 0, hwp 1 (bind, rewrites 20, passes 10, miss 0, check 0 s), pl 0 (guard 1, cap 0 W, steps 0), epp 32, pkg 75 C 53 W, mchbar not mapped, fan mode 0, power mode 0xffffffff, full speed unknown (0 / 0 rpm), sched 1 (ok, favoured 0x42, avoid 0x3fc3c)"
        let cpuParsed = EcPowerCollector.parseCpuStatus(cpuRaw)
        assertNear(cpuParsed.tempC, 75.0, 0.01, "cpu temp")
        assertNear(cpuParsed.watts, 53.0, 0.01, "cpu watts")
        assertEqual(cpuParsed.epp, 32, "cpu epp")
        assertEqual(cpuParsed.schedMode, 1, "cpu schedMode")
        assertEqual(cpuParsed.fanMode, 0, "cpu fanMode")
        assertEqual(cpuParsed.fanFullSpeedState, "unknown", "cpu fan full speed state")
        assertEqual(cpuParsed.fan0Rpm, 0, "cpu fan0 rpm")
        assertEqual(cpuParsed.fan1Rpm, 0, "cpu fan1 rpm")
        assertEqual(cpuParsed.favoured, 0x42, "cpu favoured mask")
        assertEqual(cpuParsed.avoid, 0x3fc3c, "cpu avoid mask")

        let ecRaw = "debug.legionec.status: mode 0x3 (performance), ac 1, pl 1, target 120/185 W, active 120/185 W, tau 56 s, hw_max 145/210 W, guard 1 (cap 0 W), skin 1 (sen1 46 C, cap 0 W), epp 1 (relay 32), pkg 82 C 61 W, mchbar mapped, rewrites 1, wakes 0"
        let ecParsed = EcPowerCollector.parseEcStatus(ecRaw)
        assertEqual(ecParsed.ecModeRaw, 3, "ec mode raw")
        assertEqual(ecParsed.ecModeName, "performance", "ec mode name")
        assertEqual(ecParsed.performanceMode, .performance, "ec performance mode enum")
        assertEqual(ecParsed.acConnected, true, "ec ac connected")
        assertEqual(ecParsed.targetPl1Watts, 120, "ec target pl1")
        assertEqual(ecParsed.targetPl2Watts, 185, "ec target pl2")
        assertEqual(ecParsed.activePl1Watts, 120, "ec active pl1")
        assertEqual(ecParsed.activePl2Watts, 185, "ec active pl2")
        assertEqual(ecParsed.hwMaxPl1Watts, 145, "ec hw_max pl1")
        assertEqual(ecParsed.hwMaxPl2Watts, 210, "ec hw_max pl2")
        assertEqual(ecParsed.tauSeconds, 56, "ec tau")
        assertEqual(ecParsed.guardEnabled, true, "ec guard enabled")
        assertEqual(ecParsed.guardCapWatts, 0, "ec guard cap")
        assertEqual(ecParsed.skinGuardEnabled, true, "ec skin enabled")
        assertEqual(ecParsed.skinSensorTempC, 46, "ec sen1 temp")
        assertEqual(ecParsed.skinCapWatts, 0, "ec skin cap")
        assertEqual(ecParsed.ecPackageTempC, 82, "ec pkg temp")
        assertEqual(ecParsed.ecPackageWatts, 61, "ec pkg watts")

        let powerBreakdown = PowerSnapshot(
            ecModeRaw: 1,
            ecModeName: "quiet",
            acConnected: false,
            targetPl1Watts: 35,
            targetPl2Watts: 60,
            activePl1Watts: 35,
            activePl2Watts: 60,
            hwMaxPl1Watts: 145,
            hwMaxPl2Watts: 210,
            tauSeconds: 56,
            guardEnabled: true,
            guardCapWatts: 0,
            skinGuardEnabled: true,
            skinSensorTempC: 41,
            skinCapWatts: 0,
            ecPackageTempC: 60,
            ecPackageWatts: 24,
            cpuPackageWatts: 25.5,
            cpuPackageTempC: 60,
            iaWatts: 13.0,
            igpuPowerWatts: 1.5,
            batteryWatts: -40.0,
            gpuPowerWatts: 0.0,
            rawEcStatus: "",
            rawCpuStatus: ""
        )
        assertNear(powerBreakdown.uncoreEstimatedWatts, 11.0, 0.001, "uncore estimated residual")

        let negativeResidual = PowerSnapshot(
            ecModeRaw: 1,
            ecModeName: "quiet",
            acConnected: false,
            targetPl1Watts: 35,
            targetPl2Watts: 60,
            activePl1Watts: 35,
            activePl2Watts: 60,
            hwMaxPl1Watts: 145,
            hwMaxPl2Watts: 210,
            tauSeconds: 56,
            guardEnabled: true,
            guardCapWatts: 0,
            skinGuardEnabled: true,
            skinSensorTempC: 41,
            skinCapWatts: 0,
            ecPackageTempC: 60,
            ecPackageWatts: 10,
            cpuPackageWatts: 10.0,
            cpuPackageTempC: 60,
            iaWatts: 12.0,
            igpuPowerWatts: 1.5,
            batteryWatts: -20.0,
            gpuPowerWatts: 0.0,
            rawEcStatus: "",
            rawCpuStatus: ""
        )
        assertEqual(negativeResidual.uncoreEstimatedWatts, nil, "negative uncore residual clamped to nil")
    }

    private static func testSmcFanReaderLayout() {
        assertTrue(SmcFanReader.verifyAbiLayout(), "SmcFanReader SMCKeyData_t 80-byte C ABI layout")
    }

    private static func testFormatters() {
        assertEqual(Formatters.bytes(512), "512 B", "bytes B")
        assertEqual(Formatters.bytes(1024), "1.00 KB", "bytes KB")
        assertEqual(Formatters.bytes(15 * 1024 * 1024), "15.0 MB", "bytes MB")
        assertEqual(Formatters.bytes(8 * 1024 * 1024 * 1024), "8.00 GB", "bytes GB")
        assertEqual(Formatters.bytesSigned(-2048), "-2.00 KB", "bytesSigned negative")
        assertEqual(Formatters.rate(500), "500 B/s", "rate B/s")
        assertEqual(Formatters.rate(1536), "1.50 KB/s", "rate KB/s")
        assertEqual(Formatters.percent(104.2), "100.0%", "percent clamped high")
        assertEqual(Formatters.percent(-3.5), "0.0%", "percent clamped low")
        assertEqual(Formatters.percent(42.34), "42.3%", "percent value")
        assertEqual(Formatters.watts(nil), "--", "watts nil")
        assertEqual(Formatters.watts(53.46), "53.5 W", "watts value")
        assertEqual(Formatters.tempC(nil), "--", "tempC nil")
        assertEqual(Formatters.tempC(46.0), "46.0℃", "tempC value")
        assertEqual(Formatters.ghz(nil), "--", "ghz nil")
        assertEqual(Formatters.ghz(4720), "4.72 GHz", "ghz value")
        assertEqual(Formatters.duration(seconds: 90061), "1 天 1 小时", "duration days")
        assertEqual(Formatters.duration(seconds: 3720), "1 小时 2 分", "duration hours")
        assertEqual(Formatters.duration(seconds: 180), "3 分钟", "duration minutes")
    }

    private static func testLayoutStore() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LegionMonitorTests-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("layout.json")
        let store = LayoutStore(fileURL: fileURL)

        let groupID = UUID()
        var custom = AppLayoutConfig.makeDefault()
        custom.navigationMode = .topTabs
        custom.theme = .dark
        custom.refreshIntervalSeconds = 2.0
        custom.showMenuBarPercent = false
        custom.hiddenBuiltinTabs = [.services]
        custom.builtinTabOrder = [.processes, .overview, .performance, .history, .connections, .services, .power]
        custom.overviewCards[0].span = .large
        custom.customTabs = [
            CustomTabGroup(
                id: groupID,
                name: "散热专项",
                symbolName: "flame.fill",
                cards: [DashboardCardConfig(kind: .thermalStatus, span: .medium)]
            )
        ]

        try store.save(custom)
        let loaded = store.load()
        assertEqual(loaded, custom, "layout round-trip exact equality")

        // 验证旧版 v1 布局（不含 sidebarWidth 与 popoverWidgets）可平滑迁移且不丢失已有配置。
        let legacyJSON = """
        {
          "version": 1,
          "navigationMode": "topTabs",
          "theme": "dark",
          "refreshIntervalSeconds": 2.0,
          "showMenuBarPercent": false,
          "builtinTabOrder": ["overview", "performance"],
          "hiddenBuiltinTabs": [],
          "customTabs": []
        }
        """
        try legacyJSON.write(to: fileURL, atomically: true, encoding: .utf8)
        let migrated = store.load()
        assertEqual(migrated.version, AppLayoutConfig.currentVersion, "v1 migrated to v2")
        assertEqual(migrated.navigationMode, .topTabs, "v1 navigation preserved")
        assertEqual(migrated.sidebarWidth, AppLayoutConfig.defaultSidebarWidth, "v1 gets default sidebarWidth")
        assertTrue(!migrated.popoverWidgets.isEmpty, "v1 gets default popoverWidgets")
        assertEqual(migrated.menuBarItems, [.battery, .cpu, .gpu, .memory, .disk, .network], "v1 migrated to v4 default menu bar suite")
        assertEqual(migrated.separateMenuBarItems, false, "v1 migrated defaults to compact hit-tested menu bar")

        // 验证 v3 旧配置（仅 battery 且无 menuBarItemConfigs）升级到 v4 后自动补齐常驻栏套件，自定义 v4 配置精确往返。
        let legacyV3JSON = """
        {
          "version": 3,
          "navigationMode": "topTabs",
          "theme": "dark",
          "refreshIntervalSeconds": 1.0,
          "showMenuBarPercent": false,
          "menuBarItems": ["battery"],
          "builtinTabOrder": ["overview", "performance"],
          "hiddenBuiltinTabs": [],
          "customTabs": []
        }
        """
        try legacyV3JSON.write(to: fileURL, atomically: true, encoding: .utf8)
        let migratedV3 = store.load()
        assertEqual(migratedV3.version, 4, "v3 migrated to v4")
        assertEqual(migratedV3.showMenuBarPercent, false, "v3 showMenuBarPercent preserved")
        assertEqual(migratedV3.menuBarItems, [.battery, .cpu, .gpu, .memory, .disk, .network], "v3 gets v4 menu bar defaults")

        var customV4 = AppLayoutConfig.makeDefault()
        customV4.separateMenuBarItems = true
        customV4.menuBarItemConfigs = MenuBarItemConfig.normalized([
            MenuBarItemConfig(kind: .disk, enabled: true, style: .sparkline, showLabel: false, showValue: true, showSecondaryMetric: true, accentMode: .monochrome, historyPoints: 36),
            MenuBarItemConfig(kind: .sensors, enabled: true, style: .compact, showLabel: true, showValue: true, showSecondaryMetric: true, accentMode: .color, historyPoints: 99),
        ])
        try store.save(customV4)
        let loadedV4 = store.load()
        assertEqual(loadedV4.separateMenuBarItems, true, "v4 separateMenuBarItems persisted")
        assertEqual(loadedV4.menuBarItemConfigs.first?.kind, .disk, "v4 menu bar order preserved")
        assertEqual(loadedV4.menuBarItemConfigs.first?.style, .sparkline, "v4 style preserved")
        assertEqual(loadedV4.menuBarItemConfigs.first?.accentMode, .monochrome, "v4 accentMode preserved")
        assertEqual(loadedV4.menuBarItemConfigs.first?.historyPoints, 36, "v4 historyPoints preserved")
        assertEqual(loadedV4.menuBarItemConfigs[1].historyPoints, 48, "historyPoints clamped to 48")

        let allDisabled = MenuBarItemConfig.normalized(
            MenuBarItemKind.allCases.map { MenuBarItemConfig(kind: $0, enabled: false, style: .compact) }
        )
        assertTrue(allDisabled.contains(where: \.enabled), "normalized configs keep at least one enabled item")

        try "{not-valid-json".write(to: fileURL, atomically: true, encoding: .utf8)
        let fallback = store.load()
        assertEqual(fallback.version, AppLayoutConfig.currentVersion, "invalid JSON falls back to default version")
        assertEqual(fallback.navigationMode, .sidebar, "invalid JSON falls back to sidebar")
        assertEqual(fallback.hiddenBuiltinTabs, [], "invalid JSON clears hidden tabs")
    }

    private static func testHistoryStore() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LegionMonitorTests-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("history.sqlite")
        let store = HistoryStore(databaseURL: dbURL)

        let now = Date()
        let sample1 = makeSample(timestamp: now.addingTimeInterval(-10), cpu: 25.0, mem: 60.0, watts: 30.0)
        let sample2 = makeSample(timestamp: now.addingTimeInterval(-9), cpu: 55.0, mem: 62.0, watts: 50.0)
        let spikes = [
            SpikeProcess(pid: 123, name: "clang", cpuPercent: 180.5, memoryBytes: 512 * 1024 * 1024)
        ]

        store.append(sample: sample1, topProcesses: spikes)
        store.append(sample: sample2, topProcesses: spikes)

        let points = store.query(range: .fifteenMin)
        assertTrue(!points.isEmpty, "history query returns rows")
        assertTrue(points.last?.topProcesses.first?.name == "clang", "history preserves UTF-8 top processes JSON")
        assertNear(points.last?.gpuTempC, 54.5, 0.01, "history stores gpu temp")
        assertNear(points.last?.gpuUtilPercent, 32.0, 0.01, "history stores gpu util")
        assertNear(points.last?.igpuWatts, 1.8, 0.01, "history stores igpu watts")

        store.clearAll()
        let afterClear = store.query(range: .fifteenMin)
        assertEqual(afterClear.count, 0, "history clearAll empties database")
    }

    private static func makeSample(timestamp: Date, cpu: Double, mem: Double, watts: Double) -> TelemetrySample {
        let cpuSnap = CpuSnapshot(
            totalUsage: cpu,
            userUsage: cpu * 0.7,
            systemUsage: cpu * 0.3,
            idleUsage: 100.0 - cpu,
            cores: [],
            logicalCores: 20,
            physicalCores: 20,
            loadAverage1m: 1.5,
            loadAverage5m: 1.2,
            loadAverage15m: 1.0,
            packageWatts: watts,
            packageTempC: 65.0,
            epp: 32,
            schedMode: 1,
            favouredMask: 0x42,
            avoidMask: 0x3fc3c,
            modelName: "Intel Core Ultra 7 255HX"
        )
        let gpuSnap = GpuSnapshot(
            name: "RTX 5060 Laptop",
            vramAllocatedBytes: 1024 * 1024 * 1024,
            vramTotalBytes: 8 * 1024 * 1024 * 1024,
            vramGrantsDelta: 0,
            vmAllocBytesDelta: 0,
            displayRefreshHz: 165,
            flipsPerSecond: 60,
            iopFramesPerSecond: 60,
            tgpEnabled: true,
            tgpActive: true,
            tgpOnAC: true,
            powerWatts: 28.5,
            powerLimitEnforcedWatts: 115.0,
            temperatureC: 54.5,
            coreClockMhz: 2100,
            utilizationPercent: 32.0,
            sensorAvailable: true
        )
        let memSnap = MemorySnapshot(
            totalBytes: 32 * 1024 * 1024 * 1024,
            usedBytes: UInt64(32.0 * 1024 * 1024 * 1024 * (mem / 100.0)),
            activeBytes: 0,
            inactiveBytes: 0,
            wiredBytes: 0,
            compressedBytes: 0,
            freeBytes: 0,
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            pressure: .normal
        )
        let diskSnap = DiskSnapshot(
            readBytesPerSec: 1024,
            writeBytesPerSec: 2048,
            readOpsPerSec: 10,
            writeOpsPerSec: 20,
            totalReadBytes: 1024,
            totalWriteBytes: 2048,
            rootTotalBytes: 1_000_000,
            rootFreeBytes: 500_000
        )
        let netSnap = NetworkSnapshot(
            primaryInterface: "en0",
            primaryIPv4: "192.168.1.10",
            downloadBytesPerSec: 4096,
            uploadBytesPerSec: 1024,
            totalDownloadBytes: 4096,
            totalUploadBytes: 1024,
            interfaces: []
        )
        let powerSnap = PowerSnapshot(
            ecModeRaw: 3,
            ecModeName: "performance",
            acConnected: true,
            targetPl1Watts: 120,
            targetPl2Watts: 185,
            activePl1Watts: 120,
            activePl2Watts: 185,
            hwMaxPl1Watts: 145,
            hwMaxPl2Watts: 210,
            tauSeconds: 56,
            guardEnabled: true,
            guardCapWatts: 0,
            skinGuardEnabled: true,
            skinSensorTempC: 46,
            skinCapWatts: 0,
            ecPackageTempC: 65,
            ecPackageWatts: Int(watts),
            cpuPackageWatts: watts,
            cpuPackageTempC: 65.0,
            iaWatts: watts * 0.6,
            igpuPowerWatts: 1.8,
            batteryWatts: 0,
            gpuPowerWatts: nil,
            rawEcStatus: "",
            rawCpuStatus: ""
        )
        let batterySnap = BatterySnapshot(
            mode: .conservation,
            displayPercent: 80,
            currentCapacityMah: 4000,
            maxCapacityMah: 5000,
            designCapacityMah: 5390,
            rawStateOfChargePercent: 81,
            isExternalConnected: true,
            isCharging: false,
            isFullyCharged: false,
            timeToFullMinutes: nil,
            timeToEmptyMinutes: nil,
            voltageMv: 15300,
            amperageMa: 0,
            cycleCount: 25,
            rawTemperatureDeciKelvin: 2950,
            healthLabel: "Good",
            updatedAt: timestamp
        )
        return TelemetrySample(
            timestamp: timestamp,
            cpu: cpuSnap,
            gpu: gpuSnap,
            memory: memSnap,
            disk: diskSnap,
            network: netSnap,
            power: powerSnap,
            battery: batterySnap
        )
    }
}
