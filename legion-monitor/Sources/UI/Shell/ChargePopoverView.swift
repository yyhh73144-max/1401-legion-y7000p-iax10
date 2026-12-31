import SwiftUI

private struct PopoverContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct ChargePopoverView: View {
    @ObservedObject var charge: ChargeViewModel
    @ObservedObject var monitor: MonitorStore
    @ObservedObject var layout: LayoutViewModel
    @ObservedObject var processVM: ProcessViewModel
    var maxPanelHeight: CGFloat = 680
    var onHeightChanged: ((CGFloat) -> Void)? = nil
    let onOpenMainWindow: () -> Void
    let onQuit: () -> Void

    @State private var isEditingWidgets = false
    @State private var measuredListHeight: CGFloat = 340

    private var accentColor: Color {
        MonitorTheme.chargeAccent(for: charge.activeMode)
    }

    private var maxScrollHeight: CGFloat {
        // 预留头部、按钮、底部栏与外边距高度，保证整个面板永远落在菜单栏以下且不溢出屏幕底部。
        let chromeAllowance: CGFloat = (charge.errorMessage ?? monitor.lastError) != nil ? 210 : 162
        return max(160, maxPanelHeight - chromeAllowance)
    }

    private var effectiveScrollHeight: CGFloat {
        min(max(measuredListHeight, 80), maxScrollHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if let errorMessage = charge.errorMessage ?? monitor.lastError {
                errorBanner(errorMessage)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let toast = monitor.statusToast {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(MonitorTheme.Colors.disk)
                    Text(toast)
                        .font(.system(size: 10.5))
                        .lineLimit(2)
                    Spacer(minLength: 2)
                    Button {
                        monitor.dismissToast()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MonitorTheme.Colors.disk.opacity(0.12))
                )
                .transition(.opacity.combined(with: .offset(y: -4)))
            }

            ScrollView(.vertical, showsIndicators: measuredListHeight > maxScrollHeight) {
                VStack(alignment: .leading, spacing: 10) {
                    if isEditingWidgets {
                        PopoverWidgetEditorView(layout: layout)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                    }

                    ForEach(layout.config.popoverWidgets) { widget in
                        PopoverWidgetContent(
                            widget: widget,
                            charge: charge,
                            monitor: monitor,
                            processVM: processVM,
                            onSwitchMode: { mode in
                                monitor.applyEcMode(mode)
                            },
                            onEnablePasswordless: {
                                monitor.installPasswordlessHelper()
                            }
                        )
                    }
                }
                .padding(.vertical, 1)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: PopoverContentHeightKey.self, value: geo.size.height)
                    }
                )
            }
            .frame(height: effectiveScrollHeight)
            .onPreferenceChange(PopoverContentHeightKey.self) { newHeight in
                guard newHeight > 10 else { return }
                measuredListHeight = newHeight
                onHeightChanged?(estimatedTotalHeight(scrollHeight: min(newHeight, maxScrollHeight)))
            }

            openTaskManagerButton

            Divider()
                .opacity(0.55)

            footerSection
        }
        .padding(16)
        .frame(width: 344)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onChange(of: geo.size.height) { _, total in
                        guard total > 120 else { return }
                        onHeightChanged?(total)
                    }
                    .onAppear {
                        guard geo.size.height > 120 else { return }
                        onHeightChanged?(geo.size.height)
                    }
            }
        )
        .animation(MonitorTheme.Motion.standard, value: isEditingWidgets)
        .animation(MonitorTheme.Motion.standard, value: layout.config.popoverWidgets)
        .animation(MonitorTheme.Motion.snappy, value: monitor.statusToast)
        .onAppear {
            monitor.refreshHelperStatus()
            if layout.config.popoverWidgets.contains(where: { $0.kind == .topProcesses }) {
                processVM.refresh()
            }
        }
    }

    private func estimatedTotalHeight(scrollHeight: CGFloat) -> CGFloat {
        let extraError: CGFloat = (charge.errorMessage ?? monitor.lastError) != nil ? 46 : 0
        let extraToast: CGFloat = monitor.statusToast != nil ? 36 : 0
        return 16 + 34 + 12 + extraError + extraToast + scrollHeight + 12 + 34 + 12 + 1 + 12 + 22 + 16
    }

    private var headerSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg.rectangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accentColor)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 0) {
                Text("LegionMonitor")
                    .font(.system(size: 13, weight: .semibold))
                if let snap = monitor.latest {
                    let gpuPart: String = {
                        if let temp = snap.gpu.temperatureC {
                            return "GPU \(Formatters.tempC(temp))"
                        }
                        if let mhz = snap.gpu.hybrid?.igpuCoreMhz {
                            return "iGPU \(mhz)MHz"
                        }
                        return "GPU --"
                    }()
                    Text(String(format: "CPU %.0f%% · %@", snap.cpu.totalUsage, gpuPart))
                        .font(.system(size: 9.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)

            Button {
                withAnimation(MonitorTheme.Motion.standard) {
                    isEditingWidgets.toggle()
                }
            } label: {
                Label(isEditingWidgets ? "完成" : "组件", systemImage: isEditingWidgets ? "checkmark.circle.fill" : "square.grid.2x2")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .tint(isEditingWidgets ? MonitorTheme.Colors.batteryConservation : MonitorTheme.Colors.cpu)
            .controlSize(.mini)
            .help("添加、移除、排序或切换组件精简/详细样式")
        }
    }

    private var openTaskManagerButton: some View {
        Button(action: onOpenMainWindow) {
            HStack(spacing: 6) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 12, weight: .semibold))
                Text("打开任务管理器")
                    .font(.system(size: 12, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 10.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            Button {
                charge.dismissError()
                monitor.clearError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.14))
        )
    }

    private var footerSection: some View {
        HStack(spacing: 12) {
            Toggle(
                isOn: Binding(
                    get: { charge.launchAtLogin },
                    set: { charge.setLaunchAtLogin($0) }
                )
            ) {
                Text("开机自启")
                    .font(.system(size: 11))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help(charge.loginStatusHint)

            Spacer(minLength: 4)

            Button {
                charge.refresh(forceECUpdate: true)
                monitor.refreshNow()
                monitor.refreshHelperStatus()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("立即刷新 EC 与系统遥测")

            Divider()
                .frame(height: 12)
                .opacity(0.5)

            Button("退出", action: onQuit)
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}
