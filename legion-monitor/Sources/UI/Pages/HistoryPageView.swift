import Charts
import SwiftUI

struct HistoryPageView: View {
    @ObservedObject var viewModel: HistoryViewModel
    @State private var confirmClear: Bool = false

    private var points: [HistoryPoint] { viewModel.points }
    private var selectedPoint: HistoryPoint? { viewModel.selectedPoint }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if viewModel.isLoading && points.isEmpty {
                ProgressView("正在加载历史记录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if points.isEmpty {
                emptyState
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 12) {
                            historyChartCard(
                                title: "CPU 与内存负载",
                                symbol: "cpu.fill",
                                accent: MonitorTheme.Colors.cpu,
                                series: [
                                    ChartSeries(id: "h-cpu", label: "CPU", color: MonitorTheme.Colors.cpu, points: points.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.cpuPercent) }),
                                    ChartSeries(id: "h-mem", label: "内存", color: MonitorTheme.Colors.memory, points: points.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.memoryPercent) }, showsArea: false),
                                ],
                                yDomain: 0...100,
                                formatter: { Formatters.percent($0) }
                            )

                            historyChartCard(
                                title: "功耗 (CPU / GPU / 电池)",
                                symbol: "bolt.fill",
                                accent: MonitorTheme.Colors.power,
                                series: [
                                    ChartSeries(id: "h-cpuw", label: "CPU 封装 W", color: MonitorTheme.Colors.power, points: points.enumerated().compactMap { idx, p in p.cpuWatts.map { ChartSeriesPoint(id: idx, date: p.timestamp, value: $0) } }),
                                    ChartSeries(id: "h-igpuw", label: "核显 W", color: MonitorTheme.Colors.gpu, points: points.enumerated().compactMap { idx, p in p.igpuWatts.map { ChartSeriesPoint(id: idx, date: p.timestamp, value: $0) } }, showsArea: false),
                                    ChartSeries(id: "h-gpuw", label: "独显 W", color: MonitorTheme.Colors.gpuSecondary, points: points.enumerated().compactMap { idx, p in p.gpuWatts.map { ChartSeriesPoint(id: idx, date: p.timestamp, value: $0) } }, showsArea: false),
                                    ChartSeries(id: "h-batw", label: "电池 W", color: MonitorTheme.Colors.batteryConservation, points: points.enumerated().compactMap { idx, p in p.batteryWatts.map { ChartSeriesPoint(id: idx, date: p.timestamp, value: abs($0)) } }, showsArea: false),
                                ],
                                yDomain: nil,
                                formatter: { String(format: "%.1f W", $0) }
                            )

                            historyChartCard(
                                title: "温度与 GPU 占用",
                                symbol: "thermometer.high",
                                accent: MonitorTheme.Colors.danger,
                                series: [
                                    ChartSeries(id: "h-cput", label: "CPU ℃", color: MonitorTheme.Colors.danger, points: points.enumerated().compactMap { idx, p in p.cpuTempC.map { ChartSeriesPoint(id: idx, date: p.timestamp, value: $0) } }),
                                    ChartSeries(id: "h-gput", label: "GPU ℃", color: MonitorTheme.Colors.warning, points: points.enumerated().compactMap { idx, p in p.gpuTempC.map { ChartSeriesPoint(id: idx, date: p.timestamp, value: $0) } }, showsArea: false),
                                    ChartSeries(id: "h-gpuu", label: "GPU %", color: MonitorTheme.Colors.gpu, points: points.enumerated().compactMap { idx, p in p.gpuUtilPercent.map { ChartSeriesPoint(id: idx, date: p.timestamp, value: $0) } }, showsArea: false),
                                ],
                                yDomain: 0...105,
                                formatter: { String(format: "%.0f", $0) }
                            )

                            HStack(spacing: 12) {
                                historyChartCard(
                                    title: "磁盘读写吞吐",
                                    symbol: "internaldrive.fill",
                                    accent: MonitorTheme.Colors.disk,
                                    series: [
                                        ChartSeries(id: "h-dr", label: "读", color: MonitorTheme.Colors.disk, points: points.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.diskReadBps) }),
                                        ChartSeries(id: "h-dw", label: "写", color: MonitorTheme.Colors.warning, points: points.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.diskWriteBps) }, showsArea: false),
                                    ],
                                    yDomain: nil,
                                    formatter: { Formatters.rate($0) }
                                )

                                historyChartCard(
                                    title: "网络上下行",
                                    symbol: "network",
                                    accent: MonitorTheme.Colors.network,
                                    series: [
                                        ChartSeries(id: "h-nd", label: "下行", color: MonitorTheme.Colors.network, points: points.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.netDownBps) }),
                                        ChartSeries(id: "h-nu", label: "上行", color: MonitorTheme.Colors.networkUpload, points: points.enumerated().map { ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: $0.element.netUpBps) }, showsArea: false),
                                    ],
                                    yDomain: nil,
                                    formatter: { Formatters.rate($0) }
                                )
                            }

                            historyChartCard(
                                title: "电池电量轨迹",
                                symbol: "battery.100percent",
                                accent: MonitorTheme.Colors.batteryConservation,
                                series: [
                                    ChartSeries(id: "h-bat", label: "电量", color: MonitorTheme.Colors.batteryConservation, points: points.enumerated().compactMap { idx, p in p.batteryPercent.map { ChartSeriesPoint(id: idx, date: p.timestamp, value: Double($0)) } }),
                                ],
                                yDomain: 0...100,
                                formatter: { String(format: "%.0f%%", $0) }
                            )
                        }
                        .padding(MonitorTheme.Metrics.pagePadding)
                    }

                    spikeInspectorPanel
                        .frame(width: 286)
                        .background(.bar)
                        .overlay(alignment: .leading) {
                            Divider().opacity(0.45)
                        }
                }
            }
        }
        .onAppear {
            viewModel.load()
        }
        .confirmationDialog("清空所有历史记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空历史数据", role: .destructive) {
                viewModel.clearHistory()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该操作将删除本地 SQLite 中保存的全部采样曲线和峰值进程快照，不可撤销。")
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("历史回溯")
                    .font(.system(size: 16, weight: .bold))
                Text("点击任意图表时刻，右侧立即定位当时 Top 峰值进程（共 \(points.count) 点）")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            SegmentedPillPicker(
                options: HistoryRange.allCases,
                selection: viewModel.selectedRange,
                label: { $0.rawValue },
                tint: { _ in MonitorTheme.Colors.cpu },
                compact: true
            ) { newRange in
                viewModel.selectedRange = newRange
            }

            Button {
                viewModel.load()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("刷新历史数据")

            Button(role: .destructive) {
                confirmClear = true
            } label: {
                Label("清空", systemImage: "trash")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, MonitorTheme.Metrics.pagePadding)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.45)
        }
    }

    private func historyChartCard(
        title: String,
        symbol: String,
        accent: Color,
        series: [ChartSeries],
        yDomain: ClosedRange<Double>?,
        formatter: @escaping (Double) -> String
    ) -> some View {
        let domain = yDomain ?? (0...max((series.flatMap(\.points).map(\.value).max() ?? 10) * 1.15, 1))

        return GlassCardView(title: title, symbolName: symbol, accent: accent) {
            VStack(alignment: .leading, spacing: 6) {
                if series.count > 1 {
                    HStack(spacing: 12) {
                        ForEach(series) { item in
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 2).fill(item.color).frame(width: 10, height: 3)
                                Text(item.label).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }

                Chart {
                    ForEach(series) { item in
                        ForEach(item.points) { pt in
                            if item.showsArea {
                                AreaMark(
                                    x: .value("时间", pt.date),
                                    y: .value(item.label, pt.value),
                                    series: .value("序列", item.id)
                                )
                                .interpolationMethod(.monotone)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [item.color.opacity(0.24), item.color.opacity(0.02)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            }

                            LineMark(
                                x: .value("时间", pt.date),
                                y: .value(item.label, pt.value),
                                series: .value("序列", item.id)
                            )
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 1.8))
                            .foregroundStyle(item.color)
                        }
                    }

                    if let selectedPoint {
                        RuleMark(x: .value("选中时刻", selectedPoint.timestamp))
                            .lineStyle(StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
                            .foregroundStyle(MonitorTheme.Colors.power)
                    }
                }
                .chartYScale(domain: domain)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(MonitorTheme.Colors.gridLine)
                        if let date = value.as(Date.self) {
                            AxisValueLabel {
                                Text(Formatters.historyTime(date, range: viewModel.selectedRange))
                                    .font(.system(size: 9).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(MonitorTheme.Colors.gridLine)
                        if let val = value.as(Double.self) {
                            AxisValueLabel {
                                Text(formatter(val))
                                    .font(.system(size: 9).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { location in
                                selectNearestPoint(at: location, proxy: proxy, geo: geo)
                            }
                    }
                }
                .chartLegend(.hidden)
                .frame(height: 150)
            }
        }
    }

    private func selectNearestPoint(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy) {
        guard let plotFrame = proxy.plotFrame else { return }
        let frame = geo[plotFrame]
        let x = location.x - frame.origin.x
        guard x >= 0, x <= frame.width,
              let targetDate = proxy.value(atX: x, as: Date.self),
              let nearest = points.min(by: {
                  abs($0.timestamp.timeIntervalSince(targetDate)) < abs($1.timestamp.timeIntervalSince(targetDate))
              }) else { return }

        withAnimation(MonitorTheme.Motion.snappy) {
            viewModel.selectedPoint = nearest
        }
    }

    private var spikeInspectorPanel: some View {
        let active = selectedPoint ?? points.last

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("时刻快照分析", systemImage: "flame.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MonitorTheme.Colors.power)
                Spacer()
            }

            if let active {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Formatters.historyTime(active.timestamp, range: viewModel.selectedRange))
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        miniTile("CPU", Formatters.percent(active.cpuPercent), MonitorTheme.Colors.cpu)
                        miniTile("内存", Formatters.percent(active.memoryPercent), MonitorTheme.Colors.memory)
                        miniTile("CPU 功耗", Formatters.watts(active.cpuWatts), MonitorTheme.Colors.power)
                        miniTile("CPU 温度", Formatters.tempC(active.cpuTempC), MonitorTheme.temperatureColor(active.cpuTempC))
                        miniTile("核显功耗", Formatters.watts(active.igpuWatts), MonitorTheme.Colors.gpu)
                        miniTile("独显功耗", Formatters.watts(active.gpuWatts), MonitorTheme.Colors.gpuSecondary)
                        miniTile("GPU 温度", Formatters.tempC(active.gpuTempC), MonitorTheme.temperatureColor(active.gpuTempC))
                        miniTile("电量", active.batteryPercent.map { "\($0)%" } ?? "--", MonitorTheme.Colors.batteryConservation)
                        miniTile("显存", Formatters.bytes(UInt64(max(active.gpuVramBytes, 0))), MonitorTheme.Colors.gpuSecondary)
                    }
                }

                Divider().opacity(0.45)

                Text("Top 峰值进程")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                if active.topProcesses.isEmpty {
                    Text("该采样时刻未记录峰值进程")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(active.topProcesses) { proc in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(proc.name)
                                            .font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1)
                                        Text("PID \(proc.pid) · \(Formatters.bytes(proc.memoryBytes))")
                                            .font(.system(size: 10))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    Text(Formatters.percent(proc.cpuPercent))
                                        .font(.system(size: 12, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(proc.cpuPercent >= 50 ? MonitorTheme.Colors.danger : MonitorTheme.Colors.cpu)
                                }
                                .padding(9)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(MonitorTheme.Colors.subtleSurface)
                                )
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .animation(MonitorTheme.Motion.standard, value: active?.id)
    }

    private func miniTile(_ label: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MonitorTheme.Colors.subtleSurface)
        )
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text("当前时间窗口暂无历史采样")
                .font(.system(size: 14, weight: .semibold))
            Text("LegionMonitor 在后台每约 2 秒自动落盘一次快照，请稍候刷新。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
