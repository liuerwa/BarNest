// SPDX-License-Identifier: GPL-3.0-only
// Event relay and offscreen drag approach adapted from Ice by Jordan Baird.
// See THIRD_PARTY_NOTICES.md. The transaction and error handling are BarNest's.
import AppKit
import ApplicationServices

private enum ItemEventError: LocalizedError {
    case permission, unavailable, protectedItem, busy, tap, timeout, didNotMove
    var errorDescription: String? {
        switch self {
        case .permission: return "请先在权限页授予辅助功能权限。"
        case .unavailable: return "这个图标已退出或正在切换屏幕，请刷新后重试。"
        case .protectedItem: return "macOS 不允许移动这个系统图标。"
        case .busy: return "请松开鼠标和修饰键后重试。"
        case .tap: return "无法创建事件通道；请检查辅助功能权限，并重新打开应用。"
        case .timeout: return "系统未响应图标事件；请重试或使用 ⌘ 拖动手动调整。"
        case .didNotMove: return "系统没有完成移动，请重试或使用 ⌘ 拖动手动调整。"
        }
    }
}

/// A bounded, single-use event transaction. Only our own tagged null event is
/// consumed. All unrelated input continues through unchanged.
@MainActor
private final class EventRelay {
    private var pidTap: CFMachPort?
    private var sessionTap: CFMachPort?
    private var sources: [CFRunLoopSource] = []
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var event: CGEvent?
    private var pid: pid_t = 0
    private var tag: Int64 = 0
    private var finished = false
    private var pointer: CGPoint?
    private var relayToOwner = true

    func send(_ event: CGEvent, to pid: pid_t, relayToOwner: Bool = true) async throws {
        self.relayToOwner = relayToOwner
        self.event = event
        self.pid = pid
        tag = event.getIntegerValueField(.eventSourceUserData)
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let context = Unmanaged.passUnretained(self).toOpaque()
            pidTap = CGEvent.tapCreateForPid(pid: pid, place: .tailAppendEventTap, options: .defaultTap,
                eventsOfInterest: 1, callback: { _, type, incoming, context in
                    guard let context else { return Unmanaged.passUnretained(incoming) }
                    return MainActor.assumeIsolated {
                        let relay = Unmanaged<EventRelay>.fromOpaque(context).takeUnretainedValue()
                        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                            if let tap = relay.pidTap { CGEvent.tapEnable(tap: tap, enable: true) }
                            return Unmanaged.passUnretained(incoming)
                        }
                        guard incoming.getIntegerValueField(.eventSourceUserData) == relay.tag,
                              !relay.finished else { return Unmanaged.passUnretained(incoming) }
                        if let tap = relay.pidTap { CGEvent.tapEnable(tap: tap, enable: false) }
                        // A session post can move the system pointer to a clamped edge
                        // on another display. Sample only for this event, never a batch.
                        relay.pointer = CGEvent(source: nil)?.location
                        relay.event?.post(tap: .cgSessionEventTap)
                        return nil
                    }
                }, userInfo: context)
            sessionTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                eventsOfInterest: CGEventMask(1) << event.type.rawValue,
                callback: { _, type, incoming, context in
                    guard let context else { return Unmanaged.passUnretained(incoming) }
                    MainActor.assumeIsolated {
                        let relay = Unmanaged<EventRelay>.fromOpaque(context).takeUnretainedValue()
                        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                            if let tap = relay.sessionTap { CGEvent.tapEnable(tap: tap, enable: true) }
                        } else if !relay.finished && incoming.getIntegerValueField(.eventSourceUserData) == relay.tag {
                            if let tap = relay.sessionTap { CGEvent.tapEnable(tap: tap, enable: false) }
                            if relay.relayToOwner { relay.event?.postToPid(relay.pid) }
                            relay.finish(.success(()))
                        }
                    }
                    return Unmanaged.passUnretained(incoming)
                }, userInfo: context)
            guard let pidTap, let sessionTap else { finish(.failure(ItemEventError.tap)); return }
            for tap in [pidTap, sessionTap] {
                guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { finish(.failure(ItemEventError.tap)); return }
                sources.append(source)
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            timeoutTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) }
                catch { return }
                self?.finish(.failure(ItemEventError.timeout))
            }
            guard let null = CGEvent(source: nil) else { finish(.failure(ItemEventError.unavailable)); return }
            null.setIntegerValueField(.eventSourceUserData, value: tag)
            null.postToPid(pid)
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        if let pointer, let current = CGEvent(source: nil)?.location, current != pointer,
           case .success = result { CGWarpMouseCursorPosition(pointer) }
        timeoutTask?.cancel()
        for tap in [pidTap, sessionTap].compactMap({ $0 }) {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        for source in sources { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        sources.removeAll()
        continuation?.resume(with: result)
        continuation = nil
    }
}

