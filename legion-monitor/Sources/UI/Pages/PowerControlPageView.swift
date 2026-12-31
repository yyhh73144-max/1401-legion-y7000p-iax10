import Charts
import SwiftUI

struct PowerControlPageView: View {
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var charge: ChargeViewModel

    @State private var draftCurve: [Int] = FanCurvePreset.presets[1].values
    @State private var draftCustomPl1: Double = 70
    @State private var draftCustomPl2: Double = 125
    @State private var didSeedTuning = false

    private var battery: BatterySnapshot? { charge.snapshot ?? monitor.latest?.battery }
    private var power: PowerSnapshot? { monitor.latest?.power }
    private var gpu: GpuSnapshot? { monitor.latest?.gpu }
    private var activeChargeMode: ChargeMode { battery?.mode ?? charge.activeMode }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let error = charge.errorMessage {
                    ToastBannerView(message: error, isError: true) {
                        withAnimation(MonitorTheme.Motion.snappy) {
                            charge.dismissError()
                        }
                    }
                }

                heroBatteryCard
                passwordlessHelperCard
                legionEcModeCard
                if let hybrid = gpu?.hybrid {
                    HybridGpuControlCard(
                        status: hybrid,
                        isBusy: monitor.isApplyingControl,
                        onToggleXeflip: { enabled in
                            monitor.applyTuning(
                                action: "xeflip",
                                value: enabled ? "1" : "0",
                                successToast: enabled ? "已开启核显零拷贝直出 (xeflip)" : "已切换为帧拷贝回退模式"
                            )
                        },
                        onDgpuAction: { action, toast in
                            monitor.applyTuning(action: "dgpu", value: action, successToast: toast)
                        },
                        onAddDgpuApp: { app in
                            monitor.applyTuning(action: "dgpu-add", value: app, successToast: "已将「\(app)」加入独显分流名单")
                        },
                        onRemoveDgpuApp: { app in
                            monitor.applyTuning(action: "dgpu-remove", value: app, successToast: "已从独显分流名单移除「\(app)」")
                        }
                    )
                }
                fanControlCard
                tuningControlsCard
                thermalAndPowerCards
                livePowerChartCard
            }
            .padding(MonitorTheme.Metrics.pagePadding)
        }
        .animation(MonitorTheme.Motion.standard, value: activeChargeMode)
        .animation(MonitorTheme.Motion.snappy, value: charge.errorMessage)
        .onAppear {
            seedDraftValuesIfNeeded()
        }
        .onChange(of: monitor.latest?.power.fanCurveValues) { _, _ in
            seedDraftValuesIfNeeded()
        }
    }

    private var heroBatteryCard: some View {
        let accent = MonitorTheme.chargeAccent(for: activeChargeMode)
        let pct = battery?.percentage ?? 0

        return GlassCardView(
            title: "电池健康与充电保护",
            subtitle: "百分比与 macOS 菜单栏及 pmset 保持严格一致",
            symbolName: activeChargeMode.symbolName,
            accent: accent
        ) {
            HStack(spacing: 24) {
                ZStack {
                    Circle()
                        .stroke(accent.opacity(0.14), lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(max(pct, 0), 100)) / 100.0)
                        .stroke(
                            AngularGradient(
                                colors: [accent.opacity(0.7), accent],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 12, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(MonitorTheme.Motion.gentle, value: pct)

                    VStack(spacing: 2) {
                        Text(battery != nil ? "\(pct)%" : "--")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(accent)
                            .contentTransition(.numericText())
                        Text(battery?.statusText ?? "读取中…")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 124, height: 124)

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(activeChargeMode.displayName)
                            .font(.system(size: 18, weight: .bold))
                        Text(activeChargeMode.detailDescription)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    SegmentedPillPicker(
                        options: ChargeMode.allCases,
                        selection: activeChargeMode,
                        label: { $0.shortName },
                        symbol: { $0.symbolName },
                        tint: { MonitorTheme.chargeAccent(for: $0) }
                    ) { target in
                        charge.switchMode(to: target)
                    }
                    .disabled(charge.isSwitching)

                    HStack(spacing: 16) {
                        compactBatteryMeta("原始电量", battery.map { "\($0.currentCapacityMah) / \($0.maxCapacityMah) mAh" } ?? "--")
                        compactBatteryMeta("设计容量", battery.map { "\($0.designCapacityMah) mAh" } ?? "--")
                        compactBatteryMeta("健康度", battery?.healthPercent.map { "\($0)%" } ?? (battery?.healthLabel ?? "--"))
                        compactBatteryMeta("循环次数", battery.map { "\($0.cycleCount) 次" } ?? "--")
                        compactBatteryMeta("电池温度", Formatters.tempC(battery?.temperatureCelsius))
                        compactBatteryMeta("电压 / 电流", battery.map { String(format: "%.2f V · %.2f A", Double($0.voltageMv) / 1000.0, Double($0.amperageMa) / 1000.0) } ?? "--")
                        compactBatteryMeta("功率", Formatters.watts(battery?.watts))
                    }

                    HStack(spacing: 10) {
                        Toggle(isOn: Binding(
                            get: { charge.launchAtLogin },
                            set: { charge.setLaunchAtLogin($0) }
                        )) {
                            Text("开机自动启动 LegionMonitor")
                                .font(.system(size: 11.5))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Spacer(minLength: 8)

                        Button {
                            charge.refresh(forceECUpdate: true)
                        } label: {
                            Label(charge.isRefreshing ? "刷新中…" : "强制读取 EC", systemImage: "arrow.clockwise")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(charge.isRefreshing)
                    }
                }
            }
        }
    }

    private var passwordlessHelperCard: some View {
        let installed = monitor.isPasswordlessHelperInstalled
        let accent = installed ? MonitorTheme.Colors.disk : MonitorTheme.Colors.power

        return HStack(spacing: 12) {
            Image(systemName: installed ? "lock.open.fill" : "key.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.opacity(0.14)))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("免密切换授权")
                        .font(.system(size: 13, weight: .semibold))
                    StatusPillView(text: installed ? "已启用" : "未启用", tint: accent, showsDot: true)
                }
                Text(installed
                     ? "性能模式、EPP、调度策略与功耗墙通过白名单脚本 /usr/local/libexec/legion-ctl 免密即时生效。"
                     : "只需输入一次管理员密码安装白名单脚本（visudo 校验），后续在主窗口与菜单栏弹窗切换性能模式无需重复输入密码。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if installed {
                Button("移除免密权限", role: .destructive) {
                    monitor.removePasswordlessHelper()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(monitor.isApplyingControl)
            } else {
                Button("启用免密（授权一次）") {
                    monitor.installPasswordlessHelper()
                }
                .buttonStyle(.borderedProminent)
                .tint(MonitorTheme.Colors.power)
                .controlSize(.small)
                .disabled(monitor.isApplyingControl)
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: MonitorTheme.Metrics.cardCornerRadius, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: MonitorTheme.Metrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(accent.opacity(0.32), lineWidth: 0.7)
                )
        )
        .onAppear {
            monitor.refreshHelperStatus()
        }
    }

    private var legionEcModeCard: some View {
        let activeEc = power?.performanceMode ?? .balanced
        return GlassCardView(
            title: "LegionEC 性能模式",
            subtitle: monitor.isPasswordlessHelperInstalled ? "已开启免密，点击即刻切换" : "通过 debug.legionec.mode 切换（启用上方免密后免弹窗）",
            symbolName: "gauge.with.needle.fill",
            accent: MonitorTheme.modeColor(power?.performanceMode)
        ) {
            HStack(spacing: 12) {
                SegmentedPillPicker(
                    options: LegionPerformanceMode.allCases,
                    selection: activeEc,
                    label: { $0.displayName },
                    tint: { MonitorTheme.modeColor($0) }
                ) { mode in
                    monitor.applyEcMode(mode)
                }
                .disabled(monitor.isApplyingControl)

                Spacer(minLength: 8)

                StatusPillView(
                    text: "当前: \(power?.performanceMode?.displayName ?? (power?.ecModeName ?? "--"))",
                    tint: MonitorTheme.modeColor(power?.performanceMode),
                    showsDot: true
                )
            }
        }
    }

    private var fanControlCard: some View {
        let activeFan = power?.fanMode ?? .auto
        let rpmSummary: String = {
            guard let power, power.hasLiveFanRpm else {
                return "0 / 0 RPM（当前 EC / SMC 未上报转速）"
            }
            return power.effectiveFanRpms.enumerated()
                .map { "风扇\($0.offset + 1): \($0.element) RPM" }
                .joined(separator: "  ·  ")
        }()

        return GlassCardView(
            title: "风扇转速与曲线控制",
            subtitle: rpmSummary,
            symbolName: "fan.fill",
            accent: MonitorTheme.Colors.network
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    SegmentedPillPicker(
                        options: LegionFanMode.allCases,
                        selection: activeFan,
                        label: { $0.displayName },
                        symbol: { $0.symbolName },
                        tint: { _ in MonitorTheme.Colors.network }
                    ) { target in
                        monitor.applyTuning(
                            action: "fan",
                            value: "\(target.rawValue)",
                            successToast: "已切换风扇模式：\(target.displayName)"
                        )
                    }
                    .disabled(monitor.isApplyingControl)

                    Spacer(minLength: 8)

                    StatusPillView(
                        text: power?.fanFullSpeedState.map { "全速状态: \($0)" } ?? "当前: \(activeFan.displayName)",
                        tint: activeFan == .fullSpeed ? MonitorTheme.Colors.warning : MonitorTheme.Colors.network,
                        showsDot: true
                    )
                }

                Divider().opacity(0.4)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("自定义 10 段风扇曲线（fan=2 生效）")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        ForEach(FanCurvePreset.presets) { preset in
                            Button(preset.label) {
                                draftCurve = preset.values
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        Button("写入曲线") {
                            let csv = draftCurve.map { String(min(max($0, 0), 255)) }.joined(separator: ",")
                            monitor.applyTuning(
                                action: "fancurve",
                                value: csv,
                                successToast: "已写入自定义风扇曲线（\(csv)）"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MonitorTheme.Colors.network)
                        .controlSize(.mini)
                        .disabled(monitor.isApplyingControl)
                    }

                    HStack(spacing: 6) {
                        ForEach(0..<10, id: \.self) { idx in
                            VStack(spacing: 4) {
                                Text("\(draftCurve[idx])")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .monospacedDigit()
                                Stepper(
                                    "",
                                    value: Binding(
                                        get: { draftCurve[idx] },
                                        set: { draftCurve[idx] = min(max($0, 0), 255) }
                                    ),
                                    in: 0...255,
                                    step: 5
                                )
                                .labelsHidden()
                                .controlSize(.mini)
                                Text("T\(idx + 1)")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(MonitorTheme.Colors.subtleSurface)
                            )
                        }
                    }
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    Text("自定义模式功耗墙 (mode=255)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("PL1 \(Int(draftCustomPl1)) W")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 58, alignment: .trailing)
                    Slider(value: $draftCustomPl1, in: 15...145, step: 5)
                        .frame(width: 110)
                    Text("PL2 \(Int(draftCustomPl2)) W")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 62, alignment: .trailing)
                    Slider(value: $draftCustomPl2, in: 25...210, step: 5)
                        .frame(width: 110)
                    Spacer(minLength: 0)
                    Button("应用 PL") {
                        let p1 = Int(draftCustomPl1)
                        let p2 = max(p1, Int(draftCustomPl2))
                        draftCustomPl2 = Double(p2)
                        monitor.applyTuning(
                            action: "custompl",
                            value: "\(p1),\(p2)",
                            successToast: "已更新自定义功耗墙：\(p1)/\(p2) W"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(monitor.isApplyingControl)
                }
            }
        }
    }

    private func seedDraftValuesIfNeeded() {
        guard !didSeedTuning, let power = monitor.latest?.power else { return }
        if power.fanCurveValues.count == 10 && power.fanCurveValues.contains(where: { $0 > 0 }) {
            draftCurve = power.fanCurveValues
        }
        if let p1 = power.customPl1Watts, (15...160).contains(p1) {
            draftCustomPl1 = Double(p1)
        }
        if let p2 = power.customPl2Watts, (15...220).contains(p2) {
            draftCustomPl2 = Double(p2)
        }
        didSeedTuning = true
    }

    private var tuningControlsCard: some View {
        let currentEpp = monitor.latest?.cpu.epp
        let currentSched = monitor.latest?.cpu.schedMode ?? 0
        let guardOn = power?.guardEnabled ?? false
        let skinOn = power?.skinGuardEnabled ?? false
        let tgpOn = gpu?.tgpEnabled ?? false

        return GlassCardView(
            title: "CPU 调度与硬件守护快捷开关",
            subtitle: "全部受白名单脚本校验；开启免密后无需重复输密码",
            symbolName: "slider.horizontal.3",
            accent: MonitorTheme.Colors.cpu
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Text("HWP EPP 能效")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 94, alignment: .leading)
                    ForEach([(0, "0 性能"), (32, "32 默认"), (64, "64 均衡"), (128, "128 节能")], id: \.0) { preset in
                        let selected = currentEpp == preset.0
                        Button {
                            monitor.applyTuning(action: "epp", value: "\(preset.0)", successToast: "已设置 EPP = \(preset.0)")
                        } label: {
                            Text(preset.1)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? MonitorTheme.Colors.cpu : nil)
                        .controlSize(.small)
                        .disabled(monitor.isApplyingControl)
                    }
                    Spacer(minLength: 0)
                    Text("当前 \(currentEpp.map(String.init) ?? "--")")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.4)

                HStack(spacing: 18) {
                    Toggle("P 核优先调度 (sched=1)", isOn: Binding(
                        get: { currentSched == 1 },
                        set: { enabled in
                            monitor.applyTuning(
                                action: "sched",
                                value: enabled ? "1" : "0",
                                successToast: enabled ? "已开启 P 核优先调度" : "已恢复默认调度"
                            )
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Toggle("EC 功耗墙守护", isOn: Binding(
                        get: { guardOn },
                        set: { enabled in
                            monitor.applyTuning(
                                action: "guard",
                                value: enabled ? "1" : "0",
                                successToast: enabled ? "已开启 EC 功耗墙守护" : "已关闭 EC 功耗墙守护"
                            )
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Toggle("机身肤温保护", isOn: Binding(
                        get: { skinOn },
                        set: { enabled in
                            monitor.applyTuning(
                                action: "skin",
                                value: enabled ? "1" : "0",
                                successToast: enabled ? "已开启机身肤温保护" : "已关闭机身肤温保护"
                            )
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Toggle("GPU 动态 TGP", isOn: Binding(
                        get: { tgpOn },
                        set: { enabled in
                            monitor.applyTuning(
                                action: "tgp",
                                value: enabled ? "1" : "0",
                                successToast: enabled ? "已开启 GPU 动态 TGP" : "已关闭 GPU 动态 TGP"
                            )
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Spacer(minLength: 0)
                }
                .disabled(monitor.isApplyingControl)
            }
        }
    }

    private var thermalAndPowerCards: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 10)], spacing: 10) {
            statCard("目标 PL1 / PL2", pairWatts(power?.targetPl1Watts, power?.targetPl2Watts), "target", MonitorTheme.Colors.power)
            statCard("生效 PL1 / PL2", pairWatts(power?.activePl1Watts, power?.activePl2Watts), "bolt.fill", MonitorTheme.Colors.cpu)
            statCard("硬件上限 PL1 / PL2", pairWatts(power?.hwMaxPl1Watts, power?.hwMaxPl2Watts), "speedometer", MonitorTheme.Colors.danger)
            statCard("Tau 爆发时间窗", power?.tauSeconds.map { "\($0) s" } ?? "--", "timer", MonitorTheme.Colors.memory)
            statCard("EC 限功守护", power?.guardEnabled == true ? "守护中 (限 \(power?.guardCapWatts ?? 0) W)" : "未启用", "shield.lefthalf.filled", MonitorTheme.Colors.disk)
            statCard("机身肤温保护", power?.skinSensorTempC.map { "\($0)℃ (限 \(power?.skinCapWatts ?? 0) W)" } ?? "--", "thermometer.medium", MonitorTheme.temperatureColor(power?.skinSensorTempC.map(Double.init)))
            statCard("GPU TGP 状态", gpu?.tgpActive == true ? "动态供电启用" : (gpu?.tgpEnabled == true ? "待机" : "未启用"), "display", MonitorTheme.Colors.gpu)
            statCard("系统运行时间", Formatters.duration(seconds: monitor.uptimeSeconds), "clock.fill", MonitorTheme.Colors.network)
        }
    }

    private var livePowerChartCard: some View {
        let cpuSeries = ChartSeries(
            id: "pwr-cpu",
            label: "CPU 封装 (PKG)",
            color: MonitorTheme.Colors.power,
            points: monitor.history.enumerated().compactMap { idx, sample in
                sample.power.effectiveCpuWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
            }
        )
        let iaSeries = ChartSeries(
            id: "pwr-ia",
            label: "CPU 核心 (IA)",
            color: MonitorTheme.Colors.cpu,
            points: monitor.history.enumerated().compactMap { idx, sample in
                sample.power.iaWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
            },
            showsArea: false
        )
        let igpuSeries = ChartSeries(
            id: "pwr-igpu",
            label: "核显 GPU 0 (PP1)",
            color: MonitorTheme.Colors.gpu,
            points: monitor.history.enumerated().compactMap { idx, sample in
                sample.power.igpuPowerWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
            },
            showsArea: false
        )
        let gpuSeries = ChartSeries(
            id: "pwr-gpu",
            label: "独显 GPU 1 (RTX)",
            color: MonitorTheme.Colors.gpuSecondary,
            points: monitor.history.enumerated().compactMap { idx, sample in
                sample.gpu.powerWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: $0) }
            },
            showsArea: false
        )
        let batSeries = ChartSeries(
            id: "pwr-bat",
            label: "电池功率绝对值 (W)",
            color: MonitorTheme.Colors.batteryConservation,
            points: monitor.history.enumerated().compactMap { idx, sample in
                sample.power.batteryWatts.map { ChartSeriesPoint(id: idx, date: sample.timestamp, value: abs($0)) }
            },
            showsArea: false
        )

        return GlassCardView(title: "实时功耗曲线", symbolName: "waveform.path.ecg", accent: MonitorTheme.Colors.power) {
            SparklineChartView(
                series: [cpuSeries, iaSeries, igpuSeries, gpuSeries, batSeries],
                showsAxes: true,
                showsLegend: true,
                enableScrub: true,
                valueFormatter: { String(format: "%.1f W", $0) }
            )
            .frame(height: 210)
        }
    }

    private func compactBatteryMeta(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    private func statCard(_ label: String, _ value: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.13))
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(MonitorTheme.Colors.hairline, lineWidth: 0.6)
                )
        )
    }

    private func pairWatts(_ a: Int?, _ b: Int?) -> String {
        guard let a, let b else { return "--" }
        return "\(a) / \(b) W"
    }
}
