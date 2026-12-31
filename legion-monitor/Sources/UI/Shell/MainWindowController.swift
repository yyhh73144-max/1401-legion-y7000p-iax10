import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let onVisibilityChanged: (Bool) -> Void
    private let onCycleTab: (Int) -> Void
    private var keyEventMonitor: Any?

    init(
        monitor: MonitorStore,
        charge: ChargeViewModel,
        layout: LayoutViewModel,
        processVM: ProcessViewModel,
        connectionVM: ConnectionViewModel,
        serviceVM: ServiceViewModel,
        historyVM: HistoryViewModel,
        onVisibilityChanged: @escaping (Bool) -> Void,
        onCycleTab: @escaping (Int) -> Void
    ) {
        self.onVisibilityChanged = onVisibilityChanged
        self.onCycleTab = onCycleTab

        let rootView = MainWindowView(
            monitor: monitor,
            charge: charge,
            layout: layout,
            processVM: processVM,
            connectionVM: connectionVM,
            serviceVM: serviceVM,
            historyVM: historyVM
        )
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1240, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "LegionMonitor"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unifiedCompact
        window.minSize = NSSize(width: 980, height: 640)
        window.isReleasedWhenClosed = false
        // 避免拖拽图表悬停或卡片重排时误触发整窗拖动。
        window.isMovableByWindowBackground = false
        window.contentViewController = hostingController

        let restoredFrame = window.setFrameUsingName("LegionMonitorMainWindow")
        window.setFrameAutosaveName("LegionMonitorMainWindow")
        if !restoredFrame {
            window.center()
        }

        super.init(window: window)
        window.delegate = self
        applyTheme(layout.config.theme)
        installKeyMonitor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showWindowAndActivate() {
        guard let window else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        onVisibilityChanged(true)
    }

    func applyTheme(_ theme: ThemePreference) {
        guard let window else { return }
        switch theme {
        case .system:
            window.appearance = nil
        case .dark:
            window.appearance = NSAppearance(named: .darkAqua)
        case .light:
            window.appearance = NSAppearance(named: .aqua)
        }
    }

    func shutdown() {
        if let keyEventMonitor {
            NSEvent.removeMonitor(keyEventMonitor)
            self.keyEventMonitor = nil
        }
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        onVisibilityChanged(false)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        onVisibilityChanged(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        onVisibilityChanged(true)
    }

    private func installKeyMonitor() {
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow else {
                return event
            }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])

            // Cmd+F 聚焦当前页面的可见搜索框。
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
                NotificationCenter.default.post(name: ShellNotifications.focusSearch, object: nil)
                if self.focusFirstVisibleTextField(in: window.contentView) {
                    return nil
                }
                return event
            }

            // Ctrl+Tab / Ctrl+Shift+Tab 循环切换视图标签。
            if event.keyCode == 48, flags.contains(.control), !flags.contains(.command), !flags.contains(.option) {
                let delta = flags.contains(.shift) ? -1 : 1
                self.onCycleTab(delta)
                return nil
            }
            return event
        }
    }

    private func focusFirstVisibleTextField(in view: NSView?) -> Bool {
        guard let view, !view.isHidden else { return false }
        if let field = view as? NSTextField, field.isEditable, field.isEnabled, field.window != nil {
            field.window?.makeFirstResponder(field)
            return true
        }
        for subview in view.subviews {
            if focusFirstVisibleTextField(in: subview) {
                return true
            }
        }
        return false
    }
}
