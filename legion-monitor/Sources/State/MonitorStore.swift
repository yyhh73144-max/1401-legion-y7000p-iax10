import Foundation
import SwiftUI

/// 全局遥测状态中心：后台按刷新间隔采集全机指标，每 ~2s 写入历史库；暂停时仅冻结界面显示不停止历史记录。
@MainActor
final class MonitorStore: ObservableObject {
    private static let maxLiveHistory = 180
    private static let historyWriteInterval: TimeInterval = 2.0
    private static let batteryRefreshInterval: TimeInterval = 3.0

    @Published private(set) var latest: TelemetrySample?
    @Published private(set) var history: [TelemetrySample] = []
    @Published private(set) var isPaused = false
    @Published private(set) var uptimeSeconds: TimeInterval = ProcessInfo.processInfo.systemUptime
    @Published private(set) var lastError: String?
    @Published private(set) var statusToast: String?
    @Published private(set) var isApplyingControl = false
    @Published private(set) var isPasswordlessHelperInstalled = PrivilegedHelperManager.isInstalled

    let historyStore: HistoryStore

    private let cpuCollector = CpuCollector()
    private let intelFreqCollector = IntelFreqCollector()
    private let smcFanReader = SmcFanReader()
    private let memoryCollector = MemoryCollector()
    private let diskCollector = DiskCollector()
    private let networkCollector = NetworkCollector()
    private let historyProcessCollector = ProcessCollector()
    private let chargeController = ChargeController()
    private let gpuProvider: any GpuSensorProvider

    private var refreshInterval: TimeInterval
    private var pollingTask: Task<Void, Never>?
    private var actionTask: Task<Void, Never>?
    private var lastSampleUptime: TimeInterval = 0
    private var lastHistoryWriteUptime: TimeInterval = 0
    private var lastBatteryReadUptime: TimeInterval = 0
    private var cachedBattery: BatterySnapshot?
    private var sharedTopProcesses: [SpikeProcess] = []
    private var sharedTopProcessesUptime: TimeInterval = 0
    private var isSampling = false

    init(
        historyStore: HistoryStore = HistoryStore(),
        gpuProvider: any GpuSensorProvider = NvrmSysctlCollector(),
        refreshInterval: TimeInterval = 1.0
    ) {
        self.historyStore = historyStore
        self.gpuProvider = gpuProvider
        self.refreshInterval = min(max(refreshInterval, 0.5), 5.0)
    }

    func start() {
        guard pollingTask == nil else { return }
        refreshNow()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let delayMs = Int((self.refreshInterval * 1000.0).rounded())
                try? await Task.sleep(for: .milliseconds(max(500, delayMs)))
                guard !Task.isCancelled else { break }
                self.sampleOnce(forceUIUpdate: false)
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        actionTask?.cancel()
        actionTask = nil
    }

