import SwiftUI

struct SegmentedPillPicker<Option: Identifiable & Hashable>: View {
    let options: [Option]
    let selection: Option
    let label: (Option) -> String
    var symbol: ((Option) -> String)? = nil
    var tint: (Option) -> Color = { _ in MonitorTheme.Colors.cpu }
    var compact: Bool = false
    let onSelect: (Option) -> Void

    @Namespace private var pillNamespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                let accent = tint(option)

                Button {
                    withAnimation(MonitorTheme.Motion.snappy) {
                        onSelect(option)
                    }
                } label: {
                    HStack(spacing: 4) {
                        if let symbolName = symbol?(option) {
                            Image(systemName: symbolName)
                                .font(.system(size: compact ? 10 : 11, weight: .semibold))
                        }
                        Text(label(option))
                            .font(.system(size: compact ? 11 : 11.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .padding(.horizontal, compact ? 9 : 11)
                    .padding(.vertical, compact ? 4 : 5.5)
                    .fixedSize(horizontal: true, vertical: false)
                    .background {
                        if isSelected {
                            Capsule(style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [accent, accent.opacity(0.84)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .shadow(color: accent.opacity(0.28), radius: 6, x: 0, y: 2)
                                .matchedGeometryEffect(id: "active-capsule", in: pillNamespace)
                        }
                    }
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule(style: .continuous)
                .fill(MonitorTheme.Colors.subtleSurface)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(MonitorTheme.Colors.hairline, lineWidth: 0.6)
                )
        )
    }
}
