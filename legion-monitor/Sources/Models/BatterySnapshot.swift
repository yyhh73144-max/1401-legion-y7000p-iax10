import Foundation

struct BatterySnapshot: Equatable, Sendable {
    let mode: ChargeMode
    /// 与 macOS 菜单栏及 pmset 完全一致的显示百分比（来自 IOPSCopyPowerSourcesInfo）。
    let displayPercent: Int?
    let currentCapacityMah: Int
    let maxCapacityMah: Int
    let designCapacityMah: Int
    let rawStateOfChargePercent: Int?
    let isExternalConnected: Bool
    let isCharging: Bool
    let isFullyCharged: Bool
    let timeToFullMinutes: Int?
    let timeToEmptyMinutes: Int?
    let voltageMv: Int
    let amperageMa: Int
    let cycleCount: Int
    let rawTemperatureDeciKelvin: Int?
    let healthLabel: String?
    let updatedAt: Date

    /// 优先返回系统显示百分比（对齐菜单栏），缺失时回退硬件原始百分比。
    var percentage: Int {
        if let display = displayPercent, (0...100).contains(display) {
            return display
        }
        return rawPercentage
    }

    var rawPercentage: Int {
        if let soc = rawStateOfChargePercent, (0...100).contains(soc) {
            return soc
        }
        guard maxCapacityMah > 0 else { return 0 }
        let computed = Int((Double(currentCapacityMah) / Double(maxCapacityMah) * 100.0).rounded())
        return min(max(computed, 0), 100)
    }

    var healthPercent: Int? {
        guard designCapacityMah > 0, maxCapacityMah > 0 else { return nil }
        let health = Int((Double(maxCapacityMah) / Double(designCapacityMah) * 100.0).rounded())
        return min(max(health, 1), 150)
    }

    var voltageVolts: Double? {
        guard voltageMv > 0 else { return nil }
        return Double(voltageMv) / 1000.0
    }

    /// 充电为正、放电为负；满电接电待机时 SMCBatteryManager 偶发滞留峰值电流，此时按 0 W 显示。
    var watts: Double? {
        guard voltageMv > 0 else { return nil }
        if isExternalConnected && !isCharging && (isFullyCharged || percentage >= 99) {
            return 0.0
        }
        return (Double(voltageMv) * Double(amperageMa)) / 1_000_000.0
    }

    var rawWatts: Double? {
        guard voltageMv > 0 else { return nil }
        return (Double(voltageMv) * Double(amperageMa)) / 1_000_000.0
    }

    var temperatureCelsius: Double? {
        guard let raw = rawTemperatureDeciKelvin, raw > 2000, raw < 4000 else { return nil }
        return Double(raw) / 10.0 - 273.15
    }

    var statusText: String {
        if !isExternalConnected {
            return "电池供电"
        }
        if isCharging {
            return "正在充电"
        }
        if isFullyCharged || percentage >= 99 {
            return "已充满"
        }
        if mode == .conservation {
            return "已接电 · 保护暂停"
        }
        return "已接电 · 未充电"
    }
}
