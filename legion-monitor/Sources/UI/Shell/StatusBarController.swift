import AppKit
import Combine
import SwiftUI

@MainActor
final class StatusBarController: NSObject {
    let monitorStore = MonitorStore()
    let chargeViewModel = ChargeViewModel()
    let layoutViewModel = LayoutViewModel()
    let processViewModel = ProcessViewModel()
    let connectionViewModel = ConnectionViewModel()
    let serviceViewModel = ServiceViewModel()
    let historyViewModel = HistoryViewModel()

    private let statusItem: NSStatusItem
    private var panelController: StatusBarPanelController?
    private var cancellables = Set<AnyCancellable>()
    private var showWindowObserver: NSObjectProtocol?
    private var isWindowVisible = false

    private lazy var mainWindowController = MainWindowController(
        monitor: monitorStore,
        charge: chargeViewModel,
        layout: layoutViewModel,
        processVM: processViewModel,
        connectionVM: connectionViewModel,
        serviceVM: serviceViewModel,
        historyVM: historyViewModel,
        onVisibilityChanged: { [weak self] visible in
            self?.handleMainWindowVisibility(visible)
        },
        onCycleTab: { [weak self] delta in
            self?.cycleTab(delta: delta)
        }
    )

    private lazy var powerMonitor = PowerMonitor { [weak self] in
        self?.chargeViewModel.refresh(forceECUpdate: false)
    }

    init(openMainWindowOnLaunch: Bool = false) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        chargeViewModel.onSnapshotUpdated = { [weak self] snapshot in
            self?.updateStatusItem(snapshot)
            self?.monitorStore.updateBatterySnapshot(snapshot)
        }
        processViewModel.onSnapshotRefreshed = { [weak self] top in
            self?.monitorStore.updateSharedTopProcesses(top)
        }

        configureStatusButton()
        configurePopover()
        bindLayoutChanges()
        registerDistributedNotification()

        monitorStore.setRefreshInterval(layoutViewModel.config.refreshIntervalSeconds)
        monitorStore.start()
        powerMonitor.start()
        chargeViewModel.refresh(forceECUpdate: true)

