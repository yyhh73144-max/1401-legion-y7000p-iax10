import SwiftUI

struct ToastBannerView: View {
    let message: String
    var isError: Bool = false
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        let tint = isError ? MonitorTheme.Colors.danger : MonitorTheme.Colors.cpu

        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)

            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(3)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 0.8)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 12, x: 0, y: 4)
        )
        .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.94)))
    }
}
