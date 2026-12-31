import AppKit
import Foundation

/// 通过 AppKit `NSImage(size:flipped:drawingHandler:)` 绘制轻量 HiDPI 菜单栏指标，避免在菜单栏常驻 SwiftUI 视图树。
enum StatusBarWidgetRenderer {
    static func renderCombinedImage(
        items: [MenuBarItemKind],
        showBatteryPercent: Bool,
        battery: BatterySnapshot?,
        latest: TelemetrySample?,
        history: [TelemetrySample],
        appearance: NSAppearance
    ) -> NSImage? {
        let activeItems = items.isEmpty ? [.battery] : items
        var isDark = false
        appearance.performAsCurrentDrawingAppearance {
            isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }

        let primaryText = isDark ? NSColor.white.withAlphaComponent(0.95) : NSColor.black.withAlphaComponent(0.88)
        let secondaryText = isDark ? NSColor.white.withAlphaComponent(0.68) : NSColor.black.withAlphaComponent(0.55)
        let frameStroke = isDark ? NSColor.white.withAlphaComponent(0.75) : NSColor.black.withAlphaComponent(0.45)
        let sparkBg = isDark ? NSColor.white.withAlphaComponent(0.94) : NSColor.black.withAlphaComponent(0.06)

        let segments: [(width: CGFloat, draw: (CGFloat) -> Void)] = activeItems.compactMap { item in
            switch item {
            case .battery:
                return makeBatterySegment(
                    battery: battery,
                    showPercent: showBatteryPercent,
                    primary: primaryText,
                    frameStroke: frameStroke,
                    isDark: isDark
                )
            case .cpu:
                let values = history.suffix(24).map { $0.cpu.totalUsage / 100.0 }
                let pct = latest?.cpu.totalUsage ?? 0
                return makeSparklineSegment(
                    label: "CPU",
                    valueText: String(format: "%.0f%%", pct),
                    values: values,
                    accent: NSColor.systemBlue,
                    primary: primaryText,
                    secondary: secondaryText,
                    boxFill: sparkBg,
                    boxBorder: frameStroke
                )
            case .gpu:
                let values = history.suffix(24).map { ($0.gpu.utilizationPercent ?? $0.gpu.vramUsedPercent) / 100.0 }
                let pct = latest?.gpu.utilizationPercent ?? latest?.gpu.vramUsedPercent ?? 0
                return makeSparklineSegment(
                    label: "GPU",
                    valueText: String(format: "%.0f%%", pct),
                    values: values,
                    accent: NSColor(calibratedRed: 0.42, green: 0.36, blue: 0.96, alpha: 1.0),
                    primary: primaryText,
                    secondary: secondaryText,
                    boxFill: sparkBg,
                    boxBorder: frameStroke
                )
            case .memory:
                let cpuFrac = (latest?.cpu.totalUsage ?? 0) / 100.0
                let memFrac = (latest?.memory.usedPercent ?? 0) / 100.0
                return makeDualBarSegment(
                    leftFrac: memFrac,
                    rightFrac: cpuFrac,
                    leftLabel: "MEM",
                    boxFill: sparkBg,
                    boxBorder: frameStroke,
                    secondary: secondaryText
                )
            case .network:
                let up = latest?.network.uploadBytesPerSec ?? 0
                let down = latest?.network.downloadBytesPerSec ?? 0
                return makeNetworkSegment(up: up, down: down, primary: primaryText)
            case .sensors:
                let cpuT = latest?.power.effectiveCpuTempC
                let gpuT = latest?.gpu.temperatureC
                return makeSensorDotsSegment(cpuTemp: cpuT, gpuTemp: gpuT, primary: primaryText, secondary: secondaryText)
            }
        }

        guard !segments.isEmpty else { return nil }
        let height: CGFloat = 22
        let gap: CGFloat = 10
        let totalWidth = ceil(segments.reduce(0) { $0 + $1.width } + gap * CGFloat(max(0, segments.count - 1)) + 4)

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            var x: CGFloat = 2
            for seg in segments {
                seg.draw(x)
                x += seg.width + gap
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func makeSparklineSegment(
        label: String,
        valueText: String,
        values: [Double],
        accent: NSColor,
        primary: NSColor,
        secondary: NSColor,
        boxFill: NSColor,
        boxBorder: NSColor
    ) -> (CGFloat, (CGFloat) -> Void) {
        let boxW: CGFloat = 32
        let boxH: CGFloat = 15
        let textW: CGFloat = 28
        return (boxW + 4 + textW, { x in
            let rect = NSRect(x: x, y: 3.5, width: boxW, height: boxH)
            let path = NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5)
            boxFill.setFill()
            path.fill()
            boxBorder.withAlphaComponent(0.35).setStroke()
            path.lineWidth = 0.75
            path.stroke()

            if values.count >= 2 {
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                let line = NSBezierPath()
                let fill = NSBezierPath()
                let step = (boxW - 2) / CGFloat(max(1, values.count - 1))
                for (i, v) in values.enumerated() {
                    let px = rect.minX + 1 + CGFloat(i) * step
                    let py = rect.minY + 1 + CGFloat(min(max(v, 0.04), 0.96)) * (boxH - 2)
                    if i == 0 {
                        line.move(to: NSPoint(x: px, y: py))
                        fill.move(to: NSPoint(x: px, y: rect.minY))
                        fill.line(to: NSPoint(x: px, y: py))
                    } else {
                        line.line(to: NSPoint(x: px, y: py))
                        fill.line(to: NSPoint(x: px, y: py))
                    }
                }
                fill.line(to: NSPoint(x: rect.maxX - 1, y: rect.minY))
                fill.close()
                accent.withAlphaComponent(0.28).setFill()
                fill.fill()
                accent.setStroke()
                line.lineWidth = 1.1
                line.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }

            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 7.5, weight: .semibold),
                .foregroundColor: secondary,
            ]
            let valAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: primary,
            ]
            NSString(string: label).draw(at: NSPoint(x: x + boxW + 4, y: 11.2), withAttributes: labelAttrs)
            NSString(string: valueText).draw(at: NSPoint(x: x + boxW + 4, y: 1.5), withAttributes: valAttrs)
        })
    }

    private static func makeDualBarSegment(
        leftFrac: Double,
        rightFrac: Double,
        leftLabel: String,
        boxFill: NSColor,
        boxBorder: NSColor,
        secondary: NSColor
    ) -> (CGFloat, (CGFloat) -> Void) {
        let barW: CGFloat = 9
        let barH: CGFloat = 15
        let gap: CGFloat = 3
        let labelW: CGFloat = 11
        return (barW * 2 + gap + 3 + labelW, { x in
            drawVerticalBar(
                rect: NSRect(x: x, y: 3.5, width: barW, height: barH),
                fraction: leftFrac,
                color: NSColor.systemTeal,
                bg: boxFill,
                border: boxBorder
            )
            drawVerticalBar(
                rect: NSRect(x: x + barW + gap, y: 3.5, width: barW, height: barH),
                fraction: rightFrac,
                color: NSColor.systemBlue,
                bg: boxFill,
                border: boxBorder
            )
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 5.2, weight: .bold),
                .foregroundColor: secondary,
            ]
            let chars = Array(leftLabel.prefix(3))
            for (idx, ch) in chars.enumerated() {
                NSString(string: String(ch)).draw(
                    at: NSPoint(x: x + barW * 2 + gap + 3.5, y: 12.8 - CGFloat(idx) * 5.2),
                    withAttributes: attrs
                )
            }
        })
    }

    private static func drawVerticalBar(rect: NSRect, fraction: Double, color: NSColor, bg: NSColor, border: NSColor) {
        let outer = NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5)
        bg.setFill()
        outer.fill()
        border.withAlphaComponent(0.4).setStroke()
        outer.lineWidth = 0.75
        outer.stroke()

        let clamped = CGFloat(min(max(fraction, 0.05), 1.0))
        let fillRect = NSRect(x: rect.minX + 1, y: rect.minY + 1, width: rect.width - 2, height: (rect.height - 2) * clamped)
        let inner = NSBezierPath(roundedRect: fillRect, xRadius: 1.5, yRadius: 1.5)
        color.setFill()
        inner.fill()
    }

    private static func makeNetworkSegment(up: Double, down: Double, primary: NSColor) -> (CGFloat, (CGFloat) -> Void) {
        let upStr = shortRate(up)
        let downStr = shortRate(down)
        let width: CGFloat = 46
        return (width, { x in
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .medium),
                .foregroundColor: primary,
                .paragraphStyle: style,
            ]
            NSString(string: "↑ \(upStr)").draw(in: NSRect(x: x, y: 10.6, width: width, height: 10), withAttributes: attrs)
            NSString(string: "↓ \(downStr)").draw(in: NSRect(x: x, y: 1.4, width: width, height: 10), withAttributes: attrs)
        })
    }

    private static func makeSensorDotsSegment(
        cpuTemp: Double?,
        gpuTemp: Double?,
        primary: NSColor,
        secondary: NSColor
    ) -> (CGFloat, (CGFloat) -> Void) {
        let width: CGFloat = 38
        return (width, { x in
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8.3, weight: .semibold),
                .foregroundColor: primary,
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 5.2, weight: .bold),
                .foregroundColor: secondary,
            ]
            NSString(string: "C").draw(at: NSPoint(x: x, y: 11.4), withAttributes: subAttrs)
            NSString(string: "G").draw(at: NSPoint(x: x, y: 2.3), withAttributes: subAttrs)

            let cpuColor = tempNSColor(cpuTemp)
            let gpuColor = tempNSColor(gpuTemp)
            cpuColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: x + 7.5, y: 12.2, width: 6, height: 6)).fill()
            gpuColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: x + 7.5, y: 3.1, width: 6, height: 6)).fill()

            let cpuText = cpuTemp.map { String(format: "%.0f°", $0) } ?? "--"
            let gpuText = gpuTemp.map { String(format: "%.0f°", $0) } ?? "--"
            NSString(string: cpuText).draw(at: NSPoint(x: x + 16, y: 10.2), withAttributes: labelAttrs)
            NSString(string: gpuText).draw(at: NSPoint(x: x + 16, y: 1.2), withAttributes: labelAttrs)
        })
    }

    private static func makeBatterySegment(
        battery: BatterySnapshot?,
        showPercent: Bool,
        primary: NSColor,
        frameStroke: NSColor,
        isDark: Bool
    ) -> (CGFloat, (CGFloat) -> Void) {
        let batW: CGFloat = 24
        let batH: CGFloat = 12
        let pct = battery?.percentage
        let pctStr = (showPercent && pct != nil) ? "\(pct!)%" : nil
        let pctWidth: CGFloat = pctStr != nil ? 31 : 0
        return (batW + 2 + (pctStr != nil ? 4 + pctWidth : 0), { x in
            let rect = NSRect(x: x, y: 5, width: batW, height: batH)
            let body = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            frameStroke.setStroke()
            body.lineWidth = 1.0
            body.stroke()

            let cap = NSBezierPath(roundedRect: NSRect(x: rect.maxX + 1, y: rect.midY - 2.3, width: 1.8, height: 4.6), xRadius: 0.8, yRadius: 0.8)
            frameStroke.setFill()
            cap.fill()

            let mode = battery?.mode ?? .conservation
            let fillRatio = CGFloat(min(max(Double(pct ?? 0) / 100.0, 0.08), 1.0))
            let fillColor: NSColor
            if mode == .conservation {
                fillColor = NSColor.systemGreen
            } else if battery?.isCharging == true {
                fillColor = NSColor.systemBlue
            } else {
                fillColor = isDark ? NSColor.white.withAlphaComponent(0.9) : NSColor.black.withAlphaComponent(0.75)
            }
            let inner = NSRect(x: rect.minX + 1.8, y: rect.minY + 1.8, width: (rect.width - 3.6) * fillRatio, height: rect.height - 3.6)
            let innerPath = NSBezierPath(roundedRect: inner, xRadius: 1.5, yRadius: 1.5)
            fillColor.setFill()
            innerPath.fill()

            if let pctStr {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: primary,
                ]
                NSString(string: pctStr).draw(at: NSPoint(x: x + batW + 6, y: 4.2), withAttributes: attrs)
            }
        })
    }

    private static func shortRate(_ bytesPerSec: Double) -> String {
        let val = max(0, bytesPerSec)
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
