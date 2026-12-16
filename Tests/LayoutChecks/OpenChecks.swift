import AppKit

@main @MainActor
struct OpenChecks {
    static func main() async throws {
        _ = NSApplication.shared
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let pipe = Pipe()
        fixture.standardOutput = pipe
        try fixture.run()
        defer { if fixture.isRunning { fixture.terminate() } }
        guard String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).contains("ready") else {
            fatalError("Reopen fixture did not start")
        }
        let pid = fixture.processIdentifier
        let id = "local.barnest.reopen-fixture"
        func item(_ bundle: String) -> MenuBarItem {
            MenuBarItem(id: "test", windowID: 0, ownerPID: 0, ownerBundleID: bundle, title: "Item-0", name: "Test",
                        frame: .zero, isOnScreen: true, isMovable: true, fallbackIcon: nil, sourcePID: pid)
        }
        precondition(PanelApplication.source(for: item("local.barnest.unrelated")) == nil)
        precondition(PanelApplication.source(for: item(StatusItemLabel.host)) == nil)
        precondition(PanelApplication.source(for: item(StateMetric.bundle)) == nil)
        func windowVisible() -> Bool {
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            return windows.contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
        }
        precondition(!windowVisible())
        let opened = try await PanelApplication.open(item(id))
        for _ in 0..<20 where !windowVisible() { try await Task.sleep(for: .milliseconds(50)) }
        precondition(opened && windowVisible() && NSRunningApplication.runningApplications(withBundleIdentifier: id).count == 1)
        print("PASS reopened a closed window in the existing process, using the source PID instead of the menu bar host")
    }
}
