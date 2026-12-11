import AppKit
import Foundation

@main
struct CoreChecks {
    @MainActor static func main() async throws {
        var passed = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) throws {
            if !condition() { throw CheckFailure(name: name) }
            passed += 1
            print("PASS \(name)")
        }
        func rect(_ x: CGFloat, _ width: CGFloat = 30) -> CGRect { CGRect(x: x, y: -118, width: width, height: 33) }
        // A collapsed separator can place ordinary hidden items at negative
        // coordinates. They must not be confused with the always-hidden group.
        try check(ItemClassifier.group(item: rect(-9_500), hiddenBoundary: rect(-9_200, 10_000), alwaysBoundary: rect(-19_600, 10_000)) == .hidden, "collapsed normal section")
        try check(ItemClassifier.group(item: rect(-19_700), hiddenBoundary: rect(-9_200, 10_000), alwaysBoundary: rect(-19_600, 10_000)) == .alwaysHidden, "collapsed always-hidden section")
        try check(ItemClassifier.group(item: rect(820), hiddenBoundary: rect(-9_200, 10_000), alwaysBoundary: rect(-19_600, 10_000)) == .visible, "visible section after large separator")
        try check(ItemClassifier.group(item: rect(650), hiddenBoundary: rect(750, 22), alwaysBoundary: rect(-9_400, 10_000)) == .hidden, "expanded ordinary section keeps permanent items hidden")
        try check(ItemClassifier.group(item: rect(-900), hiddenBoundary: nil, alwaysBoundary: nil) == .visible, "disabled management restores all sections")
        try check(!ItemClassifier.isCandidate(layer: 25, frame: rect(-9_000, 10_000)), "separator windows are excluded")
        try check(!ItemClassifier.isCandidate(layer: 0, frame: rect(100)), "application windows are excluded")
        try check(ItemClassifier.isCandidate(layer: 25, frame: rect(100)), "real status window is included")
        try check(CGWindowID(exactly: -1) == nil, "unallocated status window IDs cannot overflow")

        func hosted(_ title: String = "", _ ax: String = "", _ id: String = "") -> StatusItemLabel? {
            StatusItemLabel.resolve(bundle: StatusItemLabel.host, appName: "控制中心", windowTitle: title, axTitle: ax, axID: id)
        }
        try check(hosted() == nil && hosted("Item-0") == nil, "redacted hosted windows do not impersonate Control Center")
        try check(hosted("", "电池", "com.apple.menuextra.battery")?.movable == true, "AX identifies a movable battery with no window title")
        try check(hosted("", "时钟", "com.apple.menuextra.clock")?.movable == false, "redacted clock remains protected")
        try check(hosted("AudioVideoModule")?.movable == false, "privacy indicator window cannot be hidden")
        try check(hosted("", "音频和视频控制", "com.apple.menuextra.audiovideo")?.movable == false, "AX privacy indicator cannot be moved")
        try check(hosted("AudioVideoModule")?.name == "屏幕录制与隐私指示器", "privacy indicator explains its purpose")
        try check(hosted("WiFi")?.name == "Wi-Fi", "screen metadata identifies a system icon even without AX")
        try check(StatusItemLabel.resolve(bundle: "local.fixture", appName: "测试应用", windowTitle: "", axTitle: "", axID: "")?.name == "测试应用", "known source app survives redaction")

        let display = CGRect(x: -1000, y: -56, width: 1000, height: 800)
        func replica(_ id: CGWindowID, _ right: CGFloat) -> StateWindowCatalog.Window {
            .init(id: id, title: StateMetric.bundle, frame: CGRect(x: -right - 46, y: -56, width: 46, height: 30))
        }
        var catalog = StateWindowCatalog()
        let positions: [StateMetric: CGFloat] = [.cpu: 100, .fan: 146]
        let initial = catalog.resolve([replica(9, 146), replica(3, 100)], sourcePID: 42, displays: [display], positions: positions)
        try check(initial == [9: .fan, 3: .cpu], "anonymous State windows resolve by saved positions on external display")
        let moved = catalog.resolve([replica(9, 100), replica(3, 146)], sourcePID: 42, displays: [display], positions: positions)
        try check(moved == initial, "labels stay with windows after reordering")
        let ambiguous = catalog.resolve([replica(9, 100), replica(3, 146)], sourcePID: 43, displays: [display], positions: [.cpu: 100, .fan: 100])
        try check(ambiguous.isEmpty, "ambiguous positions and reused windows cannot inherit an old metric")
        try check(Set(StateMetric.allCases.compactMap { StateMetric.named($0.identifier)?.label }).count == 6, "six distinct labels from explicit State item identifiers")

