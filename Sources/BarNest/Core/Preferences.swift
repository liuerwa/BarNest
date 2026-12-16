import AppKit
import Combine

enum DisplayMode: String, CaseIterable, Codable, Identifiable {
    case fold, panel
    var id: String { rawValue }
    var title: String { self == .fold ? "普通折叠" : "聚合浮窗" }
}

enum ItemGroup: String, Codable, CaseIterable, Identifiable {
    case visible, hidden, alwaysHidden
    var id: String { rawValue }
    var title: String {
        switch self {
        case .visible: return "始终显示"
        case .hidden: return "收纳图标"
        case .alwaysHidden: return "始终隐藏"
        }
    }
    var symbol: String {
        switch self {
        case .visible: return "pin"
        case .hidden: return "tray"
        case .alwaysHidden: return "eye.slash"
        }
    }
}

enum EntryIcon: String, Codable, CaseIterable, Identifiable {
    case chevron, tray, grid, dots, star, transparent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chevron: return "箭头"
        case .tray: return "收纳盒"
        case .grid: return "方格"
        case .dots: return "圆点"
        case .star: return "星星"
        case .transparent: return "透明"
        }
    }
    var symbol: String {
        switch self {
        case .chevron: return "chevron.left"
        case .tray: return "tray"
        case .grid: return "square.grid.2x2"
        case .dots: return "ellipsis"
        case .star: return "star"
        case .transparent: return "square.dashed"
        }
    }
}

struct ItemShortcut: Codable, Equatable {
    var key: UInt32
    var modifiers: UInt32
    var revealOnly = false
}

enum BlankTrigger: String, Codable, CaseIterable {
    case off, click, doubleClick, hover
    var title: String {
        switch self {
        case .off: return "关闭"
        case .click: return "单击"
        case .doubleClick: return "双击"
        case .hover: return "悬停 0.5 秒"
        }
    }
}

struct StoredPreferences: Codable, Equatable {
    var mode: DisplayMode = .panel
    var icon: EntryIcon = .tray
    var collapseDelay: Double = 10
    var temporaryRevealDelay: Double = 15
    var autoRehide: Bool = true
    var hoverToShow: Bool = false
    var closeOnOutsideClick: Bool = true
    var compactPanel: Bool?
    var panelPinned: Bool?
    var closeOnExit: Bool?
    var blankTrigger: BlankTrigger?
    var entryShowsMenu: Bool?
    var itemShortcuts: [String: ItemShortcut]?
    var usesStrip: Bool { compactPanel ?? true }
    var pinned: Bool { panelPinned == true }
    var panelColumns: Int = 8
    var panelIconSize: Double = 26
    var panelShowsNames: Bool = true
    var panelTheme: String = "system"
    var shortcutKey: UInt32 = 11 // B
    var shortcutModifiers: UInt32 = 0x0800 | 0x1000 // option + control
    var groups: [String: ItemGroup] = [:]
    var order: [String] = []
    var aliases: [String: String] = [:]
    var hasCompletedSetup: Bool = false
    var firstLayoutPending: Bool?
    // Optional keeps pre-1.0.2 JSON compatible; an absent value means off.
    var captureMenuBarImages: Bool?
    var capturesMenuBarImages: Bool { captureMenuBarImages == true }
    var initialLayoutReviewed: Bool?
    var autoCollectNewItems: Bool?
    var hasReviewedInitialLayout: Bool { initialLayoutReviewed == true }
    var collectsNewItems: Bool { autoCollectNewItems ?? true }
}

@MainActor
final class Preferences: ObservableObject {
    static let key = "BarNest.preferences.v1"
    @Published var value: StoredPreferences {
        didSet {
            if let data = try? JSONEncoder().encode(value) {
                defaults.set(data, forKey: Self.key)
            }
        }
    }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           var stored = try? JSONDecoder().decode(StoredPreferences.self, from: data) {
            // Existing users already have a layout. Keep it collapsed during
            // upgrade; the recommendation card remains available on demand.
            if stored.initialLayoutReviewed == nil && stored.hasCompletedSetup {
                stored.initialLayoutReviewed = true
                stored.firstLayoutPending = false
                if let migrated = try? JSONEncoder().encode(stored) { defaults.set(migrated, forKey: Self.key) }
            }
            value = stored
        } else {
            value = StoredPreferences()
        }
    }

    func migrateStateIDs(_ items: [MenuBarItem]) {
        var next = value
        var changed = false
        for item in items {
            guard let old = item.previousID else { continue }
            if let group = next.groups.removeValue(forKey: old) {
                if next.groups[item.id] == nil { next.groups[item.id] = group }; changed = true
            }
            if let alias = next.aliases.removeValue(forKey: old) {
                if next.aliases[item.id] == nil { next.aliases[item.id] = alias }; changed = true
            }
            if let shortcut = next.itemShortcuts?.removeValue(forKey: old) {
                if next.itemShortcuts?[item.id] == nil { next.itemShortcuts?[item.id] = shortcut }
                changed = true
            }
            if let index = next.order.firstIndex(of: old) {
                if next.order.contains(item.id) { next.order.remove(at: index) } else { next.order[index] = item.id }
                changed = true
            }
        }
        if changed { value = next }
    }

    func ordered<T>(_ items: [T], id: (T) -> String) -> [T] {
        let indices = Dictionary(value.order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return items.enumerated().sorted {
            let lhs = indices[id($0.element)] ?? Int.max
            let rhs = indices[id($1.element)] ?? Int.max
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map(\.element)
    }

    func move(_ source: String, before destination: String, allIDs: [String]) {
        var order = ordered(allIDs, id: { $0 }).filter { $0 != source }
        if let index = order.firstIndex(of: destination) { order.insert(source, at: index) }
        else { order.append(source) }
        value.order = order
    }
}
