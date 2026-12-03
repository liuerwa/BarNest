import AppKit
import Darwin

/// Optional private WindowServer entry points are resolved at runtime. Older
/// macOS releases fall back to the public CGWindowList metadata API.
enum WindowServer {
    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private typealias Connection = @convention(c) () -> Int32
    private typealias Count = @convention(c) (Int32, Int32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias List = @convention(c) (Int32, Int32, Int32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<Int32>) -> Int32
    private typealias Frame = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32
    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }
    private static var connection: Int32? { symbol("CGSMainConnectionID", as: Connection.self)?() }

    static func menuBarWindowIDs() -> Set<CGWindowID>? {
        guard let connection,
              let countFunction = symbol("CGSGetWindowCount", as: Count.self),
              let listFunction = symbol("CGSGetProcessMenuBarWindowList", as: List.self) else { return nil }
        var count: Int32 = 0
        guard countFunction(connection, 0, &count) == 0, count > 0, count < 100_000 else { return nil }
        var windows = [UInt32](repeating: 0, count: Int(count))
        var actual: Int32 = 0
        guard listFunction(connection, 0, count, &windows, &actual) == 0,
              actual >= 0, actual <= count else { return nil }
        return Set(windows.prefix(Int(actual)))
    }

    static func frame(of windowID: CGWindowID) -> CGRect? {
        guard let connection, let function = symbol("CGSGetScreenRectForWindow", as: Frame.self) else { return nil }
        var result = CGRect.zero
        return function(connection, windowID, &result) == 0 && !result.isEmpty ? result : nil
    }
}
