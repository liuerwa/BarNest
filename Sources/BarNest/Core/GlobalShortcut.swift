import AppKit
import Carbon

@MainActor
final class GlobalShortcut {
    private var keys: [UInt32: EventHotKeyRef] = [:]
    private var targets: [UInt32: String] = [:]
    var onItem: ((String) -> Void)?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?

    init() {
        var specification = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            var hotKey = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey) == noErr,
                  hotKey.signature == 0x424E5354 else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                if hotKey.id == 1 { shortcut.onPress?() }
                else if let id = shortcut.targets[hotKey.id] { shortcut.onItem?(id) }
            }
            return noErr
        }, 1, &specification, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ preferences: StoredPreferences) -> [String] {
        unregister()
        var failed: [String] = []
        func add(_ index: UInt32, _ key: UInt32, _ modifiers: UInt32, _ target: String) {
            let identifier = EventHotKeyID(signature: 0x424E5354, id: index)
            var ref: EventHotKeyRef?
            guard modifiers != 0, RegisterEventHotKey(key, modifiers, identifier, GetApplicationEventTarget(), 0, &ref) == noErr,
                  let ref else { failed.append(target); return }
            keys[index] = ref
            if index > 1 { targets[index] = target }
        }
        add(1, preferences.shortcutKey, preferences.shortcutModifiers, "展开 / 收起")
        for (index, pair) in (preferences.itemShortcuts ?? [:]).sorted(by: { $0.key < $1.key }).enumerated() {
            add(UInt32(index + 2), pair.value.key, pair.value.modifiers, pair.key)
        }
        return failed
    }
    private func unregister() {
        for ref in keys.values { UnregisterEventHotKey(ref) }
        keys.removeAll()
        targets.removeAll()
    }
    func stop() {
        unregister()
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }

    static func carbonFlags(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
    static func label(key: UInt32, modifiers: UInt32) -> String {
        let keyNames: [UInt32: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"−",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"↩",37:"L",38:"J",40:"K",43:",",44:"/",45:"N",46:"M",47:".",48:"⇥",49:"空格",50:"`",51:"⌫",123:"←",124:"→",125:"↓",126:"↑"]
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + (keyNames[key] ?? "键 \(key)")
    }
}
