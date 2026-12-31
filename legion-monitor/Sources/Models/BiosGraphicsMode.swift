import Foundation

/// 通过 LegionHybrid 读取固件 ACPI `MXDS(0)` 判定的 BIOS 显卡直连/混合模式。
enum BiosGraphicsMode: Int, Equatable, Sendable {
    case unknown = 0
    case hybrid = 1
    case discrete = 2

    var displayName: String {
        switch self {
        case .unknown: return "未知"
        case .hybrid: return "BIOS 混合"
        case .discrete: return "BIOS 独显直连"
        }
    }

    var shortName: String {
        switch self {
        case .unknown: return "--"
        case .hybrid: return "混合"
        case .discrete: return "BIOS 独显"
        }
    }

    static func from(rawMuxState: Int?) -> BiosGraphicsMode {
        guard let rawMuxState else { return .unknown }
        return BiosGraphicsMode(rawValue: rawMuxState) ?? .unknown
    }
}