@MainActor
final class ItemEventController {
    private(set) var isBusy = false
    private func makeEvent(type: CGEventType, point: CGPoint, windowID: CGWindowID, pid: pid_t,
                           command: Bool = false, right: Bool = false, click: Bool = false) throws -> CGEvent {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: right ? .right : .left) else { throw ItemEventError.unavailable }
        source.localEventsSuppressionInterval = 0
        let filter: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        source.setLocalEventsFilterDuringSuppressionState(filter, state: .eventSuppressionStateRemoteMouseDrag)
        source.setLocalEventsFilterDuringSuppressionState(filter, state: .eventSuppressionStateSuppressionInterval)
        event.flags = command ? .maskCommand : []
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        event.setIntegerValueField(.eventSourceUserData, value: MenuBarEvents.newTag())
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        if let field = CGEventField(rawValue: 0x33) { event.setIntegerValueField(field, value: Int64(windowID)) }
        if click { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        return event
    }

    private func waitForUserInput() async throws {
        for _ in 0..<20 {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
            if flags.intersection(modifiers).isEmpty &&
                !CGEventSource.buttonState(.combinedSessionState, button: .left) &&
                !CGEventSource.buttonState(.combinedSessionState, button: .right) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ItemEventError.busy
    }

    func move(_ item: MenuBarItem, beside target: CGWindowID, toLeft: Bool,
              acceptingPosition: ((CGRect) -> Bool)? = nil) async throws {
        guard AXIsProcessTrusted() else { throw ItemEventError.permission }
        guard item.isMovable else { throw ItemEventError.protectedItem }
        guard !isBusy else { throw ItemEventError.busy }
        isBusy = true
        defer { isBusy = false }
        try await waitForUserInput()
        // Never hide the pointer or rewind user motion across a drag.
        for attempt in 0..<2 {
            try Task.checkCancellation()
            guard let original = MenuBarScanner.frame(of: item.windowID),
                  let destination = MenuBarScanner.frame(of: target) else { throw ItemEventError.unavailable }
            if abs(original.minY - destination.minY) > 4 {
                throw ItemEventError.unavailable
            }
            if acceptingPosition?(original) == true { return }
            if acceptingPosition == nil,
               toLeft ? abs(original.maxX - destination.minX) < 3 : abs(original.minX - destination.maxX) < 3 { return }
            let endpoint = CGPoint(x: toLeft ? destination.minX : destination.maxX, y: destination.midY)
            let down = try makeEvent(type: .leftMouseDown, point: CGPoint(x: 20_000, y: 20_000),
                                     windowID: item.windowID, pid: item.ownerPID, command: true)
            let up = try makeEvent(type: .leftMouseUp, point: endpoint, windowID: target, pid: item.ownerPID)
            let fallback = try makeEvent(type: .leftMouseUp, point: CGPoint(x: original.midX, y: original.midY),
                                        windowID: item.windowID, pid: item.ownerPID)
            var released = false
            do {
                try await EventRelay().send(down, to: item.ownerPID)
                try await Task.sleep(for: .milliseconds(60))
                try await EventRelay().send(up, to: item.ownerPID)
                released = true
                var lastAcceptedFrame: CGRect?
                var stableObservations = 0
                for _ in 0..<15 {
                    try await Task.sleep(for: .milliseconds(30))
                    guard let current = MenuBarScanner.frame(of: item.windowID),
                          let other = MenuBarScanner.frame(of: target) else { break }
                    if let acceptingPosition {
                        // Grouping needs a stable position inside the section,
                        // not exact adjacency to a divider. Four equal samples
                        // avoid accepting an intermediate animation frame.
                        if abs(current.minY - other.minY) <= 4 && acceptingPosition(current) {
                            stableObservations = current == lastAcceptedFrame ? stableObservations + 1 : 1
                            lastAcceptedFrame = current
                        } else {
                            lastAcceptedFrame = nil
                            stableObservations = 0
                        }
                    }
                    let adjacent = toLeft ? abs(current.maxX - other.minX) < 3 : abs(current.minX - other.maxX) < 3
                    if acceptingPosition == nil && adjacent { return }
                    // Hosted scenes sometimes pause at the destination before completing
                    // the drag. A second drag during that pause can undo the first one.
                    if stableObservations >= 4 && adjacent { return }
                }
                if stableObservations >= 4 { return }
            } catch {
                if !released { fallback.postToPid(item.ownerPID) }
                if Task.isCancelled || attempt == 1 { throw error }
            }
            if attempt == 0 { try await waitForUserInput() }
        }
        throw ItemEventError.didNotMove
    }

    func click(_ item: MenuBarItem, right: Bool = false) async throws {
        guard AXIsProcessTrusted() else { throw ItemEventError.permission }
        guard !isBusy else { throw ItemEventError.busy }
        guard let frame = MenuBarScanner.frame(of: item.windowID) else { throw ItemEventError.unavailable }
        isBusy = true
        defer { isBusy = false }
        try await waitForUserInput()
        try Task.checkCancellation()
        if let element = item.accessibilityElement {
            // NSSceneStatusItem uses a 64-bit scene identity on macOS 26.
            // Press its accessibility proxy so the originating app, rather
            // than its Control Center host window, opens the original menu.
            let action = right ? kAXShowMenuAction : kAXPressAction
            var result = AXUIElementPerformAction(element, action as CFString)
            // Standard NSStatusItem menus can expose only AXPress. Require an
            // actual menu child; custom buttons may have a different left action.
            if right, result == .actionUnsupported, hasMenuChild(element) {
                result = AXUIElementPerformAction(element, kAXPressAction as CFString)
            }
            // A tracking NSMenu can outlive the short AX reply deadline. The
            // press may already have opened it; replaying the click closes it.
            if result == .success || result == .cannotComplete { return }
        }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard NSScreen.screens.contains(where: { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            let bounds = CGDisplayBounds(id.uint32Value)
            return bounds.contains(point) && abs(bounds.minY - frame.minY) <= 4
        }) else { throw ItemEventError.unavailable }
        let down = try makeEvent(type: right ? .rightMouseDown : .leftMouseDown, point: point,
                                windowID: item.windowID, pid: item.ownerPID, right: right, click: true)
        let up = try makeEvent(type: right ? .rightMouseUp : .leftMouseUp, point: point,
                              windowID: item.windowID, pid: item.ownerPID, right: right, click: true)
        // Click at the session level so the destination app can open its native menu.
        do {
            try await EventRelay().send(down, to: item.ownerPID, relayToOwner: false)
            try await Task.sleep(for: .milliseconds(35))
            try await EventRelay().send(up, to: item.ownerPID, relayToOwner: false)
        } catch {
            up.post(tap: .cgSessionEventTap)
            throw error
        }
    }

    private func hasMenuChild(_ element: AXUIElement) -> Bool {
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
              let elements = children as? [AXUIElement] else { return false }
        return elements.contains { child in
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role) == .success &&
                role as? String == kAXMenuRole
        }
    }
}
