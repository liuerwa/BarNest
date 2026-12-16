import AppKit
import SwiftUI

struct ShortcutRecorder: NSViewRepresentable {
    var key: UInt32
    var modifiers: UInt32
    var onChange: (UInt32, UInt32) -> Void
    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.bezelStyle = .rounded
        button.target = button
        button.action = #selector(RecorderButton.beginRecording)
        return button
    }
    func updateNSView(_ button: RecorderButton, context: Context) {
        button.onChange = onChange
        button.savedTitle = modifiers == 0 ? "录制快捷键" : GlobalShortcut.label(key: key, modifiers: modifiers)
        if !button.recording { button.title = button.savedTitle }
    }
}

final class RecorderButton: NSButton {
    var recording = false
    var savedTitle = ""
    var onChange: ((UInt32, UInt32) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    @objc func beginRecording() {
        recording = true
        title = "按下组合键…"
        window?.makeFirstResponder(self)
    }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { finish(); return }
        guard !event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            title = "请带上 ⌘ / ⌃ / ⌥"; return
        }
        onChange?(UInt32(event.keyCode), GlobalShortcut.carbonFlags(event.modifierFlags))
        finish()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recording { keyDown(with: event); return true }
        return super.performKeyEquivalent(with: event)
    }
    override func resignFirstResponder() -> Bool { finish(); return super.resignFirstResponder() }
    private func finish() { recording = false; title = savedTitle }
}
