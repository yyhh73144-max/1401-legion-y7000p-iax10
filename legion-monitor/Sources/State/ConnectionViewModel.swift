import Foundation
import SwiftUI

@MainActor
final class ConnectionViewModel: ObservableObject {
    @Published var searchText = ""
    @Published var protocolFilter: SocketProtocol? = nil
    @Published var stateFilter: String? = nil
    @Published private(set) var connections: [NetworkConnection] = []
    @Published private(set) var isLoading = false
    @Published var toastMessage: String? = nil

    private let collector = ConnectionCollector()
    private var loadTask: Task<Void, Never>?
    private var actionTask: Task<Void, Never>?

    var filteredConnections: [NetworkConnection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return connections.filter { conn in
            if let protocolFilter, conn.proto != protocolFilter {
                return false
            }
            if let stateFilter, !stateFilter.isEmpty, conn.state != stateFilter {
                return false
            }
            guard !query.isEmpty else { return true }
            return conn.processName.lowercased().contains(query)
                || String(conn.pid).contains(query)
                || conn.localAddress.lowercased().contains(query)
                || conn.remoteAddress.lowercased().contains(query)
                || String(conn.localPort).contains(query)
                || String(conn.remotePort).contains(query)
                || conn.state.lowercased().contains(query)
        }
    }

    func refresh() {
        loadTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            isLoading = true
        }
        let collector = self.collector
        loadTask = Task { [weak self] in
            let items = await Task.detached(priority: .utility) {
                collector.collect()
            }.value
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self.connections = items
                self.isLoading = false
            }
        }
    }

    func killOwner(pid: Int32, name: String) {
        actionTask?.cancel()
        actionTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ProcessActions.terminate(pid: pid)
                }.value
                guard let self else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self.toastMessage = "已请求结束 \(name) (\(pid))"
                }
                try? await Task.sleep(for: .milliseconds(450))
                self.refresh()
            } catch {
                guard let self else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self.toastMessage = "结束进程失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
