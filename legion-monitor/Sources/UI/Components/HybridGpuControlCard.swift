import SwiftUI

struct HybridGpuControlCard: View {
    private static let suggestedDgpuApps = [
        "Blender", "Final Cut Pro", "DaVinci Resolve", "OBS", "Geekbench 7", "HandBrake", "Premiere Pro"
    ]

    let status: HybridGpuStatus
    let isBusy: Bool
    let onToggleXeflip: (Bool) -> Void
    let onDgpuAction: (String, String) -> Void
    let onAddDgpuApp: (String) -> Void
    let onRemoveDgpuApp: (String) -> Void

    @State private var draftAppName = ""
    @Namespace private var gpuBootModeNS

    private var backendAccent: Color {
        switch status.backend {
        case .igpu: return MonitorTheme.Colors.cpu
        case .hybrid: return MonitorTheme.Colors.gpu
        case .dgpu: return MonitorTheme.Colors.power
        }
    }

    private var dgpuAccent: Color {
        switch status.dgpuPowerState {
        case .d0: return MonitorTheme.Colors.disk
        case .d3cold: return MonitorTheme.Colors.cpu
        case .bootFallback: return MonitorTheme.Colors.warning
        case .off: return .secondary
        case .unknown: return MonitorTheme.Colors.power
        }
    }

    private var quickAddCandidates: [String] {
        Self.suggestedDgpuApps.filter { !status.dgpuAppList.contains($0) }
    }

    private var modeCaption: String {
        switch status.routingMode {
        case .igpuOnly:
            return "下次启动仅启用核显以延长续航。"
        case .hybrid:
            return "核显负责日常；名单内应用或外屏按需唤醒独显，闲置 0W 休眠。"
        case .dgpuOnly:
            return "新启动用户应用走 RTX 5060 并常驻 D0，内屏与系统界面仍由核显输出；关机/重启自动回退双显防登录卡死。"
        }
    }

    private func modeTint(_ mode: GpuRoutingMode) -> Color {
        switch mode {
        case .igpuOnly: return MonitorTheme.Colors.cpu
        case .hybrid: return MonitorTheme.Colors.gpu
        case .dgpuOnly: return MonitorTheme.Colors.power
        }
    }

    private func modeToast(_ mode: GpuRoutingMode) -> String {
        switch mode {
        case .igpuOnly: return "已设为纯核显启动（下次生效）"
        case .hybrid: return "已切回双显混合"
        case .dgpuOnly: return "已开启纯独显（重开应用生效）"
        }
    }

