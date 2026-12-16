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
    typealias Snapshot = @MainActor ([MenuBarItem], @escaping @MainActor () -> Bool) async -> [String: NSImage]
    @Published private(set) var images: [String: NSImage] = [:]
    private(set) var isEnabled = false
    private let hasPermission: () -> Bool
    private let snapshot: Snapshot
    private var capturing = false
    private var capturedWindows: [String: CGWindowID] = [:]
    private var lastAttempts: [String: Date] = [:]
    private var generation = 0

    init(hasPermission: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() }, snapshot: Snapshot? = nil) {
        self.hasPermission = hasPermission
        self.snapshot = snapshot ?? Self.captureImages
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        invalidate()
        if !enabled { images.removeAll() }
    }

    func invalidate() {
        generation += 1
        capturedWindows.removeAll()
        lastAttempts.removeAll()
    }

    func cancelPending() {
        if capturing { generation += 1; lastAttempts.removeAll() }
    }

    func update(_ items: [MenuBarItem], live: Bool = false) async {
        // Check the opt-in before even querying capture authorization. A grant
        // in System Settings must never implicitly enable image capture.
        guard isEnabled, !capturing, hasPermission() else { return }
        let candidates = items.filter(\.isMovable)
        let now = Date()
        let pending = candidates.filter {
            let age = now.timeIntervalSince(lastAttempts[$0.id] ?? .distantPast)
            if capturedWindows[$0.id] == $0.windowID { return live && age >= 2 }
            return capturedWindows[$0.id] != nil || age > 30
        }
        guard !pending.isEmpty else { return }
        let currentGeneration = generation
        capturing = true
        defer { capturing = false }
        for item in pending { lastAttempts[item.id] = now }
        let result = await snapshot(pending) { [weak self] in
            self?.isEnabled == true && self?.generation == currentGeneration
        }
        // Disabling, re-enabling, or rescanning while an API is suspended must
        // not publish stale images or mark them as successfully cached.
        guard isEnabled, currentGeneration == generation else { return }
        let active = Set(candidates.map(\.id))
        capturedWindows = capturedWindows.filter { active.contains($0.key) }
        lastAttempts = lastAttempts.filter { active.contains($0.key) }
        var next = images.filter { active.contains($0.key) }
        for item in pending {
            if let image = result[item.id] {
                next[item.id] = image
                capturedWindows[item.id] = item.windowID
            }
        }
        images = next
    }

    private static func captureImages(_ items: [MenuBarItem], isCurrent: @escaping @MainActor () -> Bool) async -> [String: NSImage] {
        var result: [String: NSImage] = [:]
        var failures: [MenuBarItem] = []
        for item in items {
            guard isCurrent() else { return [:] }
            var pointer = UnsafeRawPointer(bitPattern: UInt(item.windowID))
            guard let ids = CFArrayCreate(nil, &pointer, 1, nil),
                  let cg = OffscreenCapture.capture(ids), cg.width > 1, cg.height > 1 else {
                failures.append(item)
                continue
            }
            result[item.id] = NSImage(cgImage: cg, size: item.frame.size)
        }
        if !failures.isEmpty, isCurrent(), let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) {
            guard isCurrent() else { return [:] }
            let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            for item in failures {
                guard isCurrent() else { return [:] }
                guard let window = windows[item.windowID] else { continue }
                let config = SCStreamConfiguration()
                config.width = max(2, Int(window.frame.width * 2))
                config.height = max(2, Int(window.frame.height * 2))
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                if let cg = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config) {
                    guard isCurrent() else { return [:] }
                    result[item.id] = NSImage(cgImage: cg, size: window.frame.size)
                }
            }
        }
        return result
    }
}
