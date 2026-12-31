import AppKit
import SwiftUI

/// 菜单栏常驻项个性化配置面板：支持全局独立/合并模式、每项开关、排序、样式、配色、标签、数值与实时预览。
struct MenuBarSettingsSection: View {
    @ObservedObject var layout: LayoutViewModel
    @ObservedObject var monitor: MonitorStore
    var compact: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedKind: MenuBarItemKind?

    private var configs: [MenuBarItemConfig] {
        layout.config.menuBarItemConfigs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("菜单栏显示")
                    .font(.system(size: compact ? 12 : 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("恢复默认") {
                    withAnimation(MonitorTheme.Motion.standard) {
                        layout.resetMenuBarItems()
                    }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 10.5))
                .foregroundStyle(MonitorTheme.Colors.cpu)
            }

            Toggle(isOn: Binding(
                get: { layout.config.separateMenuBarItems },
                set: { val in
                    withAnimation(MonitorTheme.Motion.snappy) {
                        layout.setSeparateMenuBarItems(val)
                    }
                }
            )) {
                Text("拆分独立间距（支持 ⌘ 拖拽）")
                    .font(.system(size: 11.5))
                    .lineLimit(1)
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle(isOn: Binding(
                get: { layout.config.showMenuBarPercent },
                set: { val in
                    withAnimation(MonitorTheme.Motion.snappy) {
                        layout.setShowMenuBarPercent(val)
                    }
                }
            )) {
                Text("显示电池百分比")
                    .font(.system(size: 11.5))
                    .lineLimit(1)
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            VStack(spacing: 6) {
                ForEach(Array(configs.enumerated()), id: \.element.id) { index, item in
                    itemRow(index: index, config: item)
                }
            }
        }
    }

    private func itemRow(index: Int, config: MenuBarItemConfig) -> some View {
        let isExpanded = expandedKind == config.kind
        let enabledCount = configs.filter(\.enabled).count
        let isLastEnabled = config.enabled && enabledCount <= 1

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Toggle("", isOn: Binding(
                    get: { config.enabled },
                    set: { _ in
                        withAnimation(MonitorTheme.Motion.snappy) {
                            layout.toggleMenuBarItem(config.kind)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(isLastEnabled)

                Image(systemName: config.kind.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(config.enabled ? MonitorTheme.Colors.cpu : .secondary)
                    .frame(width: 15)

                Text(config.kind.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                if let preview = previewImage(for: config) {
                    Image(nsImage: preview)
                        .interpolation(.high)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(colorScheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.06))
                        )
                        .opacity(config.enabled ? 1.0 : 0.45)
                }

                Button {
                    withAnimation(MonitorTheme.Motion.snappy) {
                        layout.moveMenuBarItem(config.kind, offset: -1)
                    }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(index == 0)

                Button {
                    withAnimation(MonitorTheme.Motion.snappy) {
                        layout.moveMenuBarItem(config.kind, offset: 1)
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(index == configs.count - 1)

                Button {
                    withAnimation(MonitorTheme.Motion.standard) {
                        expandedKind = isExpanded ? nil : config.kind
                    }
                } label: {
                    Image(systemName: isExpanded ? "slider.horizontal.2.square.on.square" : "slider.horizontal.3")
                        .font(.system(size: 11))
                        .foregroundStyle(isExpanded ? MonitorTheme.Colors.cpu : .secondary)
                }
                .buttonStyle(.plain)
                .help("个性化样式")
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if config.kind != .battery && config.kind != .sensors {
                        HStack(spacing: 6) {
                            Text("样式")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .leading)
                            ForEach(MenuBarWidgetStyle.allCases) { style in
                                optionPill(
                                    title: style.label,
                                    selected: config.style == style
                                ) {
                                    layout.updateMenuBarItemConfig(config.kind) { $0.style = style }
                                }
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        Text("配色")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, alignment: .leading)
                        ForEach(MenuBarAccentMode.allCases) { mode in
                            optionPill(
                                title: mode.label,
                                selected: config.accentMode == mode
                            ) {
                                layout.updateMenuBarItemConfig(config.kind) { $0.accentMode = mode }
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 10) {
                        if config.kind != .battery {
                            Toggle("标签", isOn: Binding(
                                get: { config.showLabel },
                                set: { v in layout.updateMenuBarItemConfig(config.kind) { $0.showLabel = v } }
                            ))
                            .toggleStyle(.checkbox)
                            .font(.system(size: 10.5))
                        }

                        Toggle("数值", isOn: Binding(
                            get: { config.showValue },
                            set: { v in layout.updateMenuBarItemConfig(config.kind) { $0.showValue = v } }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10.5))

                        Toggle(config.kind.secondaryMetricHint, isOn: Binding(
                            get: { config.showSecondaryMetric },
                            set: { v in layout.updateMenuBarItemConfig(config.kind) { $0.showSecondaryMetric = v } }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10.5))
                        .lineLimit(1)
                    }

                    if config.style == .sparkline && config.kind != .battery && config.kind != .sensors {
                        HStack(spacing: 6) {
                            Text("点数")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, alignment: .leading)
                            ForEach([12, 24, 36, 48], id: \.self) { count in
                                optionPill(
                                    title: "\(count)",
                                    selected: config.historyPoints == count
                                ) {
                                    layout.updateMenuBarItemConfig(config.kind) { $0.historyPoints = count }
                                }
                            }
                        }
                    }
                }
                .padding(.top, 2)
                .padding(.leading, 22)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isExpanded ? MonitorTheme.Colors.cpu.opacity(0.08) : MonitorTheme.Colors.subtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isExpanded ? MonitorTheme.Colors.cpu.opacity(0.28) : MonitorTheme.Colors.hairline, lineWidth: 0.5)
                )
        )
    }

    private func optionPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(MonitorTheme.Motion.snappy) {
                action()
            }
        } label: {
            Text(title)
                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .foregroundStyle(selected ? .white : .primary.opacity(0.82))
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? MonitorTheme.Colors.cpu : Color.primary.opacity(0.07))
                )
        }
        .buttonStyle(.plain)
    }

    private func previewImage(for config: MenuBarItemConfig) -> NSImage? {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua) ?? NSApp.effectiveAppearance
        return StatusBarWidgetRenderer.renderItemImage(
            config: config,
            showBatteryPercent: layout.config.showMenuBarPercent,
            battery: monitor.latest?.battery,
            latest: monitor.latest,
            history: monitor.history,
            appearance: appearance
        )
    }
}
