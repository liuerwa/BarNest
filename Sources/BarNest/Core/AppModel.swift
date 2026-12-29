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
    @Published private var nativeVisibleIDs: Set<String> = []
    @Published var message: String?
    @Published var selection: SettingsPage = .general
    @Published var conflicts: [String] = []
    private var entry: NSStatusItem?
    private var hidden: NSStatusItem?
    private var always: NSStatusItem?
    private var reversedDividers = false
    private var collectionDivider: NSStatusItem? { reversedDividers ? always : hidden }
    private var permanentDivider: NSStatusItem? { reversedDividers ? hidden : always }
    private var defaultLayoutTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    private var collapseTask: Task<Void, Never>?
    private var returnTasks: [String: Task<Void, Never>] = [:]
    private var returnLocations: [String: CGWindowID] = [:]
    private var subscriptions: Set<AnyCancellable> = []
    private var settingsWindow: NSWindow?
    private var panel: PanelController?
    private var hoverMonitor: Any?
    private var hoverTask: Task<Void, Never>?
    private var blankMonitor: Any?
    private var displayTask: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    private var pendingScreenChange = false
    private var missingEntrySince: Date?
    private var promptedForEntry = false
    @Published private(set) var panelError: String?
    var menuIsTracking: Bool { menuActivity.isMenuOpen || MenuActivityMonitor.focusedElementIsMenu() }
    var protectsPanel: Bool { ignoresLayoutClicks || hasOpenSystemMenu() }
    func panelDidClose() { capture.cancelPending(); panelError = nil; panelMenuBarY = nil }
    func setPinned(_ pinned: Bool) { preferences.value.panelPinned = pinned }
    private var lastEntryIconToken = ""
    private var layoutInputSettlesAt = Date.distantPast
    var ignoresLayoutClicks: Bool { busy || Date() < layoutInputSettlesAt }
    private var transactionMenuBarY: CGFloat?
    private var panelMenuBarY: CGFloat?
    private var settingsMenuBarY: CGFloat?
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
    var layoutTargetsReady: Bool {
        guard boundary(for: .visible) != nil, let normal = dividerFrame(collectionDivider),
              let permanent = dividerFrame(permanentDivider) else { return false }
        return ItemClassifier.reversedDividers(hidden: normal, always: permanent) == false
    }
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
                             hiddenBoundary: dividerFrame(collectionDivider), alwaysBoundary: dividerFrame(permanentDivider))
    }

    func binding<Value>(_ keyPath: WritableKeyPath<StoredPreferences, Value>) -> Binding<Value> {
        Binding(get: { self.preferences.value[keyPath: keyPath] },
                set: { self.preferences.value[keyPath: keyPath] = $0 })
    }

    func start() {
        createEntry()
        shortcut.onPress = { [weak self] in self?.toggle() }
        shortcut.onItem = { [weak self] id in
            guard let self, isEnabled, !busy, let item = items.first(where: { $0.id == id }),
                  let binding = preferences.value.itemShortcuts?[id] else { return }
            Task { await self.activate(item, action: binding.revealOnly ? .revealOnly : .menu) }
        }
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
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.screenChanged() }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.screenChanged() }
            .store(in: &subscriptions)
        hoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            Task { @MainActor in self?.handleHover() }
        }
        blankMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self, self.isEnabled, !self.ignoresLayoutClicks, !MenuBarEvents.isOwn(event.cgEvent),
                  let trigger = self.preferences.value.blankTrigger,
                  (trigger == .click && event.clickCount == 1) || (trigger == .doubleClick && event.clickCount == 2),
                  self.isBlankMenuBar() else { return }
            self.toggle()
        }
        checkConflicts()
        refresh()
        if preferences.value.hasCompletedSetup && conflicts.isEmpty {
            enable()
        } else { showSettings() }
    }

    private func screenChanged() {
        displayTask?.cancel()
        pendingScreenChange = true
        displayTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self else { return }
            self.refresh()
        }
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
        else if preferences.value.entryShowsMenu == true { showMenu() }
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
        if preferences.value.mode == .panel {
            add(preferences.value.pinned ? "取消固定浮窗" : "固定浮窗", #selector(togglePin), enabled: isEnabled)
        }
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
    @objc private func togglePin() { setPinned(!preferences.value.pinned) }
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
        if permissions.accessibility && restoreSaved && !busy {
            restoreTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                guard let self else { return }
                defer { self.restoreTask = nil }
                guard self.isEnabled, !self.busy, self.temporaryIDs.isEmpty else { return }
                self.refresh()
                await self.applySavedLayout()
            }
        }
        refresh()
        if preferences.value.mode == .panel && preferences.value.pinned { showPanel() }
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
        restoreTask?.cancel()
        restoreTask = nil
        hoverTask?.cancel(); hoverTask = nil
        defaultLayoutTask?.cancel()
        defaultLayoutTask = nil
        panel?.close()
        collapseTask?.cancel()
        for task in returnTasks.values { task.cancel() }
        returnTasks.removeAll()
        returnLocations.removeAll()
        temporaryIDs.removeAll()
        nativeVisibleIDs.removeAll()
        if let hidden { NSStatusBar.system.removeStatusItem(hidden) }
        if let always { NSStatusBar.system.removeStatusItem(always) }
        hidden = nil
        always = nil
        reversedDividers = false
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

    private func showPanel() {
        if panel == nil { panel = PanelController(model: self) }
        resolveHostedWindows()
        let y = dividerFrame(entry)?.minY
        panelMenuBarY = y
        refresh()
        panel?.show(anchor: entryAnchor)
        if preferences.value.capturesMenuBarImages {
            Task { [weak self] in
                guard let self, self.isPanelVisible else { return }
                await self.capture.update(self.panelItems, live: true)
            }
        }
    }

    func toggle() {
        guard !busy else { return }
        if !isEnabled { showSettings(); return }
        if preferences.value.mode == .panel {
            if isPanelVisible { panel?.close() }
            else { showPanel() }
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
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        defer { NSAnimationContext.endGrouping() }
        if let hidden = collectionDivider, hidden.length != hiddenLength { hidden.length = hiddenLength; dividerResizeCount += 1 }
        if let always = permanentDivider, always.length != alwaysLength { always.length = alwaysLength; dividerResizeCount += 1 }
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
        let failed = shortcut.register(preferences.value)
        if !failed.isEmpty {
            let names = failed.map { id in items.first(where: { $0.id == id }).map(name(of:)) ?? id }
            message = "快捷键已被占用，请重新设置：" + names.joined(separator: "、")
        }
    }

    func setShortcut(_ shortcut: ItemShortcut?, for id: String? = nil) {
        var next = preferences.value
        var bindings = next.itemShortcuts ?? [:]
        if let shortcut {
            let duplicate = bindings.contains { $0.key != id && $0.value.key == shortcut.key && $0.value.modifiers == shortcut.modifiers }
            if duplicate || (id != nil && shortcut.key == next.shortcutKey && shortcut.modifiers == next.shortcutModifiers) {
                message = "这个快捷键已经分配给其他操作，请换一个组合。"
                return
            }
        }
        if let id {
            bindings[id] = shortcut
            next.itemShortcuts = bindings
        } else if let shortcut {
            next.shortcutKey = shortcut.key
            next.shortcutModifiers = shortcut.modifiers
        }
        preferences.value = next
    }

    private func preferencesChanged() {
        let old = lastAppliedPreferences, new = preferences.value
        lastAppliedPreferences = new
        if old.shortcutKey != new.shortcutKey || old.shortcutModifiers != new.shortcutModifiers || old.itemShortcuts != new.itemShortcuts { configureShortcut() }
        if old.icon != new.icon || old.mode != new.mode { updateEntryIcon() }
        if old.mode != new.mode || old.hasReviewedInitialLayout != new.hasReviewedInitialLayout {
            if isEnabled { updateDividers() }
            if new.mode == .fold { panel?.close() }
        }
        if old.mode != new.mode || old.pinned != new.pinned {
            if isEnabled && new.mode == .panel && new.pinned && !isPanelVisible { showPanel() }
        }
        if isPanelVisible { panel?.relayout() }
        if old.autoRehide != new.autoRehide || old.temporaryRevealDelay != new.temporaryRevealDelay {
            for id in temporaryIDs {
                if new.autoRehide { scheduleReturn(id) } else { returnTasks.removeValue(forKey: id)?.cancel() }
            }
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
            if self.ignoresLayoutClicks || self.hasOpenSystemMenu() { self.scheduleCollapse(); return }
            self.isExpanded = false
            self.updateDividers()
        }
    }

    private func inMenuBar() -> Bool {
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return false }
        return point.y >= screen.frame.maxY - max(NSStatusBar.system.thickness, screen.safeAreaInsets.top)
    }

    private func isBlankMenuBar() -> Bool {
        guard inMenuBar(), permissions.accessibility, let point = CGEvent(source: nil)?.location else { return false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.04)
        var hit: AXUIElement?
        var role: CFTypeRef?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementCopyAttributeValue(hit, kAXRoleAttribute as CFString, &role) == .success else { return false }
        return role as? String == kAXMenuBarRole
    }

    private func handleHover() {
        let prefs = preferences.value
        guard isEnabled, !ignoresLayoutClicks, !isPanelVisible, prefs.hoverToShow || prefs.blankTrigger == .hover,
              prefs.mode == .panel || !isExpanded, inMenuBar() else {
            hoverTask?.cancel(); hoverTask = nil; return
        }
        let onEntry = prefs.hoverToShow && entryAnchor?.contains(NSEvent.mouseLocation) == true
        guard onEntry || prefs.blankTrigger == .hover else { hoverTask?.cancel(); hoverTask = nil; return }
        guard hoverTask == nil else { return }
        hoverTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(onEntry ? 350 : 500)) } catch { return }
            guard let self else { return }
            self.hoverTask = nil
            guard self.isEnabled, !self.isPanelVisible, !self.protectsPanel,
                  self.preferences.value.mode == .panel || !self.isExpanded else { return }
            if (self.preferences.value.hoverToShow && self.entryAnchor?.contains(NSEvent.mouseLocation) == true) ||
                (self.preferences.value.blankTrigger == .hover && self.isBlankMenuBar()) { self.toggle() }
        }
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
        let matches = windows.compactMap { info -> (CGWindowID, CGRect, String)? in
            guard let title = info[kCGWindowName as String] as? String,
                  title == bundle || title.hasPrefix("BarNest."),
                  (info[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.statusWindow)),
                  let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  ItemClassifier.isLayoutTarget(frame) else { return nil }
            return (wid, frame, title)
        }.sorted { $0.0 < $1.0 }
        let expected = isEnabled ? 3 : 1
        // Stale scene replicas can coexist briefly during display changes.
        let grouped = Dictionary(grouping: matches, by: { Int($0.1.minY.rounded()) })
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        let mouseY = mouseScreen.map { Int((NSScreen.screens[0].frame.maxY - $0.frame.maxY).rounded()) }
        let temporaryY = temporaryIDs.isEmpty ? nil : items.first?.frame.minY
        let interactionY = transactionMenuBarY ?? panelMenuBarY ?? settingsMenuBarY ?? temporaryY
        let preferredY = interactionY.map { Int($0.rounded()) } ?? mouseY
        let selected: [(CGWindowID, CGRect, String)]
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
            // Named scenes expose the autosave identifiers. Other displays
            // expose only the bundle, in creation order.
            let names = isEnabled ? ["Entry", "Hidden", "Always"] : ["Entry"]
            var anonymous = ordered.filter { $0.2 == bundle }.makeIterator()
            for name in names {
                let match = ordered.first { $0.2 == "BarNest." + name } ?? anonymous.next()
                hostedWindowIDs[name.lowercased()] = match?.0
            }
        }
        guard isEnabled, let first = dividerFrame(hidden), let second = dividerFrame(always),
              let reversed = ItemClassifier.reversedDividers(hidden: first, always: second),
              reversed != reversedDividers else { return }
        reversedDividers = reversed
        collectionDivider?.button?.image = NSImage(systemSymbolName: "line.diagonal", accessibilityDescription: "收纳分界线")
        permanentDivider?.button?.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "始终隐藏分界线")
        updateDividers()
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
        let screenChanged = pendingScreenChange
        if screenChanged {
            pendingScreenChange = false
            panelMenuBarY = nil
            settingsMenuBarY = nil
            scanner.invalidate()
            if isEnabled { updateDividers() }
        }
        resolveHostedWindows()
        if isEnabled && permissions.screenRecording && !layoutTargetsReady {
            if missingEntrySince == nil { missingEntrySince = Date() }
            if !promptedForEntry, let since = missingEntrySince, Date().timeIntervalSince(since) > 6,
               !NSScreen.screens.contains(where: { $0.frame.maxY == $0.visibleFrame.maxY && $0.frame.contains(NSEvent.mouseLocation) }) {
                promptedForEntry = true
                message = "系统暂未显示小栏入口或分界线。请前往系统设置 → 菜单栏，检查「允许在菜单栏显示」中的 BarNest。若已开启，可关闭再开启，然后刷新图标。"
                if !isSettingsVisible { selection = .layout; showSettings(refreshAfterOpening: false) }
            }
        } else { missingEntrySince = nil }
        if let flag = CommandLine.arguments.firstIndex(of: "--runtime-report"), CommandLine.arguments.count > flag + 1 {
            let statuses = [("entry", entry), ("hidden", collectionDivider), ("always", permanentDivider)].map { name, item -> [String: Any] in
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
        let changed = !items.hasSamePresentation(as: scanned)
        if changed { items = scanned }
        preferences.migrateStateIDs(items)
        let oldVisibleIDs = nativeVisibleIDs
        if isEnabled {
            let displays = NSScreen.screens.compactMap { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) }
            }
            let canRecover = restoreTask == nil && canEditLayout && permissions.screenRecording && !isEditingLayout && !needsInitialLayoutReview
            reconcileVisibility(hidden: dividerFrame(collectionDivider), always: dividerFrame(permanentDivider),
                                displays: displays, recoveryTarget: canRecover ? boundary(for: .hidden) : nil)
        }
        if isPanelVisible {
            if screenChanged { panelMenuBarY = dividerFrame(entry)?.minY; panel?.reanchor(entryAnchor) }
            else if changed || oldVisibleIDs != nativeVisibleIDs { panel?.relayout() }
        }
        scheduleNewItemCollection()
        menuActivity.prune()
        for pid in Set(items.map { $0.sourcePID ?? $0.ownerPID }) { menuActivity.watch(pid) }
        guard preferences.value.capturesMenuBarImages else { return }
        if panel?.isVisible == true {
            Task { [weak self] in
                guard let self, self.isPanelVisible, !self.busy else { return }
                await self.capture.update(self.panelItems, live: true)
            }
        } else if settingsWindow?.isVisible == true && selection == .layout {
            Task { await capture.update(items) }
        }
    }

    func group(of item: MenuBarItem) -> ItemGroup {
        if !item.isMovable { return .visible }
        if let group = preferences.value.groups[item.id] { return group }
        return ItemClassifier.group(item: item.frame, hiddenBoundary: dividerFrame(collectionDivider), alwaysBoundary: dividerFrame(permanentDivider))
    }
    func name(of item: MenuBarItem) -> String {
        let alias = preferences.value.aliases[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alias.isEmpty ? item.name : alias
    }
    func items(in group: ItemGroup) -> [MenuBarItem] {
        preferences.ordered(items.filter { self.group(of: $0) == group }, id: \.id)
    }
    var panelItems: [MenuBarItem] {
        items(in: .hidden).filter { !temporaryIDs.contains($0.id) && !nativeVisibleIDs.contains($0.id) }
    }

    // Compare windows from the same scan and display. Inactive display replicas
    // can report isOnScreen == false even for icons in the visible section.
    func reconcileVisibility(hidden: CGRect?, always: CGRect?, displays: [CGRect], recoveryTarget: CGWindowID?) {
        let divider: CGRect?
        if let hidden, let always, ItemClassifier.reversedDividers(hidden: hidden, always: always) == false {
            divider = hidden
        } else { divider = nil }
        var visible = Set<String>()
        for item in items {
            let onBar = displays.contains { abs($0.minY - item.frame.minY) <= 4 && $0.contains(CGPoint(x: item.frame.midX, y: item.frame.midY)) }
            if onBar { visible.insert(item.id) }
            guard let divider, abs(divider.minY - item.frame.minY) <= 4 else { continue }
            let actual = ItemClassifier.group(item: item.frame, hiddenBoundary: divider, alwaysBoundary: always)
            if actual == .visible { visible.insert(item.id) }
            guard let recoveryTarget, item.isMovable, let saved = preferences.value.groups[item.id] else { continue }
            if temporaryIDs.contains(item.id) {
                if actual == saved { clearTemporaryReveal(item.id) }
                continue
            }
            guard actual == .visible, saved == .hidden else { continue }
            // A restarted app or a lost move can leave a saved item outside
            // without a timer. Adopt it once; scans must not reset its delay.
            recordTemporaryReveal(item.id, returningTo: recoveryTarget)
            if preferences.value.autoRehide { scheduleReturn(item.id) }
        }
        if visible != nativeVisibleIDs { nativeVisibleIDs = visible }
    }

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
            if hasOpenSystemMenu() {
                // AppKit can briefly keep a drag surface or a released button in the session.
                for _ in 0..<10 {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
                    if !hasOpenSystemMenu() { break }
                }
                if hasOpenSystemMenu() || Task.isCancelled { failures.append("请关闭菜单后重试剩余图标"); break }
            }
            layoutProgress = "正在调整 \(index + 1) / \(candidates.count)"
            guard MenuBarScanner.frame(of: item.windowID) != nil else { failures.append(name(of: item)); continue }
            do {
                if forceReorder || physicalGroup(of: item) != desired {
                    guard let target = desired == .visible ? visibleTarget(excluding: item.id) : boundary(for: desired) else { failures.append(name(of: item)); continue }
                    let accepts: (CGRect) -> Bool = { frame in
                        ItemClassifier.group(item: frame, hiddenBoundary: self.dividerFrame(self.collectionDivider),
                                             alwaysBoundary: self.dividerFrame(self.permanentDivider)) == desired
                    }
                    try await events.move(item, beside: target, toLeft: true, acceptingPosition: forceReorder ? nil : accepts)
                    try await Task.sleep(for: .milliseconds(150))
                    guard physicalGroup(of: item) == desired else { failures.append(name(of: item)); continue }
                }
                succeeded[item.id] = desired
            } catch { failures.append("\(name(of: item))（\(error.localizedDescription)）") }
        }
        return failures
    }
    /// Save permanent choices and retire temporary return state together.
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

    func recordTemporaryReveal(_ id: String, returningTo window: CGWindowID) {
        returnLocations[id] = window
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
        case .hidden: item = collectionDivider
        case .alwaysHidden: item = permanentDivider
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

    private func finishInteraction(rescan: Bool = false) {
        layoutInputSettlesAt = Date().addingTimeInterval(0.35)
        busy = false
        if rescan || pendingScreenChange {
            refresh()
            if isPanelVisible { panel?.relayout() }
        }
    }

    enum ItemAction { case openApplication, menu, rightMenu, revealOnly }

    func activate(_ selected: MenuBarItem, action: ItemAction) async {
        guard isEnabled, !busy, let item = items.first(where: { $0.id == selected.id }) else { return }
        if !layoutTargetsReady && group(of: item) != .visible {
            panelError = "系统菜单栏尚未就绪，请检查系统设置中的菜单栏显示开关。"
            message = panelError
            return
        }
        busy = true
        panelError = nil
        defer {
            if temporaryIDs.contains(item.id) && preferences.value.autoRehide { scheduleReturn(item.id) }
            finishInteraction()
        }
        do {
            let saved = group(of: item)
            let needsReveal = saved != .visible && !(isEditingLayout || (saved == .hidden && isExpanded && preferences.value.mode == .fold))
            if saved == .visible { clearTemporaryReveal(item.id) }
            if needsReveal && physicalGroup(of: item) != .visible {
                guard let target = visibleTarget(excluding: item.id), let fallback = boundary(for: saved) else {
                    panelError = "正在定位菜单栏，请稍后再试。"; return
                }
                let neighbor = items.filter {
                    $0.id != item.id && !temporaryIDs.contains($0.id) && group(of: $0) == saved && $0.frame.minX > item.frame.minX
                }.min { $0.frame.minX < $1.frame.minX }
                try await events.move(item, beside: target, toLeft: true) { frame in
                    ItemClassifier.group(item: frame, hiddenBoundary: self.dividerFrame(self.collectionDivider),
                                         alwaysBoundary: self.dividerFrame(self.permanentDivider)) == .visible
                }
                if preferences.value.groups[item.id] == nil { preferences.value.groups[item.id] = saved }
                recordTemporaryReveal(item.id, returningTo: neighbor?.windowID ?? fallback)
                if isPanelVisible { panel?.relayout() }
                // The hosted button can still be animating after its window
                // reaches the destination. Let its hit target catch up.
                if action == .menu || action == .rightMenu { try await Task.sleep(for: .milliseconds(300)) }
            }
            guard isEnabled, !Task.isCancelled else { return }
            switch action {
            case .revealOnly: break
            case .menu, .rightMenu:
                try await events.click(item, right: action == .rightMenu)
            case .openApplication:
                if try await PanelApplication.open(item) { return }
                // A menu-only app may already have handled the reopen request.
                guard isEnabled, !pendingScreenChange, !hasOpenSystemMenu(),
                      MenuBarScanner.frame(of: item.windowID) != nil else { return }
                try await events.click(item)
            }
        } catch {
            panelError = error.localizedDescription
            message = error.localizedDescription
        }
    }

    func scheduleReturn(_ id: String, retry: Int = 0, waitingForMenu: Bool = false) {
        returnTasks[id]?.cancel()
        let delay: Double
        if waitingForMenu { delay = 1 }
        else if retry == 0 { delay = max(1, preferences.value.temporaryRevealDelay) }
        else { delay = min(30, pow(2, Double(retry - 1))) }
        returnTasks[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            guard let self, !Task.isCancelled, self.temporaryIDs.contains(id) else { return }
            await self.returnItem(id, retry: retry)
        }
    }
    func returnAll() async {
        for id in Array(temporaryIDs) { await returnItem(id) }
    }
    private func returnItem(_ id: String, retry: Int = 0) async {
        guard temporaryIDs.contains(id), isEnabled else { return }
        if protectsPanel || isEditingLayout || pendingScreenChange {
            scheduleReturn(id, retry: retry, waitingForMenu: true)
            return
        }
        guard let item = items.first(where: { $0.id == id }), group(of: item) != .visible else {
            clearTemporaryReveal(id)
            return
        }
        func retryLater() {
            guard isEnabled, temporaryIDs.contains(id), preferences.value.autoRehide else { return }
            returnLocations.removeValue(forKey: id)
            scheduleReturn(id, retry: min(6, retry + 1))
        }
        let saved = group(of: item)
        guard layoutTargetsReady, permissions.accessibility, permissions.screenRecording,
              let frame = MenuBarScanner.frame(of: item.windowID), let divider = dividerFrame(collectionDivider),
              abs(frame.minY - divider.minY) <= 4 else { retryLater(); return }
        if physicalGroup(of: item) == saved { clearTemporaryReveal(id); refresh(); return }
        // A former neighbour may now be visible, temporarily revealed, or on another display.
        let neighbor = returnLocations[id].flatMap { location in
            items.first { $0.windowID == location && !temporaryIDs.contains($0.id) && physicalGroup(of: $0) == saved }
        }
        guard let target = neighbor?.windowID ?? boundary(for: saved) else {
            retryLater()
            return
        }
        busy = true
        defer { finishInteraction(rescan: true) }
        do {
            try await events.move(item, beside: target, toLeft: true) { frame in
                ItemClassifier.group(item: frame, hiddenBoundary: self.dividerFrame(self.collectionDivider),
                                     alwaysBoundary: self.dividerFrame(self.permanentDivider)) == saved
            }
            try await Task.sleep(for: .milliseconds(150))
            guard layoutTargetsReady, MenuBarScanner.frame(of: item.windowID) != nil,
                  physicalGroup(of: item) == saved else { retryLater(); return }
            clearTemporaryReveal(id)
        } catch {
            guard !Task.isCancelled else { return }
            if retry >= 3 || !preferences.value.autoRehide { message = "临时图标归位失败：\(error.localizedDescription)" }
            retryLater()
        }
    }

    private func hasOpenSystemMenu() -> Bool {
        if MenuActivityMonitor.focusedElementIsMenu() { return true }
        if CGEventSource.buttonState(.combinedSessionState, button: .left) ||
            CGEventSource.buttonState(.combinedSessionState, button: .right) { return true }
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let popup = windows.contains {
            ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow)) &&
            ($0[kCGWindowOwnerPID as String] as? Int32) != ProcessInfo.processInfo.processIdentifier
        }
        return menuActivity.hasActiveMenu(popupVisible: popup)
    }

    func showSettings(refreshAfterOpening: Bool = true) {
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
                .sink { [weak self] _ in self?.settingsMenuBarY = nil; self?.setEditing(false) }.store(in: &subscriptions)
        }
        settingsMenuBarY = dividerFrame(entry)?.minY
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        if refreshAfterOpening { refresh() }
    }

    func stop() {
        disable()
        refreshTimer?.invalidate()
        shortcut.stop()
        displayTask?.cancel()
        if let blankMonitor { NSEvent.removeMonitor(blankMonitor) }
        menuActivity.stop()
        hoverTask?.cancel()
        if let hoverMonitor { NSEvent.removeMonitor(hoverMonitor) }
        if let entry { NSStatusBar.system.removeStatusItem(entry) }
    }
}
