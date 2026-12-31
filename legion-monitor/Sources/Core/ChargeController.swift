import Foundation
import IOKit
import IOKit.ps

/// 通过 YogaSMC IdeaVPC 读写 EC ConservationMode，并与 IOPowerSources 对齐显示百分比与剩余时间。
/// 不触碰 RapidChargeMode（YogaSMC 1.5.3 上游 toggleRapidCharge 存在回写属性笔误）。
final class ChargeController: Sendable {
    static let modeChangedNotification = Notification.Name("org.local.LegionCharge.modeChanged")

    private static let vpcServiceName = "IdeaVPC"
    private static let batteryServiceName = "AppleSmartBattery"
    private static let conservationKey = "ConservationMode"
    private static let updateKey = "Update"
    private static let readbackDelayUs: useconds_t = 250_000

    private struct PowerSourceSummary {
        var displayPercent: Int?
        var timeToFullMinutes: Int?
        var timeToEmptyMinutes: Int?
        var healthLabel: String?
        var isCharging: Bool?
        var isExternalConnected: Bool?
    }

    func readSnapshot(forceECUpdate: Bool = true) throws -> BatterySnapshot {
        let vpc = try openService(Self.vpcServiceName)
        defer { IOObjectRelease(vpc) }

        if forceECUpdate {
            _ = IORegistryEntrySetCFProperties(vpc, [Self.updateKey: true] as CFDictionary)
            usleep(120_000)
        }

        guard let isConservation = readBoolProperty(vpc, key: Self.conservationKey) else {
            throw ChargeControlError.missingProperty(Self.conservationKey)
        }
        let mode: ChargeMode = isConservation ? .conservation : .full
        let ps = readPowerSourceSummary()

        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(Self.batteryServiceName))
        guard battery != 0 else {
            return BatterySnapshot(
                mode: mode,
                displayPercent: ps.displayPercent,
                currentCapacityMah: 0,
                maxCapacityMah: 0,
                designCapacityMah: 0,
                rawStateOfChargePercent: nil,
                isExternalConnected: ps.isExternalConnected ?? false,
                isCharging: ps.isCharging ?? false,
                isFullyCharged: false,
                timeToFullMinutes: ps.timeToFullMinutes,
                timeToEmptyMinutes: ps.timeToEmptyMinutes,
                voltageMv: 0,
                amperageMa: 0,
                cycleCount: 0,
                rawTemperatureDeciKelvin: nil,
                healthLabel: ps.healthLabel,
                updatedAt: Date()
            )
        }
        defer { IOObjectRelease(battery) }

        let batteryData = readDictProperty(battery, key: "BatteryData")
        let soc = intValue(from: batteryData?["StateOfCharge"])
        let designCapacity = readIntProperty(battery, key: "DesignCapacity")
            ?? intValue(from: batteryData?["DesignCapacity"])
            ?? 0
        let currentCapacity = readIntProperty(battery, key: "AppleRawCurrentCapacity")
            ?? readIntProperty(battery, key: "CurrentCapacity")
            ?? 0
        let maxCapacity = readIntProperty(battery, key: "AppleRawMaxCapacity")
            ?? readIntProperty(battery, key: "MaxCapacity")
            ?? 0
        let voltageMv = readIntProperty(battery, key: "Voltage") ?? 0
        let amperageMa = readIntProperty(battery, key: "InstantAmperage")
            ?? readIntProperty(battery, key: "Amperage")
            ?? 0
        let cycleCount = readIntProperty(battery, key: "CycleCount") ?? 0
        let rawTemp = readIntProperty(battery, key: "Temperature")
        let externalConnected = ps.isExternalConnected ?? readBoolProperty(battery, key: "ExternalConnected") ?? false
        let isCharging = ps.isCharging ?? readBoolProperty(battery, key: "IsCharging") ?? false
        let isFullyCharged = readBoolProperty(battery, key: "FullyCharged") ?? false

