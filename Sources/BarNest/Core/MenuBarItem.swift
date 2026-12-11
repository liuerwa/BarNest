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

enum ItemClassifier {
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
    private var statePositions: [StateMetric: CGFloat] = [:]
    private var lastStateRead = Date.distantPast

    private func preferredStatePositions() -> [StateMetric: CGFloat] {
        if Date().timeIntervalSince(lastStateRead) >= 10 {
            statePositions = StateMetric.preferredPositions()
            lastStateRead = Date()
        }
        return statePositions
    }
    private(set) var unidentifiedCount = 0
    func invalidate() { accessibility.invalidate() }
    var accessibilityReport: [[String: Any]] {
        accessibility.entries.map { ["app": $0.app.bundleIdentifier ?? "", "title": $0.title, "identifier": $0.identifier, "frame": NSStringFromRect($0.frame)] }
    }
    func scan(excluding excluded: Set<CGWindowID> = [], menuBarY: CGFloat? = nil) -> [MenuBarItem] {
        accessibility.update()
        let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        var occurrences: [String: Int] = [:]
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

        let stateWindows = candidates.compactMap { id, _, frame, title, _ -> StateWindowCatalog.Window? in
            guard title == StateMetric.bundle || StateMetric.named(title) != nil else { return nil }
            return .init(id: id, title: title, frame: frame)
        }
        let stateApp = NSRunningApplication.runningApplications(withBundleIdentifier: StateMetric.bundle).first
        let screens = NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) } }
        let metrics = stateCatalog.resolve(stateWindows, sourcePID: stateApp?.processIdentifier, displays: screens,
                                           positions: preferredStatePositions())
        unidentifiedCount = 0
        return candidates.compactMap { wid, pid, frame, title, onScreen in
            if let menuBarY, abs(frame.minY - menuBarY) > 4 { return nil }
            let owner = NSRunningApplication(processIdentifier: pid)
            let titleApp = title.isEmpty ? nil : NSRunningApplication.runningApplications(withBundleIdentifier: title).first
            // Trust an explicit source bundle over an AX element at a stale position.
            let accessible = accessibility.match(frame: frame).flatMap { entry in
                titleApp == nil || entry.app.processIdentifier == titleApp?.processIdentifier ? entry : nil
            }
            let metric = metrics[wid]
            let app = (StateMetric.named(title) != nil ? stateApp : nil) ?? titleApp ?? accessible?.app ?? owner
            let bundle = app?.bundleIdentifier ?? "pid.\(pid)"
            guard bundle != Bundle.main.bundleIdentifier, !title.hasPrefix("BarNest.") else { return nil }
            guard let label = StatusItemLabel.resolve(bundle: bundle, appName: app?.localizedName, windowTitle: title,
                                                      axTitle: accessible?.title ?? "", axID: accessible?.identifier ?? "") else {
                unidentifiedCount += 1
                return nil
            }
            let identityTitle = accessible.flatMap { $0.identifier.isEmpty ? nil : $0.identifier } ?? title
            let base = "\(bundle)|\(identityTitle)"
            let ordinal = occurrences[base, default: 0]
            occurrences[base] = ordinal + 1
            let oldID = "\(base)|\(ordinal)"
            let id = metric.map { "\(StateMetric.bundle)|\($0.identifier)|0" } ?? oldID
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
