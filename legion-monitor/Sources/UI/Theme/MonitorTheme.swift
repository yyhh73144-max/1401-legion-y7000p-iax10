import AppKit
import SwiftUI

enum MonitorTheme {
    enum Colors {
        // 使用动态 NSColor 确保深浅色切换时材质与描边同步自适应。
        static let windowBackground = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.955, green: 0.963, blue: 0.978, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.075, green: 0.084, blue: 0.105, alpha: 1.0)
        ))

        static let cardFill = Color(nsColor: dynamicColor(
            light: NSColor(calibratedWhite: 1.0, alpha: 0.72),
            dark: NSColor(calibratedRed: 0.125, green: 0.138, blue: 0.168, alpha: 0.68)
        ))

        static let cardFillElevated = Color(nsColor: dynamicColor(
            light: NSColor(calibratedWhite: 1.0, alpha: 0.88),
            dark: NSColor(calibratedRed: 0.160, green: 0.175, blue: 0.212, alpha: 0.78)
        ))

        static let subtleSurface = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.18, alpha: 0.045),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.065)
        ))

        static let hairline = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 0.10),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.11)
        ))

        static let hairlineStrong = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 0.20),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.22)
        ))

        static let gridLine = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.10, green: 0.14, blue: 0.22, alpha: 0.11),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.09)
        ))

        static let cpu = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.00, green: 0.47, blue: 0.84, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.22, green: 0.74, blue: 0.98, alpha: 1.0)
        ))

        static let cpuSecondary = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.15, green: 0.62, blue: 0.92, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.42, green: 0.85, blue: 1.0, alpha: 1.0)
        ))

        static let gpu = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.36, green: 0.29, blue: 0.86, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.62, green: 0.52, blue: 1.0, alpha: 1.0)
        ))

        static let gpuSecondary = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.58, green: 0.34, blue: 0.90, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.78, green: 0.62, blue: 1.0, alpha: 1.0)
        ))

        static let power = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.88, green: 0.42, blue: 0.04, alpha: 1.0),
            dark: NSColor(calibratedRed: 1.0, green: 0.64, blue: 0.20, alpha: 1.0)
        ))

        static let memory = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.02, green: 0.56, blue: 0.59, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.20, green: 0.83, blue: 0.82, alpha: 1.0)
        ))

        static let disk = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.05, green: 0.58, blue: 0.38, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.24, green: 0.84, blue: 0.58, alpha: 1.0)
        ))

        static let network = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.06, green: 0.52, blue: 0.80, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.32, green: 0.77, blue: 0.97, alpha: 1.0)
        ))

        static let networkUpload = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.52, green: 0.34, blue: 0.86, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.72, green: 0.56, blue: 1.0, alpha: 1.0)
        ))

        static let batteryConservation = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.09, green: 0.60, blue: 0.32, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.26, green: 0.85, blue: 0.48, alpha: 1.0)
        ))

        static let batteryFull = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.05, green: 0.44, blue: 0.90, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.30, green: 0.67, blue: 1.0, alpha: 1.0)
        ))

        static let warning = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.85, green: 0.50, blue: 0.04, alpha: 1.0),
            dark: NSColor(calibratedRed: 1.0, green: 0.70, blue: 0.24, alpha: 1.0)
        ))

        static let danger = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.84, green: 0.20, blue: 0.24, alpha: 1.0),
            dark: NSColor(calibratedRed: 1.0, green: 0.40, blue: 0.42, alpha: 1.0)
        ))

        static let pCore = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.00, green: 0.48, blue: 0.88, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.24, green: 0.78, blue: 1.0, alpha: 1.0)
        ))

        static let eCore = Color(nsColor: dynamicColor(
            light: NSColor(calibratedRed: 0.38, green: 0.46, blue: 0.72, alpha: 1.0),
            dark: NSColor(calibratedRed: 0.56, green: 0.64, blue: 0.90, alpha: 1.0)
        ))

        private static func dynamicColor(light: NSColor, dark: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                let match = appearance.bestMatch(from: [.aqua, .darkAqua])
                return match == .darkAqua ? dark : light
            }
        }
    }

    enum Motion {
        static let standard = Animation.spring(response: 0.34, dampingFraction: 0.84, blendDuration: 0.08)
        static let snappy = Animation.spring(response: 0.24, dampingFraction: 0.82, blendDuration: 0.05)
        static let gentle = Animation.spring(response: 0.44, dampingFraction: 0.88, blendDuration: 0.12)
        static let drawer = Animation.spring(response: 0.36, dampingFraction: 0.86, blendDuration: 0.08)
        static let numeric = Animation.easeOut(duration: 0.22)
    }

    enum Metrics {
        static let cardCornerRadius: CGFloat = 16
        static let innerCornerRadius: CGFloat = 12
        static let cardPadding: CGFloat = 18
        static let gridSpacing: CGFloat = 16
        static let pagePadding: CGFloat = 22
        static let pillCornerRadius: CGFloat = 999
    }

    static func accent(for kind: PerformanceMetricKind) -> Color {
        switch kind {
        case .cpu: return Colors.cpu
        case .gpu0: return Colors.gpu
        case .gpu1: return Colors.gpuSecondary
        case .memory: return Colors.memory
        case .disk: return Colors.disk
        case .network: return Colors.network
        case .power: return Colors.power
        }
    }

    static func chargeAccent(for mode: ChargeMode) -> Color {
        mode == .conservation ? Colors.batteryConservation : Colors.batteryFull
    }

    static func temperatureColor(_ celsius: Double?) -> Color {
        guard let celsius else { return .secondary }
        if celsius >= 90 { return Colors.danger }
        if celsius >= 78 { return Colors.warning }
        return Colors.disk
    }

    static func pressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal: return Colors.disk
        case .warn: return Colors.warning
        case .critical: return Colors.danger
        }
    }

    static func modeColor(_ mode: LegionPerformanceMode?) -> Color {
        switch mode {
        case .quiet: return Colors.batteryConservation
        case .balanced: return Colors.cpu
        case .performance: return Colors.power
        case .extreme: return Colors.danger
        case .custom: return Colors.gpu
        case .none: return .secondary
        }
    }
}
