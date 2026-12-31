import SwiftUI

struct StatusPillView: View {
    let text: String
    var symbolName: String? = nil
    var tint: Color = .secondary
    var showsDot: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if showsDot {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
            } else if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
            }

            Text(text)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .fixedSize(horizontal: true, vertical: false)
        .background(
            Capsule(style: .continuous)
                .fill(tint.opacity(0.12))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(tint.opacity(0.24), lineWidth: 0.6)
                )
        )
        .animation(MonitorTheme.Motion.snappy, value: text)
        .animation(MonitorTheme.Motion.snappy, value: tint)
    }
}
