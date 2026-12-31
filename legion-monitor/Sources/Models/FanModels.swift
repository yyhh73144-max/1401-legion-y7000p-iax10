import Foundation

enum LegionFanMode: Int, CaseIterable, Identifiable, Codable, Sendable {
    case auto = 0
    case fullSpeed = 1
    case customCurve = 2
    case low = 3

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动"
        case .fullSpeed: return "全速"
        case .customCurve: return "自定义曲线"
        case .low: return "低速"
        }
    }

    var symbolName: String {
        switch self {
        case .auto: return "fan.fill"
        case .fullSpeed: return "wind"
        case .customCurve: return "slider.horizontal.3"
        case .low: return "leaf.fill"
        }
    }

    static func from(rawCode: Int) -> LegionFanMode? {
        LegionFanMode(rawValue: rawCode)
    }
}

struct FanCurvePreset: Identifiable, Sendable {
    let id: String
    let label: String
    let values: [Int]

    static let presets: [FanCurvePreset] = [
        FanCurvePreset(id: "quiet", label: "静音", values: [25, 30, 38, 46, 55, 64, 74, 84, 92, 100]),
        FanCurvePreset(id: "balanced", label: "均衡", values: [30, 38, 46, 56, 66, 76, 86, 95, 100, 100]),
        FanCurvePreset(id: "cool", label: "强冷", values: [45, 55, 65, 75, 85, 92, 100, 100, 100, 100]),
    ]
}
