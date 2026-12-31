import SwiftUI

struct CustomTabGroupSheet: View {
    let title: String
    let confirmLabel: String
    @State var name: String
    @State var symbolName: String
    let onConfirm: (String, String) -> Void
    let onCancel: () -> Void

    private static let symbolChoices = [
        "rectangle.grid.2x2",
        "flame.fill",
        "cpu.fill",
        "gauge.with.dots.needle.67percent",
        "bolt.fill",
        "memorychip.fill",
        "internaldrive.fill",
        "network",
        "thermometer.medium",
        "gamecontroller.fill",
        "hammer.fill",
        "chart.xyaxis.line",
    ]

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text("分组名称")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("例如：开发负载 / 散热监控", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitIfValid()
                    }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("图标")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(Self.symbolChoices, id: \.self) { symbol in
                        let selected = symbol == symbolName
                        Button {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.78)) {
                                symbolName = symbol
                            }
                        } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 34, height: 34)
                                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? Color.accentColor : Color.primary.opacity(0.07))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) {
                    submitIfValid()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func submitIfValid() {
        guard !trimmedName.isEmpty else { return }
        onConfirm(trimmedName, symbolName)
    }
}
