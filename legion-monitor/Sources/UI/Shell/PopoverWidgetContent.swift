import SwiftUI

struct PopoverWidgetContent: View {
    let widget: PopoverWidgetConfig
    @ObservedObject var charge: ChargeViewModel
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var processVM: ProcessViewModel
    let onSwitchMode: (LegionPerformanceMode) -> Void
    let onEnablePasswordless: () -> Void

    @Namespace private var modeCapsuleNS
    @Namespace private var perfModeNS
    @Namespace private var gpuQuickNS
    @State private var showDgpuApps = false

    private var latest: TelemetrySample? { monitor.latest }
    private var history: [TelemetrySample] { monitor.history }
    private var isDetailed: Bool { widget.style == .detailed }

    var body: some View {
        Group {
            switch widget.kind {
            case .battery:
                batteryWidget
            case .performanceMode:
                performanceModeWidget
            case .cpu:
                cpuWidget
            case .gpu:
                gpuWidget
            case .coreBars:
                coreBarsWidget
            case .memory:
                memoryWidget
            case .diskIO:
                diskWidget
            case .networkIO:
                networkWidget
            case .thermalWall:
                thermalWidget
            case .fan:
                fanWidget
            case .topProcesses:
                topProcessesWidget
            }
        }
        .padding(isDetailed ? 13 : 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(MonitorTheme.Colors.subtleSurface.opacity(0.85))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(MonitorTheme.Colors.hairline.opacity(0.7), lineWidth: 0.5)
                )
        )
    }

    private var batteryWidget: some View {
        let snap = charge.snapshot ?? latest?.battery
        let mode = snap?.mode ?? charge.activeMode
        let accent = MonitorTheme.chargeAccent(for: mode)
        let pct = snap?.percentage ?? 0

        return VStack(alignment: .leading, spacing: isDetailed ? 8 : 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(pct)%")
                    .font(.system(size: isDetailed ? 26 : 19, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .contentTransition(.numericText())
                StatusPillView(text: snap?.statusText ?? "读取中…", tint: accent, showsDot: true)
                Spacer(minLength: 4)
                if let snap, snap.maxCapacityMah > 0 {
                    Text("\(snap.currentCapacityMah)/\(snap.maxCapacityMah) mAh")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let fillWidth = width * CGFloat(min(max(pct, 0), 100)) / 100.0
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous).fill(Color.primary.opacity(0.09))
                    Capsule(style: .continuous)
                        .fill(LinearGradient(colors: [accent.opacity(0.85), accent], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(fillWidth, pct > 0 ? 6 : 0))
                        .animation(MonitorTheme.Motion.standard, value: pct)
                    Rectangle()
                        .fill(Color.primary.opacity(mode == .conservation ? 0.5 : 0.0))
                        .frame(width: 1.5, height: 9)
                        .offset(x: width * 0.8 - 0.75)
                }
            }
            .frame(height: 6.5)

            HStack(spacing: 4) {
                ForEach(ChargeMode.allCases) { target in
                    let isSelected = mode == target
                    let tint = MonitorTheme.chargeAccent(for: target)
                    Button {
                        withAnimation(MonitorTheme.Motion.snappy) {
                            charge.switchMode(to: target)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: target.symbolName)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(target.shortName)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5.5)
                        .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.82))
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(tint)
                                    .matchedGeometryEffect(id: "popBat-\(widget.id)", in: modeCapsuleNS)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(charge.isSwitching)
                }
            }
            .padding(2.5)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.07)))

            if isDetailed {
                HStack(spacing: 10) {
                    if let snap {
                        Text("循环 \(snap.cycleCount) 次")
                        if let health = snap.healthPercent {
                            Text("健康 \(health)%")
                        }
                        Text(Formatters.tempC(snap.temperatureCelsius))
                        Spacer(minLength: 0)
                        Text(Formatters.watts(snap.watts))
                    }
                }
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    private var performanceModeWidget: some View {
        let active = latest?.power.performanceMode ?? .balanced
        let hasHelper = monitor.isPasswordlessHelperInstalled

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                widgetHeader("性能模式", symbol: "gauge.with.needle.fill", tint: MonitorTheme.modeColor(active))
                Spacer(minLength: 4)
                if hasHelper {
                    StatusPillView(text: "免密已启用", tint: MonitorTheme.Colors.disk, showsDot: true)
                } else {
                    Button {
                        onEnablePasswordless()
                    } label: {
                        Text("开启免密")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(MonitorTheme.Colors.power)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(MonitorTheme.Colors.power.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .help("只需授权一次，之后切换性能模式不再弹窗输入密码")
                }
            }

            HStack(spacing: 3) {
                ForEach(LegionPerformanceMode.allCases) { mode in
                    let isSelected = active == mode
                    let tint = MonitorTheme.modeColor(mode)
                    Button {
                        withAnimation(MonitorTheme.Motion.snappy) {
                            onSwitchMode(mode)
                        }
                    } label: {
                        Text(mode.displayName)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4.5)
                            .foregroundStyle(isSelected ? .white : Color.primary.opacity(0.82))
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(tint)
                                        .matchedGeometryEffect(id: "popPerf-\(widget.id)", in: perfModeNS)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(monitor.isApplyingControl)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.065))
            )

            if isDetailed, let power = latest?.power {
                HStack(spacing: 8) {
                    Text("PL \(power.activePl1Watts.map(String.init) ?? "--")/\(power.activePl2Watts.map(String.init) ?? "--") W")
                    Text("EPP \(latest?.cpu.epp.map(String.init) ?? "--")")
                    Text("sched \(latest?.cpu.schedMode.map(String.init) ?? "--")")
                    Spacer(minLength: 0)
                    Text(power.guardEnabled == true ? "守护开" : "守护关")
                }
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    private var cpuWidget: some View {
        let cpu = latest?.cpu
        let series = [
            ChartSeries(
                id: "pop-cpu",
                label: "CPU",
                color: MonitorTheme.Colors.cpu,
                points: history.suffix(45).enumerated().map {
                    ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.cpu.totalUsage)
                }
            )
        ]

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                widgetHeader("CPU", symbol: "cpu", tint: MonitorTheme.Colors.cpu)
                Spacer(minLength: 4)
                Text(Formatters.ghz(cpu?.peakClockMhz))
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(MonitorTheme.Colors.pCore)
                Text(Formatters.watts(latest?.power.effectiveCpuWatts))
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(MonitorTheme.Colors.power)
                Text(Formatters.tempC(latest?.power.effectiveCpuTempC))
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(MonitorTheme.temperatureColor(latest?.power.effectiveCpuTempC))
                Text(Formatters.percent(cpu?.totalUsage ?? 0))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(MonitorTheme.Colors.cpu)
                    .contentTransition(.numericText())
            }

            if isDetailed {
                SparklineChartView(series: series, yDomain: 0...100, showsGrid: true)
                    .frame(height: 44)
                HStack(spacing: 8) {
                    Text("P \(Formatters.ghz(cpu?.pCoreAvgClockMhz))")
                    Text("E \(Formatters.ghz(cpu?.eCoreAvgClockMhz))")
                    Spacer(minLength: 0)
                    Text("Ring \(Formatters.ghz(cpu?.ringClockMhz))")
                }
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    private var gpuWidget: some View {
        let gpu = latest?.gpu
        let utilSeries = [
            ChartSeries(
                id: "pop-gpu-u",
                label: "GPU",
                color: MonitorTheme.Colors.gpu,
                points: history.suffix(45).enumerated().map {
                    ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.gpu.utilizationPercent ?? $0.element.gpu.vramUsedPercent)
                }
            )
        ]

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                widgetHeader("GPU", symbol: "display", tint: MonitorTheme.Colors.gpu)
                if let pstate = gpu?.pstateLabel {
                    StatusPillView(text: pstate, tint: MonitorTheme.Colors.gpu)
                } else if let hybrid = gpu?.hybrid, gpu?.sensorAvailable == false {
                    let isDiscrete = hybrid.biosMode == .discrete
                    StatusPillView(
                        text: isDiscrete ? "BIOS 独显" : (hybrid.routingMode == .dgpuOnly ? "纯独显" : hybrid.backend.displayName),
                        tint: (isDiscrete || hybrid.routingMode == .dgpuOnly) ? MonitorTheme.Colors.power : MonitorTheme.Colors.cpu
                    )
                }
                Spacer(minLength: 4)
                if let hybrid = gpu?.hybrid, gpu?.sensorAvailable == false {
                    if let igpuW = hybrid.igpuPowerWatts, hybrid.biosMode != .discrete {
                        Text(Formatters.watts(igpuW))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(MonitorTheme.Colors.power)
                    }
                    Text("RTX \(hybrid.dgpuPowerState.displayName)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(hybrid.dgpuPowerState == .bootFallback ? MonitorTheme.Colors.warning : .secondary)
                    if hybrid.biosMode != .discrete {
                        Text(hybrid.igpuCoreMhz.map { "\($0) MHz" } ?? "--")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(MonitorTheme.Colors.cpu)
                            .contentTransition(.numericText())
                    }
                } else {
                    Text(Formatters.watts(gpu?.powerWatts))
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(MonitorTheme.Colors.power)
                    Text(Formatters.tempC(gpu?.temperatureC))
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(MonitorTheme.temperatureColor(gpu?.temperatureC))
                    Text(gpu?.utilizationPercent.map { Formatters.percent($0) } ?? "--")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(MonitorTheme.Colors.gpu)
                        .contentTransition(.numericText())
                }
            }

            if isDetailed {
                if let hybrid = gpu?.hybrid, gpu?.sensorAvailable == false {
                    HStack(spacing: 8) {
                        Text(hybrid.igpuCoreMhz.map { "核显 \($0) MHz" } ?? "核显 --")
                        Text(hybrid.rtd3Hooked && hybrid.rtd3OffCount > 0 ? "RTD3 ×\(hybrid.rtd3OffCount)" : (hybrid.xeflipEnabled ? "零拷贝开" : "拷贝回退"))
                        Spacer(minLength: 0)
                        Text(hybrid.igpuVramBytes > 0 ? Formatters.bytes(UInt64(hybrid.igpuVramBytes)) : "--")
                    }
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                } else {
                    SparklineChartView(series: utilSeries, yDomain: 0...100, showsGrid: true)
                        .frame(height: 44)
                    HStack(spacing: 8) {
                        Text(gpu?.coreClockMhz.map { "核心 \($0) MHz" } ?? "核心 --")
                        Text(gpu?.memoryClockMhz.map { "显存 \($0) MHz" } ?? "显存 --")
                        Spacer(minLength: 0)
                        Text(gpu.map { Formatters.bytes(UInt64(max(0, $0.vramAllocatedBytes))) } ?? "--")
                    }
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }

                if let hybrid = gpu?.hybrid, hybrid.biosMode != .discrete {
                    hybridQuickSwitchStrip(hybrid)
                }

                if let limit = gpu?.powerLimitEnforcedWatts {
                    HStack(spacing: 6) {
                        Text(String(format: "功耗墙 %.0f W", limit))
                        if let nvenc = gpu?.nvencUtilPercent, let nvdec = gpu?.nvdecUtilPercent, (nvenc > 0 || nvdec > 0) {
                            Text(String(format: "编/解 %.0f%%/%.0f%%", nvenc, nvdec))
                        }
                        Spacer(minLength: 0)
                        if let reasons = gpu?.throttleReasons, let primary = reasons.first(where: { $0.isThermalOrPowerAlert }) ?? reasons.first {
                            Text(primary.label)
                                .foregroundStyle(primary.isThermalOrPowerAlert ? MonitorTheme.Colors.warning : .secondary)
                        }
                    }
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var coreBarsWidget: some View {
        VStack(alignment: .leading, spacing: 5) {
            widgetHeader("20 核实时负载", symbol: "square.grid.3x3.fill", tint: MonitorTheme.Colors.pCore)
            CoreHeatmapGridView(cores: latest?.cpu.cores ?? [], compact: !isDetailed)
        }
    }

    private var memoryWidget: some View {
        let mem = latest?.memory
        let pct = mem?.usedPercent ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                widgetHeader("内存", symbol: "memorychip", tint: MonitorTheme.Colors.memory)
                Spacer(minLength: 4)
                if let mem {
                    Text("\(Formatters.bytes(mem.usedBytes)) / \(Formatters.bytes(mem.totalBytes))")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text(Formatters.percent(pct))
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(MonitorTheme.Colors.memory)
                    .contentTransition(.numericText())
            }

            if isDetailed, let mem {
                ProgressView(value: min(max(pct, 0), 100), total: 100)
                    .tint(MonitorTheme.pressureColor(mem.pressure))
                HStack(spacing: 8) {
                    Text("压缩 \(Formatters.bytes(mem.compressedBytes))")
                    Text("交换 \(Formatters.bytes(mem.swapUsedBytes))")
                    Spacer(minLength: 0)
                    StatusPillView(text: "压力 \(mem.pressure.rawValue)", tint: MonitorTheme.pressureColor(mem.pressure))
                }
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    private var diskWidget: some View {
        let disk = latest?.disk
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                widgetHeader("磁盘 IO", symbol: "internaldrive", tint: MonitorTheme.Colors.disk)
                Spacer(minLength: 4)
                Text("读 \(Formatters.rate(disk?.readBytesPerSec ?? 0))")
                    .foregroundStyle(MonitorTheme.Colors.disk)
                Text("写 \(Formatters.rate(disk?.writeBytesPerSec ?? 0))")
                    .foregroundStyle(MonitorTheme.Colors.warning)
            }
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()

            if isDetailed, let disk {
                HStack(spacing: 8) {
                    Text("已用 \(Formatters.percent(disk.rootUsedPercent))")
                    Spacer(minLength: 0)
                    Text("可用 \(Formatters.bytes(disk.rootFreeBytes))")
                }
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    private var networkWidget: some View {
        let net = latest?.network
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                widgetHeader("网络", symbol: "network", tint: MonitorTheme.Colors.network)
                Spacer(minLength: 4)
                Text("↓ \(Formatters.rate(net?.downloadBytesPerSec ?? 0))")
                    .foregroundStyle(MonitorTheme.Colors.network)
                Text("↑ \(Formatters.rate(net?.uploadBytesPerSec ?? 0))")
                    .foregroundStyle(MonitorTheme.Colors.networkUpload)
            }
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()

            if isDetailed, let net {
                HStack {
                    Text(net.primaryInterface)
                    Spacer(minLength: 0)
                    Text(net.primaryIPv4 ?? "无 IPv4")
                }
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    private var thermalWidget: some View {
        let power = latest?.power
        let gpu = latest?.gpu
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                widgetHeader("温度", symbol: "thermometer.medium", tint: MonitorTheme.temperatureColor(power?.effectiveCpuTempC))
                Spacer(minLength: 4)
                Text("CPU \(Formatters.tempC(power?.effectiveCpuTempC))")
                    .foregroundStyle(MonitorTheme.temperatureColor(power?.effectiveCpuTempC))
                Text("GPU \(Formatters.tempC(gpu?.temperatureC))")
                    .foregroundStyle(MonitorTheme.temperatureColor(gpu?.temperatureC))
            }
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()

            if isDetailed {
                HStack(spacing: 8) {
                    Text("机身 \(Formatters.tempC(power?.skinSensorTempC.map(Double.init)))")
                    Text("EC 限功 \(power?.guardCapWatts ?? 0) W")
                    Spacer(minLength: 0)
                    Text("肤温限 \(power?.skinCapWatts ?? 0) W")
                }
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    private var fanWidget: some View {
        let power = latest?.power
        let mode = power?.fanMode ?? .auto
        let rpmText: String = {
            guard let power, power.hasLiveFanRpm else { return "EC 未上报 RPM" }
            return power.effectiveFanRpms.map { "\($0) RPM" }.joined(separator: " / ")
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                widgetHeader("风扇", symbol: "fan.fill", tint: MonitorTheme.Colors.network)
                Spacer(minLength: 4)
                Text(mode.displayName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MonitorTheme.Colors.network)
                Text(rpmText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(power?.hasLiveFanRpm == true ? .primary : .secondary)
            }

            if isDetailed {
                HStack(spacing: 4) {
                    ForEach(LegionFanMode.allCases) { target in
                        let selected = mode == target
                        Button {
                            monitor.applyTuning(
                                action: "fan",
                                value: "\(target.rawValue)",
                                successToast: "已切换风扇模式：\(target.displayName)"
                            )
                        } label: {
                            Text(target.displayName)
                                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .foregroundStyle(selected ? .white : Color.primary.opacity(0.82))
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(selected ? MonitorTheme.Colors.network : Color.primary.opacity(0.065))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.isApplyingControl)
                    }
                }
            }
        }
    }

    private var topProcessesWidget: some View {
        let top = processVM.processes.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(isDetailed ? 5 : 3)
        return VStack(alignment: .leading, spacing: 4) {
            widgetHeader("高负载进程", symbol: "flame.fill", tint: MonitorTheme.Colors.warning)
            if top.isEmpty {
                Text("打开主窗口或稍候以采集进程列表")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(Array(top)) { entry in
                    HStack(spacing: 6) {
                        ProcessIconView(
                            pid: entry.pid,
                            executablePath: entry.executablePath,
                            appBundlePath: entry.appBundlePath,
                            category: entry.category,
                            size: 15
                        )
                        Text(entry.name)
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if isDetailed {
                            Text(Formatters.bytes(entry.memoryBytes))
                                .font(.system(size: 9.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Text(Formatters.percent(entry.cpuPercent))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(entry.cpuPercent >= 50 ? MonitorTheme.Colors.power : MonitorTheme.Colors.cpu)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func hybridQuickSwitchStrip(_ hybrid: HybridGpuStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    ForEach(GpuRoutingMode.allCases) { mode in
                        popoverGpuModeButton(
                            title: mode.shortName,
                            isSelected: hybrid.routingMode == mode,
                            tint: popoverGpuModeTint(mode)
                        ) {
                            guard hybrid.routingMode != mode else { return }
                            monitor.applyTuning(
                                action: "dgpu",
                                value: mode.rawValue,
                                successToast: popoverGpuModeToast(mode)
                            )
                        }
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.065)))

                Spacer(minLength: 4)

            if hybrid.dgpuPowerState == .d3cold && hybrid.legionHybridArmed {
                Button {
                    monitor.applyTuning(action: "dgpu", value: "wake", successToast: "已唤醒独显 (D3 → D0)")
                } label: {
                    Label("唤醒", systemImage: "bolt.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(MonitorTheme.Colors.gpu.opacity(0.16)))
                        .foregroundStyle(MonitorTheme.Colors.gpu)
                }
                .buttonStyle(.plain)
                .disabled(monitor.isApplyingControl)
            } else if hybrid.dgpuPowerState == .off && hybrid.legionHybridArmed {
                Button {
                    monitor.applyTuning(action: "dgpu", value: "on", successToast: "正在启用 RTX 5060")
                } label: {
                    Label("启用", systemImage: "power")
                        .font(.system(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(MonitorTheme.Colors.gpu.opacity(0.16)))
                        .foregroundStyle(MonitorTheme.Colors.gpu)
                }
                .buttonStyle(.plain)
                .disabled(monitor.isApplyingControl)
            } else if hybrid.dgpuPowerState == .d0 {
                StatusPillView(
                    text: hybrid.routingMode == .dgpuOnly
                        ? "D0 常驻"
                        : (hybrid.dgpuHeadless ? "闲置 0W" : "外接直出"),
                    tint: hybrid.routingMode == .dgpuOnly ? MonitorTheme.Colors.power : MonitorTheme.Colors.disk,
                    showsDot: true
                )
            }
            }

            Button {
                withAnimation(MonitorTheme.Motion.standard) {
                    showDgpuApps.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: showDgpuApps ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text("独显分流名单 (\(hybrid.dgpuAppList.count))")
                        .font(.system(size: 9.5, weight: .medium))
                    Spacer(minLength: 0)
                    Text(hybrid.dgpuAppList.prefix(2).joined(separator: " · "))
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDgpuApps {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(hybrid.dgpuAppList, id: \.self) { app in
                        HStack(spacing: 3) {
                            Text(app)
                                .font(.system(size: 9.5, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Button {
                                monitor.applyTuning(action: "dgpu-remove", value: app, successToast: "已移出独显名单：\(app)")
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(monitor.isApplyingControl)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.top, 2)
        .animation(MonitorTheme.Motion.standard, value: showDgpuApps)
        .animation(MonitorTheme.Motion.snappy, value: hybrid.routingMode)
    }

    private func popoverGpuModeTint(_ mode: GpuRoutingMode) -> Color {
        switch mode {
        case .igpuOnly: return MonitorTheme.Colors.cpu
        case .hybrid: return MonitorTheme.Colors.gpu
        case .dgpuOnly: return MonitorTheme.Colors.power
        }
    }

    private func popoverGpuModeToast(_ mode: GpuRoutingMode) -> String {
        switch mode {
        case .igpuOnly: return "已设为纯核显启动（下次生效）"
        case .hybrid: return "已切回双显混合"
        case .dgpuOnly: return "已开启纯独显"
        }
    }

    private func popoverGpuModeButton(
        title: String,
        isSelected: Bool,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimation(MonitorTheme.Motion.snappy) {
                action()
            }
        } label: {
            Text(title)
                .font(.system(size: 9.5, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(isSelected ? .white : Color.primary.opacity(0.8))
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .fill(tint)
                            .matchedGeometryEffect(id: "popGpuMode-\(widget.id)", in: gpuQuickNS)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(monitor.isApplyingControl)
    }

    private func widgetHeader(_ title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
        }
    }
}
