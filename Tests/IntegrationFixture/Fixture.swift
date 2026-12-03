import AppKit

@main
struct FixtureMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = FixtureDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
@MainActor
final class FixtureDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem?
    var observer: NSObjectProtocol?
    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: 31)
        item?.autosaveName = "BarNestFixture"
        item?.button?.image = NSImage(systemSymbolName: "star.circle.fill", accessibilityDescription: "BarNest 测试图标")
        item?.button?.toolTip = "BarNest Test Fixture"
        item?.button?.setAccessibilityLabel("BarNest Test Fixture")
        let menu = NSMenu()
        menu.delegate = self
        let label = NSMenuItem(title: "BarNest 测试菜单已打开", action: nil, keyEquivalent: "")
        label.isEnabled = false
        menu.addItem(label)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出测试图标", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        item?.menu = menu
        observer = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.barnest.fixture.closeMenu"), object: nil, queue: .main) { [weak menu] _ in
            menu?.cancelTracking()
        }
    }
    func menuDidClose(_ menu: NSMenu) {
        try? Data("closed".utf8).write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("barnest-fixture-menu-closed"))
    }
    func menuWillOpen(_ menu: NSMenu) {
        try? Data("opened".utf8).write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("barnest-fixture-menu-opened"))
    }
}
