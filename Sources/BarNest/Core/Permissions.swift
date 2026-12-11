import AppKit
import ApplicationServices
import CoreGraphics
import ServiceManagement

@MainActor
final class Permissions: ObservableObject {
    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var screenRecording = CGPreflightScreenCaptureAccess()
    @Published private(set) var loginEnabled = SMAppService.mainApp.status == .enabled
    @Published var message: String?

    func refresh() {
        let trusted = AXIsProcessTrusted()
        let recording = CGPreflightScreenCaptureAccess()
        let login = SMAppService.mainApp.status == .enabled
        if accessibility != trusted { accessibility = trusted }
        if screenRecording != recording { screenRecording = recording }
        if loginEnabled != login { loginEnabled = login }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacy("Privacy_Accessibility")
    }

    func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        openPrivacy("Privacy_ScreenCapture")
    }

    private func openPrivacy(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    func setLoginEnabled(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            refresh()
            if SMAppService.mainApp.status == .requiresApproval {
                message = "请在系统设置 → 通用 → 登录项中允许 BarNest。"
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            message = "开机启动设置失败：\(error.localizedDescription)。请先把应用移到「应用程序」文件夹再试。"
        }
    }
}
