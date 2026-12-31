import SwiftUI

struct PopoverWidgetEditorView: View {
    @ObservedObject var layout: LayoutViewModel

    private var widgets: [PopoverWidgetConfig] {
        layout.config.popoverWidgets
    }

    private var availableKinds: [PopoverWidgetKind] {
        let added = Set(widgets.map(\.kind))
        return PopoverWidgetKind.allCases.filter { !added.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已启用的组件")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认") {
                    withAnimation(MonitorTheme.Motion.standard) {
                        layout.resetPopoverWidgets()
                    }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 10.5))
                .foregroundStyle(MonitorTheme.Colors.cpu)
            }

            if widgets.isEmpty {
                Text("暂无组件，请从下方点击添加")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 5) {
                    ForEach(Array(widgets.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 6) {
                            Image(systemName: item.kind.symbolName)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(MonitorTheme.Colors.cpu)
                                .frame(width: 16)
                            Text(item.kind.title)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)

                            Button {
                                layout.togglePopoverWidgetStyle(id: item.id)
                            } label: {
                                Text(item.style.label)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(item.style == .detailed ? .white : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(item.style == .detailed ? MonitorTheme.Colors.cpu : Color.primary.opacity(0.08))
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("在精简 / 详细样式之间切换")

                            Button {
                                layout.movePopoverWidget(id: item.id, offset: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                            .disabled(index == 0)

                            Button {
                                layout.movePopoverWidget(id: item.id, offset: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                            .disabled(index == widgets.count - 1)

                            Button {
                                layout.removePopoverWidget(id: item.id)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MonitorTheme.Colors.danger.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(MonitorTheme.Colors.subtleSurface)
                        )
                    }
                }
            }

            Divider().opacity(0.5)

            if availableKinds.isEmpty {
                Text("已添加全部可用组件")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 2)
            } else {
                Text("添加组件")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(availableKinds) { kind in
                        Button {
                            withAnimation(MonitorTheme.Motion.standard) {
                                layout.addPopoverWidget(kind: kind)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(MonitorTheme.Colors.cpu)
                                Text(kind.title)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(MonitorTheme.Colors.subtleSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(MonitorTheme.Colors.hairline, lineWidth: 0.5)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(MonitorTheme.Colors.cardFill.opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(MonitorTheme.Colors.cpu.opacity(0.32), lineWidth: 0.8)
                )
        )
    }
}