    func setPaused(_ paused: Bool) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isPaused = paused
        }
        if !paused {
            refreshNow()
        }
    }

    func togglePause() {
        setPaused(!isPaused)
    }

    func setRefreshInterval(_ interval: TimeInterval) {
        refreshInterval = min(max(interval, 0.5), 5.0)
    }

    func refreshNow() {
        sampleOnce(forceUIUpdate: true)
    }

    func updateSharedTopProcesses(_ top: [SpikeProcess]) {
        sharedTopProcesses = top
        sharedTopProcessesUptime = ProcessInfo.processInfo.systemUptime
    }

    func updateBatterySnapshot(_ snapshot: BatterySnapshot) {
        cachedBattery = snapshot
        lastBatteryReadUptime = ProcessInfo.processInfo.systemUptime
        guard let current = latest, !isPaused else { return }
        latest = TelemetrySample(
            timestamp: current.timestamp,
            cpu: current.cpu,
            gpu: current.gpu,
            memory: current.memory,
            disk: current.disk,
            network: current.network,
            power: current.power,
            battery: snapshot
        )
    }

    func clearError() {
        withAnimation(.easeInOut(duration: 0.18)) {
            lastError = nil
        }
    }

    func dismissToast() {
        withAnimation(.easeInOut(duration: 0.18)) {
            statusToast = nil
        }
    }

    func refreshHelperStatus() {
        let installed = PrivilegedHelperManager.isInstalled
        if installed != isPasswordlessHelperInstalled {
            withAnimation(.easeInOut(duration: 0.2)) {
                isPasswordlessHelperInstalled = installed
            }
        }
    }

    func installPasswordlessHelper() {
        runControlAction(successToast: "已启用免密切换（仅授权白名单硬件参数）") {
            try PrivilegedHelperManager.install()
        }
    }

    func removePasswordlessHelper() {
        runControlAction(successToast: "已移除免密切换权限") {
            try PrivilegedHelperManager.remove()
        }
    }

    func applyEcMode(_ mode: LegionPerformanceMode) {
        runControlAction(successToast: "已切换为「\(mode.displayName)」模式") {
            try EcPowerCollector.setPerformanceMode(mode)
        }
    }

    func applyTuning(action: String, value: String, successToast: String) {
        runControlAction(successToast: successToast) {
            try PrivilegedHelperManager.apply(action: action, value: value)
        }
    }

    private func runControlAction(successToast: String, _ work: @escaping @Sendable () throws -> Void) {
        actionTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            isApplyingControl = true
            lastError = nil
        }
        actionTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated, operation: work).value
                guard !Task.isCancelled, let self else { return }
                let installed = PrivilegedHelperManager.isInstalled
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self.isPasswordlessHelperInstalled = installed
                    self.isApplyingControl = false
                    self.lastError = nil
                    self.statusToast = successToast
                }
                self.sampleOnce(forceUIUpdate: true)
            } catch {
                guard !Task.isCancelled, let self else { return }
                let installed = PrivilegedHelperManager.isInstalled
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.isPasswordlessHelperInstalled = installed
                    self.isApplyingControl = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    private func sampleOnce(forceUIUpdate: Bool) {
        guard !isSampling else { return }
        isSampling = true

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let delta = lastSampleUptime > 0 && nowUptime > lastSampleUptime ? (nowUptime - lastSampleUptime) : 0
        lastSampleUptime = nowUptime

        let shouldWriteHistory = (nowUptime - lastHistoryWriteUptime) >= Self.historyWriteInterval
            || lastHistoryWriteUptime == 0
        let shouldReadBattery = cachedBattery == nil
            || forceUIUpdate
            || (nowUptime - lastBatteryReadUptime) >= Self.batteryRefreshInterval

        let cpuCollector = self.cpuCollector
        let intelFreqCollector = self.intelFreqCollector
        let smcFanReader = self.smcFanReader
        let memoryCollector = self.memoryCollector
        let diskCollector = self.diskCollector
        let networkCollector = self.networkCollector
        let gpuProvider = self.gpuProvider
        let chargeController = self.chargeController
        let historyProcessCollector = self.historyProcessCollector
        let historyStore = self.historyStore
        let existingBattery = self.cachedBattery
        let cachedTop = (nowUptime - sharedTopProcessesUptime) <= 4.0 && !sharedTopProcesses.isEmpty
            ? sharedTopProcesses
            : nil

        Task.detached(priority: .utility) { [weak self] in
            let cpuStatus = SysctlReader.string("debug.legioncpu.status") ?? ""
            let freqSample = intelFreqCollector.readSample()
            let cpu = cpuCollector.readSample(cpuStatus: cpuStatus, freqSample: freqSample)
            let memory = memoryCollector.readSample()
            let disk = diskCollector.readSample(deltaSeconds: delta)
            let network = networkCollector.readSample(deltaSeconds: delta)
            let gpu = gpuProvider.readSample(deltaSeconds: delta, igpuPowerWatts: freqSample.raplGtWatts)
            let smcFans = smcFanReader.readFanRpms()

            var battery = existingBattery
            if shouldReadBattery, let fresh = try? chargeController.readSnapshot(forceECUpdate: false) {
                battery = fresh
            }

            let power = EcPowerCollector.collect(
                cpuStatus: cpuStatus,
                batteryWatts: battery?.watts,
                gpuWatts: gpu.powerWatts,
                raplPackageWatts: freqSample.raplPackageWatts,
                raplIaWatts: freqSample.raplIaWatts,
                raplGtWatts: freqSample.raplGtWatts,
                smcFanRpms: smcFans
            )
            let sample = TelemetrySample(
                timestamp: Date(),
                cpu: cpu,
                gpu: gpu,
                memory: memory,
                disk: disk,
                network: network,
                power: power,
                battery: battery
            )

            if shouldWriteHistory {
                // 主窗口活跃时直接复用 ProcessViewModel 的 top5 快照，避免重复全表扫描 400+ 进程。
                let top = cachedTop ?? historyProcessCollector.collectTop(limit: 5)
                historyStore.append(sample: sample, topProcesses: top)
            }

            let uptime = ProcessInfo.processInfo.systemUptime
            let refreshedBattery = shouldReadBattery ? battery : nil

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isSampling = false
                self.uptimeSeconds = uptime
                if let refreshedBattery {
                    self.cachedBattery = refreshedBattery
                    self.lastBatteryReadUptime = uptime
                }
                if shouldWriteHistory {
                    self.lastHistoryWriteUptime = uptime
                }
                guard !self.isPaused || forceUIUpdate else { return }
                // 实时采样高频追加不包裹隐式动画，避免多张图表每拍触发 RenderBox 整图插值重绘。
                self.latest = sample
                self.history.append(sample)
                if self.history.count > Self.maxLiveHistory {
                    self.history.removeFirst(self.history.count - Self.maxLiveHistory)
                }
            }
        }
    }
}
