// SPDX-License-Identifier: GPL-3.0-only
// Legacy offscreen capture technique adapted from Ice; see THIRD_PARTY_NOTICES.md.
import AppKit
import ScreenCaptureKit
import Darwin

// Resolved dynamically because the SDK marks this legacy API unavailable.
// An absent entry point cleanly falls through to ScreenCaptureKit.
private enum OffscreenCapture {
    private typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    private static let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
    static func capture(_ ids: CFArray) -> CGImage? {
        guard let handle, let pointer = dlsym(handle, "CGWindowListCreateImageFromArray") else { return nil }
        let function = unsafeBitCast(pointer, to: Capture.self)
        return function(.null, ids, CGWindowImageOption([.boundsIgnoreFraming, .bestResolution]).rawValue)?.takeRetainedValue()
    }
}

@MainActor
final class IconCapture: ObservableObject {
    @Published private(set) var images: [String: NSImage] = [:]
    private var capturing = false

    func update(_ items: [MenuBarItem]) async {
        guard CGPreflightScreenCaptureAccess(), !capturing else { return }
        capturing = true
        defer { capturing = false }
        var next = images.filter { key, _ in items.contains { $0.id == key } }
        var failures: [MenuBarItem] = []
        for item in items {
            var pointer = UnsafeRawPointer(bitPattern: UInt(item.windowID))
            guard let ids = CFArrayCreate(nil, &pointer, 1, nil),
                  let cg = OffscreenCapture.capture(ids), cg.width > 1, cg.height > 1 else {
                failures.append(item)
                continue
            }
            next[item.id] = NSImage(cgImage: cg, size: item.frame.size)
        }
        // Request no permission here: the guard above is deliberate.
        if !failures.isEmpty, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) {
            let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            for item in failures {
                guard let window = windows[item.windowID] else { continue }
                let config = SCStreamConfiguration()
                config.width = max(2, Int(window.frame.width * 2))
                config.height = max(2, Int(window.frame.height * 2))
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                if let cg = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config) {
                    next[item.id] = NSImage(cgImage: cg, size: window.frame.size)
                }
            }
        }
        images = next
    }
}
