import AppKit
import SwiftUI
import Combine
import ApplicationServices

@MainActor
final class AppModel: NSObject, ObservableObject {
    let preferences: Preferences
    let permissions = Permissions()
    let capture = IconCapture()
    let spacing = SpacingController()
    private let scanner = MenuBarScanner()
    private let events = ItemEventController()
    private let menuActivity = MenuActivityMonitor()
    private let shortcut = GlobalShortcut()
    @Published private(set) var items: [MenuBarItem] = []
    @Published private(set) var isEnabled = false
    @Published private(set) var isExpanded = true
    @Published private(set) var isEditingLayout = false
    @Published private(set) var busy = false
    @Published private(set) var temporaryIDs: Set<String> = []
    @Published var message: String?
    @Published var selection: SettingsPage = .general
    @Published var conflicts: [String] = []
    private var entry: NSStatusItem?
    private var hidden: NSStatusItem?
    private var always: NSStatusItem?
    private var defaultLayoutTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    private var collapseTask: Task<Void, Never>?
    private var returnTasks: [String: Task<Void, Never>] = [:]
    private var returnLocations: [String: (CGWindowID, Bool)] = [:]
    private var subscriptions: Set<AnyCancellable> = []
    private var settingsWindow: NSWindow?
    private var panel: PanelController?
    private var hoverMonitor: Any?
    private var hoverTask: Task<Void, Never>?
    private var lastShortcut = ""
    private var lastEntryIconToken = ""
    private var layoutInputSettlesAt = Date.distantPast
    var ignoresLayoutClicks: Bool { busy || Date() < layoutInputSettlesAt }
    private var transactionMenuBarY: CGFloat?
    private var hostedWindowIDs: [String: CGWindowID] = [:]
    private var lastAppliedPreferences: StoredPreferences
    private var preferencesUpdateScheduled = false
    private var newItemCollection = NewItemCollection()
    private(set) var layoutScanCount = 0
    private(set) var dividerResizeCount = 0
    @Published private(set) var layoutProgress: String?

    init(preferences: Preferences? = nil, initialItems: [MenuBarItem] = []) {
        let prefs = preferences ?? Preferences()
        self.preferences = prefs
        self.lastAppliedPreferences = prefs.value
        self.items = initialItems
        super.init()
        capture.setEnabled(self.preferences.value.capturesMenuBarImages)
    }

    var unidentifiedCount: Int { scanner.unidentifiedCount }
    var needsInitialLayoutReview: Bool { !preferences.value.hasReviewedInitialLayout }
    var isSettingsVisible: Bool { settingsWindow?.isVisible == true }
    var settingsFrame: CGRect? { settingsWindow?.frame }
    var canApplyRecommendations: Bool { !busy && permissions.accessibility && permissions.screenRecording && !items.isEmpty && conflicts.isEmpty }
    func recommendedGroups(overrides: [String: ItemGroup] = [:]) -> [String: ItemGroup] {
        LayoutPlanning.recommendations(for: items, saved: preferences.value.groups, overrides: overrides)
    }
    var layoutTargetsReady: Bool { boundary(for: .visible) != nil && boundary(for: .hidden) != nil && boundary(for: .alwaysHidden) != nil }
    var canEditLayout: Bool { isEnabled && permissions.accessibility && layoutTargetsReady && !busy }

    func rescanLayout() {
        capture.invalidate()
        scanner.invalidate()
        refresh()
    }

    var isPanelVisible: Bool { panel?.isVisible == true }
    func capturePanelForTesting(to url: URL) -> Bool { panel?.captureForTesting(to: url) ?? false }
    func captureSettingsForTesting(to url: URL) -> Bool {
        guard let view = settingsWindow?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        do { try data.write(to: url); return true } catch { return false }
    }
    func physicalGroup(of item: MenuBarItem) -> ItemGroup {
        ItemClassifier.group(item: MenuBarScanner.frame(of: item.windowID) ?? item.frame,
                             hiddenBoundary: dividerFrame(hidden), alwaysBoundary: dividerFrame(always))
    }

    func binding<Value>(_ keyPath: WritableKeyPath<StoredPreferences, Value>) -> Binding<Value> {
        Binding(get: { self.preferences.value[keyPath: keyPath] },
                set: { self.preferences.value[keyPath: keyPath] = $0 })
    }

