import AppKit
import ApplicationServices

@MainActor
final class AccessibilityCatalog {
    struct Entry {
        let element: AXUIElement
        let app: NSRunningApplication
        let title: String
        let identifier: String
        let frame: CGRect
    }
    private var elements: [(AXUIElement, NSRunningApplication)] = []
    private var lastRefresh = Date.distantPast
    private(set) var entries: [Entry] = []

    func invalidate() { lastRefresh = .distantPast }
    func update() {
        guard AXIsProcessTrusted() else { entries = []; elements.removeAll(); invalidate(); return }
        if Date().timeIntervalSince(lastRefresh) > 15 {
            lastRefresh = Date()
            elements.removeAll()
            for app in NSWorkspace.shared.runningApplications where app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                let root = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 0.04)
                guard let extras = attribute(root, kAXExtrasMenuBarAttribute as CFString), CFGetTypeID(extras) == AXUIElementGetTypeID() else { continue }
                let menu = unsafeBitCast(extras, to: AXUIElement.self)
                guard let children = attribute(menu, kAXChildrenAttribute as CFString) as? [AXUIElement] else { continue }
                for child in children {
                    AXUIElementSetMessagingTimeout(child, 0.04)
                    elements.append((child, app))
                }
            }
        }
        entries = elements.compactMap { element, app in
            guard let position = attribute(element, kAXPositionAttribute as CFString),
                  let size = attribute(element, kAXSizeAttribute as CFString),
                  CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var point = CGPoint.zero
            var dimensions = CGSize.zero
            guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &point),
                  AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &dimensions),
                  dimensions.width > 0 else { return nil }
            let title = attribute(element, kAXDescriptionAttribute as CFString) as? String ?? attribute(element, kAXTitleAttribute as CFString) as? String ?? ""
            let identifier = attribute(element, "AXIdentifier" as CFString) as? String ?? ""
            return Entry(element: element, app: app, title: title, identifier: identifier, frame: CGRect(origin: point, size: dimensions))
        }
    }
    func match(frame: CGRect) -> Entry? {
        // Accessibility reports the button's content rectangle, excluding the
        // status window's selection padding. Compare centers, not left edges.
        entries.filter { abs($0.frame.midX - frame.midX) <= 6 && abs($0.frame.midY - frame.midY) <= 6 && $0.frame.width <= frame.width + 10 }
            .min { abs($0.frame.midX - frame.midX) < abs($1.frame.midX - frame.midX) }
    }
    private func attribute(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name, &result) == .success ? result : nil
    }
}
