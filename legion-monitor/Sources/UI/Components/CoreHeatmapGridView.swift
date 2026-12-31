import SwiftUI

/// 20 核实时柱图改用轻量 Canvas，避免每拍并发 21 个 Swift Charts / RenderBox 动画插值。
struct CoreHeatmapGridView: View {
    let cores: [CpuCoreUsage]
    var compact: Bool = false

    private var gridColumns: [GridItem] {
        let count = compact ? 5 : 10
        return Array(repeating: GridItem(.flexible(minimum: 28), spacing: 5), count: count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !cores.isEmpty {
                coreBarCanvas
                    .frame(height: compact ? 62 : 96)

                LazyVGrid(columns: gridColumns, spacing: 5) {
                    ForEach(cores) { core in
                        coreTile(core)
                    }
                }

                HStack(spacing: 12) {
                    legendChip(color: MonitorTheme.Colors.pCore, label: "P 核 / 调度偏好")
                    legendChip(color: MonitorTheme.Colors.eCore, label: "E 核 / 能效提示")
                    Spacer(minLength: 0)
                    Text("共 \(cores.count) 核")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("正在采集核心负载…")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 88)
            }
        }
    }

    private var coreBarCanvas: some View {
        let leftAxis: CGFloat = compact ? 0 : 30
        return GeometryReader { geo in
            let plotRect = CGRect(x: leftAxis, y: 2, width: max(1, geo.size.width - leftAxis), height: max(1, geo.size.height - 4))
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    let dash = StrokeStyle(lineWidth: 0.5, dash: [3, 3])
                    for pct in [0.0, 0.5, 1.0] {
                        let y = plotRect.maxY - CGFloat(pct) * plotRect.height
                        var grid = Path()
                        grid.move(to: CGPoint(x: plotRect.minX, y: y))
                        grid.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                        ctx.stroke(grid, with: .color(MonitorTheme.Colors.gridLine), style: dash)
                    }

                    let count = max(cores.count, 1)
                    let gap: CGFloat = compact ? 3 : 4
                    let barWidth = max(2, (plotRect.width - gap * CGFloat(count - 1)) / CGFloat(count))

                    for (idx, core) in cores.enumerated() {
                        let ratio = CGFloat(min(max(core.total / 100.0, 0), 1))
                        let barHeight = max(2, plotRect.height * ratio)
                        let x = plotRect.minX + CGFloat(idx) * (barWidth + gap)
                        let rect = CGRect(x: x, y: plotRect.maxY - barHeight, width: barWidth, height: barHeight)
                        let path = Path(roundedRect: rect, cornerRadius: 3)
                        let base = coreColor(for: core)
                        ctx.fill(
                            path,
                            with: .linearGradient(
                                Gradient(colors: [base, base.opacity(0.55)]),
                                startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                            )
                        )
                    }
                }

                if !compact {
                    ForEach([0, 50, 100], id: \.self) { val in
                        let y = plotRect.maxY - CGFloat(val) / 100.0 * plotRect.height
                        Text("\(val)%")
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: leftAxis - 4, alignment: .trailing)
                            .position(x: (leftAxis - 4) * 0.5, y: min(max(y, 6), plotRect.maxY - 6))
                    }
                }
            }
        }
    }

    private func coreTile(_ core: CpuCoreUsage) -> some View {
        let tint = coreColor(for: core)
        let ratio = min(max(core.total / 100.0, 0), 1)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Text("\(core.id)")
                    .font(.system(size: 9, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if core.isFavoured {
                    Text("P")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(MonitorTheme.Colors.pCore)
                } else if core.isEfficiencyHint {
                    Text("E")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(MonitorTheme.Colors.eCore)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(String(format: "%.0f%%", core.total))
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                if !compact, let mhz = core.clockMhz {
                    Spacer(minLength: 0)
                    Text(String(format: "%.1fG", Double(mhz) / 1000.0))
                        .font(.system(size: 8.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(tint.opacity(0.14))
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: max(2, geo.size.width * ratio))
                }
            }
            .frame(height: 3)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(0.05 + ratio * 0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(tint.opacity(core.isFavoured ? 0.34 : 0.14), lineWidth: 0.6)
                )
        )
    }

    private func coreColor(for core: CpuCoreUsage) -> Color {
        if core.total >= 85 { return MonitorTheme.Colors.danger }
        if core.isFavoured { return MonitorTheme.Colors.pCore }
        if core.isEfficiencyHint { return MonitorTheme.Colors.eCore }
        return MonitorTheme.Colors.cpu
    }

    private func legendChip(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }
}
