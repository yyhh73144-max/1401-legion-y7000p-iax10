import SwiftUI

/// 高频实时曲线图采用原生 Canvas 绘制（保留悬停十字标尺与气泡提示），避免 Swift Charts 在 240Hz 下每拍触发 RenderBox 整图插值。
struct SparklineChartView: View {
    let series: [ChartSeries]
    var yDomain: ClosedRange<Double>? = nil
    var showsAxes: Bool = false
    var showsLegend: Bool = false
    var showsGrid: Bool = true
    var enableScrub: Bool = false
    var valueFormatter: ((Double) -> String)? = nil

    @State private var hoverRatio: CGFloat?

    private var computedDomain: ClosedRange<Double> {
        if let yDomain { return yDomain }
        var maxVal = 0.0
        for item in series {
            for point in item.points where point.value > maxVal {
                maxVal = point.value
            }
        }
        return 0...max(maxVal * 1.15, 1.0)
    }

    private var timeBounds: (min: TimeInterval, max: TimeInterval)? {
        var minT = Double.greatestFiniteMagnitude
        var maxT = -Double.greatestFiniteMagnitude
        for item in series {
            for point in item.points {
                let t = point.date.timeIntervalSince1970
                if t < minT { minT = t }
                if t > maxT { maxT = t }
            }
        }
        guard minT <= maxT, minT < Double.greatestFiniteMagnitude else { return nil }
        return (minT, maxT == minT ? minT + 1.0 : maxT)
    }