    func start() {
        createEntry()
        shortcut.onPress = { [weak self] in self?.toggle() }
        configureShortcut()
        preferences.$value.dropFirst().removeDuplicates().sink { [weak self] value in
            guard let self else { return }
            capture.setEnabled(value.capturesMenuBarImages)
            guard !preferencesUpdateScheduled else { return }
            preferencesUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.preferencesUpdateScheduled = false
                self?.preferencesChanged()
            }
        }.store(in: &subscriptions)
        // Propagate child state to the main SwiftUI tree.
        for publisher in [preferences.objectWillChange.eraseToAnyPublisher(), permissions.objectWillChange.eraseToAnyPublisher(), capture.objectWillChange.eraseToAnyPublisher(), spacing.objectWillChange.eraseToAnyPublisher()] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification))
            .sink { [weak self] _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.refresh() } }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.refresh() } }
            .store(in: &subscriptions)
        hoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            Task { @MainActor in self?.handleHover() }
        }
        checkConflicts()
        refresh()
        if preferences.value.hasCompletedSetup && conflicts.isEmpty {
            enable()
        } else { showSettings() }
    }

    private func createEntry() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "BarNest.Entry"
        item.behavior = []
        if let button = item.button {
            button.target = self
            button.action = #selector(entryClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("小栏 BarNest")
            button.toolTip = "小栏 · 点击展开，右键设置"
            button.window?.title = "BarNest.Entry"
        }
        entry = item
        updateEntryIcon()
    }

    @objc private func entryClicked() {
        guard let event = NSApp.currentEvent, !MenuBarEvents.isOwn(event.cgEvent), !ignoresLayoutClicks else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) { showMenu() }
        else if event.modifierFlags.contains(.option) { showSettings() }
        else { toggle() }
    }

    private func showMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ selector: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        add(isEnabled ? "暂停收纳（恢复全部图标）" : "启用菜单栏收纳", #selector(toggleEnabled))
        add("展开 / 收起", #selector(toggleFromMenu), enabled: isEnabled)
        add("收回临时显示的图标", #selector(returnFromMenu), enabled: !temporaryIDs.isEmpty)
        menu.addItem(.separator())
        add("偏好设置…", #selector(openSettings))
        add("菜单栏布局…", #selector(openLayout))
        menu.addItem(.separator())
        add("退出小栏", #selector(quit))
        entry?.menu = menu
        entry?.button?.performClick(nil)
        entry?.menu = nil
    }
    @objc private func toggleEnabled() { isEnabled ? disable() : enable() }
    @objc private func toggleFromMenu() { toggle() }
    @objc private func openSettings() { showSettings() }
    @objc private func openLayout() { selection = .layout; showSettings() }
    @objc private func returnFromMenu() { Task { await returnAll() } }
    @objc private func quit() { NSApp.terminate(nil) }

    func checkConflicts() {
        conflicts = MenuBarScanner.conflictingApps().map { $0.localizedName ?? $0.bundleIdentifier ?? "其他管理器" }
    }

    func enable() {
        guard !isEnabled else { return }
        checkConflicts()
        guard conflicts.isEmpty else {
            message = "请先退出 \(conflicts.joined(separator: "、"))，再启用小栏，避免两个管理器同时调整图标。"
            showSettings()
            return
        }
        // New items are inserted to the left; creation order establishes the
        // three sections. Autosave names preserve the separator positions.
        hidden = makeDivider(name: "BarNest.Hidden", symbol: "line.diagonal")
        always = makeDivider(name: "BarNest.Always", symbol: "lock.fill")
        isEnabled = true
        isExpanded = false
        let restoreSaved = preferences.value.hasReviewedInitialLayout && !preferences.value.groups.isEmpty
        preferences.value.hasCompletedSetup = true
        updateDividers()
        refresh()
        if permissions.accessibility && restoreSaved {
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                self.refresh()
                await applySavedLayout()
            }
        }
    }

    private func makeDivider(name: String, symbol: String) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: 22)
        item.autosaveName = name
        item.behavior = []
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name == "BarNest.Hidden" ? "收纳分界线" : "始终隐藏分界线")
        item.button?.image?.isTemplate = true
        item.button?.toolTip = "按住 ⌘ 拖动图标到分界线左侧"
        item.button?.window?.title = name
        return item
    }

    func disable() {
        defaultLayoutTask?.cancel()
        defaultLayoutTask = nil
        panel?.close()
        collapseTask?.cancel()
        for task in returnTasks.values { task.cancel() }
        returnTasks.removeAll()
        returnLocations.removeAll()
        temporaryIDs.removeAll()
        if let hidden { NSStatusBar.system.removeStatusItem(hidden) }
        if let always { NSStatusBar.system.removeStatusItem(always) }
        hidden = nil
        always = nil
        hostedWindowIDs.removeAll()
        isEnabled = false
        isExpanded = true
        isEditingLayout = false
        updateEntryIcon()
        refresh()
    }

    func recoverAll() {
        guard !busy else { return }
        disable()
        var next = preferences.value
        next.firstLayoutPending = false
        next.initialLayoutReviewed = true
        next.groups = Dictionary(items.map { ($0.id, ItemGroup.visible) }, uniquingKeysWith: { a, _ in a })
        next.order = []
        preferences.value = next
        message = "已恢复全部图标显示。重新启用后，可以再次配置收纳布局。"
    }

    func toggle() {
        if !isEnabled { showSettings(); return }
        if preferences.value.mode == .panel {
            if panel == nil { panel = PanelController(model: self) }
            if panel?.isVisible == true { panel?.close() }
            else {
                refresh()
                panel?.show(anchor: entryAnchor)
                if preferences.value.capturesMenuBarImages {
                    capture.invalidate()
                    Task { await capture.update(panelItems) }
                }
            }
        } else {
            isExpanded.toggle()
            isEditingLayout = false
            updateDividers()
            scheduleCollapse()
        }
    }

    func setEditing(_ editing: Bool) {
        guard isEnabled, isEditingLayout != editing else { return }
        isEditingLayout = editing
        collapseTask?.cancel()
        updateDividers()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.refresh() }
    }

    private func updateDividers() {
        let reviewPreview = needsInitialLayoutReview
        let reveal = reviewPreview || isEditingLayout || (preferences.value.mode == .fold && isExpanded)
        // Cover the combined desktop, clamped to AppKit's 10,000-point limit.
        let desktop = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        let width = min(10_000, max(3_000, desktop.width * 2 + 2_000))
        let hiddenLength: CGFloat = reveal ? 22 : width
        let alwaysLength: CGFloat = reviewPreview || isEditingLayout ? 22 : width
        if let hidden, hidden.length != hiddenLength { hidden.length = hiddenLength; dividerResizeCount += 1 }
        if let always, always.length != alwaysLength { always.length = alwaysLength; dividerResizeCount += 1 }
        if hidden?.button?.imagePosition != .imageRight { hidden?.button?.imagePosition = .imageRight }
        if always?.button?.imagePosition != .imageRight { always?.button?.imagePosition = .imageRight }
        updateEntryIcon()
    }

    private func updateEntryIcon() {
        let icon = preferences.value.icon
        let symbol = icon == .chevron && isExpanded && preferences.value.mode == .fold ? "chevron.right" : icon.symbol
        let token = icon == .transparent ? "transparent" : symbol
        guard token != lastEntryIconToken else { return }
        lastEntryIconToken = token
        entry?.button?.image = icon == .transparent ? nil : NSImage(systemSymbolName: symbol, accessibilityDescription: "小栏")
        entry?.button?.image?.isTemplate = true
        entry?.button?.title = ""
    }

    private func configureShortcut() {
        let prefs = preferences.value
        let token = "\(prefs.shortcutKey):\(prefs.shortcutModifiers)"
        guard token != lastShortcut else { return }
        if shortcut.register(key: prefs.shortcutKey, modifiers: prefs.shortcutModifiers) { lastShortcut = token }
        else { message = "快捷键被其他应用占用，请在常规设置中更换。" }
    }

    private func preferencesChanged() {
        let old = lastAppliedPreferences, new = preferences.value
        lastAppliedPreferences = new
        if old.shortcutKey != new.shortcutKey || old.shortcutModifiers != new.shortcutModifiers { configureShortcut() }
        if old.icon != new.icon || old.mode != new.mode { updateEntryIcon() }
        if old.mode != new.mode || old.hasReviewedInitialLayout != new.hasReviewedInitialLayout {
            if isEnabled { updateDividers() }
            if new.mode == .fold { panel?.close() }
        }
        if old.panelTheme != new.panelTheme { panel?.updateTheme() }
        if old.mode != new.mode || old.collapseDelay != new.collapseDelay { scheduleCollapse() }
        if !new.collectsNewItems && old.collectsNewItems { defaultLayoutTask?.cancel() }
    }

    private func scheduleCollapse() {
        collapseTask?.cancel()
        guard isEnabled, isExpanded, !isEditingLayout, preferences.value.mode == .fold,
              preferences.value.collapseDelay > 0 else { return }
        let delay = preferences.value.collapseDelay
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            if self.hasOpenSystemMenu() { self.scheduleCollapse(); return }
            self.isExpanded = false
            self.updateDividers()
        }
    }

    private func handleHover() {
        guard preferences.value.hoverToShow, isEnabled, panel?.isVisible != true,
              let rect = entryAnchor else { return }
        if rect.contains(NSEvent.mouseLocation) {
            guard hoverTask == nil else { return }
            hoverTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                self.hoverTask = nil
                guard rect.contains(NSEvent.mouseLocation) else { return }
                if self.preferences.value.mode == .panel || !self.isExpanded { self.toggle() }
            }
        } else { hoverTask?.cancel(); hoverTask = nil }
    }

    private var ownWindowIDs: Set<CGWindowID> {
        Set(hostedWindowIDs.values).union([entry, hidden, always].compactMap { $0?.button?.window }.compactMap { CGWindowID(exactly: $0.windowNumber) })
    }

    private func statusKey(_ item: NSStatusItem?) -> String? {
        guard let item else { return nil }
        if item === entry { return "entry" }
        if item === hidden { return "hidden" }
        if item === always { return "always" }
        return nil
    }

    private func resolvedWindowID(_ item: NSStatusItem?) -> CGWindowID? {
        guard let window = item?.button?.window else { return nil }
        if let direct = CGWindowID(exactly: window.windowNumber), direct != 0,
           MenuBarScanner.frame(of: direct) != nil { return direct }
        return statusKey(item).flatMap { hostedWindowIDs[$0] }
    }

    private func resolveHostedWindows() {
        // macOS 26 NSSceneStatusItem exposes a 64-bit scene number in place of
        // a CGWindowID. Control Center owns the actual hosted windows. Resolve
        // those by bundle title, retaining their creation order within a scene.
        let bundle = Bundle.main.bundleIdentifier ?? "local.barnest.mac"
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        let matches = windows.compactMap { info -> (CGWindowID, CGRect)? in
            guard let title = info[kCGWindowName as String] as? String,
                  title == bundle || title.hasPrefix("BarNest."),
                  (info[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.statusWindow)),
                  let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  ItemClassifier.isLayoutTarget(frame) else { return nil }
            return (wid, frame)
        }.sorted { $0.0 < $1.0 }
        let expected = isEnabled ? 3 : 1
        // Stale scene replicas can coexist briefly during display changes.
        let grouped = Dictionary(grouping: matches, by: { Int($0.1.minY.rounded()) })
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        let mouseY = mouseScreen.map { Int((NSScreen.screens[0].frame.maxY - $0.frame.maxY).rounded()) }
        let preferredY = transactionMenuBarY.map { Int($0.rounded()) } ?? mouseY
        let selected: [(CGWindowID, CGRect)]
        if let preferredY {
            // Wait for this scene to settle; falling back to another display
            // during creation selects a replica that cannot receive the drag.
            selected = grouped[preferredY] ?? []
        } else {
            selected = grouped.values.first(where: { $0.count >= expected }) ?? []
        }
        hostedWindowIDs.removeAll()
        if selected.count >= expected {
            let ordered = Array(selected.suffix(expected))
            hostedWindowIDs["entry"] = ordered[0].0
            if isEnabled {
                hostedWindowIDs["hidden"] = ordered[1].0
                hostedWindowIDs["always"] = ordered[2].0
            }
        }
    }

    private func dividerFrame(_ item: NSStatusItem?) -> CGRect? {
        resolvedWindowID(item).flatMap { MenuBarScanner.frame(of: $0) }
    }

    private var entryAnchor: CGRect? {
        guard let frame = dividerFrame(entry), let primary = NSScreen.screens.first else { return entry?.button?.window?.frame }
        return CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    func refresh() {
        guard !busy else { return }
        permissions.refresh()
        resolveHostedWindows()
        if let flag = CommandLine.arguments.firstIndex(of: "--runtime-report"), CommandLine.arguments.count > flag + 1 {
            let statuses = [("entry", entry), ("hidden", hidden), ("always", always)].map { name, item -> [String: Any] in
                ["name": name, "number": item?.button?.window?.windowNumber ?? -999,
                 "logicalFrame": item?.button?.window.map { NSStringFromRect($0.frame) } ?? "nil",
                 "length": item?.length ?? -999, "resolvedID": resolvedWindowID(item).map { Int($0) } ?? -1,
                 "resolvedFrame": dividerFrame(item).map { NSStringFromRect($0) } ?? "nil"]
            }
            let report: [String: Any] = ["accessibility": permissions.accessibility, "screenRecording": permissions.screenRecording,
                "statuses": statuses, "itemCount": items.count, "panelVisible": panel?.isVisible == true,
                "groups": ItemGroup.allCases.map { ["group": $0.rawValue, "count": self.items(in: $0).count] },
                "accessibilityEntries": scanner.accessibilityReport]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: CommandLine.arguments[flag + 1]), options: .atomic)
            }
        }
        guard !busy else { return }
        let y = dividerFrame(entry)?.minY ?? CGDisplayBounds(CGMainDisplayID()).minY
        let scanned = scanner.scan(excluding: ownWindowIDs, menuBarY: y)
        layoutScanCount += 1
        if !items.hasSamePresentation(as: scanned) { items = scanned }
        preferences.migrateStateIDs(items)
        scheduleNewItemCollection()
        menuActivity.prune()
        for pid in Set(items.map { $0.sourcePID ?? $0.ownerPID }) { menuActivity.watch(pid) }
        guard preferences.value.capturesMenuBarImages else { return }
        if panel?.isVisible == true {
            Task { await capture.update(panelItems) }
        } else if settingsWindow?.isVisible == true && selection == .layout {
            Task { await capture.update(items) }
        }
    }

    func group(of item: MenuBarItem) -> ItemGroup {
        if !item.isMovable { return .visible }
        if let group = preferences.value.groups[item.id] { return group }
        return ItemClassifier.group(item: item.frame, hiddenBoundary: dividerFrame(hidden), alwaysBoundary: dividerFrame(always))
    }
    func name(of item: MenuBarItem) -> String {
        let alias = preferences.value.aliases[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alias.isEmpty ? item.name : alias
    }
    func items(in group: ItemGroup) -> [MenuBarItem] {
        preferences.ordered(items.filter { self.group(of: $0) == group }, id: \.id)
    }
    var panelItems: [MenuBarItem] { items(in: .hidden) }

    func drop(_ ids: [String], into group: ItemGroup) -> Bool {
        guard canEditLayout else { return false }
        let movable = Set(items.filter(\.isMovable).map(\.id))
        let selected = ids.filter { movable.contains($0) }
        guard !selected.isEmpty else { return false }
        Task { await changeGroups(selected, to: group) }
        return true
    }

    func changeGroup(_ item: MenuBarItem, to group: ItemGroup) async {
        guard item.isMovable else { message = item.movementRestriction; return }
        await changeGroups([item.id], to: group)
    }

    func changeGroups(_ ids: [String], to group: ItemGroup) async {
        let selected = Set(ids)
        let assignments = Dictionary(items.filter { selected.contains($0.id) && $0.isMovable }.map { ($0.id, group) }, uniquingKeysWith: { a, _ in a })
        _ = await applyAssignments(assignments)
    }

    func applyRecommendedLayout(overrides: [String: ItemGroup] = [:]) async {
        _ = await applyAssignments(recommendedGroups(overrides: overrides), finishReview: true)
    }

    func keepCurrentLayout() async {
        let assignments = Dictionary(items.map { item in
            (item.id, preferences.value.groups[item.id] ?? (isEnabled ? physicalGroup(of: item) : .visible))
        }, uniquingKeysWith: { a, _ in a })
        _ = await applyAssignments(assignments, finishReview: true)
    }

    /// Hold one operation lock, preserve the native windows/dividers, and publish
    /// successful changes once. A failed item never gets a false saved group.
    @discardableResult
    private func applyAssignments(_ assignments: [String: ItemGroup], finishReview: Bool = false,
                                  forceReorder: Bool = false, automatic: Bool = false) async -> [String] {
        guard !busy, !assignments.isEmpty else { return [] }
        guard permissions.accessibility, permissions.screenRecording else {
            if !automatic { message = "请先完成辅助功能和屏幕录制授权，再应用图标分组。" }
            return ["权限未就绪"]
        }
        transactionMenuBarY = items.first?.frame.minY
        busy = true
        if !automatic { message = nil }
        var succeeded: [String: ItemGroup] = [:]
        var failures: [String] = []
        defer {
            if !succeeded.isEmpty {
                commitGroupChanges(succeeded, finishReview: finishReview && failures.isEmpty && !Task.isCancelled && isEnabled)
            }
            layoutProgress = nil
            layoutInputSettlesAt = Date().addingTimeInterval(0.2)
            transactionMenuBarY = nil
            busy = false
            refresh()
            if !automatic && !failures.isEmpty { message = "部分图标未调整，已保留成功的分组。可重试：" + failures.joined(separator: "、") }
        }
        let wasEnabled = isEnabled
        if !isEnabled { enable() }
        guard isEnabled else { failures = ["收纳尚未启用"]; return failures }
        if !wasEnabled {
            // Newly hosted scenes animate into their final geometry. Let that
            // first layout settle without resizing or recreating any divider.
            do { try await Task.sleep(for: .milliseconds(650)) }
            catch { failures = ["操作已取消"]; return failures }
        }
        for _ in 0..<30 {
            resolveHostedWindows()
            if layoutTargetsReady { break }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { failures = ["操作已取消"]; return failures }
        }
        guard layoutTargetsReady else { failures = ["菜单栏分界线尚未就绪"]; return failures }
        if !wasEnabled {
            // New scene-hosted dividers may be created on a different display.
            // Rescan once against their scene before moving anything. Mirrored
            // status windows share logical IDs across displays.
            let y = dividerFrame(entry)?.minY
            let scanned = scanner.scan(excluding: ownWindowIDs, menuBarY: y)
            layoutScanCount += 1
            if !items.hasSamePresentation(as: scanned) { items = scanned }
            transactionMenuBarY = y
        }
        if !forceReorder {
            for item in items {
                guard let desired = assignments[item.id] else { continue }
                let alreadyPlaced = item.isMovable
                    ? MenuBarScanner.frame(of: item.windowID) != nil && physicalGroup(of: item) == desired
                    : desired == .visible
                if alreadyPlaced { succeeded[item.id] = desired }
            }
            if items.allSatisfy({ assignments[$0.id] == nil || succeeded[$0.id] != nil || !$0.isMovable }) { return failures }
        }
        // A picker may be closing at the moment its action fires. Wait rather
        // than dragging through an open native menu or a held mouse button.
        for _ in 0..<20 {
            if !hasOpenSystemMenu() { break }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { failures = ["操作已取消"]; return failures }
        }
        guard !hasOpenSystemMenu() else { failures = ["请先关闭正在使用的菜单"]; return failures }
        events.beginMovementBatch()
        defer { events.endMovementBatch() }
        let ordered = preferences.ordered(items, id: \.id)
        let candidates = ItemGroup.allCases.flatMap { group in ordered.filter { assignments[$0.id] == group && succeeded[$0.id] == nil } }
        for (index, item) in candidates.enumerated() {
            guard !Task.isCancelled, isEnabled, !automatic || preferences.value.collectsNewItems else {
                failures.append("操作已暂停"); break
            }
            guard let desired = assignments[item.id] else { continue }
            if !item.isMovable {
                if desired == .visible { succeeded[item.id] = .visible }
                continue
            }
            // Do not disturb an app menu opened by the user during a long batch.
            if hasOpenSystemMenu() { failures.append("请关闭菜单后重试剩余图标"); break }
            layoutProgress = "正在调整 \(index + 1) / \(candidates.count)"
            guard MenuBarScanner.frame(of: item.windowID) != nil else { failures.append(name(of: item)); continue }
            do {
                if forceReorder || physicalGroup(of: item) != desired {
                    guard let target = desired == .visible ? visibleTarget(excluding: item.id) : boundary(for: desired) else { failures.append(name(of: item)); continue }
                    let accepts: (CGRect) -> Bool = { frame in
                        ItemClassifier.group(item: frame, hiddenBoundary: self.dividerFrame(self.hidden),
                                             alwaysBoundary: self.dividerFrame(self.always)) == desired
                    }
                    try await events.move(item, beside: target, toLeft: true, acceptingPosition: forceReorder ? nil : accepts)
                    try await Task.sleep(for: .milliseconds(150))
                }
                succeeded[item.id] = desired
            } catch { failures.append("\(name(of: item))（\(error.localizedDescription)）") }
        }
        return failures
    }
    /// Save permanent choices and retire temporary return state together.
    /// The panel is derived from these saved groups, never the reveal position.
    func commitGroupChanges(_ changes: [String: ItemGroup], finishReview: Bool = false) {
        guard !changes.isEmpty else { return }
        var next = preferences.value
        next.groups.merge(changes) { _, new in new }
        if finishReview {
            next.initialLayoutReviewed = true
            next.firstLayoutPending = false
        }
        for id in changes.keys { clearTemporaryReveal(id) }
        if next != preferences.value { preferences.value = next }
    }

    private func clearTemporaryReveal(_ id: String) {
        returnTasks.removeValue(forKey: id)?.cancel()
        returnLocations.removeValue(forKey: id)
        temporaryIDs.remove(id)
    }

    func recordTemporaryReveal(_ id: String, returningTo window: CGWindowID, toLeft: Bool = true) {
        returnLocations[id] = (window, toLeft)
        temporaryIDs.insert(id)
    }

    private func visibleTarget(excluding id: String) -> CGWindowID? {
        guard let entryID = boundary(for: .visible), let entryFrame = MenuBarScanner.frame(of: entryID) else { return nil }
        // On crowded bars the entry can be underneath application menus. Use
        // an existing visible icon near the right end as the safe drop target.
        return items.filter { $0.id != id && $0.isMovable }.compactMap { item -> (CGWindowID, CGRect)? in
            guard let frame = MenuBarScanner.frame(of: item.windowID), abs(frame.minY - entryFrame.minY) <= 4,
                  frame.minX >= entryFrame.maxX else { return nil }
            return (item.windowID, frame)
        }.max(by: { $0.1.maxX < $1.1.maxX })?.0 ?? entryID
    }

    private func boundary(for group: ItemGroup) -> CGWindowID? {
        let item: NSStatusItem?
        switch group {
        case .visible: item = entry
        case .hidden: item = hidden
        case .alwaysHidden: item = always
        }
        return resolvedWindowID(item)
    }

    func reorder(source: String, before destination: String) async {
        guard isEnabled, source != destination, !busy,
              let item = items.first(where: { $0.id == source }), item.isMovable,
              let target = items.first(where: { $0.id == destination }) else { return }
        busy = true
        defer { busy = false; refresh() }
        do {
            try await events.move(item, beside: target.windowID, toLeft: true)
            commitGroupChanges([source: group(of: target)])
            preferences.move(source, before: destination, allIDs: items.map(\.id))
        } catch { message = error.localizedDescription }
    }

    private func scheduleNewItemCollection() {
        let active = preferences.value.hasReviewedInitialLayout && preferences.value.collectsNewItems
        let candidates = newItemCollection.candidates(items, saved: preferences.value.groups, enabled: active, now: Date())
        guard active, !candidates.isEmpty, defaultLayoutTask == nil, canEditLayout,
              permissions.screenRecording, !isEditingLayout, !hasOpenSystemMenu() else { return }
        newItemCollection.attempted(candidates.map(\.id), now: Date())
        defaultLayoutTask = Task { [weak self] in
            guard let self else { return }
            defer { defaultLayoutTask = nil }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !Task.isCancelled, preferences.value.collectsNewItems, !isEditingLayout else { return }
            let pending = candidates.filter { candidate in
                self.preferences.value.groups[candidate.id] == nil && self.items.contains { $0.id == candidate.id && $0.windowID == candidate.windowID }
            }
            let assignments = Dictionary(pending.map { ($0.id, ItemGroup.hidden) }, uniquingKeysWith: { a, _ in a })
            _ = await applyAssignments(assignments, automatic: true)
        }
    }

    func applyDefaults(to candidates: [MenuBarItem]) async -> [String] {
        let pending = candidates.filter { preferences.value.groups[$0.id] == nil }
        let assignments = Dictionary(pending.compactMap { item in item.initialGroup.map { (item.id, $0) } }, uniquingKeysWith: { a, _ in a })
        return await applyAssignments(assignments)
    }

    func applySavedLayout(reorder: Bool = false) async {
        _ = await applyAssignments(preferences.value.groups, forceReorder: reorder)
    }

    func activate(_ item: MenuBarItem, right: Bool = false) async {
        guard isEnabled, !busy else { return }
        panel?.close()
        busy = true
        defer { busy = false; refresh() }
        do {
            let needsReveal = group(of: item) != .visible
            if !needsReveal { clearTemporaryReveal(item.id) }
            if needsReveal && !temporaryIDs.contains(item.id) {
                guard let entryTarget = boundary(for: .visible), let fallback = boundary(for: group(of: item)) else { return }
                // Use the right end of the real menu bar. Inserting at the
                // entry's left edge can land under application menus or a notch.
                let safeAnchor = items.filter { $0.id != item.id && $0.isMovable && self.physicalGroup(of: $0) == .visible }
                    .max(by: { $0.frame.maxX < $1.frame.maxX })
                let target = safeAnchor?.windowID ?? entryTarget
                let sameGroup = items.filter { group(of: $0) == group(of: item) && $0.frame.minX > item.frame.minX }
                let returnTarget = sameGroup.min(by: { $0.frame.minX < $1.frame.minX })?.windowID ?? fallback
                try await events.move(item, beside: target, toLeft: true)
                recordTemporaryReveal(item.id, returningTo: returnTarget)
            }
            try await events.click(item, right: right)
            if needsReveal && preferences.value.autoRehide { scheduleReturn(item.id) }
        } catch { message = error.localizedDescription; showSettings() }
    }

    func scheduleReturn(_ id: String, retry: Int = 0) {
        returnTasks[id]?.cancel()
        let delay = retry == 0 ? max(1, preferences.value.temporaryRevealDelay) : 1
        returnTasks[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            if self.busy || self.hasOpenSystemMenu() { self.scheduleReturn(id, retry: 1); return }
            await self.returnItem(id)
        }
    }
    func returnAll() async {
        for id in Array(temporaryIDs) { await returnItem(id) }
    }
    private func returnItem(_ id: String) async {
        guard !busy, temporaryIDs.contains(id) else { return }
        guard let item = items.first(where: { $0.id == id }), group(of: item) != .visible else {
            clearTemporaryReveal(id)
            return
        }
        let location = returnLocations[id]
        let target = location.flatMap { MenuBarScanner.frame(of: $0.0) == nil ? nil : $0.0 } ?? boundary(for: group(of: item))
        guard let target else { return }
        busy = true
        defer { busy = false; refresh() }
        do {
            try await events.move(item, beside: target, toLeft: true)
            clearTemporaryReveal(id)
        } catch { message = "临时图标归位失败：\(error.localizedDescription)" }
    }

    private func hasOpenSystemMenu() -> Bool {
        if menuActivity.isMenuOpen || MenuActivityMonitor.focusedElementIsMenu() { return true }
        if CGEventSource.buttonState(.combinedSessionState, button: .left) ||
            CGEventSource.buttonState(.combinedSessionState, button: .right) { return true }
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains {
            ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow)) &&
            ($0[kCGWindowOwnerPID as String] as? Int32) != ProcessInfo.processInfo.processIdentifier
        }
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 650),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "小栏 BarNest"
            window.minSize = NSSize(width: 810, height: 580)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.contentViewController = NSHostingController(rootView: SettingsView(model: self))
            window.center()
            settingsWindow = window
            NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
                .sink { [weak self] _ in self?.setEditing(false) }.store(in: &subscriptions)
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        refresh()
    }

    func stop() {
        disable()
        refreshTimer?.invalidate()
        shortcut.stop()
        menuActivity.stop()
        hoverTask?.cancel()
        if let hoverMonitor { NSEvent.removeMonitor(hoverMonitor) }
        if let entry { NSStatusBar.system.removeStatusItem(entry) }
    }
}
