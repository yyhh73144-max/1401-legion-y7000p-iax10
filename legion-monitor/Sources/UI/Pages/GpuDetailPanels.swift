import SwiftUI

/// GPU 0（核显）只读性能详情视图，与 CPU/内存/磁盘页面保持一致的图表与规格布局。
struct IgpuPerformanceDetailView: View {
    let latest: TelemetrySample?
    let history: [TelemetrySample]

    private var hybrid: HybridGpuStatus? { latest?.gpu.hybrid }
    private var maxMhz: Double {
        Double(max(hybrid?.igpuMaxMhz ?? 1850, 600))
    }

    var body: some View {
        let clockSeries = [
            ChartSeries(
                id: "igpu-clk",
                label: "核心频率 (MHz)",
                color: MonitorTheme.Colors.gpu,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.hybrid?.igpuCoreMhz.map {
                        ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0))
                    }
                }
            )
        ]

        let refreshCeiling = max(latest?.gpu.displayRefreshHz ?? 60, 60)
        let peakFps = history.compactMap { $0.gpu.hybrid?.igpuFps }.max() ?? 0
        let fpsSeries = [
            ChartSeries(
                id: "igpu-fps",
                label: "合成帧率 (FPS)",
                color: MonitorTheme.Colors.cpu,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.hybrid.map {
                        ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0.igpuFps)
                    }
                }
            )
        ]

        let vmSeries = [
            ChartSeries(
                id: "igpu-vm",
                label: "XeGfx VM 已分配 (MB)",
                color: MonitorTheme.Colors.memory,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.hybrid.map {
                        ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double(max($0.igpuVmAllocBytes, 0)) / 1_048_576.0)
                    }
                }
            )
        ]

        let igpuPowerSeries = [
            ChartSeries(
                id: "igpu-pwr",
                label: "核显功耗 (RAPL PP1, W)",
                color: MonitorTheme.Colors.power,
                points: history.enumerated().compactMap { idx, sample in
                    (sample.gpu.hybrid?.igpuPowerWatts ?? sample.power.igpuPowerWatts).map {
                        ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0)
                    }
                }
            )
        ]

        return VStack(spacing: 12) {
            if let hybrid {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        StatusPillView(
                            text: hybrid.routingMode == .dgpuOnly ? "仅核显输出" : hybrid.backend.displayName,
                            tint: hybrid.routingMode == .dgpuOnly ? MonitorTheme.Colors.power : MonitorTheme.Colors.gpu,
                            showsDot: true
                        )
                        StatusPillView(
                            text: hybrid.xeflipEnabled ? "零拷贝直出" : "帧拷贝",
                            tint: hybrid.xeflipEnabled ? MonitorTheme.Colors.disk : MonitorTheme.Colors.cpu
                        )
                        if let hz = latest?.gpu.displayRefreshHz {
                            StatusPillView(text: String(format: "%.0f Hz", hz), tint: MonitorTheme.Colors.gpu)
                        }
                        StatusPillView(
                            text: hybrid.igpuExtDpActive ? "DP 已连" : "DP 未连",
                            tint: hybrid.igpuExtDpActive ? MonitorTheme.Colors.disk : .secondary
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                )
            }

            HStack(spacing: 12) {
                GlassCardView(title: "核显频率", subtitle: "SLPC 只读", symbolName: "speedometer", accent: MonitorTheme.Colors.gpu) {
                    SparklineChartView(
                        series: clockSeries,
                        yDomain: 0...maxMhz,
                        showsAxes: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.0f MHz", $0) }
                    )
                    .frame(height: 195)
                }

                GlassCardView(title: "合成帧率", subtitle: "实时输出", symbolName: "waveform.path.ecg", accent: MonitorTheme.Colors.cpu) {
                    SparklineChartView(
                        series: fpsSeries,
                        yDomain: 0...max(refreshCeiling, peakFps * 1.15),
                        showsAxes: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.0f fps", $0) }
                    )
                    .frame(height: 195)
                }
            }

            HStack(spacing: 12) {
                GlassCardView(title: "核显功耗", subtitle: "RAPL PP1", symbolName: "bolt.fill", accent: MonitorTheme.Colors.power) {
                    SparklineChartView(
                        series: igpuPowerSeries,
                        showsAxes: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.1f W", $0) }
                    )
                    .frame(height: 165)
                }

                GlassCardView(title: "显存分配", subtitle: "XeGfx VM", symbolName: "memorychip", accent: MonitorTheme.Colors.memory) {
                    SparklineChartView(
                        series: vmSeries,
                        showsAxes: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.0f MB", $0) }
                    )
                    .frame(height: 165)
                }
            }

            PerformanceSpecGrid(items: [
                ("显卡名称", hybrid?.igpuModelName ?? "Intel Arrow Lake Xe-LPG"),
                ("核显功耗 (PP1)", Formatters.watts(hybrid?.igpuPowerWatts ?? latest?.power.igpuPowerWatts)),
                ("当前 / 频率范围", "\(hybrid?.igpuCoreMhz.map { "\($0) MHz" } ?? "--") / \(rangeMhz(hybrid?.igpuMinMhz, hybrid?.igpuMaxMhz))"),
                ("共享显存池", hybrid.map { Formatters.bytes(UInt64(max($0.igpuVramBytes, 0))) } ?? "--"),
                ("XeGfx VM 已分配", hybrid.map { Formatters.bytes(UInt64(max($0.igpuVmAllocBytes, 0))) } ?? "--"),
                ("当前合成帧率", String(format: "%.1f fps", hybrid?.igpuFps ?? 0)),
                ("主屏刷新率", latest?.gpu.displayRefreshHz.map { String(format: "%.2f Hz", $0) } ?? "--"),
                ("输出合成路径", hybrid?.xeflipEnabled == true ? "零拷贝直出 (xeflip)" : "帧拷贝合成"),
                ("直出 / 拷贝 / 失败", hybrid.map { "\($0.xeflipFlips) / \($0.igpuIopOk) / \($0.igpuIopFail)" } ?? "--"),
                ("最近拷贝 / VBL 等待", "\(formatMs(hybrid?.igpuCopyLatencyUs)) / \(formatMs(hybrid?.igpuVblWaitUs))"),
                ("累计中断计数", hybrid.map { formatCount($0.igpuIrqCount) } ?? "--"),
                ("内存池未命中", hybrid.map { "\($0.igpuMemMisses)" } ?? "--"),
                ("外接 DP 输出", hybrid?.igpuExtDpActive == true ? "已连接" : "未连接"),
            ])
        }
    }

    private func rangeMhz(_ minVal: Int?, _ maxVal: Int?) -> String {
        guard let minVal, let maxVal else { return "--" }
        return "\(minVal)–\(maxVal) MHz"
    }

    private func formatMs(_ us: Int?) -> String {
        guard let us else { return "--" }
        return String(format: "%.2f ms", Double(us) / 1000.0)
    }

    private func formatCount(_ count: UInt64) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

