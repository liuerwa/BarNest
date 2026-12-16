import AppKit

@MainActor
enum PanelApplication {
    // On macOS 26 the window owner is often Control Center. Only reopen the
    // verified source application, never the host or a generic system control.
    static func source(for item: MenuBarItem) -> NSRunningApplication? {
        guard !item.ownerBundleID.hasPrefix("com.apple."),
              item.ownerBundleID != StateMetric.bundle,
              let pid = item.sourcePID, pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleIdentifier == item.ownerBundleID, app.activationPolicy != .prohibited,
              app.bundleURL?.pathExtension.lowercased() == "app" else { return nil }
        return app
    }

    // Reopening delivers the same request as clicking the Dock icon, including
    // when the process is running but its last window has been closed.
    static func open(_ item: MenuBarItem) async throws -> Bool {
        guard let app = source(for: item), let url = app.bundleURL else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.promptsUserIfNeeded = false
        guard let opened = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration),
              opened.bundleIdentifier == item.ownerBundleID else { return false }
        try Task.checkCancellation()
        if opened.activationPolicy == .regular { return true }

        // Some accessory apps show a window on reopen, others only have a
        // status menu. Give the former time to respond before pressing again.
        for delay in [60, 140, 250] {
            try await Task.sleep(for: .milliseconds(delay))
            if opened.activationPolicy == .regular || hasVisibleWindow(pid: opened.processIdentifier) { return true }
        }
        return false
    }

    private static func hasVisibleWindow(pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let layer = info[kCGWindowLayer as String] as? Int, layer >= 0,
                  layer < Int(CGWindowLevelForKey(.statusWindow)),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.width > 40 && frame.height > 40
        }
    }
}
