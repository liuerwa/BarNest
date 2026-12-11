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
    private var hostedWindowIDs: [String: CGWindowID] = [:]

    init(preferences: Preferences? = nil) {
        self.preferences = preferences ?? Preferences()
        super.init()
        capture.setEnabled(self.preferences.value.capturesMenuBarImages)
    }

    var unidentifiedCount: Int { scanner.unidentifiedCount }
    var layoutTargetsReady: Bool { boundary(for: .hidden) != nil && boundary(for: .alwaysHidden) != nil }
    var canEditLayout: Bool { isEnabled && permissions.accessibility && layoutTargetsReady && !busy }

    func rescanLayout() {
        capture.invalidate()
        scanner.invalidate()
        refresh()
    }

    var isPanelVisible: Bool { panel?.isVisible == true }
    func capturePanelForTesting(to url: URL) -> Bool { panel?.captureForTesting(to: url) ?? false }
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
        preferences.$value.dropFirst().sink { [weak self] value in
            self?.capture.setEnabled(value.capturesMenuBarImages)
            DispatchQueue.main.async { self?.preferencesChanged() }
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
        guard let event = NSApp.currentEvent else { return }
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
        if !preferences.value.hasCompletedSetup { preferences.value.firstLayoutPending = true }
        let restoreSaved = preferences.value.firstLayoutPending != true && !preferences.value.groups.isEmpty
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
        preferences.value.firstLayoutPending = false
        preferences.value.groups = [:]
        preferences.value.order = []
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
        guard isEnabled else { return }
        isEditingLayout = editing
        collapseTask?.cancel()
        updateDividers()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.refresh() }
    }

    private func updateDividers() {
        let reveal = isEditingLayout || (preferences.value.mode == .fold && isExpanded)
        // Cover the combined desktop, clamped to AppKit's 10,000-point limit.
        let desktop = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        let width = min(10_000, max(3_000, desktop.width * 2 + 2_000))
        hidden?.length = reveal ? 22 : width
        always?.length = isEditingLayout ? 22 : width
        hidden?.button?.imagePosition = .imageRight
        always?.button?.imagePosition = .imageRight
        updateEntryIcon()
    }

    private func updateEntryIcon() {
        let icon = preferences.value.icon
        let symbol = icon == .chevron && isExpanded && preferences.value.mode == .fold ? "chevron.right" : icon.symbol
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
        configureShortcut()
        updateEntryIcon()
        if isEnabled { updateDividers() }
        if preferences.value.mode == .fold { panel?.close() }
        panel?.updateTheme()
        scheduleCollapse()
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
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (wid, frame)
        }.sorted { $0.0 < $1.0 }
        let expected = isEnabled ? 3 : 1
        // Stale scene replicas can coexist briefly during display changes.
        let grouped = Dictionary(grouping: matches, by: { Int($0.1.minY.rounded()) })
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        let mouseY = mouseScreen.map { Int((NSScreen.screens[0].frame.maxY - $0.frame.maxY).rounded()) }
        let selected = mouseY.flatMap { grouped[$0] }.flatMap { $0.count >= expected ? $0 : nil }
            ?? grouped.values.first(where: { $0.count >= expected }) ?? []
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
        items = scanner.scan(excluding: ownWindowIDs, menuBarY: y)
        preferences.migrateStateIDs(items)
        if preferences.value.firstLayoutPending == true { scheduleDefaultLayout() }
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
        if !preferences.value.hasCompletedSetup, let preview = item.initialGroup { return preview }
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
        guard canEditLayout, let id = ids.first, let item = items.first(where: { $0.id == id }), item.isMovable else { return false }
        Task { await changeGroup(item, to: group) }
        return true
    }

    func changeGroup(_ item: MenuBarItem, to group: ItemGroup) async {
        guard isEnabled, !busy else { return }
        guard item.isMovable else { message = item.movementRestriction; return }
        guard let target = boundary(for: group) else { message = "菜单栏图标尚未就绪，请稍后刷新；聚合模式需要屏幕录制权限。"; return }
        busy = true
        defer { busy = false; refresh() }
        do {
            try await events.move(item, beside: target, toLeft: true)
            preferences.value.groups[item.id] = group
            returnTasks[item.id]?.cancel()
            returnTasks.removeValue(forKey: item.id)
            returnLocations.removeValue(forKey: item.id)
            temporaryIDs.remove(item.id)
        } catch { message = error.localizedDescription }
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
            preferences.value.groups[source] = group(of: target)
            preferences.move(source, before: destination, allIDs: items.map(\.id))
        } catch { message = error.localizedDescription }
    }

    func scheduleDefaultLayout() {
        guard defaultLayoutTask == nil, canEditLayout, permissions.screenRecording,
              !items.isEmpty else { return }
        defaultLayoutTask = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard canEditLayout else { defaultLayoutTask = nil; return }
            let failures = await applyDefaults(to: items)
            guard !Task.isCancelled else { return }
            preferences.value.firstLayoutPending = false
            defaultLayoutTask = nil
            if !failures.isEmpty { message = "以下图标未能归位，可再次应用默认分组：" + failures.joined(separator: "、") }
        }
    }

    func applyDefaults(to candidates: [MenuBarItem]) async -> [String] {
        var failures: [String] = []
        for candidate in candidates {
            guard !Task.isCancelled, isEnabled else { break }
            guard let item = items.first(where: { $0.windowID == candidate.windowID && $0.id == candidate.id }),
                  preferences.value.groups[item.id] == nil, let desired = item.initialGroup else { continue }
            if physicalGroup(of: item) == desired {
                preferences.value.groups[item.id] = desired
            } else if item.isMovable {
                await changeGroup(item, to: desired)
                if preferences.value.groups[item.id] != desired { failures.append(name(of: item)) }
            }
        }
        return failures
    }

    func applySavedLayout() async {
        guard isEnabled, !busy else { return }
        let savedItems = preferences.ordered(items.filter { preferences.value.groups[$0.id] != nil && $0.isMovable }, id: \.id)
        for group in ItemGroup.allCases {
            // Inserting to the left of a fixed boundary preserves the desired
            // left-to-right order when items are processed from left to right.
            for item in savedItems where preferences.value.groups[item.id] == group {
                await changeGroup(item, to: group)
                if message != nil { return }
            }
        }
    }

    func activate(_ item: MenuBarItem, right: Bool = false) async {
        guard isEnabled, !busy else { return }
        panel?.close()
        busy = true
        defer { busy = false; refresh() }
        do {
            if !temporaryIDs.contains(item.id) {
                guard let entryTarget = boundary(for: .visible), let fallback = boundary(for: group(of: item)) else { return }
                // Use the right end of the real menu bar. Inserting at the
                // entry's left edge can land under application menus or a notch.
                let safeAnchor = items.filter { $0.id != item.id && $0.isMovable && self.physicalGroup(of: $0) == .visible }
                    .max(by: { $0.frame.maxX < $1.frame.maxX })
                let target = safeAnchor?.windowID ?? entryTarget
                let sameGroup = items.filter { group(of: $0) == group(of: item) && $0.frame.minX > item.frame.minX }
                returnLocations[item.id] = (sameGroup.min(by: { $0.frame.minX < $1.frame.minX })?.windowID ?? fallback, true)
                try await events.move(item, beside: target, toLeft: true)
                temporaryIDs.insert(item.id)
            }
            try await events.click(item, right: right)
            if preferences.value.autoRehide { scheduleReturn(item.id) }
        } catch { message = error.localizedDescription; showSettings() }
    }

    private func scheduleReturn(_ id: String, retry: Int = 0) {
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
        guard !busy else { return }
        guard let item = items.first(where: { $0.id == id }) else {
            temporaryIDs.remove(id); returnLocations.removeValue(forKey: id)
            returnTasks.removeValue(forKey: id)?.cancel()
            return
        }
        let location = returnLocations[id]
        let target = location.flatMap { MenuBarScanner.frame(of: $0.0) == nil ? nil : $0.0 } ?? boundary(for: group(of: item))
        guard let target else { return }
        busy = true
        defer { busy = false; refresh() }
        do {
            try await events.move(item, beside: target, toLeft: true)
            temporaryIDs.remove(id)
            returnLocations.removeValue(forKey: id)
            returnTasks.removeValue(forKey: id)?.cancel()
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
