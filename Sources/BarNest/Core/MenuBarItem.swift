import AppKit
import CoreGraphics
import ApplicationServices

struct MenuBarItem: Identifiable {
    let id: String
    let windowID: CGWindowID
    let ownerPID: pid_t
    let ownerBundleID: String
    let title: String
    let name: String
    let frame: CGRect
    let isOnScreen: Bool
    let isMovable: Bool
    let fallbackIcon: NSImage?
    var fallbackSymbol: String {
        let label = name.lowercased()
        if label.contains("wi-fi") || label.contains("wifi") { return "wifi" }
        if label.contains("电池") { return "battery.100percent" }
        if label.contains("蓝牙") { return "antenna.radiowaves.left.and.right" }
        if label.contains("时钟") { return "clock" }
        if label.contains("控制中心") { return "switch.2" }
        if label.contains("音量") || label.contains("声音") { return "speaker.wave.2" }
        if label.contains("屏幕录制") { return "record.circle" }
        if label.contains("输入") { return "keyboard" }
        if label.contains("专注") { return "moon" }
        if label.contains("显示器") { return "display" }
        return "menubar.rectangle"
    }
    var movementRestriction: String? {
        guard !isMovable else { return nil }
        return name == "屏幕录制与隐私指示器" ? "macOS 隐私指示器，由系统管理，不能通过小栏隐藏。" : "这个系统图标不支持移动。"
    }
    var initialGroup: ItemGroup? {
        if ownerBundleID.hasPrefix("com.apple.") { return .visible }
        guard isMovable, !ownerBundleID.hasPrefix("pid."), ownerBundleID.contains(".") else { return nil }
        return .hidden
    }
    var accessibilityElement: AXUIElement? = nil
    var sourcePID: pid_t? = nil
    var previousID: String? = nil
}

// Avoid rebuilding every SwiftUI row when a periodic scan found no changes.
extension Array where Element == MenuBarItem {
    func hasSamePresentation(as other: [MenuBarItem]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { a, b in
            a.id == b.id && a.windowID == b.windowID && a.ownerPID == b.ownerPID &&
            a.ownerBundleID == b.ownerBundleID && a.name == b.name && a.title == b.title &&
            a.frame == b.frame && a.isOnScreen == b.isOnScreen && a.isMovable == b.isMovable &&
            a.sourcePID == b.sourcePID && a.previousID == b.previousID &&
            (a.fallbackIcon == nil) == (b.fallbackIcon == nil) &&
            ((a.accessibilityElement == nil && b.accessibilityElement == nil) ||
             (a.accessibilityElement != nil && b.accessibilityElement != nil && CFEqual(a.accessibilityElement!, b.accessibilityElement!)))
        }
    }
}

//// On another display the same Control Center item may have an explicit
/// bundle title instead of Item-0. Match the slot relative to the right edge,
/// including offscreen slots. Never guess between inconsistent replicas.
struct HostedSourceIndex {
    private struct Slot: Hashable {
        let host: pid_t
        let right: Int
        let width: Int
    }
    private let displays: [CGRect]
    private var sources: [Slot: [Int: Set<String>]] = [:]

    init(displays: [CGRect]) { self.displays = displays }

    private func location(host: pid_t, frame: CGRect) -> (Slot, Int)? {
        let matches = displays.indices.filter { abs(displays[$0].minY - frame.minY) <= 4 }
        guard matches.count == 1, let screen = matches.first else { return nil }
        return (Slot(host: host, right: Int((displays[screen].maxX - frame.maxX).rounded()),
                     width: Int(frame.width.rounded())), screen)
    }

    mutating func record(host: pid_t, frame: CGRect, bundle: String) {
        guard let (slot, screen) = location(host: host, frame: frame) else { return }
        sources[slot, default: [:]][screen, default: []].insert(bundle)
    }

    func source(host: pid_t, frame: CGRect) -> String? {
        guard let (slot, screen) = location(host: host, frame: frame) else { return nil }
        // The clock at the trailing edge can differ by a few points across
        // displays. Keep the tolerance below a neighbouring icon's width.
        var bundles = Set<String>()
        for offset in -3...3 {
            let key = Slot(host: host, right: slot.right + offset, width: slot.width)
            guard let candidates = sources[key] else { continue }
            for (other, names) in candidates where other != screen { bundles.formUnion(names) }
        }
        return bundles.count == 1 ? bundles.first : nil
    }
}

