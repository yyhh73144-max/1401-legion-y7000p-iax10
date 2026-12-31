import Foundation

enum ChargeControlError: LocalizedError, Sendable {
    case serviceNotFound(String)
    case missingProperty(String)
    case writeFailed(kernReturn: Int32)
    case verificationMismatch(expected: ChargeMode, actual: ChargeMode)
    case privilegedActionFailed(String)
    case invalidArgument(String)

    var errorDescription: String? {
        switch self {
        case .serviceNotFound(let name):
            return "未找到内核服务 \(name)，请确认 YogaSMC.kext 已正常加载。"
        case .missingProperty(let key):
            return "无法从 EC 读取属性 \(key)。"
        case .writeFailed(let kr):
            return String(format: "写入 EC 失败（IOReturn 0x%x）。", UInt32(bitPattern: kr))
        case .verificationMismatch(let expected, let actual):
            return "写入后回读不一致：期望\(expected.displayName)，实际为\(actual.displayName)。"
        case .privilegedActionFailed(let detail):
            return "提权操作失败：\(detail)"
        case .invalidArgument(let arg):
            return "不支持的参数：\(arg)"
        }
    }
}
