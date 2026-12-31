import SwiftUI

/// 点击任意独立菜单栏图标后弹出的专属详情面板，含实时曲线图表、核心参数与快捷设置切换。
struct MenuBarDetailPopoverView: View {
    let kind: MenuBarItemKind
    @ObservedObject var charge: ChargeViewModel
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var layout: LayoutViewModel
    @ObservedObject var processVM: ProcessViewModel
    var maxPanelHeight: CGFloat = 680
    var onHeightChanged: ((CGFloat) -> Void)? = nil
    let onOpenMainWindow: (TabDestination?) -> Void
    let onQuit: () -> Void

    @State private var showSettings = false
    @Namespace private var detailModeNS

    private var latest: TelemetrySample? { monitor.latest }
    private var history: [TelemetrySample] { monitor.history }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let error = charge.errorMessage ?? monitor.lastError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 10.5))
                        .lineLimit(2)
                    Spacer(minLength: 2)
                    Button {
                        charge.dismissError()
                        monitor.clearError()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.14)))
            }

            if showSettings {
                ScrollView(.vertical, showsIndicators: true) {
                    MenuBarSettingsSection(layout: layout, monitor: monitor, compact: true)
                        .padding(.vertical, 2)
                }
                .frame(maxHeight: min(430, max(200, maxPanelHeight - 160)))
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    detailContent
                        .padding(.vertical, 1)
                }
                .frame(maxHeight: max(220, maxPanelHeight - 160))
                .transition(.opacity.combined(with: .move(edge: .leading)))
            }

            Divider().opacity(0.5)

            footer
        }
        .padding(14)
        .frame(width: 344)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if geo.size.height > 120 { onHeightChanged?(geo.size.height) }
                    }
                    .onChange(of: geo.size.height) { _, h in
                        if h > 120 { onHeightChanged?(h) }
                    }
            }
        )
        .animation(MonitorTheme.Motion.standard, value: showSettings)
        .onAppear {
            monitor.refreshHelperStatus()
            if kind == .cpu || kind == .memory {
                processVM.refresh()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: showSettings ? "slider.horizontal.3" : kind.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(showSettings ? MonitorTheme.Colors.cpu : accentColor)
                .contentTransition(.symbolEffect(.replace))
            Text(showSettings ? "菜单栏设置" : kind.title)
                .font(.system(size: 13.5, weight: .bold))
                .lineLimit(1)
            if !showSettings {
                StatusPillView(text: primaryBadge, tint: accentColor, showsDot: true)
            }
            Spacer(minLength: 4)
            Button {
                withAnimation(MonitorTheme.Motion.standard) {
                    showSettings.toggle()
                }
            } label: {
                Image(systemName: showSettings ? "checkmark.circle.fill" : "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(showSettings ? MonitorTheme.Colors.disk : .secondary)
            }
            .buttonStyle(.plain)
            .help(showSettings ? "完成设置" : "个性化菜单栏")
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch kind {
        case .battery: batteryDetail
        case .cpu: cpuDetail
        case .gpu: gpuDetail
        case .memory: memoryDetail
        case .disk: diskDetail
        case .network: networkDetail
        case .sensors: sensorsDetail
        }
    }

    private var batteryDetail: some View {
        let snap = charge.snapshot ?? latest?.battery
        let mode = snap?.mode ?? charge.activeMode
        let accent = MonitorTheme.chargeAccent(for: mode)
        let pct = snap?.percentage ?? 0
        let batSeries = [
            ChartSeries(
                id: "mb-bat-w",
                label: "功率 (W)",
                color: accent,
                points: history.suffix(60).enumerated().compactMap { idx, s in
                    s.power.batteryWatts.map { ChartSeriesPoint(id: idx, date: s.timestamp, value: abs($0)) }
                }
            )
        ]

        let capacityText = snap.map { "\($0.currentCapacityMah)/\($0.maxCapacityMah) mAh" } ?? "--"
        let healthText = snap?.healthPercent.map { "\($0)%" } ?? "--"
        let cycleText = snap.map { "\($0.cycleCount) 次" } ?? "--"
        let tempText = Formatters.tempC(snap?.temperatureCelsius)
        let voltageText = snap?.voltageVolts.map { String(format: "%.2f V", $0) } ?? "--"
        let currentText = snap.map { String(format: "%.2f A", Double($0.amperageMa) / 1000.0) } ?? "--"
        let batteryItems: [(String, String)] = [
            ("电量", capacityText),
            ("健康度", healthText),
            ("循环", cycleText),
            ("温度", tempText),
            ("电压", voltageText),
            ("电流", currentText),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(pct)%")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .contentTransition(.numericText())
                Text(snap?.statusText ?? "读取中…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(Formatters.watts(snap?.watts))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(MonitorTheme.Colors.power)
            }

            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(accent)
                        .frame(width: max(w * CGFloat(min(max(pct, 0), 100)) / 100.0, pct > 0 ? 6 : 0))
                        .animation(MonitorTheme.Motion.standard, value: pct)
                    Rectangle()
                        .fill(Color.primary.opacity(mode == .conservation ? 0.45 : 0))
                        .frame(width: 1.5, height: 10)
                        .offset(x: w * 0.8 - 0.75)
                }
            }
            .frame(height: 8)

            HStack(spacing: 4) {
                ForEach(ChargeMode.allCases) { target in
                    let selected = mode == target
                    let tint = MonitorTheme.chargeAccent(for: target)
                    Button {
                        withAnimation(MonitorTheme.Motion.snappy) { charge.switchMode(to: target) }
                    } label: {
                        Text(target.shortName)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .foregroundStyle(selected ? .white : .primary.opacity(0.82))
                            .background {
                                if selected {
                                    Capsule().fill(tint).matchedGeometryEffect(id: "mb-bat-mode", in: detailModeNS)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(charge.isSwitching)
                }
            }
            .padding(2.5)
            .background(Capsule().fill(Color.primary.opacity(0.07)))

            chartBox(title: "电池功率", height: 96) {
                SparklineChartView(series: batSeries, showsAxes: true, enableScrub: true, valueFormatter: { String(format: "%.1f W", $0) })
            }

            metricGrid(batteryItems)
        }
    }

    private var cpuDetail: some View {
        let cpu = latest?.cpu
        let pwr = latest?.power
        let usageSeries = [
            ChartSeries(
                id: "mb-cpu-u",
                label: "总负载",
                color: MonitorTheme.Colors.cpu,
                points: history.suffix(60).enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.cpu.totalUsage) }
            ),
            ChartSeries(
                id: "mb-cpu-sys",
                label: "系统态",
                color: MonitorTheme.Colors.danger,
                points: history.suffix(60).enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.cpu.systemUsage) },
                showsArea: false
            ),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            chartBox(title: "CPU 负载曲线", height: 112) {
                SparklineChartView(series: usageSeries, yDomain: 0...100, showsAxes: true, showsLegend: true, enableScrub: true, valueFormatter: { Formatters.percent($0) })
            }

            metricGrid([
                ("峰值", Formatters.ghz(cpu?.peakClockMhz)),
                ("P/E 核", "\(Formatters.ghz(cpu?.pCoreAvgClockMhz)) / \(Formatters.ghz(cpu?.eCoreAvgClockMhz))"),
                ("PKG 功耗", Formatters.watts(pwr?.effectiveCpuWatts)),
                ("IA 核心", Formatters.watts(pwr?.iaWatts)),
                ("温度", Formatters.tempC(pwr?.effectiveCpuTempC)),
                ("Ring", Formatters.ghz(cpu?.ringClockMhz)),
            ])

            if let cores = cpu?.cores, !cores.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("20 核分布")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    CoreHeatmapGridView(cores: cores, compact: true)
                }
            }

            topProcessesMini(sortByMemory: false)
        }
    }

    private var gpuDetail: some View {
        let gpu = latest?.gpu
        let hybrid = gpu?.hybrid
        let dgpuSeries = [
            ChartSeries(
                id: "mb-dgpu-u",
                label: "独显",
                color: MonitorTheme.Colors.gpuSecondary,
                points: history.suffix(60).enumerated().compactMap { idx, s in
                    s.gpu.utilizationPercent.map { ChartSeriesPoint(id: idx, date: s.timestamp, value: $0) }
                }
            )
        ]
        let igpuSeries = [
            ChartSeries(
                id: "mb-igpu-f",
                label: "核显频率",
                color: MonitorTheme.Colors.gpu,
                points: history.suffix(60).enumerated().compactMap { idx, s in
                    s.gpu.hybrid?.igpuCoreMhz.map { ChartSeriesPoint(id: idx, date: s.timestamp, value: Double($0)) }
                }
            )
        ]

        return VStack(alignment: .leading, spacing: 10) {
            if let hybrid {
                chartBox(title: "GPU 0 · 核显 (MHz)", height: 92) {
                    SparklineChartView(
                        series: igpuSeries,
                        yDomain: 0...Double(max(hybrid.igpuMaxMhz ?? 1850, 600)),
                        showsAxes: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.0f MHz", $0) }
                    )
                }
                metricGrid([
                    ("频率", hybrid.igpuCoreMhz.map { "\($0) MHz" } ?? "--"),
                    ("功耗 PP1", Formatters.watts(hybrid.igpuPowerWatts)),
                    ("帧率", String(format: "%.0f fps", hybrid.igpuFps)),
                    ("刷新率", gpu?.displayRefreshHz.map { String(format: "%.0f Hz", $0) } ?? "--"),
                ])
            }

            if gpu?.sensorAvailable == true {
                chartBox(title: "GPU 1 · RTX 5060 (%)", height: 92) {
                    SparklineChartView(series: dgpuSeries, yDomain: 0...100, showsAxes: true, enableScrub: true, valueFormatter: { Formatters.percent($0) })
                }
                metricGrid([
                    ("温度", Formatters.tempC(gpu?.temperatureC)),
                    ("功耗", Formatters.watts(gpu?.powerWatts)),
                    ("核心", gpu?.coreClockMhz.map { "\($0) MHz" } ?? "--"),
                    ("P-State", gpu?.pstateLabel ?? "--"),
                ])
            } else if let hybrid {
                HStack(spacing: 6) {
                    StatusPillView(
                        text: "5060 \(hybrid.dgpuPowerState.displayName)",
                        tint: hybrid.dgpuPowerState == .bootFallback ? MonitorTheme.Colors.warning : MonitorTheme.Colors.cpu,
                        showsDot: true
                    )
                    StatusPillView(
                        text: (hybrid.dgpuPowerState == .d3cold || hybrid.dgpuPowerState == .off) ? "0.0 W" : "--",
                        tint: .secondary
                    )
                    Spacer()
                }
            }

            if let hybrid, hybrid.biosMode == .discrete {
                StatusPillView(text: "BIOS 独显直连（混合开关已停用）", tint: MonitorTheme.Colors.power, showsDot: true)
            } else if let hybrid {
                HStack(spacing: 3) {
                    ForEach(GpuRoutingMode.allCases) { mode in
                        let selected = hybrid.routingMode == mode
                        let tint: Color = mode == .igpuOnly ? MonitorTheme.Colors.cpu : (mode == .hybrid ? MonitorTheme.Colors.gpu : MonitorTheme.Colors.power)
                        Button {
                            withAnimation(MonitorTheme.Motion.snappy) {
                                monitor.applyTuning(action: "dgpu", value: mode.rawValue, successToast: "已切换至\(mode.displayName)")
                            }
                        } label: {
                            Text(mode.shortName)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .foregroundStyle(selected ? .white : .primary.opacity(0.82))
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(tint)
                                            .matchedGeometryEffect(id: "mb-gpu-mode", in: detailModeNS)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.isApplyingControl)
                    }
                }
                .padding(2.5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.065)))
            }
        }
    }

    private var memoryDetail: some View {
        let mem = latest?.memory
        let series = [
            ChartSeries(
                id: "mb-mem-u",
                label: "内存占比",
                color: MonitorTheme.Colors.memory,
                points: history.suffix(60).enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.memory.usedPercent) }
            )
        ]

        return VStack(alignment: .leading, spacing: 10) {
            chartBox(title: "内存占用曲线", height: 112) {
                SparklineChartView(series: series, yDomain: 0...100, showsAxes: true, enableScrub: true, valueFormatter: { Formatters.percent($0) })
            }

            metricGrid([
                ("已用", mem.map { Formatters.bytes($0.usedBytes) } ?? "--"),
                ("总计", mem.map { Formatters.bytes($0.totalBytes) } ?? "--"),
                ("活跃", mem.map { Formatters.bytes($0.activeBytes) } ?? "--"),
                ("联动", mem.map { Formatters.bytes($0.wiredBytes) } ?? "--"),
                ("压缩", mem.map { Formatters.bytes($0.compressedBytes) } ?? "--"),
                ("交换", mem.map { Formatters.bytes($0.swapUsedBytes) } ?? "--"),
            ])

            topProcessesMini(sortByMemory: true)
        }
    }

    private var diskDetail: some View {
        let disk = latest?.disk
        let usedPct = disk?.rootUsedPercent ?? 0
        let series = [
            ChartSeries(
                id: "mb-disk-r",
                label: "读取",
                color: MonitorTheme.Colors.disk,
                points: history.suffix(60).enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.disk.readBytesPerSec / 1_048_576.0) }
            ),
            ChartSeries(
                id: "mb-disk-w",
                label: "写入",
                color: MonitorTheme.Colors.warning,
                points: history.suffix(60).enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.disk.writeBytesPerSec / 1_048_576.0) },
                showsArea: false
            ),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            chartBox(title: "磁盘吞吐 (MB/s)", height: 112) {
                SparklineChartView(series: series, showsAxes: true, showsLegend: true, enableScrub: true, valueFormatter: { String(format: "%.1f MB/s", $0) })
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("系统盘空间")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f%%", usedPct))
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                }
                ProgressView(value: min(max(usedPct, 0), 100), total: 100)
                    .tint(usedPct > 85 ? MonitorTheme.Colors.danger : MonitorTheme.Colors.disk)
            }

            metricGrid([
                ("读取", Formatters.rate(disk?.readBytesPerSec ?? 0)),
                ("写入", Formatters.rate(disk?.writeBytesPerSec ?? 0)),
                ("读 IOPS", disk.map { String(format: "%.0f", $0.readOpsPerSec) } ?? "--"),
                ("写 IOPS", disk.map { String(format: "%.0f", $0.writeOpsPerSec) } ?? "--"),
                ("可用", disk.map { Formatters.bytes($0.rootFreeBytes) } ?? "--"),
                ("总容量", disk.map { Formatters.bytes($0.rootTotalBytes) } ?? "--"),
            ])
        }
    }

    private var networkDetail: some View {
        let net = latest?.network
        let series = [
            ChartSeries(
                id: "mb-net-d",
                label: "下行",
                color: MonitorTheme.Colors.network,
                points: history.suffix(60).enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.network.downloadBytesPerSec / 1024.0) }
            ),
            ChartSeries(
                id: "mb-net-u",
                label: "上行",
                color: MonitorTheme.Colors.networkUpload,
                points: history.suffix(60).enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.network.uploadBytesPerSec / 1024.0) },
                showsArea: false
            ),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            chartBox(title: "网络速率 (KB/s)", height: 112) {
                SparklineChartView(series: series, showsAxes: true, showsLegend: true, enableScrub: true, valueFormatter: { Formatters.rate($0 * 1024.0) })
            }

            metricGrid([
                ("下行", Formatters.rate(net?.downloadBytesPerSec ?? 0)),
                ("上行", Formatters.rate(net?.uploadBytesPerSec ?? 0)),
                ("接口", net?.primaryInterface ?? "--"),
                ("IPv4", net?.primaryIPv4 ?? "--"),
                ("累计收", net.map { Formatters.bytes($0.totalDownloadBytes) } ?? "--"),
                ("累计发", net.map { Formatters.bytes($0.totalUploadBytes) } ?? "--"),
            ])
        }
    }

    private var sensorsDetail: some View {
        let power = latest?.power
        let gpu = latest?.gpu
        let activeEc = power?.performanceMode ?? .balanced
        let tempSeries = [
            ChartSeries(
                id: "mb-t-cpu",
                label: "CPU",
                color: MonitorTheme.Colors.danger,
                points: history.suffix(60).enumerated().compactMap { idx, s in
                    s.power.effectiveCpuTempC.map { ChartSeriesPoint(id: idx, date: s.timestamp, value: $0) }
                }
            ),
            ChartSeries(
                id: "mb-t-gpu",
                label: "GPU",
                color: MonitorTheme.Colors.gpu,
                points: history.suffix(60).enumerated().compactMap { idx, s in
                    s.gpu.temperatureC.map { ChartSeriesPoint(id: idx, date: s.timestamp, value: $0) }
                },
                showsArea: false
            ),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            chartBox(title: "温度曲线 (℃)", height: 112) {
                SparklineChartView(series: tempSeries, yDomain: 30...105, showsAxes: true, showsLegend: true, enableScrub: true, valueFormatter: { Formatters.tempC($0) })
            }

            metricGrid([
                ("CPU", Formatters.tempC(power?.effectiveCpuTempC)),
                ("GPU", Formatters.tempC(gpu?.temperatureC)),
                ("机身", Formatters.tempC(power?.skinSensorTempC.map(Double.init))),
                ("PL 墙", "\(power?.activePl1Watts.map(String.init) ?? "--")/\(power?.activePl2Watts.map(String.init) ?? "--") W"),
                ("风扇", power?.fanMode?.displayName ?? "--"),
                ("转速", power?.hasLiveFanRpm == true ? (power!.effectiveFanRpms.map(String.init).joined(separator: "/")) : "--"),
            ])

            HStack(spacing: 3) {
                ForEach(LegionPerformanceMode.allCases) { mode in
                    let selected = activeEc == mode
                    Button {
                        withAnimation(MonitorTheme.Motion.snappy) {
                            monitor.applyEcMode(mode)
                        }
                    } label: {
                        Text(mode.displayName)
                            .font(.system(size: 10, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4.5)
                            .foregroundStyle(selected ? .white : .primary.opacity(0.82))
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(MonitorTheme.modeColor(mode))
                                        .matchedGeometryEffect(id: "mb-ec-mode", in: detailModeNS)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(monitor.isApplyingControl)
                }
            }
            .padding(2.5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.065)))
        }
    }

    private func topProcessesMini(sortByMemory: Bool) -> some View {
        let sorted = processVM.processes.sorted {
            sortByMemory ? $0.memoryBytes > $1.memoryBytes : $0.cpuPercent > $1.cpuPercent
        }
        let top = Array(sorted.prefix(3))
        return VStack(alignment: .leading, spacing: 4) {
            Text(sortByMemory ? "高占用进程" : "高负载进程")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            if top.isEmpty {
                Text("正在采集…")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(top) { entry in
                    HStack(spacing: 6) {
                        ProcessIconView(
                            pid: entry.pid,
                            executablePath: entry.executablePath,
                            appBundlePath: entry.appBundlePath,
                            category: entry.category,
                            size: 14
                        )
                        Text(entry.name)
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(sortByMemory ? Formatters.bytes(entry.memoryBytes) : Formatters.percent(entry.cpuPercent))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(sortByMemory ? MonitorTheme.Colors.memory : MonitorTheme.Colors.cpu)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MonitorTheme.Colors.subtleSurface))
    }

    private func chartBox<Content: View>(title: String, height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            content()
                .frame(height: height)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MonitorTheme.Colors.subtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(MonitorTheme.Colors.hairline, lineWidth: 0.5)
                )
        )
    }

    private func metricGrid(_ items: [(String, String)]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, pair in
                HStack(spacing: 4) {
                    Text(pair.0)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(pair.1)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MonitorTheme.Colors.subtleSurface))
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                onOpenMainWindow(preferredDestination)
            } label: {
                Label("打开任务管理器", systemImage: "macwindow.on.rectangle")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Spacer(minLength: 4)

            Button {
                charge.refresh(forceECUpdate: true)
                monitor.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("刷新")

            Button("退出", action: onQuit)
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private var preferredDestination: TabDestination {
        switch kind {
        case .battery: return .builtin(.power)
        case .cpu, .gpu, .memory, .disk, .sensors: return .builtin(.performance)
        case .network: return .builtin(.connections)
        }
    }

    private var accentColor: Color {
        switch kind {
        case .battery: return MonitorTheme.chargeAccent(for: charge.activeMode)
        case .cpu: return MonitorTheme.Colors.cpu
        case .gpu: return MonitorTheme.Colors.gpu
        case .memory: return MonitorTheme.Colors.memory
        case .disk: return MonitorTheme.Colors.disk
        case .network: return MonitorTheme.Colors.network
        case .sensors: return MonitorTheme.temperatureColor(latest?.power.effectiveCpuTempC)
        }
    }

    private var primaryBadge: String {
        switch kind {
        case .battery: return (charge.snapshot ?? latest?.battery).map { "\($0.percentage)%" } ?? "--"
        case .cpu: return Formatters.percent(latest?.cpu.totalUsage ?? 0)
        case .gpu:
            if let u = latest?.gpu.utilizationPercent { return Formatters.percent(u) }
            if let m = latest?.gpu.hybrid?.igpuCoreMhz { return "\(m) MHz" }
            return "--"
        case .memory: return Formatters.percent(latest?.memory.usedPercent ?? 0)
        case .disk: return Formatters.percent(latest?.disk.rootUsedPercent ?? 0)
        case .network: return Formatters.rate(latest?.network.downloadBytesPerSec ?? 0)
        case .sensors: return Formatters.tempC(latest?.power.effectiveCpuTempC)
        }
    }
}
