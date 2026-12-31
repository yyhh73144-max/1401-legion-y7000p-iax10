import Foundation
import SwiftUI

@MainActor
final class ChargeViewModel: ObservableObject {
    @Published private(set) var snapshot: BatterySnapshot?
    @Published private(set) var activeMode: ChargeMode = .conservation
    @Published private(set) var isRefreshing = false
    @Published private(set) var isSwitching = false
    @Published private(set) var errorMessage: String?
    @Published var launchAtLogin: Bool = LoginItemManager.isEnabled
    @Published private(set) var loginStatusHint: String = LoginItemManager.statusDescription

    var onSnapshotUpdated: ((BatterySnapshot) -> Void)?

    private let controller: ChargeController
    private var inFlightTask: Task<Void, Never>?
    private var followUpTask: Task<Void, Never>?
    private var requestRevision: UInt64 = 0

    init(controller: ChargeController = ChargeController()) {
        self.controller = controller
    }

    func refresh(forceECUpdate: Bool = true) {
        followUpTask?.cancel()
        inFlightTask?.cancel()
        requestRevision &+= 1
        let revision = requestRevision
        let controller = self.controller

        withAnimation(.easeInOut(duration: 0.2)) {
            isRefreshing = true
        }

        inFlightTask = Task {
            do {
                let latest = try await Task.detached(priority: .userInitiated) {
                    try controller.readSnapshot(forceECUpdate: forceECUpdate)
                }.value
                guard !Task.isCancelled, revision == self.requestRevision else { return }
                self.apply(snapshot: latest, clearError: true)
            } catch {
                guard !Task.isCancelled, revision == self.requestRevision else { return }
                withAnimation(.easeInOut(duration: 0.22)) {
                    self.errorMessage = error.localizedDescription
                }
            }
            if revision == self.requestRevision {
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.isRefreshing = false
                }
            }
        }
    }

    func switchMode(to target: ChargeMode) {
        guard !isSwitching || activeMode != target else { return }
        followUpTask?.cancel()
        inFlightTask?.cancel()
        requestRevision &+= 1
        let revision = requestRevision
        let controller = self.controller
        let previousMode = activeMode

        withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
            activeMode = target
            isSwitching = true
            errorMessage = nil
        }

        inFlightTask = Task {
            do {
                let updated = try await Task.detached(priority: .userInitiated) {
                    try controller.setMode(target)
                }.value
                guard !Task.isCancelled, revision == self.requestRevision else { return }
                self.apply(snapshot: updated, clearError: true)
                ChargeController.broadcastModeChanged(updated.mode)
                self.scheduleFollowUpRefresh(revision: revision)
            } catch {
                guard !Task.isCancelled, revision == self.requestRevision else { return }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                    self.activeMode = previousMode
                    self.errorMessage = error.localizedDescription
                }
            }
            if revision == self.requestRevision {
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.isSwitching = false
                }
            }
        }
    }

    func toggleMode() {
        switchMode(to: activeMode.opposite)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItemManager.setEnabled(enabled)
            withAnimation(.easeInOut(duration: 0.2)) {
                launchAtLogin = LoginItemManager.isEnabled
                loginStatusHint = LoginItemManager.statusDescription
                errorMessage = nil
            }
        } catch {
            withAnimation(.easeInOut(duration: 0.2)) {
                launchAtLogin = LoginItemManager.isEnabled
                loginStatusHint = LoginItemManager.statusDescription
                errorMessage = "设置开机自启失败：\(error.localizedDescription)"
            }
        }
    }

    func dismissError() {
        withAnimation(.easeInOut(duration: 0.2)) {
            errorMessage = nil
        }
    }

    func cancelPendingTasks() {
        inFlightTask?.cancel()
        followUpTask?.cancel()
        inFlightTask = nil
        followUpTask = nil
    }

    /// EC 切换后 SMCBatteryManager 约需 1~3 秒刷新 IsCharging/Amperage，延迟回读一次同步功率与图标。
    private func scheduleFollowUpRefresh(revision: UInt64) {
        let controller = self.controller
        followUpTask = Task {
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, revision == self.requestRevision else { return }
            if let settled = try? await Task.detached(priority: .utility, operation: {
                try controller.readSnapshot(forceECUpdate: false)
            }).value {
                guard !Task.isCancelled, revision == self.requestRevision else { return }
                self.apply(snapshot: settled, clearError: false)
            }
        }
    }

    private func apply(snapshot latest: BatterySnapshot, clearError: Bool) {
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            self.snapshot = latest
            self.activeMode = latest.mode
            if clearError {
                self.errorMessage = nil
            }
        }
        onSnapshotUpdated?(latest)
    }
}
