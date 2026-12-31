import Foundation
import SwiftUI

@MainActor
final class HistoryViewModel: ObservableObject {
    @Published var selectedRange: HistoryRange = .oneHour {
        didSet {
            if oldValue != selectedRange {
                load()
            }
        }
    }
    @Published private(set) var points: [HistoryPoint] = []
    @Published var selectedPoint: HistoryPoint? = nil
    @Published private(set) var isLoading = false

    private let store: HistoryStore
    private var loadTask: Task<Void, Never>?

    init(store: HistoryStore = HistoryStore()) {
        self.store = store
    }

    func load() {
        loadTask?.cancel()
        let range = selectedRange
        let store = self.store
        withAnimation(.easeInOut(duration: 0.18)) {
            isLoading = true
        }
        loadTask = Task { [weak self] in
            let fetched = await Task.detached(priority: .utility) {
                store.query(range: range)
            }.value
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.points = fetched
                self.selectedPoint = fetched.max(by: { $0.cpuPercent < $1.cpuPercent })
                self.isLoading = false
            }
        }
    }

    func clearHistory() {
        loadTask?.cancel()
        let store = self.store
        withAnimation(.easeInOut(duration: 0.18)) {
            isLoading = true
        }
        loadTask = Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                store.clearAll()
            }.value
            guard !Task.isCancelled, let self else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                self.points = []
                self.selectedPoint = nil
                self.isLoading = false
            }
        }
    }
}