/// GPU 1（独显）只读性能详情视图，不在此处提供供电切换或分流修改控件。
struct DgpuPerformanceDetailView: View {
    let latest: TelemetrySample?
    let history: [TelemetrySample]

    private var gpu: GpuSnapshot? { latest?.gpu }
    private var hybrid: HybridGpuStatus? { gpu?.hybrid }
    private var dgpuName: String { hybrid?.dgpuModelName ?? gpu?.name ?? "NVIDIA GeForce RTX 5060 Laptop GPU" }
    private var dgpuVramTotal: Int64 { hybrid?.dgpuVramTotalBytes ?? gpu?.vramTotalBytes ?? 0 }

    var body: some View {
        let utilSeries = [
            ChartSeries(
                id: "dgpu-gr",
                label: "GPU 核心",
                color: MonitorTheme.Colors.gpuSecondary,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.utilizationPercent.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                }
            ),
            ChartSeries(
                id: "dgpu-mem",
                label: "显存带宽",
                color: MonitorTheme.Colors.gpu,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.memoryUtilPercent.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                },
                showsArea: false
            ),
            ChartSeries(
                id: "dgpu-nvdec",
                label: "NVDEC",
                color: MonitorTheme.Colors.disk,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.nvdecUtilPercent.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                },
                showsArea: false
            ),
        ]
        let powerSeries = [
            ChartSeries(
                id: "dgpu-pwr",
                label: "实时功耗 (W)",
                color: MonitorTheme.Colors.power,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.powerWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                }
            ),
            ChartSeries(
                id: "dgpu-limit",
                label: "功耗墙 (W)",
                color: MonitorTheme.Colors.danger.opacity(0.65),
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.powerLimitEnforcedWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                },
                showsArea: false
            ),
        ]
        let tempSeries = [
            ChartSeries(
                id: "dgpu-temp",
                label: "GPU 温度 (℃)",
                color: MonitorTheme.Colors.danger,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.temperatureC.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
                }
            ),
        ]
        let clockSeries = [
            ChartSeries(
                id: "dgpu-clk-gr",
                label: "核心 (MHz)",
                color: MonitorTheme.Colors.cpu,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.coreClockMhz.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0)) }
                }
            ),
            ChartSeries(
                id: "dgpu-clk-vid",
                label: "视频 (MHz)",
                color: MonitorTheme.Colors.memory,
                points: history.enumerated().compactMap { idx, sample in
                    sample.gpu.videoClockMhz.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: Double($0)) }
                },
                showsArea: false
            ),
        ]
        let vramSeries = [
            ChartSeries(
                id: "dgpu-vram-gb",
                label: "已分配显存 (GB)",
                color: MonitorTheme.Colors.gpuSecondary,
                points: history.enumerated().map {
                    ChartSeriesPoint(id: $0.offset, date: $0.element.timestamp, value: Double(max($0.element.gpu.vramAllocatedBytes, 0)) / 1_073_741_824.0)
                }
            )
        ]

        return VStack(spacing: 12) {
            if gpu?.sensorAvailable != true {
                readonlyStatusBanner
            } else if let reasons = gpu?.throttleReasons, !reasons.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if hybrid?.routingMode == .dgpuOnly {
                            StatusPillView(text: "D0 常驻", tint: MonitorTheme.Colors.power, showsDot: true)
                        }
                        Text("P-State")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        StatusPillView(text: gpu?.pstateLabel ?? "--", tint: MonitorTheme.Colors.gpuSecondary)
                        Divider().frame(height: 12).padding(.horizontal, 4)
                        Text("状态")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        ForEach(reasons) { reason in
                            StatusPillView(
                            text: reason.label,
                            tint: reason.isThermalOrPowerAlert ? MonitorTheme.Colors.warning : .secondary
                        )
                    }
                }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                )
            }

            HStack(spacing: 12) {
                GlassCardView(title: "引擎占用", symbolName: "gauge.with.dots.needle.67percent", accent: MonitorTheme.Colors.gpuSecondary) {
                    SparklineChartView(
                        series: utilSeries,
                        yDomain: 0...100,
                        showsAxes: true,
                        showsLegend: true,
                        enableScrub: true,
                        valueFormatter: { Formatters.percent($0) }
                    )
                    .frame(height: 185)
                }

                GlassCardView(title: "功耗与温度", symbolName: "bolt.fill", accent: MonitorTheme.Colors.power) {
                    VStack(spacing: 8) {
                        SparklineChartView(
                            series: powerSeries,
                            showsAxes: true,
                            showsLegend: true,
                            enableScrub: true,
                            valueFormatter: { String(format: "%.1f W", $0) }
                        )
                        .frame(height: 92)
                        SparklineChartView(
                            series: tempSeries,
                            yDomain: 30...100,
                            showsAxes: true,
                            showsLegend: true,
                            enableScrub: true,
                            valueFormatter: { String(format: "%.0f℃", $0) }
                        )
                        .frame(height: 85)
                    }
                }
            }

            HStack(spacing: 12) {
                GlassCardView(title: "时钟频率", symbolName: "waveform.path.ecg", accent: MonitorTheme.Colors.cpu) {
                    SparklineChartView(
                        series: clockSeries,
                        showsAxes: true,
                        showsLegend: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.0f MHz", $0) }
                    )
                    .frame(height: 165)
                }

                GlassCardView(title: "显存占用", symbolName: "memorychip", accent: MonitorTheme.Colors.gpuSecondary) {
                    SparklineChartView(
                        series: vramSeries,
                        showsAxes: true,
                        enableScrub: true,
                        valueFormatter: { String(format: "%.2f GB", $0) }
                    )
                    .frame(height: 165)
                }
            }

            PerformanceSpecGrid(items: [
                ("显卡名称", dgpuName),
                ("BIOS 模式", hybrid?.biosMode.displayName ?? "--"),
                ("供电状态", hybrid?.dgpuPowerState.displayName ?? (gpu?.sensorAvailable == true ? "在线 D0" : "待就绪")),
                ("工作模式", workModeLabel),
                ("RTD3 休眠 / 唤醒", hybrid.map { $0.biosMode == .discrete ? "已停用（BIOS 独显）" : "\($0.rtd3OffCount) 次 / \($0.rtd3OnCount) 次" } ?? "--"),
                ("GPU 温度", Formatters.tempC(gpu?.temperatureC)),
                ("GPU 功耗 / 功耗墙", "\(Formatters.watts(gpu?.powerWatts)) / \(Formatters.watts(gpu?.powerLimitEnforcedWatts))"),
                ("核心 / 目标频率", "\(gpu?.coreClockMhz.map { "\($0)" } ?? "--") / \(gpu?.targetCoreClockMhz.map { "\($0) MHz" } ?? "--")"),
                ("显存 / 视频频率", "\(gpu?.memoryClockMhz.map { "\($0)" } ?? "--") / \(gpu?.videoClockMhz.map { "\($0) MHz" } ?? "--")"),
                ("核心 / 显存占用", "\(gpu?.utilizationPercent.map { Formatters.percent($0) } ?? "--") / \(gpu?.memoryUtilPercent.map { Formatters.percent($0) } ?? "--")"),
                ("NVENC / NVDEC", "\(gpu?.nvencUtilPercent.map { Formatters.percent($0) } ?? "--") / \(gpu?.nvdecUtilPercent.map { Formatters.percent($0) } ?? "--")"),
                ("当前 P-State", gpu?.pstateLabel ?? "--"),
                ("独显显存已用 / 总量", "\(Formatters.bytes(UInt64(max(gpu?.vramAllocatedBytes ?? 0, 0)))) / \(Formatters.bytes(UInt64(max(dgpuVramTotal, 0))))"),
                ("TGP 开关 / 状态", "\(boolLabel(gpu?.tgpEnabled)) / \(boolLabel(gpu?.tgpActive))"),
                ("风扇转速", gpu?.fanRpm.map { "\($0) RPM" } ?? "由 EC 托管"),
            ])
        }
    }

    private var workModeLabel: String {
        guard let hybrid else { return "独显直连" }
        if hybrid.dgpuPowerState == .bootFallback { return "启动保护回退 (NVRMBootFB)" }
        if hybrid.biosMode == .discrete { return "BIOS 独显直连" }
        return hybrid.dgpuHeadless ? "无头计算/渲染卸载" : "外接直出"
    }

    private var readonlyStatusBanner: some View {
        let isD3cold = hybrid?.dgpuPowerState == .d3cold
        let isOff = hybrid?.dgpuPowerState == .off
        let isFallback = hybrid?.dgpuPowerState == .bootFallback
        let tint = isD3cold ? MonitorTheme.Colors.cpu : (isFallback ? MonitorTheme.Colors.warning : MonitorTheme.Colors.gpuSecondary)
        let title: String
        let detail: String
        if isFallback {
            title = "独显驱动未加载（启动保护回退）"
            detail = "RTX 5060 在线但 NVRM 未挂载（当前使用软件帧缓冲 NVRMBootFB），壁纸与液体玻璃暂不可用；修复后重启可恢复。"
        } else if isD3cold {
            title = "独显当前处于 0W D3cold 休眠"
            detail = "后台已暂停 NV00DE 传感轮询以维持零唤醒省电；性能页仅做只读预览，如需唤醒独显或修改策略请前往「电源与电池」。"
        } else if isOff {
            title = "独显当前已断电离线"
            detail = "RTX 5060 未上电枚举，待机功耗为 0 W；如需上电启用或修改分流名单请前往「电源与电池」。"
        } else if hybrid?.biosMode == .discrete {
            title = "BIOS 独显直连 · 等待传感器通道"
            detail = "未获取到 RUSD 共享块时仅展示基础显示与 TGP 状态。"
        } else if hybrid != nil {
            title = "独显 D0 闲置待休眠"
            detail = "当前无其他进程持有独显会话，后台不主动打开连接以防干扰 60 秒 RTD3 休眠；应用调用 RTX 5060 时将自动启用按需短读传感。"
        } else {
            title = "正在等待 NV00DE 实时传感器通道"
            detail = "未获取到 RUSD 共享块时仅展示 sysctl 显存、Flip/IOP 帧率与 TGP 状态。"
        }

        return HStack(spacing: 10) {
            Image(systemName: isD3cold ? "leaf.circle.fill" : (isFallback ? "exclamationmark.triangle.fill" : "info.circle.fill"))
                .font(.system(size: 16))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tint.opacity(0.28), lineWidth: 0.7)
                )
        )
    }

    private func boolLabel(_ value: Bool?) -> String {
        guard let value else { return "--" }
        return value ? "已启用" : "未启用"
    }
}