        return BatterySnapshot(
            mode: mode,
            displayPercent: ps.displayPercent,
            currentCapacityMah: currentCapacity,
            maxCapacityMah: maxCapacity,
            designCapacityMah: designCapacity,
            rawStateOfChargePercent: soc,
            isExternalConnected: externalConnected,
            isCharging: isCharging,
            isFullyCharged: isFullyCharged,
            timeToFullMinutes: ps.timeToFullMinutes,
            timeToEmptyMinutes: ps.timeToEmptyMinutes,
            voltageMv: voltageMv,
            amperageMa: amperageMa,
            cycleCount: cycleCount,
            rawTemperatureDeciKelvin: rawTemp,
            healthLabel: ps.healthLabel,
            updatedAt: Date()
        )
    }

    func setMode(_ target: ChargeMode) throws -> BatterySnapshot {
        let vpc = try openService(Self.vpcServiceName)
        defer { IOObjectRelease(vpc) }

        let kr = IORegistryEntrySetCFProperties(
            vpc,
            [Self.conservationKey: target.conservationEnabled] as CFDictionary
        )
        guard kr == KERN_SUCCESS else {
            throw ChargeControlError.writeFailed(kernReturn: kr)
        }

        usleep(Self.readbackDelayUs)
        let snapshot = try readSnapshot(forceECUpdate: true)
        guard snapshot.mode == target else {
            throw ChargeControlError.verificationMismatch(expected: target, actual: snapshot.mode)
        }
        return snapshot
    }

    func toggleMode() throws -> BatterySnapshot {
        let current = try readSnapshot(forceECUpdate: true)
        return try setMode(current.mode.opposite)
    }

    static func broadcastModeChanged(_ mode: ChargeMode) {
        DistributedNotificationCenter.default().postNotificationName(
            modeChangedNotification,
            object: mode.rawValue,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func readPowerSourceSummary() -> PowerSourceSummary {
        var summary = PowerSourceSummary()
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return summary
        }

        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let type = desc[kIOPSTypeKey] as? String, type != kIOPSInternalBatteryType {
                continue
            }
            if let current = intValue(from: desc[kIOPSCurrentCapacityKey]),
               let maxCap = intValue(from: desc[kIOPSMaxCapacityKey]),
               maxCap > 0 {
                let pct = Int((Double(current) / Double(maxCap) * 100.0).rounded())
                summary.displayPercent = min(max(pct, 0), 100)
            }
            if let ttf = intValue(from: desc[kIOPSTimeToFullChargeKey]), ttf >= 0 {
                summary.timeToFullMinutes = ttf
            }
            if let tte = intValue(from: desc[kIOPSTimeToEmptyKey]), tte >= 0 {
                summary.timeToEmptyMinutes = tte
            }
            if let health = desc[kIOPSBatteryHealthKey] as? String, !health.isEmpty {
                summary.healthLabel = health
            }
            if let charging = desc[kIOPSIsChargingKey] as? Bool {
                summary.isCharging = charging
            }
            if let state = desc[kIOPSPowerSourceStateKey] as? String {
                summary.isExternalConnected = (state == kIOPSACPowerValue)
            }
            break
        }
        return summary
    }

    private func openService(_ name: String) throws -> io_service_t {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
        guard service != 0 else {
            throw ChargeControlError.serviceNotFound(name)
        }
        return service
    }

    private func readBoolProperty(_ service: io_service_t, key: String) -> Bool? {
        guard let raw = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return (raw as? NSNumber)?.boolValue
    }

    private func readIntProperty(_ service: io_service_t, key: String) -> Int? {
        guard let raw = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return intValue(from: raw)
    }

    private func readDictProperty(_ service: io_service_t, key: String) -> [String: Any]? {
        guard let raw = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return raw as? [String: Any]
    }

    private func intValue(from value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        return number.intValue
    }
}
