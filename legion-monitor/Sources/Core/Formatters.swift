import Foundation

enum Formatters {
    static func bytes(_ value: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var val = Double(value)
        var idx = 0
        while val >= 1024.0 && idx < units.count - 1 {
            val /= 1024.0
            idx += 1
        }
        if idx == 0 { return "\(Int(val)) B" }
        if val >= 100 { return String(format: "%.0f %@", val, units[idx]) }
        if val >= 10 { return String(format: "%.1f %@", val, units[idx]) }
        return String(format: "%.2f %@", val, units[idx])
    }

    static func bytesSigned(_ value: Int64) -> String {
        if value < 0 { return "-\(bytes(UInt64(-value)))" }
        return bytes(UInt64(value))
    }

    static func rate(_ bytesPerSec: Double) -> String {
        let clamped = max(0, bytesPerSec)
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var val = clamped
        var idx = 0
        while val >= 1024.0 && idx < units.count - 1 {
            val /= 1024.0
            idx += 1
        }
        if idx == 0 { return String(format: "%.0f B/s", val) }
        if val >= 100 { return String(format: "%.0f %@", val, units[idx]) }
        if val >= 10 { return String(format: "%.1f %@", val, units[idx]) }
        return String(format: "%.2f %@", val, units[idx])
    }

    static func percent(_ value: Double) -> String {
        let clamped = min(max(value, 0), 100)
        return String(format: "%.1f%%", clamped)
    }

    static func watts(_ value: Double?) -> String {
        guard let value else { return "--" }
        return String(format: "%.1f W", value)
    }

    static func tempC(_ value: Double?) -> String {
        guard let value else { return "--" }
        return String(format: "%.1f℃", value)
    }

    static func ghz(_ mhz: Int?) -> String {
        guard let mhz, mhz > 0 else { return "--" }
        return String(format: "%.2f GHz", Double(mhz) / 1000.0)
    }

    static func duration(seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let mins = (total % 3_600) / 60
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(mins) 分" }
        return "\(mins) 分钟"
    }

    static func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    static func historyTime(_ date: Date, range: HistoryRange) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        switch range {
        case .fifteenMin, .oneHour:
            formatter.dateFormat = "HH:mm:ss"
        case .oneDay:
            formatter.dateFormat = "HH:mm"
        case .sevenDays, .thirtyDays:
            formatter.dateFormat = "MM/dd HH:mm"
        }
        return formatter.string(from: date)
    }
}
