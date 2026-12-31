import AppKit
import Foundation
import IOKit.ps

/// 监听电源插拔、系统唤醒、跨进程 CLI 切换通知，以及菜单栏弹窗可见期间的轻量轮询。
@MainActor
final class PowerMonitor {
    private let onExternalEvent: () -> Void
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var wakeObserver: NSObjectProtocol?
    private var modeObserver: NSObjectProtocol?
    private var popoverTimer: Timer?
    private var isStarted = false

    init(onExternalEvent: @escaping () -> Void) {
        self.onExternalEvent = onExternalEvent
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                monitor.onExternalEvent()
            }
        }, context)?.takeRetainedValue() {
            powerSourceRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onExternalEvent()
            }
        }

        modeObserver = DistributedNotificationCenter.default().addObserver(
            forName: ChargeController.modeChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onExternalEvent()
            }
        }
    }

    func startPopoverPolling() {
        stopPopoverPolling()
        popoverTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.onExternalEvent()
            }
        }
    }

    func stopPopoverPolling() {
        popoverTimer?.invalidate()
        popoverTimer = nil
    }

    func stop() {
        stopPopoverPolling()
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = nil
        }
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
        if let observer = modeObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            modeObserver = nil
        }
        isStarted = false
    }
}
