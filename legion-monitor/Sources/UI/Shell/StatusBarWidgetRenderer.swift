import AppKit
import Foundation

struct RenderedStatusBarResult {
    let image: NSImage
    /// 每个菜单栏指标在图像坐标系（左下原点，与 NSStatusBarButton 一致）中的可点击热区。
    let hitRects: [(kind: MenuBarItemKind, rect: NSRect)]
}

/// 通过 AppKit `NSImage(size:flipped:drawingHandler:)` 绘制紧凑 HiDPI 菜单栏指标与叠加迷你曲线，节省横向空间。
enum StatusBarWidgetRenderer {
    private static let canvasHeight: CGFloat = 22
    private static let compactGap: CGFloat = 6.5

    private struct Palette {
        let isDark: Bool
        let primary: NSColor
        let secondary: NSColor
        let boxFill: NSColor
        let boxBorder: NSColor

        func accent(for base: NSColor, mode: MenuBarAccentMode) -> NSColor {
            mode == .monochrome ? primary : base
        }

        static func make(appearance: NSAppearance) -> Palette {
            var isDark = false
            appearance.performAsCurrentDrawingAppearance {
                isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            }
            return Palette(
                isDark: isDark,
                primary: isDark ? NSColor.white.withAlphaComponent(0.96) : NSColor.black.withAlphaComponent(0.88),
                secondary: isDark ? NSColor.white.withAlphaComponent(0.74) : NSColor.black.withAlphaComponent(0.58),
                // 深色/彩色菜单栏使用低透暗色毛玻璃底衬，避免刺眼白块并突出曲线与数值对比度。
                boxFill: isDark ? NSColor.black.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.065),
                boxBorder: isDark ? NSColor.white.withAlphaComponent(0.26) : NSColor.black.withAlphaComponent(0.22)
            )
        }
    }

    static func renderItemImage(
        config: MenuBarItemConfig,
        showBatteryPercent: Bool,
        battery: BatterySnapshot?,
        latest: TelemetrySample?,
        history: [TelemetrySample],
        appearance: NSAppearance
    ) -> NSImage? {
        let palette = Palette.make(appearance: appearance)
        guard let segment = makeSegment(
            config: config,
            showBatteryPercent: showBatteryPercent,
            battery: battery,
            latest: latest,
            history: history,
            palette: palette
        ) else {
            return nil
        }
        let totalWidth = ceil(segment.width + 2)
        let image = NSImage(size: NSSize(width: totalWidth, height: canvasHeight), flipped: false) { _ in
            segment.draw(1)
            return true
        }
        image.isTemplate = false
        return image
    }

    static func renderCombined(
        configs: [MenuBarItemConfig],
        showBatteryPercent: Bool,
        battery: BatterySnapshot?,
        latest: TelemetrySample?,
        history: [TelemetrySample],
        appearance: NSAppearance
    ) -> RenderedStatusBarResult? {
        let active = configs.filter(\.enabled)
        let target = active.isEmpty ? [MenuBarItemConfig.defaultConfig(for: .battery)] : active
        let palette = Palette.make(appearance: appearance)

        var entries: [(kind: MenuBarItemKind, width: CGFloat, draw: (CGFloat) -> Void)] = []
        for cfg in target {
            if let seg = makeSegment(
                config: cfg,
                showBatteryPercent: showBatteryPercent,
                battery: battery,
                latest: latest,
                history: history,
                palette: palette
            ) {
                entries.append((cfg.kind, seg.width, seg.draw))
            }
        }
        guard !entries.isEmpty else { return nil }

        let totalWidth = ceil(entries.reduce(0) { $0 + $1.width } + compactGap * CGFloat(max(0, entries.count - 1)) + 4)
        var hitRects: [(kind: MenuBarItemKind, rect: NSRect)] = []
        var cursor: CGFloat = 2
        for (idx, entry) in entries.enumerated() {
            let padLeft: CGFloat = idx == 0 ? 2 : compactGap * 0.5
            let padRight: CGFloat = idx == entries.count - 1 ? 2 : compactGap * 0.5
            let rect = NSRect(x: cursor - padLeft, y: 0, width: entry.width + padLeft + padRight, height: canvasHeight)
            hitRects.append((entry.kind, rect))
            cursor += entry.width + compactGap
        }

        let image = NSImage(size: NSSize(width: totalWidth, height: canvasHeight), flipped: false) { _ in
            var x: CGFloat = 2
            for entry in entries {
                entry.draw(x)
                x += entry.width + compactGap
            }
            return true
        }
        image.isTemplate = false
        return RenderedStatusBarResult(image: image, hitRects: hitRects)
    }

    private static func makeSegment(
        config: MenuBarItemConfig,
        showBatteryPercent: Bool,
        battery: BatterySnapshot?,
        latest: TelemetrySample?,
        history: [TelemetrySample],
        palette: Palette
    ) -> (width: CGFloat, draw: (CGFloat) -> Void)? {
        let pts = min(max(config.historyPoints, 12), 48)
        switch config.kind {
        case .battery:
            return makeBatterySegment(
                config: config,
                battery: battery,
                showPercent: config.showValue && showBatteryPercent,
                palette: palette
            )
        case .cpu:
            let pct = latest?.cpu.totalUsage ?? 0
            let vals = history.suffix(pts).map { $0.cpu.totalUsage / 100.0 }
            let sec = config.showSecondaryMetric ? latest?.power.effectiveCpuTempC.map { String(format: "%.0f°", $0) } : nil
            return makeMetricSegment(
                config: config,
                shortLabel: "C",
                fullLabel: "CPU",
                symbol: "cpu",
                valueText: String(format: "%.0f%%", pct),
                secondaryText: sec,
                fraction: pct / 100.0,
                values: vals,
                accent: palette.accent(for: .systemBlue, mode: config.accentMode),
                palette: palette
            )
        case .gpu:
            let hasDgpu = latest?.gpu.sensorAvailable == true
            let fraction: Double
            let valueText: String
            let vals: [Double]
            let sec: String?
            if hasDgpu {
                let pct = latest?.gpu.utilizationPercent ?? latest?.gpu.vramUsedPercent ?? 0
                fraction = pct / 100.0
                valueText = String(format: "%.0f%%", pct)
                vals = history.suffix(pts).map { ($0.gpu.utilizationPercent ?? $0.gpu.vramUsedPercent) / 100.0 }
                sec = config.showSecondaryMetric ? latest?.gpu.temperatureC.map { String(format: "%.0f°", $0) } : nil
            } else if let hybrid = latest?.gpu.hybrid, let maxMhz = hybrid.igpuMaxMhz, maxMhz > 0 {
                let act = Double(hybrid.igpuCoreMhz ?? 0)
                fraction = min(max(act / Double(maxMhz), 0), 1)
                valueText = String(format: "%.0f%%", fraction * 100.0)
                vals = history.suffix(pts).map { sample in
                    guard let h = sample.gpu.hybrid, let m = h.igpuMaxMhz, m > 0 else { return 0 }
                    return min(max(Double(h.igpuCoreMhz ?? 0) / Double(m), 0), 1)
                }
                sec = config.showSecondaryMetric ? hybrid.igpuPowerWatts.map { String(format: "%.1fW", $0) } : nil
            } else {
                fraction = 0
                valueText = "0%"
                vals = history.suffix(pts).map { _ in 0 }
                sec = config.showSecondaryMetric ? "0W" : nil
            }
            return makeMetricSegment(
                config: config,
                shortLabel: "G",
                fullLabel: "GPU",
                symbol: "display",
                valueText: valueText,
                secondaryText: sec,
                fraction: fraction,
                values: vals,
                accent: palette.accent(for: NSColor(calibratedRed: 0.50, green: 0.42, blue: 1.0, alpha: 1.0), mode: config.accentMode),
                palette: palette
            )
        case .memory:
            let memPct = latest?.memory.usedPercent ?? 0
            let cpuFrac = (latest?.cpu.totalUsage ?? 0) / 100.0
            let vals = history.suffix(pts).map { $0.memory.usedPercent / 100.0 }
            let accent = palette.accent(for: .systemTeal, mode: config.accentMode)
            if config.style == .bar && config.showSecondaryMetric {
                return makeDualBarSegment(
                    leftFrac: memPct / 100.0,
                    rightFrac: cpuFrac,
                    shortLabel: config.showLabel ? "MEM" : nil,
                    valueText: config.showValue ? String(format: "%.0f%%", memPct) : nil,
                    leftColor: accent,
                    rightColor: palette.accent(for: .systemBlue, mode: config.accentMode),
                    palette: palette
                )
            }
            return makeMetricSegment(
                config: config,
                shortLabel: "M",
                fullLabel: "MEM",
                symbol: "memorychip",
                valueText: String(format: "%.0f%%", memPct),
                secondaryText: nil,
                fraction: memPct / 100.0,
                values: vals,
                accent: accent,
                palette: palette
            )
        case .disk:
            let usedPct = latest?.disk.rootUsedPercent ?? 0
            let readRate = latest?.disk.readBytesPerSec ?? 0
            let writeRate = latest?.disk.writeBytesPerSec ?? 0
            let accent = palette.accent(for: .systemGreen, mode: config.accentMode)
            let rwSum = readRate + writeRate
            if config.style == .sparkline {
                let tail = history.suffix(pts)
                let peak = max(tail.map { $0.disk.readBytesPerSec + $0.disk.writeBytesPerSec }.max() ?? 0, 1_048_576)
                let vals = tail.map { ($0.disk.readBytesPerSec + $0.disk.writeBytesPerSec) / peak }
                return makeMetricSegment(
                    config: config,
                    shortLabel: "D",
                    fullLabel: "SSD",
                    symbol: "internaldrive",
                    valueText: shortRate(rwSum, compact: true),
                    secondaryText: config.showSecondaryMetric ? String(format: "%.0f%%", usedPct) : nil,
                    fraction: usedPct / 100.0,
                    values: vals,
                    accent: accent,
                    palette: palette
                )
            }
            let sec = config.showSecondaryMetric ? "R\(shortRate(readRate, compact: true))" : nil
            return makeMetricSegment(
                config: config,
                shortLabel: "D",
                fullLabel: "SSD",
                symbol: "internaldrive",
                valueText: String(format: "%.0f%%", usedPct),
                secondaryText: sec,
                fraction: usedPct / 100.0,
                values: [],
                accent: accent,
                palette: palette
            )
        case .network:
            let up = latest?.network.uploadBytesPerSec ?? 0
            let down = latest?.network.downloadBytesPerSec ?? 0
            if config.style == .sparkline {
                let tail = history.suffix(pts)
                let peak = max(tail.map { max($0.network.downloadBytesPerSec, $0.network.uploadBytesPerSec) }.max() ?? 0, 65_536)
                let vals = tail.map { max($0.network.downloadBytesPerSec, $0.network.uploadBytesPerSec) / peak }
                return makeMetricSegment(
                    config: config,
                    shortLabel: "N",
                    fullLabel: "NET",
                    symbol: "arrow.up.arrow.down",
                    valueText: shortRate(down, compact: true),
                    secondaryText: config.showSecondaryMetric ? "↑\(shortRate(up, compact: true))" : nil,
                    fraction: min(max(down / peak, 0), 1),
                    values: vals,
                    accent: palette.accent(for: .systemCyan, mode: config.accentMode),
                    palette: palette
                )
            }
            return makeNetworkSegment(config: config, up: up, down: down, palette: palette)
        case .sensors:
            return makeSensorDotsSegment(
                config: config,
                cpuTemp: latest?.power.effectiveCpuTempC,
                gpuTemp: latest?.gpu.temperatureC,
                palette: palette
            )
        }
    }

    /// 曲线与文字并排分离，保持曲线完整清晰不遮挡，同时支持仅文字、竖条与图标样式。
    private static func makeMetricSegment(
        config: MenuBarItemConfig,
        shortLabel: String,
        fullLabel: String,
        symbol: String,
        valueText: String,
        secondaryText: String?,
        fraction: Double,
        values: [Double],
        accent: NSColor,
        palette: Palette
    ) -> (CGFloat, (CGFloat) -> Void) {
        switch config.style {
        case .sparkline:
            let boxW: CGFloat = 28
            let boxH: CGFloat = 15
            let showRight = config.showLabel || config.showValue || (secondaryText != nil)
            let topText = secondaryText ?? (config.showLabel ? fullLabel : nil)
            let botText = config.showValue ? valueText : nil
            let topAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 7.2, weight: .semibold),
                .foregroundColor: secondaryText != nil ? palette.primary : palette.secondary,
            ]
            let botAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold),
                .foregroundColor: palette.primary,
            ]
            let topW = topText.map { ceil(($0 as NSString).size(withAttributes: topAttrs).width) } ?? 0
            let botW = botText.map { ceil(($0 as NSString).size(withAttributes: botAttrs).width) } ?? 0
            let rightW = showRight ? max(topW, botW, 22) : 0
            let totalW = boxW + (showRight ? 3.5 + rightW : 0)
            return (totalW, { x in
                let rect = NSRect(x: x, y: 3.5, width: boxW, height: boxH)
                drawSparkBox(rect: rect, values: values, accent: accent, palette: palette)
                guard showRight else { return }
                drawRightTextStack(
                    x: x + boxW + 3.5,
                    top: topText,
                    bottom: botText,
                    topAttrs: topAttrs,
                    botAttrs: botAttrs
                )
            })
        case .bar:
            let barW: CGFloat = 7
            let barH: CGFloat = 15
            let showRight = config.showLabel || config.showValue || (secondaryText != nil)
            let topText = secondaryText ?? (config.showLabel ? fullLabel : nil)
            let botText = config.showValue ? valueText : nil
            let topAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 7.0, weight: .semibold),
                .foregroundColor: secondaryText != nil ? palette.primary : palette.secondary,
            ]
            let botAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8.8, weight: .semibold),
                .foregroundColor: palette.primary,
            ]
            let topW = topText.map { ceil(($0 as NSString).size(withAttributes: topAttrs).width) } ?? 0
            let botW = botText.map { ceil(($0 as NSString).size(withAttributes: botAttrs).width) } ?? 0
            let rightW = showRight ? max(topW, botW, 22) : 0
            let totalW = barW + (showRight ? 3 + rightW : 0)
            return (totalW, { x in
                drawVerticalBar(
                    rect: NSRect(x: x, y: 3.5, width: barW, height: barH),
                    fraction: fraction,
                    color: accent,
                    palette: palette
                )
                guard showRight else { return }
                drawRightTextStack(
                    x: x + barW + 3,
                    top: topText,
                    bottom: botText,
                    topAttrs: topAttrs,
                    botAttrs: botAttrs
                )
            })
        case .compact:
            let text = [config.showLabel ? fullLabel : nil, config.showValue ? valueText : nil, secondaryText]
                .compactMap { $0 }
                .joined(separator: " ")
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: palette.primary,
            ]
            let w = max(24, ceil((text as NSString).size(withAttributes: attrs).width))
            return (w, { x in
                let h = (text as NSString).size(withAttributes: attrs).height
                NSString(string: text).draw(at: NSPoint(x: x, y: (canvasHeight - h) * 0.5), withAttributes: attrs)
            })
        case .iconText:
            let iconSize: CGFloat = 12.5
            let valText = config.showValue ? valueText : (config.showLabel ? shortLabel : "")
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: palette.primary,
            ]
            let valW = valText.isEmpty ? 0 : ceil((valText as NSString).size(withAttributes: attrs).width)
            let totalW = iconSize + (valW > 0 ? 2 + valW : 0)
            return (totalW, { x in
                if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: fullLabel)?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)) {
                    tintedSymbol(img, color: accent).draw(in: NSRect(x: x, y: 4.8, width: iconSize, height: iconSize))
                }
                if !valText.isEmpty {
                    let vh = (valText as NSString).size(withAttributes: attrs).height
                    NSString(string: valText).draw(at: NSPoint(x: x + iconSize + 2, y: (canvasHeight - vh) * 0.5), withAttributes: attrs)
                }
            })
        }
    }

    private static func drawSparkBox(rect: NSRect, values: [Double], accent: NSColor, palette: Palette) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5)
        palette.boxFill.setFill()
        path.fill()
        palette.boxBorder.setStroke()
        path.lineWidth = 0.65
        path.stroke()

        guard values.count >= 2 else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let line = NSBezierPath()
        let fill = NSBezierPath()
        let step = (rect.width - 1.5) / CGFloat(max(1, values.count - 1))
        for (i, v) in values.enumerated() {
            let px = rect.minX + 0.75 + CGFloat(i) * step
            let py = rect.minY + 1 + CGFloat(min(max(v, 0.06), 0.92)) * (rect.height - 2)
            if i == 0 {
                line.move(to: NSPoint(x: px, y: py))
                fill.move(to: NSPoint(x: px, y: rect.minY))
                fill.line(to: NSPoint(x: px, y: py))
            } else {
                line.line(to: NSPoint(x: px, y: py))
                fill.line(to: NSPoint(x: px, y: py))
            }
        }
        fill.line(to: NSPoint(x: rect.maxX - 0.75, y: rect.minY))
        fill.close()
        accent.withAlphaComponent(0.38).setFill()
        fill.fill()
        accent.setStroke()
        line.lineWidth = 1.15
        line.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawRightTextStack(
        x: CGFloat,
        top: String?,
        bottom: String?,
        topAttrs: [NSAttributedString.Key: Any],
        botAttrs: [NSAttributedString.Key: Any]
    ) {
        if let top, let bottom {
            NSString(string: top).draw(at: NSPoint(x: x, y: 11.4), withAttributes: topAttrs)
            NSString(string: bottom).draw(at: NSPoint(x: x, y: 1.7), withAttributes: botAttrs)
        } else if let only = bottom ?? top {
            let h = (only as NSString).size(withAttributes: botAttrs).height
            NSString(string: only).draw(at: NSPoint(x: x, y: (canvasHeight - h) * 0.5), withAttributes: botAttrs)
        }
    }

    private static func makeDualBarSegment(
        leftFrac: Double,
        rightFrac: Double,
        shortLabel: String?,
        valueText: String?,
        leftColor: NSColor,
        rightColor: NSColor,
        palette: Palette
    ) -> (CGFloat, (CGFloat) -> Void) {
        let barW: CGFloat = 6.5
        let barH: CGFloat = 15
        let gap: CGFloat = 2
        let barsW = barW * 2 + gap
        let topAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 7.0, weight: .semibold),
            .foregroundColor: palette.secondary,
        ]
        let botAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8.8, weight: .semibold),
            .foregroundColor: palette.primary,
        ]
        let topW = shortLabel.map { ceil(($0 as NSString).size(withAttributes: topAttrs).width) } ?? 0
        let botW = valueText.map { ceil(($0 as NSString).size(withAttributes: botAttrs).width) } ?? 0
        let rightW: CGFloat = (shortLabel != nil || valueText != nil) ? max(topW, botW, 22) : 0
        return (barsW + (rightW > 0 ? 3 + rightW : 0), { x in
            drawVerticalBar(rect: NSRect(x: x, y: 3.5, width: barW, height: barH), fraction: leftFrac, color: leftColor, palette: palette)
            drawVerticalBar(rect: NSRect(x: x + barW + gap, y: 3.5, width: barW, height: barH), fraction: rightFrac, color: rightColor, palette: palette)
            if rightW > 0 {
                drawRightTextStack(x: x + barsW + 3, top: shortLabel, bottom: valueText, topAttrs: topAttrs, botAttrs: botAttrs)
            }
        })
    }

    private static func drawVerticalBar(rect: NSRect, fraction: Double, color: NSColor, palette: Palette) {
        let outer = NSBezierPath(roundedRect: rect, xRadius: 2.2, yRadius: 2.2)
        palette.boxFill.setFill()
        outer.fill()
        palette.boxBorder.setStroke()
        outer.lineWidth = 0.65
        outer.stroke()

        let clamped = CGFloat(min(max(fraction, 0.08), 1.0))
        let innerH = (rect.height - 2) * clamped
        let fillRect = NSRect(x: rect.minX + 1, y: rect.minY + 1, width: rect.width - 2, height: innerH)
        NSBezierPath(roundedRect: fillRect, xRadius: 1.3, yRadius: 1.3).fill(with: color)
    }

    private static func makeNetworkSegment(
        config: MenuBarItemConfig,
        up: Double,
        down: Double,
        palette: Palette
    ) -> (CGFloat, (CGFloat) -> Void) {
        let upStr = "↑\(shortRate(up, compact: true))"
        let downStr = "↓\(shortRate(down, compact: true))"
        if !config.showSecondaryMetric && config.style == .compact {
            let text = config.showValue ? downStr : "NET"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.8, weight: .medium),
                .foregroundColor: palette.primary,
            ]
            let w = ceil((text as NSString).size(withAttributes: attrs).width)
            return (w, { x in
                let h = (text as NSString).size(withAttributes: attrs).height
                NSString(string: text).draw(at: NSPoint(x: x, y: (canvasHeight - h) * 0.5), withAttributes: attrs)
            })
        }
        let width: CGFloat = 31
        return (width, { x in
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            let upAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8.1, weight: .medium),
                .foregroundColor: palette.accent(for: .systemPurple, mode: config.accentMode),
                .paragraphStyle: style,
            ]
            let downAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8.1, weight: .semibold),
                .foregroundColor: palette.primary,
                .paragraphStyle: style,
            ]
            NSString(string: upStr).draw(in: NSRect(x: x, y: 10.9, width: width, height: 10), withAttributes: upAttrs)
            NSString(string: downStr).draw(in: NSRect(x: x, y: 1.7, width: width, height: 10), withAttributes: downAttrs)
        })
    }

    private static func makeSensorDotsSegment(
        config: MenuBarItemConfig,
        cpuTemp: Double?,
        gpuTemp: Double?,
        palette: Palette
    ) -> (CGFloat, (CGFloat) -> Void) {
        let showGpu = config.showSecondaryMetric
        let width: CGFloat = config.showValue ? 27 : 12
        return (width, { x in
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8.1, weight: .semibold),
                .foregroundColor: palette.primary,
            ]
            let cpuColor = config.accentMode == .monochrome ? palette.primary : tempNSColor(cpuTemp)
            let gpuColor = config.accentMode == .monochrome ? palette.secondary : tempNSColor(gpuTemp)
            if showGpu {
                cpuColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: 12.6, width: 4.8, height: 4.8)).fill()
                gpuColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: 3.4, width: 4.8, height: 4.8)).fill()
                if config.showValue {
                    NSString(string: cpuTemp.map { String(format: "%.0f°", $0) } ?? "--").draw(at: NSPoint(x: x + 7, y: 10.6), withAttributes: labelAttrs)
                    NSString(string: gpuTemp.map { String(format: "%.0f°", $0) } ?? "--").draw(at: NSPoint(x: x + 7, y: 1.4), withAttributes: labelAttrs)
                }
            } else {
                cpuColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: 8.5, width: 5.2, height: 5.2)).fill()
                if config.showValue {
                    let t = cpuTemp.map { String(format: "%.0f°", $0) } ?? "--"
                    let h = (t as NSString).size(withAttributes: labelAttrs).height
                    NSString(string: t).draw(at: NSPoint(x: x + 7.5, y: (canvasHeight - h) * 0.5), withAttributes: labelAttrs)
                }
            }
        })
    }

    private static func makeBatterySegment(
        config: MenuBarItemConfig,
        battery: BatterySnapshot?,
        showPercent: Bool,
        palette: Palette
    ) -> (CGFloat, (CGFloat) -> Void) {
        let batW: CGFloat = 21
        let batH: CGFloat = 10.8
        let pct = battery?.percentage
        let pctStr = (showPercent && pct != nil) ? "\(pct!)%" : nil
        let wattsStr = (config.showSecondaryMetric && battery?.watts != nil)
            ? String(format: "%.0fW", abs(battery!.watts!))
            : nil

        let pctAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.2, weight: .semibold),
            .foregroundColor: palette.primary,
        ]
        let secAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 7.6, weight: .medium),
            .foregroundColor: palette.secondary,
        ]
        let pctW = pctStr.map { ceil(($0 as NSString).size(withAttributes: pctAttrs).width) } ?? 0
        let wattsW = wattsStr.map { ceil(($0 as NSString).size(withAttributes: secAttrs).width) } ?? 0
        let rightW = (pctStr != nil && wattsStr != nil) ? max(pctW, wattsW) : (pctW + wattsW)
        let totalW = batW + 2.5 + (rightW > 0 ? 3 + rightW : 0)

        return (totalW, { x in
            let rect = NSRect(x: x, y: (canvasHeight - batH) * 0.5, width: batW, height: batH)
            let body = NSBezierPath(roundedRect: rect, xRadius: 2.8, yRadius: 2.8)
            palette.primary.withAlphaComponent(0.75).setStroke()
            body.lineWidth = 0.95
            body.stroke()

            let cap = NSBezierPath(
                roundedRect: NSRect(x: rect.maxX + 1.0, y: rect.midY - 2.1, width: 1.6, height: 4.2),
                xRadius: 0.7,
                yRadius: 0.7
            )
            palette.primary.withAlphaComponent(0.75).setFill()
            cap.fill()

            let mode = battery?.mode ?? .conservation
            let fillRatio = CGFloat(min(max(Double(pct ?? 0) / 100.0, 0.08), 1.0))
            let fillColor: NSColor
            if config.accentMode == .monochrome {
                fillColor = palette.primary
            } else if let pct, pct <= 20, battery?.isCharging != true {
                fillColor = NSColor.systemRed
            } else if mode == .conservation {
                fillColor = NSColor.systemGreen
            } else if battery?.isCharging == true {
                fillColor = NSColor.systemBlue
            } else {
                fillColor = palette.primary
            }

            let inner = NSRect(
                x: rect.minX + 1.6,
                y: rect.minY + 1.6,
                width: (rect.width - 3.2) * fillRatio,
                height: rect.height - 3.2
            )
            NSBezierPath(roundedRect: inner, xRadius: 1.3, yRadius: 1.3).fill(with: fillColor)

            if battery?.isCharging == true {
                let bolt = NSBezierPath()
                let cx = rect.midX
                let cy = rect.midY
                bolt.move(to: NSPoint(x: cx + 1.0, y: cy + 4.0))
                bolt.line(to: NSPoint(x: cx - 2.0, y: cy - 0.1))
                bolt.line(to: NSPoint(x: cx + 0.1, y: cy - 0.1))
                bolt.line(to: NSPoint(x: cx - 1.0, y: cy - 4.0))
                bolt.line(to: NSPoint(x: cx + 2.0, y: cy + 0.1))
                bolt.line(to: NSPoint(x: cx - 0.1, y: cy + 0.1))
                bolt.close()
                NSColor.black.withAlphaComponent(0.45).setStroke()
                bolt.lineWidth = 1.4
                bolt.stroke()
                NSColor.white.setFill()
                bolt.fill()
            }

            if let pctStr, let wattsStr {
                NSString(string: pctStr).draw(at: NSPoint(x: x + batW + 5.5, y: 10.1), withAttributes: pctAttrs)
                NSString(string: wattsStr).draw(at: NSPoint(x: x + batW + 5.5, y: 1.4), withAttributes: secAttrs)
            } else if let pctStr {
                let h = (pctStr as NSString).size(withAttributes: pctAttrs).height
                NSString(string: pctStr).draw(at: NSPoint(x: x + batW + 5.5, y: (canvasHeight - h) * 0.5), withAttributes: pctAttrs)
            } else if let wattsStr {
                let h = (wattsStr as NSString).size(withAttributes: secAttrs).height
                NSString(string: wattsStr).draw(at: NSPoint(x: x + batW + 5.5, y: (canvasHeight - h) * 0.5), withAttributes: secAttrs)
            }
        })
    }

    private static func tintedSymbol(_ image: NSImage, color: NSColor) -> NSImage {
        let copy = (image.copy() as? NSImage) ?? image
        copy.isTemplate = false
        let tinted = NSImage(size: copy.size, flipped: false) { rect in
            copy.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        return tinted
    }

    private static func shortRate(_ bytesPerSec: Double, compact: Bool) -> String {
        let val = max(0, bytesPerSec)
        if compact {
            if val < 1024 { return String(format: "%.0fB", val) }
            if val < 1_048_576 { return String(format: "%.0fK", val / 1024.0) }
            if val < 1_073_741_824 { return String(format: "%.1fM", val / 1_048_576.0) }
            return String(format: "%.1fG", val / 1_073_741_824.0)
        }
        if val < 1024 { return String(format: "%.0f B/s", val) }
        if val < 1_048_576 { return String(format: "%.0f K/s", val / 1024.0) }
        if val < 1_073_741_824 { return String(format: "%.1f M/s", val / 1_048_576.0) }
        return String(format: "%.1f G/s", val / 1_073_741_824.0)
    }

    private static func tempNSColor(_ celsius: Double?) -> NSColor {
        guard let celsius else { return NSColor.secondaryLabelColor }
        if celsius >= 88 { return NSColor.systemRed }
        if celsius >= 75 { return NSColor.systemOrange }
        return NSColor.systemBlue
    }
}

private extension NSBezierPath {
    func fill(with color: NSColor) {
        color.setFill()
        fill()
    }
}
