import Foundation

struct CpuCoreUsage: Identifiable, Equatable, Sendable {
    let id: Int
    let total: Double
    let user: Double
    let system: Double
    let isFavoured: Bool
    let isEfficiencyHint: Bool
    let clockMhz: Int?

    init(
        id: Int,
        total: Double,
        user: Double,
        system: Double,
        isFavoured: Bool,
        isEfficiencyHint: Bool,
        clockMhz: Int? = nil
    ) {
        self.id = id
        self.total = total
        self.user = user
        self.system = system
        self.isFavoured = isFavoured
        self.isEfficiencyHint = isEfficiencyHint
        self.clockMhz = clockMhz
    }
}

struct CpuSnapshot: Equatable, Sendable {
    let totalUsage: Double
    let userUsage: Double
    let systemUsage: Double
    let idleUsage: Double
    let cores: [CpuCoreUsage]
    let logicalCores: Int
    let physicalCores: Int
    let loadAverage1m: Double
    let loadAverage5m: Double
    let loadAverage15m: Double
    let packageWatts: Double?
    let packageTempC: Double?
    let epp: Int?
    let schedMode: Int?
    let favouredMask: UInt64
    let avoidMask: UInt64
    let modelName: String
    let avgClockMhz: Int?
    let peakClockMhz: Int?
    let pCoreAvgClockMhz: Int?
    let eCoreAvgClockMhz: Int?
    let ringClockMhz: Int?
    let iaWatts: Double?

    init(
        totalUsage: Double,
        userUsage: Double,
        systemUsage: Double,
        idleUsage: Double,
        cores: [CpuCoreUsage],
        logicalCores: Int,
        physicalCores: Int,
        loadAverage1m: Double,
        loadAverage5m: Double,
        loadAverage15m: Double,
        packageWatts: Double?,
        packageTempC: Double?,
        epp: Int?,
        schedMode: Int?,
        favouredMask: UInt64,
        avoidMask: UInt64,
        modelName: String,
        avgClockMhz: Int? = nil,
        peakClockMhz: Int? = nil,
        pCoreAvgClockMhz: Int? = nil,
        eCoreAvgClockMhz: Int? = nil,
        ringClockMhz: Int? = nil,
        iaWatts: Double? = nil
    ) {
        self.totalUsage = totalUsage
        self.userUsage = userUsage
        self.systemUsage = systemUsage
        self.idleUsage = idleUsage
        self.cores = cores
        self.logicalCores = logicalCores
        self.physicalCores = physicalCores
        self.loadAverage1m = loadAverage1m
        self.loadAverage5m = loadAverage5m
        self.loadAverage15m = loadAverage15m
        self.packageWatts = packageWatts
        self.packageTempC = packageTempC
        self.epp = epp
        self.schedMode = schedMode
        self.favouredMask = favouredMask
        self.avoidMask = avoidMask
        self.modelName = modelName
        self.avgClockMhz = avgClockMhz
        self.peakClockMhz = peakClockMhz
        self.pCoreAvgClockMhz = pCoreAvgClockMhz
        self.eCoreAvgClockMhz = eCoreAvgClockMhz
        self.ringClockMhz = ringClockMhz
        self.iaWatts = iaWatts
    }
}
