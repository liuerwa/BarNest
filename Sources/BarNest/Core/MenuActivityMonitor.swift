import AppKit
import ApplicationServices

@MainActor
final class MenuActivityMonitor {
    private var observers: [pid_t: (AXObserver, AXUIElement)] = [:]
    private var openMenus: [pid_t: [AXUIElement]] = [:]
    private var unconfirmedSince: TimeInterval?
    var isMenuOpen: Bool { openMenus.values.contains { !$0.isEmpty } }

    // Some apps never send AXMenuClosed. Only retire stale notifications
    // after consecutive checks without a focused menu or popup window.
    func hasActiveMenu(popupVisible: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if popupVisible || !isMenuOpen { unconfirmedSince = nil; return popupVisible }
        guard let since = unconfirmedSince else { unconfirmedSince = now; return true }
        guard now - since >= 1 else { return true }
        openMenus.removeAll()
        unconfirmedSince = nil
        return false
    }

    func watch(_ pid: pid_t) {
        guard AXIsProcessTrusted(), observers[pid] == nil, pid != ProcessInfo.processInfo.processIdentifier else { return }
        var observer: AXObserver?
        let result = AXObserverCreate(pid, { _, element, notification, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let monitor = Unmanaged<MenuActivityMonitor>.fromOpaque(context).takeUnretainedValue()
                var pid: pid_t = 0
                guard AXUIElementGetPid(element, &pid) == .success else { return }
                if notification as String == kAXMenuOpenedNotification {
                    monitor.unconfirmedSince = nil
                    if monitor.openMenus[pid]?.contains(where: { CFEqual($0, element) }) != true {
                        monitor.openMenus[pid, default: []].append(element)
                    }
                } else {
                    monitor.openMenus[pid]?.removeAll { CFEqual($0, element) }
                }
            }
        }, &observer)
        guard result == .success, let observer else { return }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.05)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let opened = AXObserverAddNotification(observer, root, kAXMenuOpenedNotification as CFString, context)
        let closed = AXObserverAddNotification(observer, root, kAXMenuClosedNotification as CFString, context)
        guard opened == .success && closed == .success else { return }
        observers[pid] = (observer, root)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    func stop() {
        for (_, (observer, root)) in observers {
            AXObserverRemoveNotification(observer, root, kAXMenuOpenedNotification as CFString)
            AXObserverRemoveNotification(observer, root, kAXMenuClosedNotification as CFString)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeAll()
        openMenus.removeAll()
    }
    func prune() {
        let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        for pid in Array(observers.keys) where !running.contains(pid) {
            if let (observer, root) = observers.removeValue(forKey: pid) {
                AXObserverRemoveNotification(observer, root, kAXMenuOpenedNotification as CFString)
                AXObserverRemoveNotification(observer, root, kAXMenuClosedNotification as CFString)
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
            openMenus.removeValue(forKey: pid)
        }
    }

    static func focusedElementIsMenu() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.04)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let element = unsafeBitCast(focused, to: AXUIElement.self)
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        return (role as? String).map { $0 == kAXMenuRole || $0 == kAXMenuItemRole } ?? false
    }
}
