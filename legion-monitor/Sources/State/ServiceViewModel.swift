import Foundation
import SwiftUI

@MainActor
final class ServiceViewModel: ObservableObject {
    @Published var searchText = ""
    @Published var scopeFilter: ServiceScope? = nil
    @Published private(set) var services: [LaunchServiceItem] = []
    @Published private(set) var pinnedLabels: Set<String> = []
    @Published private(set) var notes: [String: String] = [:]
    @Published private(set) var isLoading = false
    @Published var toastMessage: String? = nil

    private let manager = LaunchServiceManager()
    private let metaStore: ServiceMetaStore
    private let saveQueue = DispatchQueue(label: "org.local.LegionMonitor.serviceMetaSave", qos: .utility)
    private var loadTask: Task<Void, Never>?
    private var actionTask: Task<Void, Never>?

    init(metaStore: ServiceMetaStore = ServiceMetaStore()) {
        self.metaStore = metaStore
        let loaded = metaStore.load()
        self.pinnedLabels = loaded.pinnedLabels
        self.notes = loaded.notes
    }

    var filteredServices: [LaunchServiceItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = services.filter { item in
            if let scopeFilter, item.scope != scopeFilter {
                return false
            }
            guard !query.isEmpty else { return true }
            let note = notes[item.label]?.lowercased() ?? ""
            return item.label.lowercased().contains(query)
                || (item.programPath?.lowercased().contains(query) ?? false)
                || note.contains(query)
        }
        return filtered.sorted { lhs, rhs in
            let lPinned = pinnedLabels.contains(lhs.label)
            let rPinned = pinnedLabels.contains(rhs.label)
            if lPinned != rPinned { return lPinned }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }
    }

    func refresh() {
        loadTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            isLoading = true
        }
        let manager = self.manager
        loadTask = Task { [weak self] in
            let scanned = await Task.detached(priority: .utility) {
                manager.scanServices()
            }.value
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self.services = scanned
                self.isLoading = false
            }
        }
    }

    func togglePin(_ label: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
            if pinnedLabels.contains(label) {
                pinnedLabels.remove(label)
            } else {
                pinnedLabels.insert(label)
            }
        }
        persistMeta()
    }

    func updateNote(_ label: String, note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            notes.removeValue(forKey: label)
        } else {
            notes[label] = trimmed
        }
        persistMeta()
    }

    func setEnabled(_ item: LaunchServiceItem, enabled: Bool) {
        let manager = self.manager
        actionTask?.cancel()
        actionTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try manager.setEnabled(item: item, enabled: enabled)
                }.value
                guard let self else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self.toastMessage = "已\(enabled ? "启用" : "禁用")：\(item.label)"
                }
                self.refresh()
            } catch {
                guard let self else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self.toastMessage = "操作失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func restart(_ item: LaunchServiceItem) {
        let manager = self.manager
        actionTask?.cancel()
        actionTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try manager.restart(item: item)
                }.value
                guard let self else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self.toastMessage = "已重启服务：\(item.label)"
                }
                self.refresh()
            } catch {
                guard let self else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self.toastMessage = "重启失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func persistMeta() {
        let pinned = pinnedLabels
        let currentNotes = notes
        let store = metaStore
        saveQueue.async {
            do {
                try store.save(pinnedLabels: pinned, notes: currentNotes)
            } catch {
                NSLog("LegionMonitor.ServiceViewModel: 保存服务元数据失败 (%@)", error.localizedDescription)
            }
        }
    }
}
