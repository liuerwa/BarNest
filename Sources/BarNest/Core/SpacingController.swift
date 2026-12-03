import Foundation

@MainActor
final class SpacingController: ObservableObject {
    enum Preset: Int, CaseIterable, Identifiable {
        case system = 16, compact = 12, tight = 8, none = 0
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .system: return "系统默认"
            case .compact: return "较小间距"
            case .tight: return "小间距"
            case .none: return "无间距"
            }
        }
    }
    private let keys = ["NSStatusItemSpacing", "NSStatusItemSelectionPadding"]
    private let backupKey = "BarNest.spacing.original"
    @Published var selected: Preset = .system
    @Published var message: String?
    @Published private(set) var hasBackup = UserDefaults.standard.dictionary(forKey: "BarNest.spacing.original") != nil

    init() {
        if let value = read(keys[0]) as? Int { selected = Preset(rawValue: value) ?? .system }
    }
    private func read(_ key: String) -> Any? {
        CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
    private func write(_ key: String, value: Any?) {
        CFPreferencesSetValue(key as CFString, value as CFPropertyList?, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
    private func sync() -> Bool {
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
    func apply() {
        if !hasBackup {
            var original: [String: Any] = [:]
            for key in keys { original[key] = read(key) ?? "__unset__" }
            UserDefaults.standard.set(original, forKey: backupKey)
            hasBackup = true
        }
        for key in keys { write(key, value: selected == .system ? nil : selected.rawValue) }
        message = sync() ? "间距设置已保存。注销后重新登录或重启 Mac 后生效。" : "系统未能保存间距，请重试。"
    }
    func restore() {
        guard let original = UserDefaults.standard.dictionary(forKey: backupKey) else { return }
        for key in keys {
            let value = original[key]
            write(key, value: (value as? String == "__unset__") ? nil : value)
        }
        if sync() {
            UserDefaults.standard.removeObject(forKey: backupKey)
            hasBackup = false
            selected = (read(keys[0]) as? Int).flatMap(Preset.init(rawValue:)) ?? .system
            message = "已恢复首次修改前的设置。注销后重新登录或重启 Mac 后生效。"
        } else { message = "恢复失败，原设置备份已保留。" }
    }
}