        if openMainWindowOnLaunch {
            showMainWindow()
        }
    }

    func showMainWindow() {
        panelController?.close()
        mainWindowController.showWindowAndActivate()
    }

    func shutdown() {
        if let showWindowObserver {
            DistributedNotificationCenter.default().removeObserver(showWindowObserver)
            self.showWindowObserver = nil
        }
        cancellables.removeAll()
        powerMonitor.stop()
        monitorStore.stop()
        processViewModel.stop()
        chargeViewModel.cancelPendingTasks()
        panelController?.close()
        panelController = nil
        mainWindowController.shutdown()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusIcon(mode: .conservation, percentage: nil, tooltip: "LegionMonitor · 读取中…")
    }

    private func configurePopover() {
        panelController = StatusBarPanelController(
            rootView: makePopoverView(maxHeight: 680),
            onClose: { [weak self] in
                self?.powerMonitor.stopPopoverPolling()
            }
        )
    }

    private func makePopoverView(maxHeight: CGFloat) -> ChargePopoverView {
        ChargePopoverView(
            charge: chargeViewModel,
            monitor: monitorStore,
            layout: layoutViewModel,
            processVM: processViewModel,
            maxPanelHeight: maxHeight,
            onHeightChanged: { [weak self] desiredHeight in
                self?.panelController?.setPreferredContentHeight(desiredHeight)
            },
            onOpenMainWindow: { [weak self] in
                self?.showMainWindow()
            },
            onQuit: { NSApp.terminate(nil) }
        )
    }

    private func bindLayoutChanges() {
        layoutViewModel.$config
            .map { [$0.showMenuBarPercent.description] + $0.menuBarItems.map(\.rawValue) }
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.refreshStatusBarDisplay()
            }
            .store(in: &cancellables)

        monitorStore.$latest
            .throttle(for: .milliseconds(900), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                guard let self else { return }
                let hasDynamicItem = self.layoutViewModel.config.menuBarItems.contains { $0 != .battery }
                if hasDynamicItem {
                    self.refreshStatusBarDisplay()
                }
            }
            .store(in: &cancellables)

        layoutViewModel.$config
            .map(\.refreshIntervalSeconds)
            .removeDuplicates()
            .sink { [weak self] interval in
                self?.monitorStore.setRefreshInterval(interval)
            }
            .store(in: &cancellables)

        layoutViewModel.$config
            .map(\.theme)
            .removeDuplicates()
            .sink { [weak self] theme in
                self?.mainWindowController.applyTheme(theme)
            }
            .store(in: &cancellables)
    }

    private func registerDistributedNotification() {
        showWindowObserver = DistributedNotificationCenter.default().addObserver(
            forName: ShellNotifications.showWindow,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showMainWindow()
            }
        }
    }

    private func handleMainWindowVisibility(_ visible: Bool) {
        guard isWindowVisible != visible else { return }
        isWindowVisible = visible
        if visible {
            processViewModel.start()
            if layoutViewModel.selectedDestination == .builtin(.history) {
                historyViewModel.load()
            }
        } else {
            processViewModel.stop()
        }
    }

    private func cycleTab(delta: Int) {
        var destinations = layoutViewModel.visibleBuiltinTabs.map(TabDestination.builtin)
        destinations.append(contentsOf: layoutViewModel.config.customTabs.map { .custom($0.id) })
        guard destinations.count > 1 else { return }
        let currentIndex = destinations.firstIndex(of: layoutViewModel.selectedDestination) ?? 0
        let nextIndex = (currentIndex + delta + destinations.count) % destinations.count
        withAnimation(MonitorTheme.Motion.standard) {
            layoutViewModel.selectedDestination = destinations[nextIndex]
        }
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            panelController?.close()
            showContextMenu()
            return
        }
        togglePopover(sender)
    }

    private func togglePopover(_ anchor: NSStatusBarButton) {
        guard let panelController else { return }
        if panelController.isShown {
            panelController.close()
            return
        }
        chargeViewModel.refresh(forceECUpdate: true)
        monitorStore.refreshNow()
        monitorStore.refreshHelperStatus()
        let maxHeight = panelController.maxAvailablePanelHeight(relativeTo: anchor)
        panelController.updateRootView(makePopoverView(maxHeight: maxHeight))
        panelController.show(relativeTo: anchor)
        powerMonitor.startPopoverPolling()
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let current = chargeViewModel.activeMode

        let openItem = NSMenuItem(
            title: "打开任务管理器",
            action: #selector(openMainWindowAction),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let protectItem = NSMenuItem(
            title: "保护电池（约 80%）",
            action: #selector(selectConservationMode),
            keyEquivalent: ""
        )
        protectItem.target = self
        protectItem.state = current == .conservation ? .on : .off
        menu.addItem(protectItem)

        let fullItem = NSMenuItem(
            title: "充满电（100%）",
            action: #selector(selectFullMode),
            keyEquivalent: ""
        )
        fullItem.target = self
        fullItem.state = current == .full ? .on : .off
        menu.addItem(fullItem)

        let toggleItem = NSMenuItem(
            title: "快速切换模式",
            action: #selector(toggleModeAction),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(
            title: "开机自启",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = chargeViewModel.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

        let refreshItem = NSMenuItem(
            title: "立即刷新状态",
            action: #selector(refreshAction),
            keyEquivalent: ""
        )
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 LegionMonitor",
            action: #selector(quitAction),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        // 菜单弹出后清空引用，确保下次左键仍触发自定义弹窗。
        statusItem.menu = nil
    }

    private func updateStatusItem(_ snapshot: BatterySnapshot) {
        refreshStatusBarDisplay()
    }

    private func refreshStatusBarDisplay() {
        updateStatusIcon(
            mode: chargeViewModel.activeMode,
            percentage: chargeViewModel.snapshot?.percentage,
            tooltip: makeTooltip(snapshot: chargeViewModel.snapshot)
        )
    }

    private func makeTooltip(snapshot: BatterySnapshot?) -> String {
        guard let snapshot else { return "LegionMonitor · 读取中…" }
        var parts = ["LegionMonitor", snapshot.mode.displayName, "\(snapshot.percentage)%", snapshot.statusText]
        if let latest = monitorStore.latest {
            parts.append(String(format: "CPU %.0f%%", latest.cpu.totalUsage))
            if let gpuT = latest.gpu.temperatureC {
                parts.append(Formatters.tempC(gpuT))
            }
        }
        return parts.joined(separator: " · ")
    }

    private func updateStatusIcon(mode: ChargeMode, percentage: Int?, tooltip: String) {
        guard let button = statusItem.button else { return }
        button.toolTip = tooltip

        let items = layoutViewModel.config.menuBarItems
        if items == [.battery] {
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            let image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: mode.displayName)?
                .withSymbolConfiguration(config)
            image?.isTemplate = true
            button.image = image
            if layoutViewModel.config.showMenuBarPercent, let percentage {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                ]
                button.attributedTitle = NSAttributedString(string: " \(percentage)%", attributes: attrs)
                button.imagePosition = .imageLeading
            } else {
                button.title = ""
                button.imagePosition = .imageOnly
            }
            return
        }

        let image = StatusBarWidgetRenderer.renderCombinedImage(
            items: items,
            showBatteryPercent: layoutViewModel.config.showMenuBarPercent,
            battery: chargeViewModel.snapshot ?? monitorStore.latest?.battery,
            latest: monitorStore.latest,
            history: monitorStore.history,
            appearance: button.effectiveAppearance
        )
        button.title = ""
        button.image = image
        button.imagePosition = .imageOnly
    }

    @objc private func openMainWindowAction() {
        showMainWindow()
    }

    @objc private func selectConservationMode() {
        chargeViewModel.switchMode(to: .conservation)
    }

    @objc private func selectFullMode() {
        chargeViewModel.switchMode(to: .full)
    }

    @objc private func toggleModeAction() {
        chargeViewModel.toggleMode()
    }

    @objc private func toggleLaunchAtLogin() {
        chargeViewModel.setLaunchAtLogin(!chargeViewModel.launchAtLogin)
    }

    @objc private func refreshAction() {
        chargeViewModel.refresh(forceECUpdate: true)
        monitorStore.refreshNow()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}
