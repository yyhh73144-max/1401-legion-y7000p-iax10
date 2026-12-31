import Charts
import SwiftUI

struct PerformancePageView: View {
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var layout: LayoutViewModel

    @Namespace private var metricSelectionNS

    private var latest: TelemetrySample? { monitor.latest }
    private var history: [TelemetrySample] { monitor.history }
    private var isDualGpu: Bool { latest?.gpu.hybrid?.xegfxLoaded == true }
    private var visibleMetrics: [PerformanceMetricKind] {
        PerformanceMetricKind.visibleCases(isDualGpu: isDualGpu)
    }
    private var selected: PerformanceMetricKind {
        let current = layout.selectedPerformanceMetric
        return visibleMetrics.contains(current) ? current : (visibleMetrics.first ?? .cpu)
    }

    var body: some View {
        HStack(spacing: 0) {
            leftMetricRail
                .frame(width: 248)
                .background(.bar)
                .overlay(alignment: .trailing) {
                    Divider().opacity(0.45)
                }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    detailHeader
                    detailBody
                }
                .id(selected)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 6)),
                    removal: .opacity
                ))
                .padding(MonitorTheme.Metrics.pagePadding)
            }
            .animation(MonitorTheme.Motion.standard, value: selected)
        }
        .onChange(of: isDualGpu) { _, dual in
            let valid = PerformanceMetricKind.visibleCases(isDualGpu: dual)
            if !valid.contains(layout.selectedPerformanceMetric) {
                layout.selectedPerformanceMetric = dual ? .gpu0 : .gpu1
            }
        }
    }

    private var leftMetricRail: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(visibleMetrics) { kind in
                    metricRailCard(kind)
                }
            }
            .padding(10)
        }
    }

    private func metricRailCard(_ kind: PerformanceMetricKind) -> some View {
        let isSelected = selected == kind
        let accent = MonitorTheme.accent(for: kind)

        return Button {
            withAnimation(MonitorTheme.Motion.standard) {
                layout.selectedPerformanceMetric = kind
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: kind.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(kind.displayTitle(isDualGpu: isDualGpu))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    Text(railPrimaryValue(for: kind))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentTransition(.numericText())
                }

                Text(railSubtitle(for: kind))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                SparklineChartView(
                    series: railSeries(for: kind),
                    yDomain: railYDomain(for: kind),
                    showsAxes: false,
                    showsGrid: false
                )
                .frame(height: 36)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isSelected ? accent.opacity(0.11) : MonitorTheme.Colors.subtleSurface)
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(accent.opacity(0.55), lineWidth: 1.2)
                                .matchedGeometryEffect(id: "rail-active", in: metricSelectionNS)
                        } else {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(MonitorTheme.Colors.hairline, lineWidth: 0.6)
                        }
                    }
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var detailHeader: some View {
        let accent = MonitorTheme.accent(for: selected)
        return HStack(spacing: 12) {
            Image(systemName: selected.symbolName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(accent.opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(selected.displayTitle(isDualGpu: isDualGpu))
                    .font(.system(size: 20, weight: .bold))
                Text(detailSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Text(railPrimaryValue(for: selected))
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
                .contentTransition(.numericText())
        }
    }

    @ViewBuilder
    private var detailBody: some View {
        switch selected {
        case .cpu:
            cpuDetail
        case .gpu0:
            IgpuPerformanceDetailView(latest: latest, history: history)
        case .gpu1:
            DgpuPerformanceDetailView(latest: latest, history: history)
        case .memory:
            memoryDetail
        case .disk:
            diskDetail
        case .network:
            networkDetail
        case .power:
            powerDetail
        }
    }

    private var cpuDetail: some View {
        let cpu = latest?.cpu
        let series = [
            ChartSeries(
                id: "cpu-total",
                label: "总负载",
                color: MonitorTheme.Colors.cpu,
                points: history.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.cpu.totalUsage) }
            ),
            ChartSeries(
                id: "cpu-user",
                label: "用户态",
                color: MonitorTheme.Colors.disk,
                points: history.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.cpu.userUsage) },
                showsArea: false
            ),
            ChartSeries(
                id: "cpu-sys",
                label: "系统态",
                color: MonitorTheme.Colors.danger,
                points: history.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.cpu.systemUsage) },
                showsArea: false
            ),
        ]
        let freqSeries = [
            ChartSeries(
                id: "cpu-f-peak",
                label: "峰值频率 (GHz)",
                color: MonitorTheme.Colors.pCore,
                points: history.enumerated().compactMap { idx, sample in
                    sample.cpu.peakClockMhz.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0) / 1000.0) }
                }
            ),
            ChartSeries(
                id: "cpu-f-pavg",
                label: "P 核均值 (GHz)",
                color: MonitorTheme.Colors.cpu,
                points: history.enumerated().compactMap { idx, sample in
                    sample.cpu.pCoreAvgClockMhz.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0) / 1000.0) }
                },
                showsArea: false
            ),
            ChartSeries(
                id: "cpu-f-eavg",
                label: "E 核均值 (GHz)",
                color: MonitorTheme.Colors.eCore,
                points: history.enumerated().compactMap { idx, sample in
                    sample.cpu.eCoreAvgClockMhz.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0) / 1000.0) }
                },
                showsArea: false
            ),
            ChartSeries(
                id: "cpu-f-ring",
                label: "Ring (GHz)",
                color: MonitorTheme.Colors.memory,
                points: history.enumerated().compactMap { idx, sample in
                    sample.cpu.ringClockMhz.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0) / 1000.0) }
                },
                showsArea: false
            ),
        ]

        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                GlassCardView(title: "CPU 实时曲线", subtitle: "悬停查看细分占比", symbolName: "waveform.path.ecg", accent: MonitorTheme.Colors.cpu) {
                    SparklineChartView(
                        series: series,
                        yDomain: 0...100,
                        showsAxes: true,
                        showsLegend: true,
                        enableScrub: true,
                        valueFormatter: { Formatters.percent($0) }
                    )
                    .frame(height: 195)
                }

                GlassCardView(title: "核心频率", subtitle: "APERF/MPERF", symbolName: "speedometer", accent: MonitorTheme.Colors.pCore) {
                    SparklineChartView(
                        series: freqSeries,
                        yDomain: 0.5...5.6,
                        showsAxes: true,
                        showsLegend: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.2f GHz", $0) }
                    )
                    .frame(height: 195)
                }
            }

            GlassCardView(title: "逐核负载", subtitle: "P/E 核分布", symbolName: "square.grid.3x3.fill", accent: MonitorTheme.Colors.pCore) {
                CoreHeatmapGridView(cores: cpu?.cores ?? [], compact: false)
            }

            specGrid(items: [
                ("物理 / 逻辑核", "\(cpu?.physicalCores ?? 0) / \(cpu?.logicalCores ?? 0)"),
                ("平均 / 峰值频率", "\(Formatters.ghz(cpu?.avgClockMhz)) / \(Formatters.ghz(cpu?.peakClockMhz))"),
                ("P 核 / E 核均值", "\(Formatters.ghz(cpu?.pCoreAvgClockMhz)) / \(Formatters.ghz(cpu?.eCoreAvgClockMhz))"),
                ("Ring 环形总线", Formatters.ghz(cpu?.ringClockMhz)),
                ("平均负载 (1/5/15m)", String(format: "%.2f / %.2f / %.2f", cpu?.loadAverage1m ?? 0, cpu?.loadAverage5m ?? 0, cpu?.loadAverage15m ?? 0)),
                ("封装 / 核心功耗", "\(Formatters.watts(cpu?.packageWatts)) / \(Formatters.watts(cpu?.iaWatts))"),
                ("核显 / Uncore 估算", "\(Formatters.watts(latest?.power.igpuPowerWatts)) / \(Formatters.watts(latest?.power.uncoreEstimatedWatts))"),
                ("封装温度", Formatters.tempC(cpu?.packageTempC)),
                ("EPP / 调度模式", "\(cpu?.epp.map(String.init) ?? "--") / \(cpu?.schedMode.map { $0 == 1 ? "P 核优先" : "默认" } ?? "--")"),
            ])
        }
    }

    private var memoryDetail: some View {
        let mem = latest?.memory
        let series = [
            ChartSeries(
                id: "mem-used",
                label: "已用占比",
                color: MonitorTheme.Colors.memory,
                points: history.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.memory.usedPercent) }
            )
        ]

        return VStack(spacing: 12) {
            GlassCardView(title: "内存使用率曲线", symbolName: "memorychip.fill", accent: MonitorTheme.Colors.memory) {
                SparklineChartView(
                    series: series,
                    yDomain: 0...100,
                    showsAxes: true,
                    enableScrub: true,
                    valueFormatter: { Formatters.percent($0) }
                )
                .frame(height: 220)
            }

            if let mem {
                GlassCardView(title: "物理内存构成", symbolName: "chart.bar.xaxis", accent: MonitorTheme.Colors.memory) {
                    memoryBreakdownBar(mem)
                }
            }

            specGrid(items: [
                ("物理总容量", mem.map { Formatters.bytes($0.totalBytes) } ?? "--"),
                ("已用内存", mem.map { Formatters.bytes($0.usedBytes) } ?? "--"),
                ("活跃 (Active)", mem.map { Formatters.bytes($0.activeBytes) } ?? "--"),
                ("非活跃 (Inactive)", mem.map { Formatters.bytes($0.inactiveBytes) } ?? "--"),
                ("联动 (Wired)", mem.map { Formatters.bytes($0.wiredBytes) } ?? "--"),
                ("已压缩 (Compressed)", mem.map { Formatters.bytes($0.compressedBytes) } ?? "--"),
                ("可用 (Free)", mem.map { Formatters.bytes($0.freeBytes) } ?? "--"),
                ("交换分区 (Swap)", mem.map { "\(Formatters.bytes($0.swapUsedBytes)) / \(Formatters.bytes($0.swapTotalBytes))" } ?? "--"),
            ])
        }
    }

    private var diskDetail: some View {
        let disk = latest?.disk
        let series = [
            ChartSeries(
                id: "disk-read",
                label: "读取速率",
                color: MonitorTheme.Colors.disk,
                points: history.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.disk.readBytesPerSec) }
            ),
            ChartSeries(
                id: "disk-write",
                label: "写入速率",
                color: MonitorTheme.Colors.warning,
                points: history.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.disk.writeBytesPerSec) },
                showsArea: false
            ),
        ]

        return VStack(spacing: 12) {
            GlassCardView(title: "磁盘读写吞吐量", symbolName: "internaldrive.fill", accent: MonitorTheme.Colors.disk) {
                SparklineChartView(
                    series: series,
                    showsAxes: true,
                    showsLegend: true,
                    enableScrub: true,
                    valueFormatter: { Formatters.rate($0) }
                )
                .frame(height: 230)
            }

            specGrid(items: [
                ("实时读取", Formatters.rate(disk?.readBytesPerSec ?? 0)),
                ("实时写入", Formatters.rate(disk?.writeBytesPerSec ?? 0)),
                ("读 IOPS", String(format: "%.0f /s", disk?.readOpsPerSec ?? 0)),
                ("写 IOPS", String(format: "%.0f /s", disk?.writeOpsPerSec ?? 0)),
                ("累计读取", disk.map { Formatters.bytes($0.totalReadBytes) } ?? "--"),
                ("累计写入", disk.map { Formatters.bytes($0.totalWriteBytes) } ?? "--"),
                ("系统盘总容量", disk.map { Formatters.bytes($0.rootTotalBytes) } ?? "--"),
                ("系统盘可用空间", disk.map { "\(Formatters.bytes($0.rootFreeBytes)) (\(Formatters.percent(100 - $0.rootUsedPercent)))" } ?? "--"),
            ])
        }
    }

    private var networkDetail: some View {
        let net = latest?.network
        let series = [
            ChartSeries(
                id: "net-dl",
                label: "下行",
                color: MonitorTheme.Colors.network,
                points: history.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.network.downloadBytesPerSec) }
            ),
            ChartSeries(
                id: "net-ul",
                label: "上行",
                color: MonitorTheme.Colors.networkUpload,
                points: history.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.network.uploadBytesPerSec) },
                showsArea: false
            ),
        ]

        return VStack(spacing: 12) {
            GlassCardView(title: "网络实时速率", symbolName: "antenna.radiowaves.left.and.right", accent: MonitorTheme.Colors.network) {
                SparklineChartView(
                    series: series,
                    showsAxes: true,
                    showsLegend: true,
                    enableScrub: true,
                    valueFormatter: { Formatters.rate($0) }
                )
                .frame(height: 220)
            }

            GlassCardView(title: "活跃网络接口", symbolName: "network", accent: MonitorTheme.Colors.network) {
                VStack(spacing: 6) {
                    ForEach(net?.interfaces ?? []) { iface in
                        HStack {
                            StatusPillView(text: iface.id, tint: iface.isUp ? MonitorTheme.Colors.disk : .secondary, showsDot: true)
                            Text(iface.ipv4Address ?? "无 IPv4")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text("↓ \(Formatters.rate(iface.rxBytesPerSec))")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(MonitorTheme.Colors.network)
                                .frame(width: 96, alignment: .trailing)
                            Text("↑ \(Formatters.rate(iface.txBytesPerSec))")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(MonitorTheme.Colors.networkUpload)
                                .frame(width: 96, alignment: .trailing)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(MonitorTheme.Colors.subtleSurface)
                        )
                    }
                }
            }
        }
    }

    private var powerDetail: some View {
        let power = latest?.power
        let wattSeries = [
            ChartSeries(
                id: "pw-cpu",
                label: "CPU 封装 (PKG)",
                color: MonitorTheme.Colors.power,
                points: history.enumerated().compactMap { idx, sample in
                    sample.power.effectiveCpuWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                }
            ),
            ChartSeries(
                id: "pw-ia",
                label: "CPU 核心 (IA)",
                color: MonitorTheme.Colors.cpu,
                points: history.enumerated().compactMap { idx, sample in
                    sample.power.iaWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                },
                showsArea: false
            ),
            ChartSeries(
                id: "pw-igpu",
                label: "核显 GPU 0 (PP1)",
                color: MonitorTheme.Colors.gpu,
                points: history.enumerated().compactMap { idx, sample in
                    sample.power.igpuPowerWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                },
                showsArea: false
            ),
            ChartSeries(
                id: "pw-gpu",
                label: "独显 GPU 1 (RTX)",
                color: MonitorTheme.Colors.gpuSecondary,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.powerWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                },
                showsArea: false
            ),
            ChartSeries(
                id: "pw-bat",
                label: "电池功率 (绝对值)",
                color: MonitorTheme.Colors.batteryConservation,
                points: history.enumerated().compactMap { idx, sample in
                    sample.power.batteryWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: abs($0)) }
                },
                showsArea: false
            ),
        ]
        let tempSeries = [
            ChartSeries(
                id: "temp-cpu",
                label: "CPU 温度",
                color: MonitorTheme.Colors.danger,
                points: history.enumerated().compactMap { idx, sample in
                    sample.power.effectiveCpuTempC.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                }
            ),
            ChartSeries(
                id: "temp-gpu",
                label: "GPU 温度",
                color: MonitorTheme.Colors.gpu,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.temperatureC.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                },
                showsArea: false
            ),
            ChartSeries(
                id: "temp-skin",
                label: "机身传感器",
                color: MonitorTheme.Colors.warning,
                points: history.enumerated().compactMap { idx, sample in
                    sample.power.skinSensorTempC.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0)) }
                },
                showsArea: false
            ),
        ]

        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                GlassCardView(title: "功耗曲线", symbolName: "bolt.fill", accent: MonitorTheme.Colors.power) {
                    SparklineChartView(
                        series: wattSeries,
                        showsAxes: true,
                        showsLegend: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.1f W", $0) }
                    )
                    .frame(height: 195)
                }

                GlassCardView(title: "温度曲线", symbolName: "thermometer.high", accent: MonitorTheme.Colors.danger) {
                    SparklineChartView(
                        series: tempSeries,
                        yDomain: 25...105,
                        showsAxes: true,
                        showsLegend: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.0f℃", $0) }
                    )
                    .frame(height: 195)
                }
            }

            specGrid(items: [
                ("CPU 封装 (PKG)", Formatters.watts(power?.effectiveCpuWatts)),
                ("CPU 核心 (IA / PP0)", Formatters.watts(power?.iaWatts)),
                ("核显 GPU 0 (PP1)", Formatters.watts(power?.igpuPowerWatts)),
                ("独显 GPU 1 (RTX)", Formatters.watts(latest?.gpu.powerWatts)),
                ("Uncore / SA 估算", Formatters.watts(power?.uncoreEstimatedWatts)),
                ("电池净功率", Formatters.watts(power?.batteryWatts)),
                ("EC 性能模式", power?.performanceMode?.displayName ?? (power?.ecModeName ?? "--")),
                ("目标 PL1 / PL2", pairWatts(power?.targetPl1Watts, power?.targetPl2Watts)),
                ("当前生效 PL1 / PL2", pairWatts(power?.activePl1Watts, power?.activePl2Watts)),
                ("硬件上限 PL1 / PL2", pairWatts(power?.hwMaxPl1Watts, power?.hwMaxPl2Watts)),
                ("Tau 窗口", power?.tauSeconds.map { "\($0) s" } ?? "--"),
                ("EC 限功守护", power?.guardEnabled == true ? "启用 (限 \(power?.guardCapWatts ?? 0) W)" : "关闭"),
                ("肤温保护", power?.skinGuardEnabled == true ? "传感器 \(power?.skinSensorTempC ?? 0)℃ (限 \(power?.skinCapWatts ?? 0) W)" : "关闭"),
                ("外接电源", boolLabel(power?.acConnected)),
            ])
        }
    }

    private func memoryBreakdownBar(_ mem: MemorySnapshot) -> some View {
        let total = max(Double(mem.totalBytes), 1)
        let segments: [(String, Double, Color)] = [
            ("活跃", Double(mem.activeBytes), MonitorTheme.Colors.memory),
            ("联动", Double(mem.wiredBytes), MonitorTheme.Colors.power),
            ("压缩", Double(mem.compressedBytes), MonitorTheme.Colors.gpu),
            ("非活跃", Double(mem.inactiveBytes), MonitorTheme.Colors.cpu.opacity(0.6)),
        ]

        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(segments, id: \.0) { seg in
                        let frac = max(0, min(seg.1 / total, 1))
                        if frac > 0.005 {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(seg.2)
                                .frame(width: max(4, geo.size.width * frac))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                )
            }
            .frame(height: 18)

            HStack(spacing: 14) {
                ForEach(segments, id: \.0) { seg in
                    HStack(spacing: 5) {
                        Circle().fill(seg.2).frame(width: 7, height: 7)
                        Text("\(seg.0) \(Formatters.bytes(UInt64(seg.1)))")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                StatusPillView(text: "压力 \(mem.pressure.rawValue)", tint: MonitorTheme.pressureColor(mem.pressure), showsDot: true)
            }
        }
    }

    private func specGrid(items: [(String, String)]) -> some View {
        PerformanceSpecGrid(items: items)
    }

    private var detailSubtitle: String {
        switch selected {
        case .cpu: return latest?.cpu.modelName ?? "Intel Core Ultra 7 255HX"
        case .gpu0:
            let model = latest?.gpu.hybrid?.igpuModelName ?? "Intel Arrow Lake Xe-LPG"
            let shared = latest?.gpu.hybrid.map { Formatters.bytes(UInt64(max($0.igpuVramBytes, 0))) }
            return shared.map { "\(model) · 核显 · 共享 \($0)" } ?? "\(model) · 核显"
        case .gpu1:
            let model = latest?.gpu.hybrid?.dgpuModelName ?? latest?.gpu.name ?? "NVIDIA GeForce RTX 5060 Laptop GPU"
            let role = isDualGpu ? "独显 · \(latest?.gpu.hybrid?.dgpuPowerState.displayName ?? "待就绪")" : "独显直连"
            return "\(model) · \(role)"
        case .memory: return latest.map { "物理内存 \(Formatters.bytes($0.memory.totalBytes)) · 压力 \($0.memory.pressure.rawValue)" } ?? "系统内存详情"
        case .disk: return latest.map { "系统盘已用 \(Formatters.percent($0.disk.rootUsedPercent))" } ?? "磁盘 IO 吞吐"
        case .network: return latest?.network.primaryInterface ?? "活跃网络接口"
        case .power: return "LegionEC 与 Intel 封装功耗、散热墙遥测"
        }
    }

    private func railPrimaryValue(for kind: PerformanceMetricKind) -> String {
        switch kind {
        case .cpu: return Formatters.percent(latest?.cpu.totalUsage ?? 0)
        case .gpu0:
            if let mhz = latest?.gpu.hybrid?.igpuCoreMhz {
                return "\(mhz) MHz"
            }
            return "--"
        case .gpu1:
            if let util = latest?.gpu.utilizationPercent {
                return Formatters.percent(util)
            }
            if let state = latest?.gpu.hybrid?.dgpuPowerState {
                return state.displayName
            }
            return latest.map { Formatters.bytes(UInt64(max($0.gpu.vramAllocatedBytes, 0))) } ?? "--"
        case .memory: return Formatters.percent(latest?.memory.usedPercent ?? 0)
        case .disk: return Formatters.rate((latest?.disk.readBytesPerSec ?? 0) + (latest?.disk.writeBytesPerSec ?? 0))
        case .network: return Formatters.rate(latest?.network.downloadBytesPerSec ?? 0)
        case .power: return Formatters.watts(latest?.power.effectiveCpuWatts)
        }
    }

    private func railSubtitle(for kind: PerformanceMetricKind) -> String {
        switch kind {
        case .cpu: return "\(Formatters.ghz(latest?.cpu.peakClockMhz)) · \(Formatters.watts(latest?.cpu.packageWatts))"
        case .gpu0:
            let model = "Intel Xe-LPG"
            let fps = latest?.gpu.hybrid?.igpuFps ?? 0
            if let watts = latest?.gpu.hybrid?.igpuPowerWatts {
                return String(format: "%@ · %.1f W · %.0f fps", model, watts, fps)
            }
            return String(format: "%@ · %.0f fps", model, fps)
        case .gpu1:
            if latest?.gpu.sensorAvailable == true {
                return "RTX 5060 · \(Formatters.tempC(latest?.gpu.temperatureC)) · \(Formatters.watts(latest?.gpu.powerWatts))"
            }
            if let hybrid = latest?.gpu.hybrid {
                let watts = Formatters.watts(latest?.gpu.powerWatts)
                if hybrid.dgpuPowerState == .bootFallback {
                    return "RTX 5060 · \(hybrid.biosMode == .discrete ? "BIOS 独显" : "驱动回退")"
                }
                if hybrid.biosMode == .discrete {
                    return "RTX 5060 · \(watts) · BIOS 独显"
                }
                return "RTX 5060 · \(watts) · \(hybrid.dgpuHeadless ? "无头卸载" : "外接直出")"
            }
            return String(format: "RTX 5060 · Flip %.0f fps", latest?.gpu.flipsPerSecond ?? 0)
        case .memory: return latest.map { "\(Formatters.bytes($0.memory.usedBytes)) / \(Formatters.bytes($0.memory.totalBytes))" } ?? "--"
        case .disk: return "读 \(Formatters.rate(latest?.disk.readBytesPerSec ?? 0))"
        case .network: return "↑ \(Formatters.rate(latest?.network.uploadBytesPerSec ?? 0))"
        case .power: return "EC \(latest?.power.performanceMode?.displayName ?? "--") · \(Formatters.tempC(latest?.power.effectiveCpuTempC))"
        }
    }

    private func railSeries(for kind: PerformanceMetricKind) -> [ChartSeries] {
        let accent = MonitorTheme.accent(for: kind)
        let points: [ChartSeriesPoint] = history.enumerated().map { idx, sample in
            let val: Double
            switch kind {
            case .cpu: val = sample.cpu.totalUsage
            case .gpu0: val = Double(sample.gpu.hybrid?.igpuCoreMhz ?? 0)
            case .gpu1:
                if let util = sample.gpu.utilizationPercent {
                    val = util
                } else if sample.gpu.hybrid != nil {
                    val = 0
                } else {
                    val = Double(max(sample.gpu.vramAllocatedBytes, 0)) / 1_073_741_824.0
                }
            case .memory: val = sample.memory.usedPercent
            case .disk: val = sample.disk.readBytesPerSec + sample.disk.writeBytesPerSec
            case .network: val = sample.network.downloadBytesPerSec
            case .power: val = sample.power.effectiveCpuWatts ?? 0
            }
            return ChartSeriesPoint(id: idx, date: sample.timestamp, value: val)
        }
        return [ChartSeries(id: kind.rawValue, label: kind.displayTitle(isDualGpu: isDualGpu), color: accent, points: points)]
    }

    private func railYDomain(for kind: PerformanceMetricKind) -> ClosedRange<Double>? {
        switch kind {
        case .cpu, .memory: return 0...100
        case .gpu0:
            let maxMhz = Double(max(latest?.gpu.hybrid?.igpuMaxMhz ?? 1850, 600))
            return 0...maxMhz
        case .gpu1:
            return (latest?.gpu.sensorAvailable == true || latest?.gpu.hybrid != nil) ? 0...100 : nil
        default: return nil
        }
    }

    private func pairWatts(_ a: Int?, _ b: Int?) -> String {
        guard let a, let b else { return "--" }
        return "\(a) / \(b) W"
    }

    private func boolLabel(_ value: Bool?) -> String {
        guard let value else { return "--" }
        return value ? "已启用" : "未启用"
    }
}
