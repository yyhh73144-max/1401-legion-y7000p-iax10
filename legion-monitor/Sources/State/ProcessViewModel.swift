import AppKit
import Foundation
import SwiftUI

@MainActor
final class ProcessViewModel: ObservableObject {
    private static let maxSelectedHistory = 40

    @Published var searchText = ""
    @Published var viewMode: ProcessViewMode = .flat
    @Published var sortField: ProcessSortField = .cpu
    @Published var sortAscending = false
    @Published var categoryFilter: ProcessCategory? = nil
    @Published var selectedPid: Int32? = nil {
        didSet {
            if selectedPid != oldValue {
                selectedDetail = nil
                selectedCpuHistory = []
                if let pid = selectedPid {
                    loadDetail(for: pid)
                }
            }
        }
    }
    @Published private(set) var processes: [ProcessEntry] = []
    @Published private(set) var selectedDetail: ProcessDetailInfo? = nil
    @Published private(set) var selectedCpuHistory: [ChartSeriesPoint] = []
    @Published var collapsedPids: Set<Int32> = []
    @Published var isPaused = false
    @Published var toastMessage: String? = nil

    var onSnapshotRefreshed: (([SpikeProcess]) -> Void)?

    private let collector = ProcessCollector()
    private var pollingTask: Task<Void, Never>?
    private var actionTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var isCollecting = false
    private var historySeq = 0

    var filteredProcesses: [ProcessEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = processes.filter { entry in
            if let categoryFilter, entry.category != categoryFilter {
                return false
            }
            guard !query.isEmpty else { return true }
            return entry.name.lowercased().contains(query)
                || String(entry.pid).contains(query)
                || entry.userName.lowercased().contains(query)
                || (entry.bundleIdentifier?.lowercased().contains(query) ?? false)
                || entry.executablePath.lowercased().contains(query)
        }

        switch viewMode {
        case .flat:
            return sortedEntries(base)
        case .tree:
            // 搜索时临时忽略折叠状态，避免命中项被隐藏。
            return ProcessCollector.buildTree(base, collapsedPids: query.isEmpty ? collapsedPids : [])
        case .grouped:
            let order: [ProcessCategory] = [.app, .background, .system]
            return order.flatMap { cat in
                sortedEntries(base.filter { $0.category == cat })
            }
        }
    }

    var selectedProcess: ProcessEntry? {
        guard let selectedPid else { return nil }
        return processes.first { $0.pid == selectedPid }
    }

    func toggleTreeNode(_ pid: Int32) {
        withAnimation(MonitorTheme.Motion.snappy) {
            if collapsedPids.contains(pid) {
                collapsedPids.remove(pid)
            } else {
                collapsedPids.insert(pid)
            }
        }
    }

    func collapseAllTreeNodes() {
        let parents = Set(processes.map(\.ppid))
        withAnimation(MonitorTheme.Motion.standard) {
            collapsedPids = Set(processes.map(\.pid).filter { parents.contains($0) })
        }
    }

    func expandAllTreeNodes() {
        withAnimation(MonitorTheme.Motion.standard) {
            collapsedPids.removeAll()
        }
    }

    func loadDetail(for pid: Int32) {
        detailTask?.cancel()
        detailTask = Task { [weak self] in
            let info = await Task.detached(priority: .utility) {
                ProcessInspectorCollector.inspect(pid: pid)
            }.value
            guard !Task.isCancelled, let self, self.selectedPid == pid else { return }
            self.selectedDetail = info
        }
    }

