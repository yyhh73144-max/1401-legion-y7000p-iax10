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

    private static let combinedKey = "combined"
    private var statusItems: [(key: String, item: NSStatusItem)] = []
    private var combinedHitRects: [(kind: MenuBarItemKind, rect: NSRect)] = []
    private var activePopoverKey: String?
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
        super.init()

        chargeViewModel.onSnapshotUpdated = { [weak self] snapshot in
            self?.monitorStore.updateBatterySnapshot(snapshot)
            self?.refreshStatusBarDisplay()
        }
        processViewModel.onSnapshotRefreshed = { [weak self] top in
            self?.monitorStore.updateSharedTopProcesses(top)
        }

        configurePopover()
        syncStatusItemsIfNeeded()
        refreshStatusBarDisplay()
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

    func showMainWindow(destination: TabDestination? = nil, metric: PerformanceMetricKind? = nil) {
        if let destination {
            layoutViewModel.selectedDestination = destination
        }
        if let metric {
            layoutViewModel.selectedPerformanceMetric = metric
        }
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
        removeAllStatusItems()
    }

    private func desiredStatusItemKeys() -> [String] {
        if !layoutViewModel.config.separateMenuBarItems {
            return [Self.combinedKey]
        }
        return layoutViewModel.enabledMenuBarConfigs.map { $0.kind.rawValue }
    }

    private func syncStatusItemsIfNeeded() {
        let wanted = desiredStatusItemKeys()
        let current = statusItems.map(\.key)
        guard wanted != current else { return }

        if panelController?.isShown == true {
            panelController?.close()
        }
        removeAllStatusItems()

        // NSStatusBar 将新创建的项插入到已有项左侧，倒序创建可保证视觉从左到右与配置顺序一致。
        var created: [(key: String, item: NSStatusItem)] = []
        for key in wanted.reversed() {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.target = self
                button.action = #selector(handleStatusButtonClick(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.identifier = NSUserInterfaceItemIdentifier(key)
            }
            created.append((key, item))
        }
        statusItems = created.reversed()
    }

    private func removeAllStatusItems() {
        for entry in statusItems {
            NSStatusBar.system.removeStatusItem(entry.item)
        }
        statusItems.removeAll()
    }

    private func configurePopover() {
        panelController = StatusBarPanelController(
            rootView: makeCombinedPopoverView(maxHeight: 680),
            onClose: { [weak self] in
                self?.activePopoverKey = nil
                self?.powerMonitor.stopPopoverPolling()
            }
        )
    }

    private func makeCombinedPopoverView(maxHeight: CGFloat) -> ChargePopoverView {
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

    private func makeDetailPopoverView(kind: MenuBarItemKind, maxHeight: CGFloat) -> MenuBarDetailPopoverView {
        MenuBarDetailPopoverView(
            kind: kind,
            charge: chargeViewModel,
            monitor: monitorStore,
            layout: layoutViewModel,
            processVM: processViewModel,
            maxPanelHeight: maxHeight,
            onHeightChanged: { [weak self] desiredHeight in
                self?.panelController?.setPreferredContentHeight(desiredHeight)
            },
            onOpenMainWindow: { [weak self] destination in
                let metric: PerformanceMetricKind? = {
                    switch kind {
                    case .cpu: return .cpu
                    case .gpu: return .gpu0
                    case .memory: return .memory
                    case .disk: return .disk
                    case .sensors: return .power
                    case .battery, .network: return nil
                    }
                }()
                self?.showMainWindow(destination: destination, metric: metric)
            },
            onQuit: { NSApp.terminate(nil) }
        )
    }

    private func bindLayoutChanges() {
        layoutViewModel.$config
            .map { config in
                MenuBarLayoutSignature(
                    separate: config.separateMenuBarItems,
                    showPercent: config.showMenuBarPercent,
                    configs: config.menuBarItemConfigs
                )
            }
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.syncStatusItemsIfNeeded()
                self?.refreshStatusBarDisplay()
            }
            .store(in: &cancellables)

        monitorStore.$latest
            .throttle(for: .milliseconds(900), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                self?.refreshStatusBarDisplay()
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
        let baseKey = sender.identifier?.rawValue ?? Self.combinedKey
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            panelController?.close()
            if let entry = statusItems.first(where: { $0.key == baseKey }) {
                showContextMenu(on: entry.item)
            }
            return
        }

        if baseKey == Self.combinedKey {
            // 紧凑合并模式下依据点击 X 坐标命中具体指标热区，保留单图标省空间优势与按项详情弹窗。
            let hit = hitTestCombinedZone(button: sender, event: event)
            if let hit {
                togglePopover(key: hit.kind.rawValue, anchor: sender, subRect: hit.rect)
                return
            }
        }
        togglePopover(key: baseKey, anchor: sender, subRect: nil)
    }

    private func hitTestCombinedZone(button: NSStatusBarButton, event: NSEvent?) -> (kind: MenuBarItemKind, rect: NSRect)? {
        guard !combinedHitRects.isEmpty, let event, let image = button.image else { return nil }
        let local = button.convert(event.locationInWindow, from: nil)
        // NSImage 居中绘制在 button.bounds 内，将按钮局部坐标换算回图像左下原点坐标。
        let originX = (button.bounds.width - image.size.width) * 0.5
        let localX = local.x - originX
        let matched = combinedHitRects.first { localX >= $0.rect.minX && localX <= $0.rect.maxX }
            ?? combinedHitRects.min(by: { abs($0.rect.midX - localX) < abs($1.rect.midX - localX) })
        guard let matched else { return nil }
        let mapped = NSRect(x: originX + matched.rect.minX, y: 0, width: matched.rect.width, height: button.bounds.height)
        return (matched.kind, mapped)
    }

    private func togglePopover(key: String, anchor: NSStatusBarButton, subRect: NSRect?) {
        guard let panelController else { return }
        if panelController.isShown && activePopoverKey == key {
            panelController.close()
            return
        }
        activePopoverKey = key
        chargeViewModel.refresh(forceECUpdate: true)
        monitorStore.refreshNow()
        monitorStore.refreshHelperStatus()
        let maxHeight = panelController.maxAvailablePanelHeight(relativeTo: anchor, subRect: subRect)

        if key == Self.combinedKey {
            panelController.updateRootView(makeCombinedPopoverView(maxHeight: maxHeight))
        } else if let kind = MenuBarItemKind(rawValue: key) {
            panelController.updateRootView(makeDetailPopoverView(kind: kind, maxHeight: maxHeight))
        } else {
            panelController.updateRootView(makeCombinedPopoverView(maxHeight: maxHeight))
        }

        panelController.show(relativeTo: anchor, subRect: subRect)
        powerMonitor.startPopoverPolling()
    }

    private func showContextMenu(on item: NSStatusItem) {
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
            title: "快速切换充电模式",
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

        item.menu = menu
        item.button?.performClick(nil)
        // 菜单弹出后清空引用，确保下次左键仍触发自定义弹窗。
        item.menu = nil
    }

    private func refreshStatusBarDisplay() {
        let battery = chargeViewModel.snapshot ?? monitorStore.latest?.battery
        let latest = monitorStore.latest
        let history = monitorStore.history
        let showPct = layoutViewModel.config.showMenuBarPercent
        let configsByKind = Dictionary(uniqueKeysWithValues: layoutViewModel.config.menuBarItemConfigs.map { ($0.kind, $0) })

        for entry in statusItems {
            guard let button = entry.item.button else { continue }
            button.title = ""
            button.imagePosition = .imageOnly

            if entry.key == Self.combinedKey {
                button.toolTip = makeTooltip(snapshot: battery, kind: nil)
                let rendered = StatusBarWidgetRenderer.renderCombined(
                    configs: layoutViewModel.config.menuBarItemConfigs,
                    showBatteryPercent: showPct,
                    battery: battery,
                    latest: latest,
                    history: history,
                    appearance: button.effectiveAppearance
                )
                button.image = rendered?.image
                combinedHitRects = rendered?.hitRects ?? []
            } else if let kind = MenuBarItemKind(rawValue: entry.key), let cfg = configsByKind[kind] {
                button.toolTip = makeTooltip(snapshot: battery, kind: kind)
                button.image = StatusBarWidgetRenderer.renderItemImage(
                    config: cfg,
                    showBatteryPercent: showPct,
                    battery: battery,
                    latest: latest,
                    history: history,
                    appearance: button.effectiveAppearance
                )
            }
        }
    }

    private func makeTooltip(snapshot: BatterySnapshot?, kind: MenuBarItemKind?) -> String {
        let latest = monitorStore.latest
        guard let kind else {
            guard let snapshot else { return "LegionMonitor · 读取中…" }
            var parts = ["LegionMonitor", snapshot.mode.displayName, "\(snapshot.percentage)%", snapshot.statusText]
            if let latest {
                parts.append(String(format: "CPU %.0f%%", latest.cpu.totalUsage))
                if let gpuT = latest.gpu.temperatureC {
                    parts.append(Formatters.tempC(gpuT))
                }
            }
            return parts.joined(separator: " · ")
        }
        switch kind {
        case .battery:
            guard let snapshot else { return "电池 · 读取中…" }
            return "电池 \(snapshot.percentage)% · \(snapshot.statusText) · \(Formatters.watts(snapshot.watts))"
        case .cpu:
            guard let latest else { return "CPU · 读取中…" }
            return String(format: "CPU %.1f%% · %@ · %@", latest.cpu.totalUsage, Formatters.watts(latest.power.effectiveCpuWatts), Formatters.tempC(latest.power.effectiveCpuTempC))
        case .gpu:
            guard let latest else { return "GPU · 读取中…" }
            if latest.gpu.sensorAvailable {
                return "GPU \(Formatters.percent(latest.gpu.utilizationPercent ?? 0)) · \(Formatters.tempC(latest.gpu.temperatureC)) · \(Formatters.watts(latest.gpu.powerWatts))"
            }
            return "iGPU \(latest.gpu.hybrid?.igpuCoreMhz.map { "\($0) MHz" } ?? "--") · 5060 \(latest.gpu.hybrid?.dgpuPowerState.displayName ?? "--")"
        case .memory:
            guard let latest else { return "内存 · 读取中…" }
            return "内存 \(Formatters.percent(latest.memory.usedPercent)) · \(Formatters.bytes(latest.memory.usedBytes)) / \(Formatters.bytes(latest.memory.totalBytes))"
        case .disk:
            guard let latest else { return "存储 · 读取中…" }
            return "存储 已用 \(Formatters.percent(latest.disk.rootUsedPercent)) · R \(Formatters.rate(latest.disk.readBytesPerSec)) · W \(Formatters.rate(latest.disk.writeBytesPerSec))"
        case .network:
            guard let latest else { return "网络 · 读取中…" }
            return "网络 ↓ \(Formatters.rate(latest.network.downloadBytesPerSec)) · ↑ \(Formatters.rate(latest.network.uploadBytesPerSec))"
        case .sensors:
            guard let latest else { return "传感器 · 读取中…" }
            return "CPU \(Formatters.tempC(latest.power.effectiveCpuTempC)) · GPU \(Formatters.tempC(latest.gpu.temperatureC))"
        }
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

private struct MenuBarLayoutSignature: Equatable {
    let separate: Bool
    let showPercent: Bool
    let configs: [MenuBarItemConfig]
}
