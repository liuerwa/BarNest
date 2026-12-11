import CoreGraphics

/// A reserved prefix distinguishes our synthetic drag/click events from real
/// outside clicks, without filtering or swallowing the user's input.
enum MenuBarEvents {
    private static let prefix: Int64 = 0x424E_0000_0000_0000
    private static let mask: Int64 = 0x7FFF_0000_0000_0000
    static func newTag() -> Int64 { prefix | Int64.random(in: 1...0x0000_FFFF_FFFF_FFFF) }
    static func isOwn(_ event: CGEvent?) -> Bool {
        guard let event else { return false }
        return event.getIntegerValueField(.eventSourceUserData) & mask == prefix
    }
}
