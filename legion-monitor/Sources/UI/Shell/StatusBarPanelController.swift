import AppKit
import SwiftUI

private final class TransientMenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 顶边锚定于菜单栏图标下方的悬浮面板，避免 NSPopover 动态增高时向上翻转或被屏幕顶部/菜单栏遮挡。
@MainActor
final class StatusBarPanelController {
    private static let screenEdgeMargin: CGFloat = 8
    private static let menuBarGap: CGFloat = 6
    private static let panelWidth: CGFloat = 344

    private let panel: TransientMenuPanel
    private let hostingView: NSHostingView<AnyView>
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var activeAnchorButton: NSStatusBarButton?
    private var anchoredTopY: CGFloat = 0
    private var anchoredCenterX: CGFloat = 0
    private var onClose: (() -> Void)?
    private var currentHeight: CGFloat = 460
    private var contentHeightKey: CGFloat = 0

    var isShown: Bool { panel.isVisible }

    init<Content: View>(rootView: Content, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.hostingView = NSHostingView(rootView: AnyView(rootView))
        self.hostingView.wantsLayer = true
        self.hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView.translatesAutoresizingMaskIntoConstraints = false

        let style: NSWindow.StyleMask = [.nonactivatingPanel, .borderless]
        self.panel = TransientMenuPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 460),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.75
        effect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.32).cgColor
        effect.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(effect)
        effect.addSubview(hostingView)

        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            effect.topAnchor.constraint(equalTo: container.topAnchor),
            effect.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            hostingView.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: effect.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        panel.contentView = container
    }

    func updateRootView<Content: View>(_ rootView: Content) {
        hostingView.rootView = AnyView(rootView)
    }

    func maxAvailablePanelHeight(relativeTo anchor: NSStatusBarButton, subRect: NSRect? = nil) -> CGFloat {
        let screen = anchor.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return 560 }
        let topY = anchorScreenRect(anchor, subRect: subRect).minY - Self.menuBarGap
        let clampedTop = min(topY, visible.maxY - Self.menuBarGap)
        return max(280, clampedTop - visible.minY - Self.screenEdgeMargin)
    }

    func show(relativeTo anchor: NSStatusBarButton, subRect: NSRect? = nil) {
        let wasShown = isShown
        activeAnchorButton = anchor
        let anchorRect = anchorScreenRect(anchor, subRect: subRect)
        let screen = anchor.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        // 严格锁死顶部 Y 坐标在状态栏图标及菜单栏底边下方，只允许向下展开。
        anchoredTopY = min(anchorRect.minY - Self.menuBarGap, visible.maxY - Self.menuBarGap)
        anchoredCenterX = anchorRect.midX

        let fitted = measureDesiredHeight(maxHeight: maxAvailablePanelHeight(relativeTo: anchor, subRect: subRect))
        currentHeight = fitted
        contentHeightKey = fitted
        if wasShown {
            // 切换不同菜单栏图标时原地平滑重锚定，避免闪断或归零重播。
            applyAnchoredFrame(height: fitted, visible: visible, animated: true)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        applyAnchoredFrame(height: fitted, visible: visible, animated: false)

        // 使用 nonactivatingPanel 时不再调用 NSApp.activate，避免点击菜单栏图标误把后台主窗口呼出到前台。
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        installDismissMonitors()
    }

    func refreshHeightIfNeeded() {
        guard isShown, let anchor = activeAnchorButton else { return }
        let screen = anchor.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxH = maxAvailablePanelHeight(relativeTo: anchor)
        let desired = measureDesiredHeight(maxHeight: maxH)
        guard abs(desired - contentHeightKey) > 1.0 else { return }
        contentHeightKey = desired
        currentHeight = desired
        applyAnchoredFrame(height: desired, visible: visible, animated: true)
    }

    func setPreferredContentHeight(_ height: CGFloat) {
        guard isShown, let anchor = activeAnchorButton else { return }
        let screen = anchor.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxH = maxAvailablePanelHeight(relativeTo: anchor)
        let clamped = min(max(ceil(height), 180), maxH)
        guard abs(clamped - contentHeightKey) > 1.0 else { return }
        contentHeightKey = clamped
        currentHeight = clamped
        applyAnchoredFrame(height: clamped, visible: visible, animated: true)
    }

    func close() {
        removeDismissMonitors()
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        onClose?()
    }

    private func anchorScreenRect(_ anchor: NSStatusBarButton, subRect: NSRect? = nil) -> NSRect {
        guard let win = anchor.window else { return .zero }
        let targetBounds = subRect ?? anchor.bounds
        let inWindow = anchor.convert(targetBounds, to: nil)
        return win.convertToScreen(inWindow)
    }

    private func measureDesiredHeight(maxHeight: CGFloat) -> CGFloat {
        hostingView.layoutSubtreeIfNeeded()
        let fit = hostingView.fittingSize.height
        if fit.isFinite && fit > 100 {
            return min(ceil(fit), maxHeight)
        }
        return min(currentHeight, maxHeight)
    }

    private func applyAnchoredFrame(height: CGFloat, visible: NSRect, animated: Bool) {
        let clampedHeight = min(max(height, 180), max(240, anchoredTopY - visible.minY - Self.screenEdgeMargin))
        let rawX = anchoredCenterX - Self.panelWidth * 0.5
        let clampedX = min(
            max(rawX, visible.minX + Self.screenEdgeMargin),
            visible.maxX - Self.panelWidth - Self.screenEdgeMargin
        )
        let originY = anchoredTopY - clampedHeight
        let target = NSRect(x: round(clampedX), y: round(originY), width: Self.panelWidth, height: round(clampedHeight))
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isShown else { return }
                let loc = NSEvent.mouseLocation
                if self.panel.frame.contains(loc) { return }
                if let btn = self.activeAnchorButton, self.anchorScreenRect(btn).contains(loc) {
                    return
                }
                self.close()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.close()
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}