// Anonymous icons from the same app keep their identities when reordered.
struct StatusItemIdentityCatalog {
    private struct Key: Hashable { let window: CGWindowID; let pid: pid_t; let base: String; let sceneY: Int }
    private var ids: [Key: Int] = [:]
    static func base(bundle: String, title: String, axIdentifier: String?) -> String {
        // Scene-hosted third-party icons expose their autosave name on one
        // display and only the source bundle on another. Track source slots.
        let label = bundle.hasPrefix("com.apple.") ? (title.isEmpty ? (axIdentifier ?? title) : title) : "status-item"
        return "\(bundle)|\(label)"
    }
    mutating func retain(_ windows: Set<CGWindowID>) { ids = ids.filter { windows.contains($0.key.window) } }
    mutating func id(window: CGWindowID, pid: pid_t, base: String, sceneY: Int = 0) -> String {
        // A corrected source must release the old app's slot. Window IDs can
        // survive a hosted scene's metadata/accessibility reclassification.
        ids = ids.filter { $0.key.window != window || $0.key.pid != pid || $0.key.base == base }
        let key = Key(window: window, pid: pid, base: base, sceneY: sceneY)
        if let ordinal = ids[key] { return "\(base)|\(ordinal)" }
        let used = Set(ids.filter { $0.key.base == base && $0.key.sceneY == sceneY }.map(\.value))
        let ordinal = (0...).first { !used.contains($0) }!
        ids[key] = ordinal
        return "\(base)|\(ordinal)"
    }
}

enum ItemClassifier {
    // The normal section is between the two dividers. macOS can restore
    // autosaved positions in the opposite order to NSStatusItem creation.
    static func reversedDividers(hidden: CGRect, always: CGRect) -> Bool? {
        guard isLayoutTarget(hidden), isLayoutTarget(always), abs(hidden.minY - always.minY) <= 4 else { return nil }
        if hidden.maxX <= always.minX + 1 { return true }
        if always.maxX <= hidden.minX + 1 { return false }
        return nil
    }

    static func isLayoutTarget(_ frame: CGRect) -> Bool {
        frame.width >= 20 && frame.height >= 16 && frame.height <= 80
    }
    static func group(item: CGRect, hiddenBoundary: CGRect?, alwaysBoundary: CGRect?) -> ItemGroup {
        guard let hiddenBoundary else { return .visible }
        if item.midX >= hiddenBoundary.maxX { return .visible }
        if let alwaysBoundary, item.midX < alwaysBoundary.maxX { return .alwaysHidden }
        return .hidden
    }

    static func isCandidate(layer: Int, frame: CGRect) -> Bool {
        layer == Int(CGWindowLevelForKey(.statusWindow)) &&
        frame.width >= 4 && frame.width < 600 && frame.height >= 16 && frame.height <= 80
    }
}

// Control Center hosts other apps' status items. Its process name and icon
// alone say nothing about which item occupies a particular window.
struct StatusItemLabel {
    let name: String
    let movable: Bool

    static let host = "com.apple.controlcenter"
    private static let systemLabels = ["clock": "日期与时间", "wifi": "Wi-Fi", "battery": "电池",
                                       "controlcenter": "控制中心", "bentobox-0": "控制中心",
                                       "spotlight": "聚焦搜索", "siri": "Siri"]

    static func resolve(bundle: String, appName: String?, windowTitle: String, axTitle: String, axID: String) -> Self? {
        if bundle != host {
            let name = appName ?? (axTitle.isEmpty ? windowTitle : axTitle)
            return name.isEmpty ? nil : Self(name: name, movable: true)
        }
        let privacyIdentifiers: Set<String> = ["audiovideomodule", "audiovideo", "com.apple.menuextra.audiovideo"]
        if privacyIdentifiers.contains(windowTitle.lowercased()) || privacyIdentifiers.contains(axID.lowercased()) {
            return Self(name: "屏幕录制与隐私指示器", movable: false)
        }
        let identifier = axID.lowercased()
        let key = identifier.hasPrefix("com.apple.menuextra.") ? String(identifier.dropFirst("com.apple.menuextra.".count)) : windowTitle.lowercased()
        if let name = systemLabels[key] {
            return Self(name: name, movable: !["clock", "controlcenter", "bentobox-0", "siri", "spotlight"].contains(key))
        }
        if !axTitle.isEmpty { return Self(name: axTitle, movable: true) }
        guard !windowTitle.isEmpty, windowTitle != host, !windowTitle.hasPrefix("Item-") else { return nil }
        return Self(name: windowTitle, movable: true)
    }
}