        func defaultGroup(_ bundle: String, movable: Bool = true) -> ItemGroup? {
            MenuBarItem(id: bundle, windowID: 1, ownerPID: 1, ownerBundleID: bundle, title: "", name: "", frame: .zero, isOnScreen: true, isMovable: movable, fallbackIcon: nil).initialGroup
        }
        try check(defaultGroup("com.apple.controlcenter", movable: false) == .visible && defaultGroup("com.apple.TextInputMenuAgent") == .visible, "system items remain visible")
        try check(defaultGroup("com.better365.menubar") == .hidden && defaultGroup("pid.123") == nil, "only identified third-party items default to regular collection")

        let suiteName = "local.barnest.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = Preferences(defaults: defaults)
        prefs.value.mode = .fold
        prefs.value.groups["app-a"] = .alwaysHidden
        prefs.value.aliases["app-a"] = "自定义名称"
        prefs.value.order = ["c", "a"]
        let reloaded = Preferences(defaults: defaults)
        try check(reloaded.value.mode == .fold && reloaded.value.groups["app-a"] == .alwaysHidden && reloaded.value.aliases["app-a"] == "自定义名称", "mode, grouping and aliases survive relaunch")
        try check(reloaded.ordered(["a", "b", "c", "d"], id: { $0 }) == ["c", "a", "b", "d"], "newly discovered apps retain a stable order")
        reloaded.move("d", before: "a", allIDs: ["a", "b", "c", "d"])
        try check(reloaded.value.order == ["c", "d", "a", "b"], "dragging updates stored layout without losing apps")
        reloaded.value.order = ["c", "c", "a"]
        try check(reloaded.ordered(["a", "b", "c"], id: { $0 }) == ["c", "a", "b"], "duplicate stored IDs are tolerated")
        try check(!prefs.value.capturesMenuBarImages, "image capture defaults off even with permission")
        prefs.value.captureMenuBarImages = true
        try check(Preferences(defaults: defaults).value.capturesMenuBarImages, "image capture opt-in persists")
        var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs.value)) as! [String: Any]
        oldJSON.removeValue(forKey: "captureMenuBarImages")
        defaults.set(try JSONSerialization.data(withJSONObject: oldJSON), forKey: Preferences.key)
        let migrated = Preferences(defaults: defaults)
        try check(!migrated.value.capturesMenuBarImages && migrated.value.groups["app-a"] == .alwaysHidden && migrated.value.aliases["app-a"] == "自定义名称", "old preferences migrate capture off without losing layout")

        let iconItem = MenuBarItem(id: "fixture", windowID: 123, ownerPID: 1, ownerBundleID: "local.fixture", title: "", name: "Fixture", frame: CGRect(x: 0, y: 0, width: 20, height: 20), isOnScreen: true, isMovable: true, fallbackIcon: nil)
        let sampleImage = NSImage(size: NSSize(width: 20, height: 20))
        var permissionChecks = 0
        var snapshots = 0
        let capture = IconCapture(hasPermission: { permissionChecks += 1; return true }, snapshot: { items, _ in
            snapshots += 1
            return [items[0].id: sampleImage]
        })
        await capture.update([iconItem])
        try check(permissionChecks == 0 && snapshots == 0 && capture.images.isEmpty, "disabled capture never checks permission or calls capture backend")
        capture.setEnabled(true)
        await capture.update([iconItem])
        await capture.update([iconItem])
        try check(snapshots == 1 && capture.images[iconItem.id] != nil, "opted-in capture caches successful windows")
        capture.setEnabled(false)
        await capture.update([iconItem])
        try check(capture.images.isEmpty && snapshots == 1, "disabling capture clears images and stops subsequent snapshots")
        var deniedSnapshots = 0
        let denied = IconCapture(hasPermission: { false }, snapshot: { _, _ in deniedSnapshots += 1; return [:] })
        denied.setEnabled(true)
        await denied.update([iconItem])
        try check(deniedSnapshots == 0, "capture opt-in cannot bypass system permission")

        var completion: CheckedContinuation<[String: NSImage], Never>?
        var stillCurrent: (() -> Bool)?
        let suspended = IconCapture(hasPermission: { true }, snapshot: { _, isCurrent in
            stillCurrent = isCurrent
            return await withCheckedContinuation { completion = $0 }
        })
        suspended.setEnabled(true)
        let inFlight = Task { await suspended.update([iconItem]) }
        for _ in 0..<1000 {
            if completion != nil { break }
            await Task.yield()
        }
        try check(completion != nil && stillCurrent?() == true, "capture backend can suspend with a valid generation")
        suspended.setEnabled(false)
        suspended.setEnabled(true)
        try check(stillCurrent?() == false, "disabling invalidates in-flight requests even after re-enabling")
        completion?.resume(returning: [iconItem.id: sampleImage])
        await inFlight.value
        try check(suspended.images.isEmpty, "stale asynchronous results cannot restore cleared images")

        defaults.set(Data("invalid json".utf8), forKey: Preferences.key)
        try check(Preferences(defaults: defaults).value.mode == .panel, "damaged preferences recover to defaults")

        print("\(passed) core checks passed.")
    }
}
struct CheckFailure: Error, CustomStringConvertible {
    let name: String
    var description: String { "FAILED: \(name)" }
}
