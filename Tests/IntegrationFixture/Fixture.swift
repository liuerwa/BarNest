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
    var items: [NSStatusItem] = []
    var observers: [NSObjectProtocol] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        for _ in 0..<3 { addItem() }
        // A distributed notification on the default run loop can be held until
        // menu tracking ends. Also accept the harness signal in tracking mode.
        let signal = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("barnest-fixture-cancel-menu")
        try? FileManager.default.removeItem(at: signal)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard FileManager.default.fileExists(atPath: signal.path) else { return }
            try? FileManager.default.removeItem(at: signal)
            MainActor.assumeIsolated { for item in self?.items ?? [] { item.menu?.cancelTracking() } }
        }
        RunLoop.main.add(timer, forMode: .common)
        observers.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.barnest.fixture.closeMenu"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                for item in self?.items ?? [] { item.menu?.cancelTracking() }
            }
        })
        observers.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.barnest.fixture.addItem"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.addItem() }
        })
    }
    private func addItem() {
        let symbols = ["star.circle.fill", "heart.circle.fill", "bolt.circle.fill", "moon.circle.fill"]
        let index = items.count
        let item = NSStatusBar.system.statusItem(withLength: 31)
        item.autosaveName = "BarNestFixture.\(index)"
        item.button?.image = NSImage(systemSymbolName: symbols[index % symbols.count], accessibilityDescription: "BarNest 测试图标 \(index)")
        item.button?.toolTip = "BarNest Test Fixture \(index)"
        item.button?.setAccessibilityLabel("BarNest Test Fixture \(index)")
        item.button?.setAccessibilityIdentifier("barnest.fixture.\(index)")
        let menu = NSMenu()
        menu.delegate = self
        let label = NSMenuItem(title: "BarNest 测试菜单已打开", action: nil, keyEquivalent: "")
        label.isEnabled = false
        menu.addItem(label)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出测试图标", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        item.menu = menu
        items.append(item)
    }
    func menuDidClose(_ menu: NSMenu) {
        try? Data("closed".utf8).write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("barnest-fixture-menu-closed"))
    }
    func menuWillOpen(_ menu: NSMenu) {
        try? Data("opened".utf8).write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("barnest-fixture-menu-opened"))
    }
}
