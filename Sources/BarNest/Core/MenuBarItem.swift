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
    var accessibilityElement: AXUIElement? = nil
    var sourcePID: pid_t? = nil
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

@MainActor
final class MenuBarScanner {
    private let accessibility = AccessibilityCatalog()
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
            if let menuBarY, abs(frame.minY - menuBarY) > 4 { return nil }
            return (wid, pid, frame, info[kCGWindowName as String] as? String ?? "", info[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }.sorted { $0.2.minX == $1.2.minX ? $0.0 < $1.0 : $0.2.minX < $1.2.minX }

        return candidates.compactMap { wid, pid, frame, title, onScreen in
            let owner = NSRunningApplication(processIdentifier: pid)
            let accessible = accessibility.match(frame: frame)
            // macOS 26 hosts status items in Control Center. Their window title
            // usually identifies the originating app; the hosting PID is retained
            // for event delivery and must not be replaced with the app's PID.
            let titleApp = NSRunningApplication.runningApplications(withBundleIdentifier: title).first
            let app = accessible?.app ?? titleApp ?? owner
            let bundle = app?.bundleIdentifier ?? "pid.\(pid)"
            guard bundle != Bundle.main.bundleIdentifier, !title.hasPrefix("BarNest.") else { return nil }
            let identityTitle = accessible.flatMap { $0.identifier.isEmpty ? nil : $0.identifier } ?? title
            let base = "\(bundle)|\(identityTitle)"
            let ordinal = occurrences[base, default: 0]
            occurrences[base] = ordinal + 1
            let accessibleTitle = accessible.flatMap { $0.title.isEmpty ? nil : $0.title }
            let rawName = accessible?.app.localizedName ?? accessibleTitle ?? titleApp?.localizedName ?? (title.isEmpty ? owner?.localizedName : title) ?? "菜单栏图标"
            let friendly: [String: String] = ["Clock": "日期与时间", "WiFi": "Wi-Fi", "Battery": "电池", "BentoBox-0": "控制中心", "Spotlight": "聚焦搜索", "Siri": "Siri"]
            let name = friendly[title] ?? rawName
            let protected = ["Clock", "BentoBox-0", "Siri", "Spotlight"].contains(title) ||
                (bundle == "com.apple.controlcenter" && title.isEmpty)
            return MenuBarItem(id: "\(base)|\(ordinal)", windowID: wid, ownerPID: pid,
                               ownerBundleID: bundle, title: title, name: name, frame: frame,
                               isOnScreen: onScreen, isMovable: !protected, fallbackIcon: app?.icon, accessibilityElement: accessible?.element, sourcePID: accessible?.app.processIdentifier ?? app?.processIdentifier)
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
