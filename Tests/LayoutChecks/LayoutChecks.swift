import AppKit

@main
struct LayoutChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let suite = "local.barnest.layout-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        prefs.value = StoredPreferences()
        prefs.value.initialLayoutReviewed = true
        prefs.value.temporaryRevealDelay = 1
        let chat = MenuBarItem(id: "chat", windowID: .max, ownerPID: 0, ownerBundleID: "local.barnest.test-chat", title: "chat", name: "聊天应用", frame: .zero, isOnScreen: true, isMovable: true, fallbackIcon: nil)
        let work = MenuBarItem(id: "work", windowID: .max - 1, ownerPID: 0, ownerBundleID: "local.barnest.test-work", title: "work", name: "工作应用", frame: .zero, isOnScreen: true, isMovable: true, fallbackIcon: nil)
        prefs.value.groups = [chat.id: .hidden, work.id: .hidden]
        let model = AppModel(preferences: prefs, initialItems: [chat, work])
        var passed = 0
        func check(_ condition: @autoclosure () -> Bool, _ description: String) throws {
            guard condition() else { throw CheckFailure(description: description) }
            passed += 1
            print("PASS \(description)")
        }
        model.recordTemporaryReveal(chat.id, returningTo: 1)
        model.scheduleReturn(chat.id)
        try check(model.temporaryIDs.contains(chat.id) && model.panelItems.map(\.id) == [work.id] && model.group(of: chat) == .hidden,
                  "temporary reveal leaves the panel immediately without changing the saved group")
        model.commitGroupChanges([chat.id: .visible])
        try check(prefs.value.groups[chat.id] == .visible && model.group(of: chat) == .visible, "manual visible choice replaces the saved hidden group")
        try check(!model.temporaryIDs.contains(chat.id), "manual grouping retires the temporary reveal immediately")
        try check(model.panelItems.map(\.id) == [work.id], "permanently visible item immediately leaves the panel while other hidden items remain")
        await model.returnAll()
        try await Task.sleep(for: .seconds(1.2))
        try check(prefs.value.groups[chat.id] == .visible && model.temporaryIDs.isEmpty && model.message == nil, "cancelled delayed return and return-all cannot undo the manual visible choice")
        let restored = AppModel(preferences: Preferences(defaults: defaults), initialItems: [chat, work])
        try check(restored.group(of: chat) == .visible && restored.panelItems.map(\.id) == [work.id], "saved manual grouping survives a new model and preferences instance")
        model.recordTemporaryReveal(chat.id, returningTo: 1)
        model.commitGroupChanges([chat.id: .alwaysHidden])
        try check(!model.temporaryIDs.contains(chat.id) && !model.panelItems.contains { $0.id == chat.id }, "manual always-hidden choice clears temporary status and excludes the icon from the panel")
        model.recordTemporaryReveal(chat.id, returningTo: 1)
        model.commitGroupChanges([chat.id: .hidden])
        try check(!model.temporaryIDs.contains(chat.id) && model.panelItems.contains { $0.id == chat.id }, "manual hidden choice is permanent collection rather than a temporary reveal")
        let outside = MenuBarItem(id: chat.id, windowID: 42, ownerPID: 0, ownerBundleID: chat.ownerBundleID, title: "", name: "聊天应用",
                                  frame: CGRect(x: 1184, y: 0, width: 38, height: 30), isOnScreen: false, isMovable: true, fallbackIcon: nil)
        let inside = MenuBarItem(id: work.id, windowID: 43, ownerPID: 0, ownerBundleID: chat.ownerBundleID, title: "", name: "同应用另一项",
                                 frame: CGRect(x: -4209, y: 0, width: 34, height: 30), isOnScreen: true, isMovable: true, fallbackIcon: nil)
        let drift = AppModel(preferences: prefs, initialItems: [outside, inside])
        let hidden = CGRect(x: -4137, y: 0, width: 5016, height: 30)
        let always = CGRect(x: -9607, y: 0, width: 5016, height: 30)
        drift.reconcileVisibility(hidden: hidden.offsetBy(dx: 0, dy: -1142), always: always.offsetBy(dx: 0, dy: -1142), displays: [], recoveryTarget: 12)
        try check(drift.temporaryIDs.isEmpty && drift.panelItems.count == 2, "another display's boundaries cannot trigger recovery")
        drift.reconcileVisibility(hidden: nil, always: nil, displays: [CGRect(x: 0, y: 0, width: 1512, height: 982)], recoveryTarget: nil)
        try check(drift.panelItems.map(\.id) == [work.id] && drift.temporaryIDs.isEmpty, "a visible icon stays out of the panel while dividers are unavailable")
        drift.reconcileVisibility(hidden: hidden, always: always, displays: [], recoveryTarget: 12)
        try check(drift.temporaryIDs == [chat.id] && drift.panelItems.map(\.id) == [work.id], "recover an untracked outside icon without hiding another item from the same app")
        drift.reconcileVisibility(hidden: hidden.offsetBy(dx: 400, dy: 0), always: always, displays: [], recoveryTarget: 12)
        try check(drift.temporaryIDs.isEmpty && drift.panelItems.count == 2, "confirmed physical return restores panel membership and cancels recovery")
        model.commitGroupChanges([chat.id: .visible, work.id: .visible])
        try check(model.panelItems.isEmpty && prefs.value.groups[chat.id] == .visible && prefs.value.groups[work.id] == .visible, "batch manual visibility consistently updates the panel for every selected app")
        try check(model.recommendedGroups()[chat.id] == .visible && model.recommendedGroups()[work.id] == .visible, "recommendations preserve the newly saved manual choices")
        let custom = ItemShortcut(key: 18, modifiers: 0x1800, revealOnly: true)
        model.setShortcut(custom, for: chat.id)
        model.setShortcut(custom, for: work.id)
        try check(prefs.value.itemShortcuts?[chat.id] == custom && prefs.value.itemShortcuts?[work.id] == nil,
                  "conflicting per-item shortcuts do not overwrite an existing binding")
        model.setShortcut(custom)
        try check(prefs.value.shortcutKey == 11, "toggle shortcut cannot shadow an icon shortcut")
        try check(Preferences(defaults: defaults).value.itemShortcuts?[chat.id] == custom, "per-item shortcut and reveal-only mode persist")
        model.setShortcut(nil, for: chat.id)
        try check(prefs.value.itemShortcuts?.isEmpty == true, "removing a shortcut releases its binding")
        print("\(passed) layout state checks passed; no native status items created or moved.")
    }
}
struct CheckFailure: Error, CustomStringConvertible { let description: String }