    func start() {
        guard pollingTask == nil else { return }
        refresh()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2000))
                guard !Task.isCancelled, let self else { break }
                if !self.isPaused {
                    self.refresh()
                }
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        actionTask?.cancel()
        actionTask = nil
    }

    func refresh() {
        guard !isCollecting else { return }
        isCollecting = true

        var guiMap: [Int32: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            if let bundleId = app.bundleIdentifier, app.activationPolicy == .regular {
                guiMap[app.processIdentifier] = bundleId
            }
        }
        let collector = self.collector
        let bundleSnapshot = guiMap

        Task.detached(priority: .utility) { [weak self] in
            let entries = collector.collect(guiBundleMap: bundleSnapshot)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isCollecting = false
                guard !self.isPaused || self.processes.isEmpty else { return }
                self.processes = entries
                let top5 = entries
                    .sorted { lhs, rhs in
                        if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                        return lhs.memoryBytes > rhs.memoryBytes
                    }
                    .prefix(5)
                    .map { SpikeProcess(pid: $0.pid, name: $0.name, cpuPercent: $0.cpuPercent, memoryBytes: $0.memoryBytes) }
                self.onSnapshotRefreshed?(Array(top5))

                if let sel = self.selectedPid {
                    if let match = entries.first(where: { $0.pid == sel }) {
                        self.historySeq += 1
                        self.selectedCpuHistory.append(
                            ChartSeriesPoint(id: self.historySeq, date: Date(), value: match.cpuPercent)
                        )
                        if self.selectedCpuHistory.count > Self.maxSelectedHistory {
                            self.selectedCpuHistory.removeFirst(self.selectedCpuHistory.count - Self.maxSelectedHistory)
                        }
                    } else {
                        self.selectedPid = nil
                    }
                }
            }
        }
    }

    func setPaused(_ paused: Bool) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isPaused = paused
        }
        if !paused {
            refresh()
        }
    }

    func toggleSort(_ field: ProcessSortField) {
        withAnimation(.easeInOut(duration: 0.18)) {
            if sortField == field {
                sortAscending.toggle()
            } else {
                sortField = field
                sortAscending = (field == .name || field == .pid)
            }
        }
    }

    func terminate(_ process: ProcessEntry) {
        performAction(successMessage: "已发送结束信号：\(process.name) (\(process.pid))") {
            try ProcessActions.terminate(pid: process.pid)
        }
    }

    func forceKill(_ process: ProcessEntry) {
        performAction(successMessage: "已强制结束：\(process.name) (\(process.pid))") {
            try ProcessActions.forceKill(pid: process.pid)
        }
    }

    func toggleSuspend(_ process: ProcessEntry) {
        let label = process.isStopped ? "恢复" : "暂停"
        performAction(successMessage: "已\(label)：\(process.name) (\(process.pid))") {
            try ProcessActions.toggleSuspend(pid: process.pid, currentlyStopped: process.isStopped)
        }
    }

    func setNice(_ process: ProcessEntry, nice: Int32) {
        performAction(successMessage: "已调整优先级（nice \(nice)）：\(process.name)") {
            try ProcessActions.setNice(pid: process.pid, nice: nice)
        }
    }

    func revealInFinder(_ process: ProcessEntry) {
        ProcessActions.revealInFinder(path: process.executablePath)
    }

    private func performAction(successMessage: String, _ work: @escaping @Sendable () throws -> Void) {
        actionTask?.cancel()
        actionTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated, operation: work).value
                guard let self else { return }
                self.showToast(successMessage)
                try? await Task.sleep(for: .milliseconds(350))
                self.refresh()
            } catch {
                guard let self else { return }
                self.showToast("操作失败：\(error.localizedDescription)")
            }
        }
    }

    private func sortedEntries(_ entries: [ProcessEntry]) -> [ProcessEntry] {
        entries.sorted { lhs, rhs in
            let ordered: Bool
            switch sortField {
            case .cpu:
                ordered = lhs.cpuPercent == rhs.cpuPercent
                    ? lhs.memoryBytes < rhs.memoryBytes
                    : lhs.cpuPercent < rhs.cpuPercent
            case .memory:
                ordered = lhs.memoryBytes == rhs.memoryBytes
                    ? lhs.cpuPercent < rhs.cpuPercent
                    : lhs.memoryBytes < rhs.memoryBytes
            case .diskIO:
                ordered = lhs.totalDiskBytesPerSec < rhs.totalDiskBytesPerSec
            case .threads:
                ordered = lhs.threadCount < rhs.threadCount
            case .user:
                ordered = lhs.userName.localizedCaseInsensitiveCompare(rhs.userName) == .orderedAscending
            case .name:
                ordered = lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .pid:
                ordered = lhs.pid < rhs.pid
            }
            return sortAscending ? ordered : !ordered
        }
    }

    private func showToast(_ message: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            toastMessage = message
        }
    }
}
