import SwiftUI

struct LayoutSettingsPopover: View {
    @ObservedObject var layout: LayoutViewModel
    @ObservedObject var monitor: MonitorStore
    let onCreateCustomTab: () -> Void

    @State private var confirmReset = false

    private static let refreshChoices: [Double] = [0.5, 1.0, 2.0, 5.0]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("界面与布局设置")
                .font(.system(size: 13.5, weight: .semibold))

            VStack(alignment: .leading, spacing: 8) {
                Text("导航模式")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker(
                    "导航模式",
                    selection: Binding(
                        get: { layout.config.navigationMode },
                        set: { mode in
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                layout.setNavigationMode(mode)
                            }
                        }
                    )
                ) {
                    ForEach(NavigationMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbolName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            HStack {
                Text("主题外观")
                    .font(.system(size: 12))
                Spacer()
                Picker(
                    "主题",
                    selection: Binding(
                        get: { layout.config.theme },
                        set: { theme in
                            withAnimation(.easeInOut(duration: 0.22)) {
                                layout.setTheme(theme)
                            }
                        }
                    )
                ) {
                    ForEach(ThemePreference.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .labelsHidden()
                .frame(width: 112)
            }

            HStack {
                Text("刷新频率")
                    .font(.system(size: 12))
                Spacer()
                Picker(
                    "刷新频率",
                    selection: Binding(
                        get: { layout.config.refreshIntervalSeconds },
                        set: { layout.setRefreshInterval($0) }
                    )
                ) {
                    ForEach(Self.refreshChoices, id: \.self) { interval in
                        Text(intervalLabel(interval)).tag(interval)
                    }
                }
                .labelsHidden()
                .frame(width: 112)
            }

            Toggle(
                isOn: Binding(
                    get: { layout.config.showMenuBarPercent },
                    set: { layout.setShowMenuBarPercent($0) }
                )
            ) {
                Text("菜单栏显示电池百分比")
                    .font(.system(size: 12))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            VStack(alignment: .leading, spacing: 6) {
                Text("菜单栏信息显示（可多选）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                ForEach(MenuBarItemKind.allCases) { item in
                    let isEnabled = layout.config.menuBarItems.contains(item)
                    let isLastOne = isEnabled && layout.config.menuBarItems.count <= 1
                    Toggle(
                        isOn: Binding(
                            get: { isEnabled },
                            set: { _ in
                                withAnimation(MonitorTheme.Motion.snappy) {
                                    layout.toggleMenuBarItem(item)
                                }
                            }
                        )
                    ) {
                        Label(item.title, systemImage: item.symbolName)
                            .font(.system(size: 11.5))
                    }
                    .toggleStyle(.checkbox)
                    .disabled(isLastOne)
                }
            }

            Divider()
                .opacity(0.6)

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("免密切换权限")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    StatusPillView(
                        text: monitor.isPasswordlessHelperInstalled ? "已启用" : "未启用",
                        tint: monitor.isPasswordlessHelperInstalled ? MonitorTheme.Colors.disk : .secondary,
                        showsDot: true
                    )
                }
                Text("通过白名单脚本 /usr/local/libexec/legion-ctl 仅授权性能模式、EPP、调度与功耗墙开关。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    if monitor.isPasswordlessHelperInstalled {
                        Button("移除免密权限", role: .destructive) {
                            monitor.removePasswordlessHelper()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("启用免密（授权一次）") {
                            monitor.installPasswordlessHelper()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Spacer()
                }
            }

            Divider()
                .opacity(0.6)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("内置标签显隐")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        onCreateCustomTab()
                    } label: {
                        Label("新建分组", systemImage: "plus")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                }

                ForEach(layout.config.builtinTabOrder) { page in
                    let isHidden = layout.config.hiddenBuiltinTabs.contains(page)
                    let isLastVisible = !isHidden && layout.visibleBuiltinTabs.count <= 1
                    Toggle(
                        isOn: Binding(
                            get: { !isHidden },
                            set: { _ in
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    layout.toggleTabVisibility(page)
                                }
                            }
                        )
                    ) {
                        Label(page.title, systemImage: page.symbolName)
                            .font(.system(size: 12))
                    }
                    .toggleStyle(.checkbox)
                    .disabled(isLastVisible)
                }
            }

            Divider()
                .opacity(0.6)

            HStack {
                if confirmReset {
                    Text("确认重置全部布局与分组？")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("取消") {
                        withAnimation(.easeOut(duration: 0.16)) {
                            confirmReset = false
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    Button("重置") {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            layout.resetToDefault()
                            confirmReset = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                } else {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            confirmReset = true
                        }
                    } label: {
                        Label("重置默认布局", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                }
            }
        }
        .padding(16)
        .frame(width: 306)
        .onAppear {
            monitor.refreshHelperStatus()
        }
    }

    private func intervalLabel(_ seconds: Double) -> String {
        seconds < 1 ? String(format: "%.1fs", seconds) : String(format: "%.0fs", seconds)
    }
}
