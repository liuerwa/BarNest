import Foundation

/// Recommendations are a draft. Saved choices win, and unidentified sources
/// stay visible. Generating this plan never moves a native window.
enum LayoutPlanning {
    static func recommendations(for items: [MenuBarItem], saved: [String: ItemGroup], overrides: [String: ItemGroup] = [:]) -> [String: ItemGroup] {
        Dictionary(items.map { item in
            (item.id, item.isMovable ? (overrides[item.id] ?? saved[item.id] ?? item.initialGroup ?? .visible) : .visible)
        }, uniquingKeysWith: { first, _ in first })
    }
}

/// Two observations separated in time prevent collecting transient/restarting
/// windows. Failures get a cooldown, rather than retrying every refresh tick.
struct NewItemCollection {
    private var firstSeen: [String: Date] = [:]
    private var retryAfter: [String: Date] = [:]

    mutating func candidates(_ items: [MenuBarItem], saved: [String: ItemGroup], enabled: Bool, now: Date) -> [MenuBarItem] {
        guard enabled else { firstSeen.removeAll(); retryAfter.removeAll(); return [] }
        let eligible = items.filter { $0.initialGroup == .hidden && saved[$0.id] == nil }
        let ids = Set(eligible.map(\.id))
        firstSeen = firstSeen.filter { ids.contains($0.key) }
        retryAfter = retryAfter.filter { ids.contains($0.key) }
        return eligible.filter { item in
            guard let first = firstSeen[item.id] else { firstSeen[item.id] = now; return false }
            return now.timeIntervalSince(first) >= 2 && now >= (retryAfter[item.id] ?? .distantPast)
        }
    }

    mutating func attempted(_ ids: [String], now: Date) {
        for id in ids { retryAfter[id] = now.addingTimeInterval(30) }
    }
}