@MainActor
final class MenuBarScanner {
    private let accessibility = AccessibilityCatalog()
    private var stateCatalog = StateWindowCatalog()
    private var identityCatalog = StatusItemIdentityCatalog()
    private var legacyIdentityCatalog = StatusItemIdentityCatalog()
    private struct Source { let ownerPID: pid_t; let title: String; let app: NSRunningApplication }
    private var knownSources: [CGWindowID: Source] = [:]
    private var lastNativeFrames: [CGWindowID: CGRect] = [:]
    private var statePositions: [StateMetric: CGFloat] = [:]
    private var stateReadInFlight = false
    private var lastStateRead = Date.distantPast

    private func preferredStatePositions() -> [StateMetric: CGFloat] {
        if !stateReadInFlight && Date().timeIntervalSince(lastStateRead) >= 10 {
            stateReadInFlight = true
            Task { [weak self] in
                let positions = await Task.detached(priority: .utility) { StateMetric.preferredPositions() }.value
                guard let self else { return }
                if !positions.isEmpty { self.statePositions = positions }
                self.lastStateRead = Date()
                self.stateReadInFlight = false
            }
        }
        return statePositions
    }
    private(set) var unidentifiedCount = 0
    func invalidate() { accessibility.invalidate(); knownSources.removeAll() }
    var accessibilityReport: [[String: Any]] {
        accessibility.entries.map { ["app": $0.app.bundleIdentifier ?? "", "title": $0.title, "identifier": $0.identifier, "frame": NSStringFromRect($0.frame)] }
    }
    func scan(excluding excluded: Set<CGWindowID> = [], menuBarY: CGFloat? = nil) -> [MenuBarItem] {
        let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        let nativeIDs = WindowServer.menuBarWindowIDs()
        // The same item can have a hosted window per display on recent macOS.
        let candidates = list.compactMap { info -> (CGWindowID, pid_t, CGRect, String, Bool)? in
            guard let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  !excluded.contains(wid),
                  nativeIDs?.contains(wid) ?? true,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let metadataFrame = CGRect(dictionaryRepresentation: bounds),
                  ItemClassifier.isCandidate(layer: info[kCGWindowLayer as String] as? Int ?? 0, frame: metadataFrame)
            else { return nil }
            let frame = WindowServer.frame(of: wid) ?? metadataFrame
            return (wid, pid, frame, info[kCGWindowName as String] as? String ?? "", info[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }.sorted { $0.2.minX == $1.2.minX ? $0.0 < $1.0 : $0.2.minX < $1.2.minX }

        let frames = Dictionary(candidates.map { ($0.0, $0.2) }, uniquingKeysWith: { first, _ in first })
        // AX entries include positions. A native move can invalidate them even
        // when the window IDs are unchanged; stale positions swap app labels.
        if frames != lastNativeFrames { accessibility.invalidate() }
        lastNativeFrames = frames
        accessibility.update()
        let stateWindows = candidates.compactMap { id, _, frame, title, _ -> StateWindowCatalog.Window? in
            guard title == StateMetric.bundle || StateMetric.named(title) != nil else { return nil }
            return .init(id: id, title: title, frame: frame)
        }
        let stateApp = NSRunningApplication.runningApplications(withBundleIdentifier: StateMetric.bundle).first
        let screens = NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) } }
        var replicas = HostedSourceIndex(displays: screens)
        var namedApps: [String: NSRunningApplication] = [:]
        for (_, pid, frame, title, _) in candidates where title.contains(".") {
            guard let app = namedApps[title] ?? NSRunningApplication.runningApplications(withBundleIdentifier: title).first,
                  app.bundleIdentifier != StatusItemLabel.host else { continue }
            namedApps[title] = app
            if screens.count > 1 { replicas.record(host: pid, frame: frame, bundle: title) }
        }
        let metrics = stateCatalog.resolve(stateWindows, sourcePID: stateApp?.processIdentifier, displays: screens,
                                           positions: preferredStatePositions())
        unidentifiedCount = 0
        let liveIDs = Set(candidates.map { $0.0 })
        identityCatalog.retain(liveIDs)
        legacyIdentityCatalog.retain(liveIDs)
        knownSources = knownSources.filter { liveIDs.contains($0.key) && !$0.value.app.isTerminated }
        return candidates.compactMap { wid, pid, frame, title, onScreen in
            if let menuBarY, abs(frame.minY - menuBarY) > 4 { return nil }
            let owner = NSRunningApplication(processIdentifier: pid)
            let mirror = owner?.bundleIdentifier == StatusItemLabel.host && title.hasPrefix("Item-")
                ? replicas.source(host: pid, frame: frame).flatMap { namedApps[$0] } : nil
            let explicit = (StateMetric.named(title) != nil ? stateApp : nil) ?? namedApps[title]
            let match = accessibility.match(frame: frame)
            // A fresh observation must be able to correct a cached Item-0. A
            // conflicting AX element must never receive another app's clicks.
            let known = knownSources[wid].flatMap { $0.ownerPID == pid && $0.title == title ? $0.app : nil }
            let app = explicit ?? mirror ?? match?.app ?? known ?? owner
            let accessible = match.flatMap { $0.app.processIdentifier == app?.processIdentifier ? $0 : nil }
            let metric = metrics[wid]
            if let app, app.bundleIdentifier != StatusItemLabel.host {
                knownSources[wid] = Source(ownerPID: pid, title: title, app: app)
            }
            let bundle = app?.bundleIdentifier ?? "pid.\(pid)"
            guard bundle != Bundle.main.bundleIdentifier, !title.hasPrefix("BarNest.") else { return nil }
            guard let label = StatusItemLabel.resolve(bundle: bundle, appName: app?.localizedName, windowTitle: title,
                                                      axTitle: accessible?.title ?? "", axID: accessible?.identifier ?? "") else {
                unidentifiedCount += 1
                return nil
            }
            // Scene-specific metadata must not change the logical source slot.
            // Keep the former ID available for migration of saved choices.
            let axIdentifier = accessible.flatMap { $0.identifier.isEmpty ? nil : $0.identifier }
            let base = StatusItemIdentityCatalog.base(bundle: bundle, title: title, axIdentifier: axIdentifier)
            let sceneY = Int(frame.minY.rounded())
            let nativeID = identityCatalog.id(window: wid, pid: pid, base: base, sceneY: sceneY)
            let legacyBase = "\(bundle)|\(axIdentifier ?? title)"
            let oldID = legacyBase == base ? nativeID : legacyIdentityCatalog.id(window: wid, pid: pid, base: legacyBase, sceneY: sceneY)
            let id = metric.map { "\(StateMetric.bundle)|\($0.identifier)|0" } ?? nativeID
            let name = metric.map { "State · \($0.label)" } ?? (bundle == StateMetric.bundle ? "State · 待识别监控项" : label.name)
            return MenuBarItem(id: id, windowID: wid, ownerPID: pid,
                               ownerBundleID: bundle, title: title, name: name, frame: frame,
                               isOnScreen: onScreen, isMovable: label.movable, fallbackIcon: bundle == StatusItemLabel.host ? nil : app?.icon,
                               accessibilityElement: accessible?.element, sourcePID: app?.processIdentifier, previousID: id == oldID ? nil : oldID)
        }
    }

    static func frame(of windowID: CGWindowID) -> CGRect? {
        if let frame = WindowServer.frame(of: windowID) { return frame }
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    static func conflictingApps() -> [NSRunningApplication] {
        let known: Set<String> = ["cn.better365.iBar", "com.surteesstudios.Bartender", "com.surteesstudios.Bartender5", "com.surteesstudios.Bartender6", "com.jordanbaird.Ice", "com.dwarvesv.minimalbar", "com.mortennn.Dozer"]
        return NSWorkspace.shared.runningApplications.filter { known.contains($0.bundleIdentifier ?? "") }
    }
}
