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
        try check(!ItemClassifier.isLayoutTarget(.zero) && !ItemClassifier.isLayoutTarget(CGRect(x: 116, y: 10, width: 14, height: 13)), "new scene placeholders and glyph windows cannot become drag targets")
        try check(ItemClassifier.isLayoutTarget(CGRect(x: -4800, y: -1080, width: 5016, height: 30)), "settled collapsed dividers remain valid targets off screen")
        try check(CGWindowID(exactly: -1) == nil, "unallocated status window IDs cannot overflow")

        // Reproduce the two adjacent, reversed 5016-point dividers on a
        // dual-display desktop. A new icon opens a gap at the drop position.
        let left = rect(-9167, 5016), right = rect(-4151, 5016)
        try check(ItemClassifier.reversedDividers(hidden: left, always: right) == true, "restored dividers use physical order even when their autosave names are reversed")
        try check(ItemClassifier.reversedDividers(hidden: right, always: left) == false, "normal divider order is preserved")
        try check(ItemClassifier.reversedDividers(hidden: left, always: left) == nil, "overlapping scene placeholders cannot receive a move")
        let shifted = left.offsetBy(dx: -38, dy: 0)
        try check(ItemClassifier.group(item: rect(right.minX - 38, 38), hiddenBoundary: right, alwaysBoundary: shifted) == .hidden,
                  "a FastZip-sized icon dropped beside the right divider remains in normal collection")
        try check(ItemClassifier.group(item: rect(shifted.minX - 38, 38), hiddenBoundary: right, alwaysBoundary: shifted) == .alwaysHidden,
                  "the left divider still protects permanent hiding")
        let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let external = CGRect(x: -521, y: -1080, width: 2560, height: 1080)
        var sources = HostedSourceIndex(displays: [laptop, external])
        let named = CGRect(x: 1545, y: -1080, width: 38, height: 24)
        let anonymous = CGRect(x: 1020, y: 0, width: 38, height: 33)
        sources.record(host: 1, frame: named, bundle: "cn.better365.FastZip")
        try check(sources.source(host: 1, frame: anonymous) == "cn.better365.FastZip", "a mirrored Item-0 resolves to FastZip despite different menu bar heights")
        try check(sources.source(host: 1, frame: anonymous.offsetBy(dx: 38, dy: 0)) == nil && sources.source(host: 2, frame: anonymous) == nil,
                  "another icon or another host cannot inherit the mirrored identity")
        sources.record(host: 1, frame: named.offsetBy(dx: -10_000, dy: 0), bundle: "local.hidden")
        try check(sources.source(host: 1, frame: anonymous.offsetBy(dx: -10_000, dy: 0)) == "local.hidden", "mirrored identities survive offscreen collection")
        sources.record(host: 1, frame: named, bundle: "local.conflict")
        try check(sources.source(host: 1, frame: anonymous) == nil, "conflicting mirrored sources are ignored")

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

        var previousVersion = StoredPreferences()
        previousVersion.hasCompletedSetup = true
        previousVersion.groups = ["kept": .alwaysHidden]
        defaults.set(try JSONEncoder().encode(previousVersion), forKey: Preferences.key)
        let upgraded = Preferences(defaults: defaults)
        try check(upgraded.value.hasReviewedInitialLayout && upgraded.value.groups["kept"] == .alwaysHidden, "upgrade preserves accepted existing layouts without expanding dividers")
        try check(!StoredPreferences().hasReviewedInitialLayout && StoredPreferences().collectsNewItems, "fresh install waits for review and offers automatic collection")
        func plannedItem(_ id: String, _ bundle: String, movable: Bool = true) -> MenuBarItem {
            MenuBarItem(id: id, windowID: CGWindowID(abs(id.hashValue % 100000) + 1), ownerPID: 1, ownerBundleID: bundle, title: "", name: id, frame: .zero, isOnScreen: true, isMovable: movable, fallbackIcon: nil)
        }
        let planningItems = [plannedItem("wifi", "com.apple.controlcenter"), plannedItem("chat", "local.chat"), plannedItem("unknown", "pid.99"), plannedItem("privacy", "com.apple.controlcenter", movable: false)]
        let plan = LayoutPlanning.recommendations(for: planningItems, saved: [:])
        try check(plan["wifi"] == .visible && plan["chat"] == .hidden && plan["unknown"] == .visible && !plan.values.contains(.alwaysHidden), "recommendations keep system and unknown items visible without permanently hiding apps")
        let kept = LayoutPlanning.recommendations(for: planningItems, saved: ["chat": .visible, "privacy": .hidden])
        try check(kept["chat"] == .visible && kept["privacy"] == .visible, "recommendations preserve explicit choices while protecting system indicators")
        try check(LayoutPlanning.recommendations(for: planningItems, saved: ["chat": .alwaysHidden], overrides: ["chat": .visible])["chat"] == .visible, "draft changes take precedence without mutating saved groups")
        var collection = NewItemCollection()
        let time = Date(timeIntervalSince1970: 100)
        try check(collection.candidates(planningItems, saved: [:], enabled: true, now: time).isEmpty, "new icons require an initial stable observation")
        try check(collection.candidates(planningItems, saved: [:], enabled: true, now: time.addingTimeInterval(1)).isEmpty, "transient icons are not collected immediately")
        try check(collection.candidates(planningItems, saved: [:], enabled: true, now: time.addingTimeInterval(2.5)).map(\.id) == ["chat"], "only stable unassigned third-party icons are automatically collected")
        collection.attempted(["chat"], now: time.addingTimeInterval(2.5))
        try check(collection.candidates(planningItems, saved: [:], enabled: true, now: time.addingTimeInterval(5)).isEmpty, "failed automatic moves have a bounded retry cooldown")
        try check(collection.candidates(planningItems, saved: ["chat": .visible], enabled: true, now: time.addingTimeInterval(40)).isEmpty, "automatic collection never overrides an explicit visible choice")
        _ = collection.candidates(planningItems, saved: [:], enabled: false, now: time.addingTimeInterval(41))
        try check(collection.candidates(planningItems, saved: [:], enabled: true, now: time.addingTimeInterval(42)).isEmpty, "re-enabling auto collection starts a fresh stabilization window")
        _ = collection.candidates([], saved: [:], enabled: true, now: time.addingTimeInterval(43))
        try check(collection.candidates(planningItems, saved: [:], enabled: true, now: time.addingTimeInterval(50)).isEmpty, "disappearing and reappearing icons must stabilize again")

        var identities = StatusItemIdentityCatalog()
        let firstID = identities.id(window: 10, pid: 1, base: "local.app|anonymous")
        let secondID = identities.id(window: 20, pid: 1, base: "local.app|anonymous")
        try check(identities.id(window: 20, pid: 1, base: "local.app|anonymous") == secondID && identities.id(window: 10, pid: 1, base: "local.app|anonymous") == firstID, "anonymous icons retain identity when physical order changes")
        identities.retain([20])
        try check(identities.id(window: 30, pid: 1, base: "local.app|anonymous") == firstID && identities.id(window: 20, pid: 1, base: "local.app|anonymous") == secondID, "new icons cannot change a surviving icon identity")
        var corrected = StatusItemIdentityCatalog()
        _ = corrected.id(window: 100, pid: 5, base: "local.chat|status-item")
        _ = corrected.id(window: 100, pid: 5, base: "local.other|status-item")
        try check(corrected.id(window: 101, pid: 5, base: "local.chat|status-item") == "local.chat|status-item|0", "correcting a stale app label releases the other app's canonical slot")
        var native = StatusItemIdentityCatalog()
        var legacy = StatusItemIdentityCatalog()
        let stable = native.id(window: 100, pid: 5, base: "local.chat|status-item")
        _ = legacy.id(window: 100, pid: 5, base: "local.chat|old-title")
        try check(native.id(window: 100, pid: 5, base: "local.chat|status-item") == stable, "legacy identity migration cannot displace the live native identity")
        try check(planningItems.hasSamePresentation(as: planningItems), "identical scans can reuse the existing SwiftUI snapshot")
        var changedItem = planningItems[1]
        changedItem.previousID = "changed"
        try check(!planningItems.hasSamePresentation(as: [planningItems[0], changedItem] + Array(planningItems.dropFirst(2))), "identity migrations are still published to the UI")
        let realEvent = CGEvent(source: nil)!
        try check(!MenuBarEvents.isOwn(realEvent) && !MenuBarEvents.isOwn(nil), "real input remains an outside-click candidate")
        realEvent.setIntegerValueField(.eventSourceUserData, value: MenuBarEvents.newTag())
        try check(MenuBarEvents.isOwn(realEvent), "synthetic menu-bar events are recognized without blocking real input")

        try check(StatusItemIdentityCatalog.base(bundle: "local.fixture", title: "Fixture.0", axIdentifier: "slot0") == StatusItemIdentityCatalog.base(bundle: "local.fixture", title: "local.fixture", axIdentifier: nil), "scene-specific titles cannot change a third-party icon's identity base")
        var replicas = StatusItemIdentityCatalog()
        let primaryID = replicas.id(window: 10, pid: 5, base: "local.replica|item", sceneY: 0)
        let secondaryID = replicas.id(window: 11, pid: 5, base: "local.replica|item", sceneY: -1080)
        try check(primaryID == secondaryID, "mirrored displays retain the same logical icon identity")
        try check(replicas.id(window: 12, pid: 5, base: "local.replica|item", sceneY: 0) != primaryID, "separate anonymous icons on one display remain distinct")
        let large = (0..<1000).map { plannedItem("app-\($0)", "local.app.\($0)") }
        let started = Date()
        let largePlan = LayoutPlanning.recommendations(for: large, saved: [:])
        try check(largePlan.count == 1000 && largePlan.values.allSatisfy { $0 == .hidden }, "recommendation planning handles 1000 distinct icons")
        print(String(format: "1000-icon planning: %.2f ms", Date().timeIntervalSince(started) * 1000))

        print("\(passed) core checks passed.")
    }
}
struct CheckFailure: Error, CustomStringConvertible {
    let name: String
    var description: String { "FAILED: \(name)" }
}
