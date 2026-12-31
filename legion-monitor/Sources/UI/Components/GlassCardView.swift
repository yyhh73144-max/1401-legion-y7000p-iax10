import SwiftUI

struct GlassCardView<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var symbolName: String? = nil
    var accent: Color = MonitorTheme.Colors.cpu
    var isEditing: Bool = false
    var isHidden: Bool = false
    var isDropTargeted: Bool = false
    var currentSpan: DashboardCardSpan? = nil
    var onSpanChange: ((DashboardCardSpan) -> Void)? = nil
    var onToggleHide: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content

    @Namespace private var spanNamespace
    @State private var isHovered: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .opacity(isHidden ? 0.42 : 1.0)
        }
        .padding(MonitorTheme.Metrics.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: MonitorTheme.Metrics.cardCornerRadius, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: MonitorTheme.Metrics.cardCornerRadius, style: .continuous)
                        .fill(MonitorTheme.Colors.cardFill.opacity(isHovered ? 0.48 : 0.28))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MonitorTheme.Metrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(
                            borderColor,
                            style: StrokeStyle(
                                lineWidth: isDropTargeted ? 1.6 : 0.55,
                                dash: isEditing && !isDropTargeted ? [4, 3] : []
                            )
                        )
                )
                .shadow(
                    color: isDropTargeted ? accent.opacity(0.22) : Color.black.opacity(isHovered ? 0.07 : 0.03),
                    radius: isDropTargeted ? 14 : 10,
                    x: 0,
                    y: isHovered ? 4 : 2
                )
        )
        .scaleEffect(isDropTargeted ? 1.012 : 1.0)
        .onHover { hovering in
            withAnimation(MonitorTheme.Motion.snappy) {
                isHovered = hovering
            }
        }
        .animation(MonitorTheme.Motion.standard, value: isEditing)
        .animation(MonitorTheme.Motion.snappy, value: isDropTargeted)
        .animation(MonitorTheme.Motion.snappy, value: isHidden)
    }

    private var borderColor: Color {
        if isDropTargeted { return accent }
        if isEditing { return accent.opacity(0.55) }
        return isHovered ? MonitorTheme.Colors.hairlineStrong : MonitorTheme.Colors.hairline
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            if isEditing {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MonitorTheme.Colors.subtleSurface)
                    )
                    .help("拖拽以调整顺序")
                    .transition(.scale.combined(with: .opacity))
            }

            if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(accent.opacity(0.11))
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isEditing {
                editControls
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private var editControls: some View {
        HStack(spacing: 5) {
            if let currentSpan, let onSpanChange {
                HStack(spacing: 2) {
                    ForEach(DashboardCardSpan.allCases) { span in
                        Button {
                            withAnimation(MonitorTheme.Motion.snappy) {
                                onSpanChange(span)
                            }
                        } label: {
                            Text(span.label)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(currentSpan == span ? .white : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background {
                                    if currentSpan == span {
                                        Capsule(style: .continuous)
                                            .fill(accent)
                                            .matchedGeometryEffect(id: "span-pill", in: spanNamespace)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    Capsule(style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                )
            }

            if let onToggleHide {
                Button(action: onToggleHide) {
                    Image(systemName: isHidden ? "eye.slash.fill" : "eye.fill")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(isHidden ? MonitorTheme.Colors.warning : .secondary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(MonitorTheme.Colors.subtleSurface))
                }
                .buttonStyle(.plain)
                .help(isHidden ? "显示卡片" : "隐藏卡片")
            }

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(MonitorTheme.Colors.danger)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(MonitorTheme.Colors.danger.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .help("移除卡片")
            }
        }
    }
}
