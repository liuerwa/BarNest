import AppKit

// No status items or user preferences. Start with a closed window and only
// show it in response to a real reopen event from Launch Services.
@main @MainActor
final class ReopenFixture: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = ReopenFixture()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 220, height: 80),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "BarNest Reopen Test"
        window.isReleasedWhenClosed = false
        window.close()
        print("ready")
        fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { NSApp.terminate(nil) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }
}
