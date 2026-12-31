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
        case .off: return .secondary
        case .unknown: return MonitorTheme.Colors.power
        }
    }

    private var quickAddCandidates: [String] {
        Self.suggestedDgpuApps.filter { !status.dgpuAppList.contains($0) }
    }

    var body: some View {
        GlassCardView(
            title: "核显 / 独显切换与分流",
            subtitle: "控制 Intel Xe-LPG 主显、RTX 5060 按需 RTD3 0W 唤醒与单应用独显名单",
            symbolName: "rectangle.2.swap",
            accent: backendAccent
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    StatusPillView(text: status.backend.displayName, tint: backendAccent, showsDot: true)
                    StatusPillView(text: "RTX 5060: \(status.dgpuPowerState.displayName)", tint: dgpuAccent, showsDot: true)
                    if status.dgpuPresent {
                        StatusPillView(
                            text: status.dgpuHeadless ? "无头卸载" : "外接直出",
                            tint: status.dgpuHeadless ? MonitorTheme.Colors.gpu : MonitorTheme.Colors.power
                        )
                    }
                    if status.rtd3Hooked && status.rtd3OffCount > 0 {
                        StatusPillView(text: "RTD3 休眠 \(status.rtd3OffCount) 次", tint: MonitorTheme.Colors.cpu)
                    }
                    Spacer(minLength: 8)
                    if let mhz = status.igpuCoreMhz, let maxMhz = status.igpuMaxMhz {
                        Text("核显 \(mhz) / \(maxMhz) MHz")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("启动供电策略")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 3) {
                            modeSegmentButton(
                                title: "纯核显省电",
                                symbol: "leaf.fill",
                                isSelected: !status.bootAutoDgpuEnabled,
                                tint: MonitorTheme.Colors.cpu
                            ) {
                                guard status.bootAutoDgpuEnabled else { return }
                                onDgpuAction("auto-off", "已切换为纯核显省电启动（下次生效）")
                            }
                            modeSegmentButton(
                                title: "双显混合 (RTD3 0W)",
                                symbol: "bolt.horizontal.fill",
                                isSelected: status.bootAutoDgpuEnabled,
                                tint: MonitorTheme.Colors.gpu
                            ) {
                                guard !status.bootAutoDgpuEnabled else { return }
                                onDgpuAction("auto-on", "已开启双显混合按需唤醒（RTD3 0W）")
                            }
                        }
                        .padding(2.5)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(0.065))
                        )
                    }

                    Spacer(minLength: 8)

                    Toggle(isOn: Binding(
                        get: { status.xeflipEnabled },
                        set: { onToggleXeflip($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("核显零拷贝直出 (xeflip)")
                                .font(.system(size: 11.5, weight: .medium))
                            Text("减少逐帧 CPU 拷贝")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(isBusy || !status.xegfxLoaded)
                }

                HStack(spacing: 10) {
                    if status.dgpuPowerState == .d3cold {
                        Button {
                            onDgpuAction("wake", "已发送 RTX 5060 唤醒指令 (D3cold → D0)")
                        } label: {
                            Label("立即唤醒独显 (D0)", systemImage: "bolt.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MonitorTheme.Colors.gpu)
                        .controlSize(.small)
                        .disabled(isBusy || !status.legionHybridArmed)
                    } else if status.dgpuPowerState == .off {
                        Button {
                            onDgpuAction("on", "正在上电并枚举 RTX 5060")
                        } label: {
                            Label("热上电启用 RTX 5060", systemImage: "power")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MonitorTheme.Colors.gpu)
                        .controlSize(.small)
                        .disabled(isBusy || !status.legionHybridArmed)
                    } else if status.dgpuPowerState == .d0 {
                        Label(
                            status.dgpuHeadless
                                ? "RTX 5060 在线就绪 · 无独显负载时自动回归 0W 休眠"
                                : "RTX 5060 正在驱动外接显示器",
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MonitorTheme.Colors.disk)
                    } else if !status.legionHybridArmed {
                        Text("LegionHybrid 未加载（需重启生效后可热切换 RTX 5060 供电）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(MonitorTheme.Colors.power)
                    }

                    Spacer(minLength: 8)

                    Text("直出 \(status.xeflipFlips) · 拷贝 \(status.igpuIopOk) · 失败 \(status.igpuIopFail)")
                        .font(.system(size: 10, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 8) {
                    Text("按应用强制独显名单 (nvmtl-dgpu.txt)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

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
                        HStack(spacing: 6) {
                            Text("快捷添加:")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            ForEach(quickAddCandidates.prefix(4), id: \.self) { candidate in
                                Button {
                                    onAddDgpuApp(candidate)
                                } label: {
                                    Label(candidate, systemImage: "plus")
                                        .font(.system(size: 10, weight: .medium))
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
        }
        .animation(MonitorTheme.Motion.standard, value: status)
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
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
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
