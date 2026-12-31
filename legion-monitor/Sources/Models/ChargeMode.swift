import Foundation

enum ChargeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case conservation
    case full

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .conservation: return "保护电池"
        case .full: return "充满电"
        }
    }

    var shortName: String {
        switch self {
        case .conservation: return "保护 (~80%)"
        case .full: return "充满 (100%)"
        }
    }

    var detailDescription: String {
        switch self {
        case .conservation: return "接电时将电量维持在约 80%，减缓电池循环老化"
        case .full: return "接电时允许充至 100%，适合外出携带使用"
        }
    }

    var symbolName: String {
        switch self {
        case .conservation: return "leaf.circle.fill"
        case .full: return "bolt.circle.fill"
        }
    }

    var opposite: ChargeMode {
        self == .conservation ? .full : .conservation
    }

    var conservationEnabled: Bool {
        self == .conservation
    }
}
