import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let menu = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu()
        let settings = NSMenuItem(title: "小栏偏好设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        applicationMenu.addItem(settings)
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(NSMenuItem(title: "退出小栏", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        applicationItem.submenu = applicationMenu
        menu.addItem(applicationItem)
        NSApp.mainMenu = menu
        model.start()
        ReleaseUpdater.shared.start()
        if CommandLine.arguments.contains("--show-settings") { model.showSettings() }
    }
    @objc private func showSettings() { model.showSettings() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.showSettings()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { model.stop() }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

@main
struct BarNestMain {
    @MainActor static func main() throws {
if CommandLine.arguments.contains("--diagnostics") {
    let scanner = MenuBarScanner()
    let items = scanner.scan()
    let report: [String: Any] = [
        "app": "BarNest",
        "version": ReleaseUpdater.version,
        "os": ProcessInfo.processInfo.operatingSystemVersionString,
        "architecture": ProcessInfo.processInfo.machineArchitecture,
        "accessibility": AXIsProcessTrusted(),
        "screenRecording": CGPreflightScreenCaptureAccess(),
        "menuBarItems": items.count,
        "nativeEnumeration": WindowServer.menuBarWindowIDs() != nil,
        "displays": NSScreen.screens.count,
        "conflicts": MenuBarScanner.conflictingApps().compactMap(\.bundleIdentifier),
        "items": items.map { ["name": $0.name, "title": $0.title, "windowID": $0.windowID, "pid": $0.ownerPID,
                               "x": $0.frame.minX, "y": $0.frame.minY, "width": $0.frame.width,
                               "movable": $0.isMovable, "onscreen": $0.isOnScreen] as [String: Any] }
    ]
    let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
} else {
    // A second instance must not install another set of status items.
    let bundleID = Bundle.main.bundleIdentifier ?? "local.barnest.mac"
    if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
        running.activate(options: [.activateAllWindows])
    } else {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }
}

    }
}

private extension ProcessInfo {
    var machineArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
}
