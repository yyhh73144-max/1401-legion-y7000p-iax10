import Foundation
import SwiftUI

@MainActor
final class LayoutViewModel: ObservableObject {
    @Published private(set) var config: AppLayoutConfig
    @Published var selectedDestination: TabDestination = .builtin(.overview)
    @Published var isEditingLayout = false
    @Published var selectedPerformanceMetric: PerformanceMetricKind = .cpu

    private let store: LayoutStore
    private let saveQueue = DispatchQueue(label: "org.local.LegionMonitor.layoutSave", qos: .utility)

    init(store: LayoutStore = LayoutStore()) {
        self.store = store
        let loaded = store.load()
        self.config = loaded
        if let firstVisible = loaded.builtinTabOrder.first(where: { !loaded.hiddenBuiltinTabs.contains($0) }) {
            self.selectedDestination = .builtin(firstVisible)
        }
    }

    var visibleBuiltinTabs: [BuiltinPage] {
        let hidden = Set(config.hiddenBuiltinTabs)
        return config.builtinTabOrder.filter { !hidden.contains($0) }
    }

    func setNavigationMode(_ mode: NavigationMode) {
        guard config.navigationMode != mode else { return }
        mutate { $0.navigationMode = mode }
    }

    func setTheme(_ theme: ThemePreference) {
        guard config.theme != theme else { return }
        mutate { $0.theme = theme }
    }

    func setRefreshInterval(_ interval: Double) {
        let clamped = min(max(interval, 0.5), 5.0)
        guard config.refreshIntervalSeconds != clamped else { return }
        mutate { $0.refreshIntervalSeconds = clamped }
    }

    func setShowMenuBarPercent(_ show: Bool) {
        guard config.showMenuBarPercent != show else { return }
        mutate { $0.showMenuBarPercent = show }
    }

    func toggleMenuBarItem(_ item: MenuBarItemKind) {
        mutate { cfg in
            if let idx = cfg.menuBarItems.firstIndex(of: item) {
                guard cfg.menuBarItems.count > 1 else { return }
                cfg.menuBarItems.remove(at: idx)
            } else {
                cfg.menuBarItems.append(item)
                cfg.menuBarItems.sort {
                    (MenuBarItemKind.allCases.firstIndex(of: $0) ?? 0) < (MenuBarItemKind.allCases.firstIndex(of: $1) ?? 0)
                }
            }
        }
    }

    func setSidebarWidth(_ width: Double, animated: Bool = false) {
        let clamped = min(
            max(width, AppLayoutConfig.sidebarWidthRange.lowerBound),
            AppLayoutConfig.sidebarWidthRange.upperBound
        )
        guard abs(config.sidebarWidth - clamped) > 0.2 else { return }
        mutate(animated: animated) { $0.sidebarWidth = clamped }
    }

    func addPopoverWidget(kind: PopoverWidgetKind, style: PopoverWidgetStyle? = nil) {
        guard !config.popoverWidgets.contains(where: { $0.kind == kind }) else { return }
        mutate { cfg in
            cfg.popoverWidgets.append(PopoverWidgetConfig(kind: kind, style: style))
        }
    }

    func removePopoverWidget(id: UUID) {
        mutate { cfg in
            cfg.popoverWidgets.removeAll { $0.id == id }
        }
    }

    func togglePopoverWidgetStyle(id: UUID) {
        mutate { cfg in
            guard let idx = cfg.popoverWidgets.firstIndex(where: { $0.id == id }) else { return }
            cfg.popoverWidgets[idx].style = cfg.popoverWidgets[idx].style == .compact ? .detailed : .compact
        }
    }

    func movePopoverWidget(id: UUID, offset: Int) {
        mutate { cfg in
            guard let idx = cfg.popoverWidgets.firstIndex(where: { $0.id == id }) else { return }
            let target = idx + offset
            guard cfg.popoverWidgets.indices.contains(target) else { return }
            let item = cfg.popoverWidgets.remove(at: idx)
            cfg.popoverWidgets.insert(item, at: target)
        }
    }

    func movePopoverWidget(dragging: UUID, to target: UUID) {
        guard dragging != target else { return }
        mutate { cfg in
            guard let from = cfg.popoverWidgets.firstIndex(where: { $0.id == dragging }),
                  let to = cfg.popoverWidgets.firstIndex(where: { $0.id == target }) else {
                return
            }
            let item = cfg.popoverWidgets.remove(at: from)
            cfg.popoverWidgets.insert(item, at: to)
        }
    }

    func resetPopoverWidgets() {
        mutate { cfg in
            cfg.popoverWidgets = PopoverWidgetConfig.makeDefaultList()
        }
    }