    var body: some View {
        GlassCardView(
            title: "显卡模式",
            subtitle: status.biosMode == .discrete ? "BIOS 独显直连（只读状态）" : "切换供电策略与独显名单",
            symbolName: "rectangle.2.swap",
            accent: backendAccent
        ) {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        statusPillStrip
                        Spacer(minLength: 8)
                        igpuClockLabel
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            statusPillStrip
                        }
                        igpuClockLabel
                    }
                }

                if status.biosMode == .discrete {
                    biosDiscreteNoticeBlock
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                modePickerBlock
                                Spacer(minLength: 8)
                                xeflipToggle
                            }
                            VStack(alignment: .leading, spacing: 10) {
                                modePickerBlock
                                xeflipToggle
                            }
                        }

                        Text(modeCaption)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            dgpuActionControl
                            Spacer(minLength: 8)
                            frameCounterLabel
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            dgpuActionControl
                            frameCounterLabel
                        }
                    }

                    Divider().opacity(0.45)

                    hybridAppListBlock
                }
            }
        }
        .animation(MonitorTheme.Motion.standard, value: status)
    }

    private var biosDiscreteNoticeBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            if status.dgpuPowerState == .bootFallback {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(MonitorTheme.Colors.warning)
                    Text("NVRM 未挂载（启动保护回退），壁纸与液体玻璃暂不可用；修复后重启可恢复加速。")
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(MonitorTheme.Colors.warning.opacity(0.11))
                )
            }
            Text("当前处于 BIOS 独显直连（MXDS=2），全部屏幕与渲染由 RTX 5060 直接接管，已停用混合模式的 RTD3 休眠与分流开关。如需切换回双显混合，请在 BIOS 中修改 Graphics Device。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hybridAppListBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
                    Text(status.routingMode == .dgpuOnly ? "原独显名单（切回双显恢复）" : "独显应用名单")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if status.dgpuAppList.isEmpty {
                        Text("当前名单为空，全部应用默认使用核显运行以降低功耗。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 6)], alignment: .leading, spacing: 6) {
                            ForEach(status.dgpuAppList, id: \.self) { appName in
                                HStack(spacing: 4) {
                                    Text(appName)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Button {
                                        onRemoveDgpuApp(appName)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isBusy)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(Color.primary.opacity(0.06))
                                )
                                .transition(.scale(scale: 0.92).combined(with: .opacity))
                            }
                        }
                    }

                    if !quickAddCandidates.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                Text("快捷:")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                ForEach(quickAddCandidates.prefix(4), id: \.self) { candidate in
                                    Button {
                                        onAddDgpuApp(candidate)
                                    } label: {
                                        Label(candidate, systemImage: "plus")
                                            .font(.system(size: 10, weight: .medium))
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(
                                                Capsule().fill(MonitorTheme.Colors.gpu.opacity(0.11))
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isBusy)
                                }
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("输入进程名或 .app（如 Blender）", text: $draftAppName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                        Button("添加") {
                            let name = draftAppName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return }
                            onAddDgpuApp(name)
                            draftAppName = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isBusy || draftAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
        }
    }

    private var statusPillStrip: some View {
        HStack(spacing: 6) {
            if status.biosMode != .unknown {
                StatusPillView(
                    text: status.biosMode.displayName,
                    tint: status.biosMode == .discrete ? MonitorTheme.Colors.power : MonitorTheme.Colors.cpu,
                    showsDot: true
                )
            }
            if status.biosMode != .discrete {
                StatusPillView(
                    text: status.routingMode == .dgpuOnly ? "纯独显" : status.backend.displayName,
                    tint: status.routingMode == .dgpuOnly ? MonitorTheme.Colors.power : backendAccent,
                    showsDot: true
                )
            }
            StatusPillView(text: "5060 \(status.dgpuPowerState.displayName)", tint: dgpuAccent, showsDot: true)
            if status.biosMode != .discrete && status.dgpuPresent {
                StatusPillView(
                    text: status.dgpuHeadless ? "无头卸载" : "外接直出",
                    tint: status.dgpuHeadless ? MonitorTheme.Colors.gpu : MonitorTheme.Colors.power
                )
            }
            if status.biosMode != .discrete && status.routingMode == .dgpuOnly && !status.rtd3Enabled {
                StatusPillView(text: "D0 常驻", tint: MonitorTheme.Colors.power)
            } else if status.biosMode != .discrete && status.rtd3Hooked && status.rtd3OffCount > 0 {
                StatusPillView(text: "休眠 \(status.rtd3OffCount) 次", tint: MonitorTheme.Colors.cpu)
            }
        }
    }

    @ViewBuilder
    private var igpuClockLabel: some View {
        if let mhz = status.igpuCoreMhz, let maxMhz = status.igpuMaxMhz {
            Text("核显 \(mhz)/\(maxMhz) MHz")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var modePickerBlock: some View {
        HStack(spacing: 3) {
            ForEach(GpuRoutingMode.allCases) { mode in
                modeSegmentButton(
                    title: mode.displayName,
                    symbol: mode.symbolName,
                    isSelected: status.routingMode == mode,
                    tint: modeTint(mode)
                ) {
                    guard status.routingMode != mode else { return }
                    onDgpuAction(mode.rawValue, modeToast(mode))
                }
            }
        }
        .padding(2.5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.065))
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    private var xeflipToggle: some View {
        Toggle(isOn: Binding(
            get: { status.xeflipEnabled },
            set: { onToggleXeflip($0) }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text("零拷贝直出")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Text("降低 CPU 拷贝")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isBusy || !status.xegfxLoaded)
    }

    @ViewBuilder
    private var dgpuActionControl: some View {
        if status.dgpuPowerState == .d3cold {
            Button {
                onDgpuAction("wake", "已发送唤醒指令 (D3 → D0)")
            } label: {
                Label("唤醒独显", systemImage: "bolt.fill")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderedProminent)
            .tint(MonitorTheme.Colors.gpu)
            .controlSize(.small)
            .disabled(isBusy || !status.legionHybridArmed)
        } else if status.dgpuPowerState == .off {
            Button {
                onDgpuAction("on", "正在启用 RTX 5060")
            } label: {
                Label("启用独显", systemImage: "power")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderedProminent)
            .tint(MonitorTheme.Colors.gpu)
            .controlSize(.small)
            .disabled(isBusy || !status.legionHybridArmed)
        } else if status.dgpuPowerState == .d0 {
            Label(
                status.routingMode == .dgpuOnly
                    ? "5060 常驻 D0"
                    : (status.dgpuHeadless ? "5060 在线 · 闲置 0W" : "5060 驱动外屏"),
                systemImage: "checkmark.circle.fill"
            )
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(status.routingMode == .dgpuOnly ? MonitorTheme.Colors.power : MonitorTheme.Colors.disk)
        } else if !status.legionHybridArmed {
            Text("LegionHybrid 未加载（重启后生效）")
                .font(.system(size: 10.5))
                .lineLimit(1)
                .foregroundStyle(MonitorTheme.Colors.power)
        }
    }

    private var frameCounterLabel: some View {
        Text("直出 \(status.xeflipFlips) · 拷贝 \(status.igpuIopOk) · 失败 \(status.igpuIopFail)")
            .font(.system(size: 10, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func modeSegmentButton(
        title: String,
        symbol: String,
        isSelected: Bool,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimation(MonitorTheme.Motion.snappy) {
                action()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.82))
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tint)
                        .matchedGeometryEffect(id: "gpuBootMode", in: gpuBootModeNS)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}
