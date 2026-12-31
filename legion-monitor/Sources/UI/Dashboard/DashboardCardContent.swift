import Charts
import SwiftUI

struct DashboardCardContent: View {
    let card: DashboardCardConfig
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var charge: ChargeViewModel
    @ObservedObject var processVM: ProcessViewModel

    private var latest: TelemetrySample? { monitor.latest }
    private var history: [TelemetrySample] { monitor.history }

    var body: some View {
        switch card.kind {
        case .cpuSummary:
            cpuSummaryContent
        case .coreGrid:
            coreGridContent
        case .gpuSummary:
            gpuSummaryContent
        case .powerBreakdown:
            powerBreakdownContent
        case .memorySummary:
            memorySummaryContent
        case .diskIO:
            diskIOContent
        case .networkIO:
            networkIOContent
        case .batteryControl:
            batteryControlContent
        case .thermalStatus:
            thermalStatusContent
        case .topProcesses:
            topProcessesContent
        }
    }

    private var cpuSummaryContent: some View {
        let cpu = latest?.cpu
        let series = [
            ChartSeries(
                id: "total",
                label: "总负载",
                color: MonitorTheme.Colors.cpu,
                points: history.enumerated().map { idx, sample in
                    ChartSeriesPoint(id: idx, date: sample.timestamp, value: sample.cpu.totalUsage)
                }
            ),
            ChartSeries(
                id: "system",
                label: "系统",
                color: MonitorTheme.Colors.cpuSecondary,
                points: history.enumerated().map { idx, sample in
                    ChartSeriesPoint(id: idx, date: sample.timestamp, value: sample.cpu.systemUsage)
                },
                showsArea: false
            ),
        ]

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Formatters.percent(cpu?.totalUsage ?? 0))
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(MonitorTheme.Colors.cpu)
                    .contentTransition(.numericText())

                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "用户 %.1f%% · 系统 %.1f%%", cpu?.userUsage ?? 0, cpu?.systemUsage ?? 0))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(String(format: "负载 %.2f / %.2f / %.2f", cpu?.loadAverage1m ?? 0, cpu?.loadAverage5m ?? 0, cpu?.loadAverage15m ?? 0))
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 0)

                if let peak = cpu?.peakClockMhz {
                    StatusPillView(text: Formatters.ghz(peak), symbolName: "waveform.path.ecg", tint: MonitorTheme.Colors.pCore)
                }
                if let watts = cpu?.packageWatts {
                    StatusPillView(text: Formatters.watts(watts), symbolName: "bolt.fill", tint: MonitorTheme.Colors.power)
                }
                if let temp = cpu?.packageTempC {
                    StatusPillView(text: Formatters.tempC(temp), symbolName: "thermometer.medium", tint: MonitorTheme.temperatureColor(temp))
                }
            }

            SparklineChartView(
                series: series,
                yDomain: 0...100,
                showsAxes: true,
                showsLegend: true,
                enableScrub: true,
                valueFormatter: { Formatters.percent($0) }
            )
            .frame(minHeight: 118, maxHeight: 152)
        }
    }

    private var coreGridContent: some View {
        CoreHeatmapGridView(
            cores: latest?.cpu.cores ?? [],
            compact: card.span == .small
        )
    }

    private var gpuSummaryContent: some View {
        let gpu = latest?.gpu
        let hybrid = gpu?.hybrid
        let hasLive = gpu?.sensorAvailable == true
        let isHybridIgpu = !hasLive && hybrid != nil
        let chartSeries: [ChartSeries] = hasLive
            ? [
                ChartSeries(
                    id: "gpu-util",
                    label: "核心占用",
                    color: MonitorTheme.Colors.gpu,
                    points: history.enumerated().compactMap { idx, sample in
                        sample.gpu.utilizationPercent.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                    }
                ),
                ChartSeries(
                    id: "gpu-mem-util",
                    label: "显存带宽",
                    color: MonitorTheme.Colors.gpuSecondary,
                    points: history.enumerated().compactMap { idx, sample in
                        sample.gpu.memoryUtilPercent.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                    },
                    showsArea: false
                ),
            ]
            : isHybridIgpu
            ? [
                ChartSeries(
                    id: "igpu-mhz",
                    label: "核显频率 (MHz)",
                    color: MonitorTheme.Colors.cpu,
                    points: history.enumerated().compactMap { idx, sample in
                        sample.gpu.hybrid?.igpuCoreMhz.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0)) }
                    }
                )
            ]
            : [
                ChartSeries(
                    id: "vram",
                    label: "显存",
                    color: MonitorTheme.Colors.gpu,
                    points: history.enumerated().map { idx, sample in
                        ChartSeriesPoint(
                            id: idx,
                            date: sample.timestamp,
                            value: Double(max(sample.gpu.vramAllocatedBytes, 0)) / 1_073_741_824.0
                        )
                    }
                )
            ]

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if hasLive, let util = gpu?.utilizationPercent {
                    Text(Formatters.percent(util))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(MonitorTheme.Colors.gpu)
                        .contentTransition(.numericText())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(gpu.map { "VRAM \(Formatters.bytes(UInt64(max(0, $0.vramAllocatedBytes)))) / \(Formatters.bytes(UInt64(max(0, $0.vramTotalBytes))))" } ?? "--")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text("\(gpu?.coreClockMhz.map { "核心 \($0) MHz" } ?? "--") · \(gpu?.memoryClockMhz.map { "显存 \($0) MHz" } ?? "--")")
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                } else if let hybrid {
                    Text(hybrid.igpuCoreMhz.map { "\($0) MHz" } ?? "--")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(MonitorTheme.Colors.cpu)
                        .contentTransition(.numericText())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hybrid.igpuModelName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("共享显存 \(Formatters.bytes(UInt64(max(hybrid.igpuVramBytes, 0))))")
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    Text(gpu.map { Formatters.bytes(UInt64(max($0.vramAllocatedBytes, 0))) } ?? "--")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(MonitorTheme.Colors.gpu)
                        .contentTransition(.numericText())
                    Text("/ \(gpu.map { Formatters.bytes(UInt64(max($0.vramTotalBytes, 0))) } ?? "--")")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let pstate = gpu?.pstateLabel {
                    StatusPillView(text: pstate, tint: MonitorTheme.Colors.gpu)
                } else if let hybrid {
                    let pillTint: Color = hybrid.dgpuPowerState == .bootFallback
                        ? MonitorTheme.Colors.warning
                        : (hybrid.dgpuPowerState == .d3cold ? MonitorTheme.Colors.cpu : MonitorTheme.Colors.gpu)
                    StatusPillView(text: "5060 \(hybrid.dgpuPowerState.displayName)", tint: pillTint, showsDot: true)
                }
                if let hybrid, !hasLive, let igpuW = hybrid.igpuPowerWatts {
                    StatusPillView(text: "核显 \(Formatters.watts(igpuW))", symbolName: "bolt.fill", tint: MonitorTheme.Colors.power)
                } else if let watts = gpu?.powerWatts {
                    StatusPillView(text: Formatters.watts(watts), symbolName: "bolt.fill", tint: MonitorTheme.Colors.power)
                }
                if let temp = gpu?.temperatureC {
                    StatusPillView(text: Formatters.tempC(temp), symbolName: "thermometer.medium", tint: MonitorTheme.temperatureColor(temp))
                }
            }

            SparklineChartView(
                series: chartSeries,
                yDomain: hasLive ? 0...100 : nil,
                showsAxes: card.span != .small,
                showsLegend: hasLive && card.span != .small,
                enableScrub: card.span != .small,
                valueFormatter: {
                    if hasLive { return Formatters.percent($0) }
                    if isHybridIgpu { return String(format: "%.0f MHz", $0) }
                    return String(format: "%.2f GB", $0)
                }
            )
            .frame(minHeight: card.span == .small ? 58 : 112, maxHeight: card.span == .small ? 68 : 144)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let hybrid, !hasLive {
                        if hybrid.biosMode == .discrete {
                            StatusPillView(text: "BIOS 独显", tint: MonitorTheme.Colors.power, showsDot: true)
                        } else {
                            StatusPillView(text: hybrid.routingMode == .dgpuOnly ? "纯独显" : hybrid.backend.displayName, tint: MonitorTheme.Colors.cpu, showsDot: true)
                            StatusPillView(text: String(format: "iGPU %.0f fps", hybrid.igpuFps), tint: MonitorTheme.Colors.gpu)
                            if hybrid.rtd3Hooked && hybrid.rtd3OffCount > 0 {
                                StatusPillView(text: "休眠 ×\(hybrid.rtd3OffCount)", tint: MonitorTheme.Colors.disk)
                            }
                        }
                    } else {
                        StatusPillView(
                            text: String(format: "Flip %.0f fps", gpu?.flipsPerSecond ?? 0),
                            tint: MonitorTheme.Colors.gpu
                        )
                        if let limit = gpu?.powerLimitEnforcedWatts {
                            StatusPillView(text: String(format: "功耗墙 %.0f W", limit), tint: MonitorTheme.Colors.power)
                        } else {
                            StatusPillView(
                                text: gpu?.tgpActive == true ? "TGP 开" : "TGP 待机",
                                tint: gpu?.tgpActive == true ? MonitorTheme.Colors.disk : .secondary,
                                showsDot: true
                            )
                        }
                        if let primaryReason = gpu?.throttleReasons.first(where: { $0.isThermalOrPowerAlert }) ?? gpu?.throttleReasons.first {
                            StatusPillView(
                                text: primaryReason.label,
                                tint: primaryReason.isThermalOrPowerAlert ? MonitorTheme.Colors.warning : .secondary
                            )
                        }
                    }
                }
            }
        }
    }

    private var powerBreakdownContent: some View {
        let power = latest?.power
        let igpuW = power?.igpuPowerWatts
        let dgpuW = latest?.gpu.powerWatts
        let cpuSeries = ChartSeries(
            id: "cpu-w",
            label: "CPU 封装",
            color: MonitorTheme.Colors.power,
            points: history.enumerated().compactMap { idx, sample in
                guard let watts = sample.power.effectiveCpuWatts else { return nil }
                return ChartSeriesPoint(id: idx, date: sample.timestamp, value: watts)
            }
        )
        let igpuSeries = ChartSeries(
            id: "igpu-w",
            label: "核显 PP1",
            color: MonitorTheme.Colors.gpu,
            points: history.enumerated().compactMap { idx, sample in
                guard let watts = sample.power.igpuPowerWatts else { return nil }
                return ChartSeriesPoint(id: idx, date: sample.timestamp, value: watts)
            },
            showsArea: false
        )
        let gpuSeries = ChartSeries(
            id: "gpu-w",
            label: "独显 RTX",
            color: MonitorTheme.Colors.gpuSecondary,
            points: history.enumerated().compactMap { idx, sample in
                guard let watts = sample.gpu.powerWatts else { return nil }
                return ChartSeriesPoint(id: idx, date: sample.timestamp, value: watts)
            },
            showsArea: false
        )
        let batSeries = ChartSeries(
            id: "bat-w",
            label: "电池功率",
            color: MonitorTheme.Colors.batteryConservation,
            points: history.enumerated().compactMap { idx, sample in
                guard let watts = sample.power.batteryWatts else { return nil }
                return ChartSeriesPoint(id: idx, date: sample.timestamp, value: abs(watts))
            },
            showsArea: false
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                metricStat(label: "CPU 封装", value: Formatters.watts(power?.effectiveCpuWatts), tint: MonitorTheme.Colors.power)
                metricStat(label: "核显 PP1", value: Formatters.watts(igpuW), tint: MonitorTheme.Colors.gpu)
                metricStat(label: "独显 RTX", value: Formatters.watts(dgpuW), tint: MonitorTheme.Colors.gpuSecondary)
                metricStat(label: "电池净功率", value: Formatters.watts(power?.batteryWatts), tint: MonitorTheme.Colors.batteryConservation)
                if let pl1 = power?.activePl1Watts, let pl2 = power?.activePl2Watts {
                    metricStat(label: "PL1 / PL2", value: "\(pl1)/\(pl2) W", tint: MonitorTheme.Colors.cpu)
                }
                Spacer(minLength: 0)
                StatusPillView(
                    text: power?.performanceMode?.displayName ?? (power?.ecModeName ?? "--"),
                    tint: MonitorTheme.modeColor(power?.performanceMode),
                    showsDot: true
                )
            }

            SparklineChartView(
                series: [cpuSeries, igpuSeries, gpuSeries, batSeries],
                showsAxes: true,
                showsLegend: true,
                enableScrub: true,
                valueFormatter: { String(format: "%.1f W", $0) }
            )
            .frame(minHeight: 112, maxHeight: 144)
        }
    }

    private var memorySummaryContent: some View {
        let mem = latest?.memory
        let memSeries = [
            ChartSeries(
                id: "mem",
                label: "已用",
                color: MonitorTheme.Colors.memory,
                points: history.enumerated().map { idx, sample in
                    ChartSeriesPoint(id: idx, date: sample.timestamp, value: sample.memory.usedPercent)
                }
            )
        ]

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(Formatters.percent(mem?.usedPercent ?? 0))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(MonitorTheme.Colors.memory)
                    .contentTransition(.numericText())
                Spacer(minLength: 0)
                if let pressure = mem?.pressure {
                    StatusPillView(text: "压力 \(pressure.rawValue)", tint: MonitorTheme.pressureColor(pressure), showsDot: true)
                }
            }

            SparklineChartView(
                series: memSeries,
                yDomain: 0...100,
                valueFormatter: { Formatters.percent($0) }
            )
            .frame(height: 52)

            if let mem {
                HStack(spacing: 8) {
                    Text("已用 \(Formatters.bytes(mem.usedBytes))")
                    Spacer(minLength: 0)
                    Text("总计 \(Formatters.bytes(mem.totalBytes))")
                }
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)

                Text("压缩 \(Formatters.bytes(mem.compressedBytes)) · 交换 \(Formatters.bytes(mem.swapUsedBytes))")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private var diskIOContent: some View {
        let disk = latest?.disk
        let readSeries = ChartSeries(
            id: "disk-r",
            label: "读取",
            color: MonitorTheme.Colors.disk,
            points: history.enumerated().map { idx, sample in
                ChartSeriesPoint(id: idx, date: sample.timestamp, value: sample.disk.readBytesPerSec)
            }
        )
        let writeSeries = ChartSeries(
            id: "disk-w",
            label: "写入",
            color: MonitorTheme.Colors.warning,
            points: history.enumerated().map { idx, sample in
                ChartSeriesPoint(id: idx, date: sample.timestamp, value: sample.disk.writeBytesPerSec)
            },
            showsArea: false
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                metricStat(label: "读取", value: Formatters.rate(disk?.readBytesPerSec ?? 0), tint: MonitorTheme.Colors.disk)
                metricStat(label: "写入", value: Formatters.rate(disk?.writeBytesPerSec ?? 0), tint: MonitorTheme.Colors.warning)
                Spacer(minLength: 0)
            }

            SparklineChartView(
                series: [readSeries, writeSeries],
                showsLegend: false,
                valueFormatter: { Formatters.rate($0) }
            )
            .frame(height: 54)

            if let disk {
                HStack {
                    Text("系统盘已用 \(Formatters.percent(disk.rootUsedPercent))")
                    Spacer(minLength: 0)
                    Text("可用 \(Formatters.bytes(disk.rootFreeBytes))")
                }
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    private var networkIOContent: some View {
        let net = latest?.network
        let downSeries = ChartSeries(
            id: "net-down",
            label: "下行",
            color: MonitorTheme.Colors.network,
            points: history.enumerated().map { idx, sample in
                ChartSeriesPoint(id: idx, date: sample.timestamp, value: sample.network.downloadBytesPerSec)
            }
        )
        let upSeries = ChartSeries(
            id: "net-up",
            label: "上行",
            color: MonitorTheme.Colors.networkUpload,
            points: history.enumerated().map { idx, sample in
                ChartSeriesPoint(id: idx, date: sample.timestamp, value: sample.network.uploadBytesPerSec)
            },
            showsArea: false
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                metricStat(label: "下行", value: Formatters.rate(net?.downloadBytesPerSec ?? 0), tint: MonitorTheme.Colors.network)
                metricStat(label: "上行", value: Formatters.rate(net?.uploadBytesPerSec ?? 0), tint: MonitorTheme.Colors.networkUpload)
                Spacer(minLength: 0)
            }

            SparklineChartView(
                series: [downSeries, upSeries],
                showsLegend: false,
                valueFormatter: { Formatters.rate($0) }
            )
            .frame(height: 54)

            HStack {
                Text(net?.primaryInterface ?? "--")
                    .font(.system(size: 10, weight: .medium))
                Spacer(minLength: 0)
                Text(net?.primaryIPv4 ?? "无 IPv4")
                    .font(.system(size: 10))
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
        }
    }

    private var batteryControlContent: some View {
        let snap = charge.snapshot ?? latest?.battery
        let mode = snap?.mode ?? charge.activeMode
        let accent = MonitorTheme.chargeAccent(for: mode)
        let pct = snap?.percentage ?? 0

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(snap != nil ? "\(pct)%" : "--")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .contentTransition(.numericText())

                Spacer(minLength: 0)

                StatusPillView(
                    text: snap?.statusText ?? "读取中…",
                    tint: accent,
                    showsDot: true
                )
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(accent.opacity(0.14))
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [accent, accent.opacity(0.75)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(4, geo.size.width * CGFloat(min(max(pct, 0), 100)) / 100.0))
                    // 标记 80% 保护上限参考线
                    Rectangle()
                        .fill(Color.primary.opacity(0.45))
                        .frame(width: 1.5, height: 10)
                        .offset(x: geo.size.width * 0.80 - 0.75)
                }
            }
            .frame(height: 8)
            .animation(MonitorTheme.Motion.standard, value: pct)

            if let snap {
                Text("原始 \(snap.currentCapacityMah) / \(snap.maxCapacityMah) mAh · 循环 \(snap.cycleCount) 次")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            SegmentedPillPicker(
                options: ChargeMode.allCases,
                selection: mode,
                label: { $0.shortName },
                symbol: { $0.symbolName },
                tint: { MonitorTheme.chargeAccent(for: $0) },
                compact: true
            ) { target in
                charge.switchMode(to: target)
            }
            .disabled(charge.isSwitching)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var thermalStatusContent: some View {
        let power = latest?.power
        let cpuTemp = power?.effectiveCpuTempC
        let gpuTemp = latest?.gpu.temperatureC
        let skinTemp = power?.skinSensorTempC.map(Double.init)

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                metricStat(
                    label: "CPU",
                    value: Formatters.tempC(cpuTemp),
                    tint: MonitorTheme.temperatureColor(cpuTemp)
                )
                metricStat(
                    label: "GPU",
                    value: Formatters.tempC(gpuTemp),
                    tint: MonitorTheme.temperatureColor(gpuTemp)
                )
                metricStat(
                    label: "机身",
                    value: Formatters.tempC(skinTemp),
                    tint: MonitorTheme.temperatureColor(skinTemp)
                )
                Spacer(minLength: 0)
            }

            Divider().opacity(0.4)

            VStack(spacing: 5) {
                infoRow(label: "风扇状态", value: fanSummaryText(power))
                infoRow(label: "EC 性能墙", value: guardText(enabled: power?.guardEnabled, capWatts: power?.guardCapWatts))
                infoRow(label: "肤温限功墙", value: guardText(enabled: power?.skinGuardEnabled, capWatts: power?.skinCapWatts))
                infoRow(label: "EPP / 调度", value: "EPP \(latest?.cpu.epp.map(String.init) ?? "--") · sched \(latest?.cpu.schedMode.map(String.init) ?? "--")")
            }
        }
    }

    private var topProcessesContent: some View {
        let top = processVM.processes
            .sorted { $0.cpuPercent > $1.cpuPercent }
            .prefix(card.span == .small ? 4 : 6)

        return VStack(alignment: .leading, spacing: 5) {
            if top.isEmpty {
                Text("暂无进程快照，正在采集…")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ForEach(Array(top)) { entry in
                    HStack(spacing: 8) {
                        ProcessIconView(
                            pid: entry.pid,
                            executablePath: entry.executablePath,
                            appBundlePath: entry.appBundlePath,
                            category: entry.category,
                            size: 16
                        )
                        Text(entry.name)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: "PID \(entry.pid)")
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                        Text(Formatters.bytes(entry.memoryBytes))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .trailing)
                        Text(Formatters.percent(entry.cpuPercent))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(entry.cpuPercent >= 50 ? MonitorTheme.Colors.power : MonitorTheme.Colors.cpu)
                            .frame(width: 52, alignment: .trailing)
                    }
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MonitorTheme.Colors.subtleSurface)
                    )
                }
            }
        }
    }

    private func metricStat(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText())
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
    }

    private func guardText(enabled: Bool?, capWatts: Int?) -> String {
        guard let enabled else { return "--" }
        if !enabled { return "未开启" }
        if let capWatts, capWatts > 0 { return "限功 \(capWatts) W" }
        return "守护中 (未限功)"
    }

    private func fanSummaryText(_ power: PowerSnapshot?) -> String {
        guard let power else { return "--" }
        let modeText = power.fanMode?.displayName ?? "未知"
        if power.hasLiveFanRpm {
            return "\(modeText) · " + power.effectiveFanRpms.map { "\($0) RPM" }.joined(separator: " / ")
        }
        return "\(modeText) · 未上报 RPM"
    }
}