    private var hoveredSnapshot: (date: Date, entries: [(series: ChartSeries, point: ChartSeriesPoint)])? {
        guard enableScrub, let hoverRatio, let bounds = timeBounds else { return nil }
        let targetTs = bounds.min + (bounds.max - bounds.min) * Double(min(max(hoverRatio, 0), 1))
        let targetDate = Date(timeIntervalSince1970: targetTs)
        let entries: [(series: ChartSeries, point: ChartSeriesPoint)] = series.compactMap { line in
            guard let nearest = line.points.min(by: {
                abs($0.date.timeIntervalSince(targetDate)) < abs($1.date.timeIntervalSince(targetDate))
            }) else { return nil }
            return (line, nearest)
        }
        guard let anchor = entries.first?.point.date else { return nil }
        return (anchor, entries)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsLegend && series.count > 1 {
                HStack(spacing: 12) {
                    ForEach(series) { item in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(item.color)
                                .frame(width: 10, height: 3)
                            Text(item.label)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                            if let last = item.points.last {
                                Text(formatValue(last.value))
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            if series.allSatisfy({ $0.points.isEmpty }) {
                ZStack {
                    RoundedRectangle(cornerRadius: MonitorTheme.Metrics.innerCornerRadius, style: .continuous)
                        .fill(MonitorTheme.Colors.subtleSurface)
                    Text("等待采样数据…")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            } else {
                let domain = computedDomain
                let yTicks = makeYTicks(domain: domain, count: showsAxes ? 4 : 3)
                let labelWidth: CGFloat = showsAxes ? 52 : 0
                let xAxisHeight: CGFloat = showsAxes ? 16 : 0

                GeometryReader { geo in
                    let plotWidth = max(1, geo.size.width - labelWidth)
                    let plotHeight = max(1, geo.size.height - xAxisHeight)
                    let plotRect = CGRect(x: labelWidth, y: 0, width: plotWidth, height: plotHeight)

                    ZStack(alignment: .topLeading) {
                        Canvas { ctx, _ in
                            drawGrid(in: &ctx, rect: plotRect, yTickCount: yTicks.count)
                            drawSeries(in: &ctx, rect: plotRect, domain: domain)
                            if enableScrub, let hoverRatio {
                                let hx = plotRect.minX + plotRect.width * min(max(hoverRatio, 0), 1)
                                var line = Path()
                                line.move(to: CGPoint(x: hx, y: plotRect.minY))
                                line.addLine(to: CGPoint(x: hx, y: plotRect.maxY))
                                ctx.stroke(
                                    line,
                                    with: .color(Color.secondary.opacity(0.65)),
                                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                                )
                            }
                        }

                        if showsAxes {
                            ForEach(Array(yTicks.enumerated()), id: \.offset) { idx, tick in
                                let fraction = yTicks.count > 1 ? CGFloat(idx) / CGFloat(yTicks.count - 1) : 0
                                let y = plotRect.maxY - fraction * plotRect.height
                                Text(formatValue(tick))
                                    .font(.system(size: 9).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(width: labelWidth - 6, alignment: .trailing)
                                    .position(x: (labelWidth - 6) * 0.5, y: min(max(y, 6), plotRect.maxY - 6))
                            }

                            if let bounds = timeBounds {
                                HStack {
                                    Text(Formatters.shortTime(Date(timeIntervalSince1970: bounds.min)))
                                    Spacer()
                                    Text(Formatters.shortTime(Date(timeIntervalSince1970: (bounds.min + bounds.max) * 0.5)))
                                    Spacer()
                                    Text(Formatters.shortTime(Date(timeIntervalSince1970: bounds.max)))
                                }
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: plotWidth, height: xAxisHeight)
                                .offset(x: labelWidth, y: plotHeight)
                            }
                        }

                        if let snapshot = hoveredSnapshot, let hoverRatio {
                            let hx = plotRect.minX + plotRect.width * min(max(hoverRatio, 0), 1)
                            let tooltipX = hx > plotRect.midX ? max(plotRect.minX + 64, hx - 74) : min(plotRect.maxX - 64, hx + 74)
                            scrubTooltip(snapshot)
                                .position(x: tooltipX, y: max(28, plotRect.minY + 30))
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard enableScrub else { return }
                        switch phase {
                        case .active(let location):
                            let x = location.x - plotRect.minX
                            if x >= 0, x <= plotRect.width {
                                hoverRatio = x / plotRect.width
                            } else {
                                hoverRatio = nil
                            }
                        case .ended:
                            hoverRatio = nil
                        }
                    }
                }
            }
        }
    }

    private func drawGrid(in ctx: inout GraphicsContext, rect: CGRect, yTickCount: Int) {
        guard showsGrid else { return }
        let dashStyle = StrokeStyle(lineWidth: 0.5, dash: [3, 3])
        if yTickCount > 1 {
            for i in 0..<yTickCount {
                let y = rect.maxY - (CGFloat(i) / CGFloat(yTickCount - 1)) * rect.height
                var p = Path()
                p.move(to: CGPoint(x: rect.minX, y: y))
                p.addLine(to: CGPoint(x: rect.maxX, y: y))
                ctx.stroke(p, with: .color(MonitorTheme.Colors.gridLine), style: dashStyle)
            }
        }
        let xDivisions = 4
        for i in 0...xDivisions {
            let x = rect.minX + (CGFloat(i) / CGFloat(xDivisions)) * rect.width
            var p = Path()
            p.move(to: CGPoint(x: x, y: rect.minY))
            p.addLine(to: CGPoint(x: x, y: rect.maxY))
            ctx.stroke(p, with: .color(MonitorTheme.Colors.gridLine), style: dashStyle)
        }
    }

    private func drawSeries(in ctx: inout GraphicsContext, rect: CGRect, domain: ClosedRange<Double>) {
        guard let bounds = timeBounds else { return }
        let tSpan = bounds.max - bounds.min
        let ySpan = max(domain.upperBound - domain.lowerBound, 1e-6)
        let strokeWidth: CGFloat = showsAxes ? 2.0 : 1.65

        for item in series where !item.points.isEmpty {
            var linePath = Path()
            var areaPath = Path()
            var prevPoint: CGPoint?
            var firstX: CGFloat = rect.minX
            var lastX: CGFloat = rect.minX

            for (idx, pt) in item.points.enumerated() {
                let tx = CGFloat((pt.date.timeIntervalSince1970 - bounds.min) / tSpan)
                let vy = CGFloat((pt.value - domain.lowerBound) / ySpan)
                let x = rect.minX + min(max(tx, 0), 1) * rect.width
                let y = rect.maxY - min(max(vy, 0), 1) * rect.height
                let cur = CGPoint(x: x, y: y)

                if idx == 0 {
                    firstX = x
                    linePath.move(to: cur)
                    areaPath.move(to: CGPoint(x: x, y: rect.maxY))
                    areaPath.addLine(to: cur)
                } else if let prev = prevPoint {
                    // 水平中点三次贝塞尔曲线兼顾平滑观感与极低绘制开销。
                    let midX = (prev.x + cur.x) * 0.5
                    linePath.addCurve(to: cur, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: cur.y))
                    areaPath.addCurve(to: cur, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: cur.y))
                }
                lastX = x
                prevPoint = cur
            }

            if item.showsArea && item.points.count >= 2 {
                areaPath.addLine(to: CGPoint(x: lastX, y: rect.maxY))
                areaPath.addLine(to: CGPoint(x: firstX, y: rect.maxY))
                areaPath.closeSubpath()
                ctx.fill(
                    areaPath,
                    with: .linearGradient(
                        Gradient(colors: [item.color.opacity(0.28), item.color.opacity(0.02)]),
                        startPoint: CGPoint(x: rect.midX, y: rect.minY),
                        endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                    )
                )
            }

            ctx.stroke(
                linePath,
                with: .color(item.color),
                style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
            )

            if let last = prevPoint {
                let dotRect = CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(item.color))
            }
        }
    }

    private func scrubTooltip(_ snapshot: (date: Date, entries: [(series: ChartSeries, point: ChartSeriesPoint)])) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Formatters.shortTime(snapshot.date))
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            ForEach(snapshot.entries, id: \.series.id) { entry in
                HStack(spacing: 4) {
                    Circle()
                        .fill(entry.series.color)
                        .frame(width: 5, height: 5)
                    Text(entry.series.label)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    Text(formatValue(entry.point.value))
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(MonitorTheme.Colors.hairlineStrong, lineWidth: 0.6)
                )
        )
    }

    private func makeYTicks(domain: ClosedRange<Double>, count: Int) -> [Double] {
        guard count > 1 else { return [domain.lowerBound] }
        let span = domain.upperBound - domain.lowerBound
        return (0..<count).map { domain.lowerBound + span * Double($0) / Double(count - 1) }
    }

    private func formatValue(_ value: Double) -> String {
        if let valueFormatter {
            return valueFormatter(value)
        }
        return String(format: "%.1f", value)
    }
}
