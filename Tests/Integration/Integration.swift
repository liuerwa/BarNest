import AppKit
import Foundation

@main
struct IntegrationMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = IntegrationDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class IntegrationDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel!
    var results: [String] = []
    let suite = "local.barnest.integration.\(UUID().uuidString)"
    let marker = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("barnest-fixture-menu-opened")
    let report = URL(fileURLWithPath: "/tmp/barnest-integration.json")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let prefs = Preferences(defaults: UserDefaults(suiteName: suite)!)
        prefs.value.hasCompletedSetup = true
        prefs.value.mode = .panel
        prefs.value.temporaryRevealDelay = 3
        model = AppModel(preferences: prefs)
        model.start()
        Task {
            do {
                try await runChecks()
                finish(error: nil)
            } catch { finish(error: error.localizedDescription) }
        }
    }
    func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
        guard condition() else { throw IntegrationFailure(label: label + (model.message.map { ": \($0)" } ?? "")) }
        results.append(label)
        print("PASS \(label)")
        fflush(stdout)
    }
    func runChecks() async throws {
        try await Task.sleep(for: .seconds(1.5))
        model.refresh()
        try check(model.isEnabled, "status items created")
        try check(model.permissions.accessibility && model.permissions.screenRecording, "existing development permissions available")
        guard let reference = model.items.first else { throw IntegrationFailure(label: "no native reference window") }
        let before = MenuBarScanner.frame(of: reference.windowID)
        let indicator = MenuBarItem(id: "privacy-test", windowID: reference.windowID, ownerPID: reference.ownerPID,
                                    ownerBundleID: StatusItemLabel.host, title: "AudioVideoModule", name: "屏幕录制与隐私指示器",
                                    frame: reference.frame, isOnScreen: true, isMovable: false, fallbackIcon: nil)
        model.preferences.value.groups[indicator.id] = .alwaysHidden
        try check(model.group(of: indicator) == .visible, "stale saved group cannot hide the privacy indicator")
        await model.changeGroup(indicator, to: .alwaysHidden)
        try check(model.message?.contains("不能通过小栏隐藏") == true && MenuBarScanner.frame(of: reference.windowID) == before,
                  "privacy indicator grouping is rejected without moving a native window")
        if CommandLine.arguments.contains("--privacy-only") { return }
        model.message = nil
        guard let fixture = model.items.first(where: { $0.ownerBundleID == "local.barnest.fixture" || $0.name.contains("BarNestFixture") || $0.title.contains("barnest.fixture") }) else {
            throw IntegrationFailure(label: "test fixture not found")
        }
        try check(!model.name(of: fixture).isEmpty, "fixture identified")
        model.message = nil
        let failures = await model.applyDefaults(to: [fixture])
        try check(failures.isEmpty && model.preferences.value.groups[fixture.id] == .hidden && model.physicalGroup(of: fixture) == .hidden, "default rule collects the native third-party fixture")
        await model.changeGroup(fixture, to: .visible)
        _ = await model.applyDefaults(to: [fixture])
        try check(model.preferences.value.groups[fixture.id] == .visible && model.physicalGroup(of: fixture) == .visible, "explicit visible choice survives reapplying defaults")
        try check(model.drop([fixture.id], into: .hidden), "layout drop accepts the identified fixture")
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(100))
            if !model.busy && model.preferences.value.groups[fixture.id] == .hidden { break }
        }
        try check(model.message == nil && model.physicalGroup(of: fixture) == .hidden, "native item moved into hidden section")
        model.toggle()
        try await Task.sleep(for: .milliseconds(350))
        try check(model.isPanelVisible && model.panelItems.contains(where: { $0.id == fixture.id }), "panel presents hidden item")
        try check(model.capturePanelForTesting(to: URL(fileURLWithPath: "/tmp/barnest-panel.png")), "panel rendered to QA artifact")
        try? FileManager.default.removeItem(at: marker)
        try? FileManager.default.removeItem(at: marker.deletingLastPathComponent().appendingPathComponent("barnest-fixture-menu-closed"))
        await model.activate(fixture)
        try await Task.sleep(for: .milliseconds(300))
        try check(model.temporaryIDs.contains(fixture.id) && model.physicalGroup(of: fixture) == .visible, "panel activation temporarily reveals item")
        try check(FileManager.default.fileExists(atPath: marker.path), "fixture's original native menu opened")
        try await Task.sleep(for: .seconds(3.4))
        let closeMarker = marker.deletingLastPathComponent().appendingPathComponent("barnest-fixture-menu-closed")
        try check(model.temporaryIDs.contains(fixture.id) && !FileManager.default.fileExists(atPath: closeMarker.path), "rehide waits while native menu remains open")
        DistributedNotificationCenter.default().postNotificationName(Notification.Name("local.barnest.fixture.closeMenu"), object: nil, userInfo: nil, deliverImmediately: true)
        try await Task.sleep(for: .seconds(2.8))
        model.refresh()
        try check(!model.temporaryIDs.contains(fixture.id) && model.physicalGroup(of: fixture) == .hidden, "item returns to its original section after menu closes")
        await model.changeGroup(fixture, to: .alwaysHidden)
        try check(model.message == nil && model.physicalGroup(of: fixture) == .alwaysHidden && !model.panelItems.contains(where: { $0.id == fixture.id }), "always-hidden item excluded from panel")
        await model.changeGroup(fixture, to: .visible)
        try check(model.message == nil && model.physicalGroup(of: fixture) == .visible, "item restored to visible section")
        model.recoverAll()
        try check(!model.isEnabled, "pause removes separators and restores menu bar")
        try check(!model.drop([fixture.id], into: .hidden), "paused layout rejects drops")
    }
    func finish(error: String?) {
        model.stop()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let data: [String: Any] = ["passed": error == nil, "checks": results, "error": error ?? "", "os": ProcessInfo.processInfo.operatingSystemVersionString]
        if let json = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]) { try? json.write(to: report) }
        print(error.map { "FAIL \($0)" } ?? "All \(results.count) integration checks passed.")
        fflush(stdout)
        NSApp.terminate(nil)
    }
}
struct IntegrationFailure: LocalizedError {
    let label: String
    var errorDescription: String? { label }
}
