import AppKit
import Foundation

@main
struct CoreChecks {
    @MainActor static func main() throws {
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
        defaults.set(Data("invalid json".utf8), forKey: Preferences.key)
        try check(Preferences(defaults: defaults).value.mode == .panel, "damaged preferences recover to defaults")

        print("\(passed) core checks passed.")
    }
}
struct CheckFailure: Error, CustomStringConvertible {
    let name: String
    var description: String { "FAILED: \(name)" }
}