    func toggleTabVisibility(_ page: BuiltinPage) {
        mutate { cfg in
            if let idx = cfg.hiddenBuiltinTabs.firstIndex(of: page) {
                cfg.hiddenBuiltinTabs.remove(at: idx)
            } else {
                let remaining = cfg.builtinTabOrder.filter { $0 != page && !cfg.hiddenBuiltinTabs.contains($0) }
                guard !remaining.isEmpty else { return }
                cfg.hiddenBuiltinTabs.append(page)
                if selectedDestination == .builtin(page), let next = remaining.first {
                    selectedDestination = .builtin(next)
                }
            }
        }
    }

    func moveBuiltinTab(dragging: BuiltinPage, to target: BuiltinPage) {
        guard dragging != target else { return }
        mutate { cfg in
            guard let from = cfg.builtinTabOrder.firstIndex(of: dragging),
                  let to = cfg.builtinTabOrder.firstIndex(of: target) else {
                return
            }
            let item = cfg.builtinTabOrder.remove(at: from)
            cfg.builtinTabOrder.insert(item, at: to)
        }
    }

    func moveCard(in groupID: UUID?, dragging: UUID, to target: UUID) {
        guard dragging != target else { return }
        mutateCards(in: groupID) { cards in
            guard let from = cards.firstIndex(where: { $0.id == dragging }),
                  let to = cards.firstIndex(where: { $0.id == target }) else {
                return
            }
            let item = cards.remove(at: from)
            cards.insert(item, at: to)
        }
    }

    func setCardSpan(in groupID: UUID?, cardID: UUID, span: DashboardCardSpan) {
        mutateCards(in: groupID) { cards in
            guard let idx = cards.firstIndex(where: { $0.id == cardID }) else { return }
            cards[idx].span = span
        }
    }

    func toggleCardHidden(in groupID: UUID?, cardID: UUID) {
        mutateCards(in: groupID) { cards in
            guard let idx = cards.firstIndex(where: { $0.id == cardID }) else { return }
            cards[idx].isHidden.toggle()
        }
    }

    func addCard(in groupID: UUID?, kind: DashboardCardKind) {
        mutateCards(in: groupID) { cards in
            cards.append(DashboardCardConfig(kind: kind))
        }
    }

    func removeCard(in groupID: UUID?, cardID: UUID) {
        mutateCards(in: groupID) { cards in
            cards.removeAll { $0.id == cardID }
        }
    }

    @discardableResult
    func createCustomTab(name: String, symbolName: String = "rectangle.grid.2x2") -> CustomTabGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = CustomTabGroup(
            name: trimmed.isEmpty ? "自定义视图" : trimmed,
            symbolName: symbolName,
            cards: [
                DashboardCardConfig(kind: .cpuSummary, span: .medium),
                DashboardCardConfig(kind: .memorySummary, span: .small),
            ]
        )
        mutate { cfg in
            cfg.customTabs.append(group)
            selectedDestination = .custom(group.id)
        }
        return group
    }

    func renameCustomTab(id: UUID, name: String, symbolName: String? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutate { cfg in
            guard let idx = cfg.customTabs.firstIndex(where: { $0.id == id }) else { return }
            cfg.customTabs[idx].name = trimmed
            if let symbolName, !symbolName.isEmpty {
                cfg.customTabs[idx].symbolName = symbolName
            }
        }
    }

    func deleteCustomTab(id: UUID) {
        mutate { cfg in
            cfg.customTabs.removeAll { $0.id == id }
            if selectedDestination == .custom(id) {
                if let fallback = cfg.builtinTabOrder.first(where: { !cfg.hiddenBuiltinTabs.contains($0) }) {
                    selectedDestination = .builtin(fallback)
                } else {
                    selectedDestination = .builtin(.overview)
                }
            }
        }
    }

    func moveCustomTab(dragging: UUID, to target: UUID) {
        guard dragging != target else { return }
        mutate { cfg in
            guard let from = cfg.customTabs.firstIndex(where: { $0.id == dragging }),
                  let to = cfg.customTabs.firstIndex(where: { $0.id == target }) else {
                return
            }
            let item = cfg.customTabs.remove(at: from)
            cfg.customTabs.insert(item, at: to)
        }
    }

    func resetToDefault() {
        mutate { cfg in
            cfg = .makeDefault()
            selectedDestination = .builtin(.overview)
            isEditingLayout = false
        }
    }

    private func mutateCards(in groupID: UUID?, _ transform: (inout [DashboardCardConfig]) -> Void) {
        mutate { cfg in
            if let groupID {
                guard let idx = cfg.customTabs.firstIndex(where: { $0.id == groupID }) else { return }
                transform(&cfg.customTabs[idx].cards)
            } else {
                transform(&cfg.overviewCards)
            }
        }
    }

    private func mutate(animated: Bool = true, _ transform: (inout AppLayoutConfig) -> Void) {
        if animated {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                transform(&config)
            }
        } else {
            transform(&config)
        }
        let snapshot = config
        let store = self.store
        saveQueue.async {
            do {
                try store.save(snapshot)
            } catch {
                NSLog("LegionMonitor.LayoutViewModel: 保存布局失败 (%@)", error.localizedDescription)
            }
        }
    }
}
