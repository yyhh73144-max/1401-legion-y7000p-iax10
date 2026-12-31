import Foundation

enum LegionPerformanceMode: Int, CaseIterable, Identifiable, Codable, Sendable {
    case quiet = 1
    case balanced = 2
    case performance = 3
    case extreme = 224
    case custom = 255

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .quiet: return "安静"
        case .balanced: return "均衡"
        case .performance: return "野兽"
        case .extreme: return "极客"
        case .custom: return "自定义"
        }
    }

    static func from(rawCode: Int) -> LegionPerformanceMode? {
        switch rawCode {
        case 1: return .quiet
        case 2: return .balanced
        case 3: return .performance
        case 224: return .extreme
        case 255: return .custom
        default: return nil
        }
    }
}

struct PowerSnapshot: Equatable, Sendable {
    let ecModeRaw: Int?
    let ecModeName: String
    let acConnected: Bool?
    let targetPl1Watts: Int?
    let targetPl2Watts: Int?
    let activePl1Watts: Int?
    let activePl2Watts: Int?
    let hwMaxPl1Watts: Int?
    let hwMaxPl2Watts: Int?
    let tauSeconds: Int?
    let guardEnabled: Bool?
    let guardCapWatts: Int?
    let skinGuardEnabled: Bool?
    let skinSensorTempC: Int?
    let skinCapWatts: Int?
    let ecPackageTempC: Int?
    let ecPackageWatts: Int?
    let cpuPackageWatts: Double?
    let cpuPackageTempC: Double?
    let iaWatts: Double?
    let igpuPowerWatts: Double?
    let batteryWatts: Double?
    let gpuPowerWatts: Double?
    let fanModeRaw: Int?
    let fanFullSpeedState: String?
    let fan0Rpm: Int?
    let fan1Rpm: Int?
    let smcFanRpms: [Int]
    let fanCurveValues: [Int]
    let customPl1Watts: Int?
    let customPl2Watts: Int?
    let rawEcStatus: String
    let rawCpuStatus: String

    init(
        ecModeRaw: Int?,
        ecModeName: String,
        acConnected: Bool?,
        targetPl1Watts: Int?,
        targetPl2Watts: Int?,
        activePl1Watts: Int?,
        activePl2Watts: Int?,
        hwMaxPl1Watts: Int?,
        hwMaxPl2Watts: Int?,
        tauSeconds: Int?,
        guardEnabled: Bool?,
        guardCapWatts: Int?,
        skinGuardEnabled: Bool?,
        skinSensorTempC: Int?,
        skinCapWatts: Int?,
        ecPackageTempC: Int?,
        ecPackageWatts: Int?,
        cpuPackageWatts: Double?,
        cpuPackageTempC: Double?,
        iaWatts: Double? = nil,
        igpuPowerWatts: Double? = nil,
        batteryWatts: Double?,
        gpuPowerWatts: Double?,
        fanModeRaw: Int? = nil,
        fanFullSpeedState: String? = nil,
        fan0Rpm: Int? = nil,
        fan1Rpm: Int? = nil,
        smcFanRpms: [Int] = [],
        fanCurveValues: [Int] = [],
        customPl1Watts: Int? = nil,
        customPl2Watts: Int? = nil,
        rawEcStatus: String,
        rawCpuStatus: String
    ) {
        self.ecModeRaw = ecModeRaw
        self.ecModeName = ecModeName
        self.acConnected = acConnected
        self.targetPl1Watts = targetPl1Watts
        self.targetPl2Watts = targetPl2Watts
        self.activePl1Watts = activePl1Watts
        self.activePl2Watts = activePl2Watts
        self.hwMaxPl1Watts = hwMaxPl1Watts
        self.hwMaxPl2Watts = hwMaxPl2Watts
        self.tauSeconds = tauSeconds
        self.guardEnabled = guardEnabled
        self.guardCapWatts = guardCapWatts
        self.skinGuardEnabled = skinGuardEnabled
        self.skinSensorTempC = skinSensorTempC
        self.skinCapWatts = skinCapWatts
        self.ecPackageTempC = ecPackageTempC
        self.ecPackageWatts = ecPackageWatts
        self.cpuPackageWatts = cpuPackageWatts
        self.cpuPackageTempC = cpuPackageTempC
        self.iaWatts = iaWatts
        self.igpuPowerWatts = igpuPowerWatts
        self.batteryWatts = batteryWatts
        self.gpuPowerWatts = gpuPowerWatts
        self.fanModeRaw = fanModeRaw
        self.fanFullSpeedState = fanFullSpeedState
        self.fan0Rpm = fan0Rpm
        self.fan1Rpm = fan1Rpm
        self.smcFanRpms = smcFanRpms
        self.fanCurveValues = fanCurveValues
        self.customPl1Watts = customPl1Watts
        self.customPl2Watts = customPl2Watts
        self.rawEcStatus = rawEcStatus
        self.rawCpuStatus = rawCpuStatus
    }

    var performanceMode: LegionPerformanceMode? {
        ecModeRaw.flatMap(LegionPerformanceMode.from(rawCode:))
    }

    var fanMode: LegionFanMode? {
        fanModeRaw.flatMap(LegionFanMode.from(rawCode:))
    }

    var effectiveFanRpms: [Int] {
        let ec = [fan0Rpm, fan1Rpm].compactMap { $0 }.filter { $0 > 0 }
        if !ec.isEmpty { return ec }
        return smcFanRpms.filter { $0 > 0 }
    }

    var hasLiveFanRpm: Bool {
        !effectiveFanRpms.isEmpty
    }

    /// 优先取 LegionCpuPower 读数，缺失时回退 LegionECMode 读数。
    var effectiveCpuWatts: Double? {
        cpuPackageWatts ?? ecPackageWatts.map(Double.init)
    }

    var effectiveCpuTempC: Double? {
        cpuPackageTempC ?? ecPackageTempC.map(Double.init)
    }

    /// PKG 封装功耗包含 IA (PP0)、核显 GT (PP1) 与 Uncore/SA，仅在非负时返回估算残差。
    var uncoreEstimatedWatts: Double? {
        guard let pkg = effectiveCpuWatts, let ia = iaWatts else { return nil }
        let residual = pkg - ia - (igpuPowerWatts ?? 0.0)
        return residual >= 0 ? residual : nil
    }
}
