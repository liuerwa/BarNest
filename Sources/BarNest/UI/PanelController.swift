import AppKit
import SwiftUI

private final class NestPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PanelController {
    private weak var model: AppModel?
    private var window: NestPanel?
    private var outsideMonitor: Any?
    private var localMonitor: Any?
    private var anchor: CGRect?
    private var leaveTask: Task<Void, Never>?
    private var moveMonitor: Any?
    var isVisible: Bool { window?.isVisible == true }
    init(model: AppModel) { self.model = model }

    func show(anchor: CGRect?) {
        guard let model else { return }
        self.anchor = anchor
        if window == nil {
            let panel = NestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "小栏 · 收纳图标"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.animationBehavior = .none
            panel.becomesKeyOnlyIfNeeded = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.contentViewController = NSHostingController(rootView: IconPanelView(model: model, close: { [weak self] in self?.close() }))
            window = panel
        }
        updateTheme()
        relayout()
        if model.preferences.value.usesStrip { window?.orderFrontRegardless() }
        else { window?.makeKeyAndOrderFront(nil) }
        installMonitors()
    }

    func reanchor(_ rect: CGRect?) {
        anchor = rect
        relayout()
    }

    func relayout() {
        guard let model else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(self.anchor.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation) }) ?? NSScreen.main
        let available = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1000, height: 700)
        let count = model.panelItems.count
        let cols = min(model.preferences.value.panelColumns, max(3, count))
        let cellWidth = max(58, model.preferences.value.panelIconSize + 32)
        var width: CGFloat = min(available.width - 24, max(330, CGFloat(cols) * CGFloat(cellWidth) + 36))
        let rowHeight = model.preferences.value.panelShowsNames ? 72.0 : 52.0
        let rows = ceil(Double(max(1, count)) / Double(cols))
        var height: CGFloat = min(available.height - 36, min(420, max(190, CGFloat(rows * rowHeight + 134))))
        if model.preferences.value.usesStrip {
            let content = model.panelItems.reduce(CGFloat(0)) { $0 + StripMetrics.width($1, model.preferences.value) }
            width = min(available.width - 24, (count == 0 ? 160 : content) + 52)
            height = StripMetrics.height(model.preferences.value)
        }
        let anchor = self.anchor ?? CGRect(x: available.maxX - 90, y: available.maxY, width: 28, height: 28)
        let x = max(available.minX + 12, min(anchor.midX - width / 2, available.maxX - width - 12))
        let y = max(available.minY + 12, min(available.maxY, anchor.minY) - height - 5)
        let frame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        if window?.frame != frame { window?.setFrame(frame, display: true, animate: false) }
    }

    func updateTheme() {
        guard let model else { return }
        switch model.preferences.value.panelTheme {
        case "light": window?.appearance = NSAppearance(named: .aqua)
        case "dark": window?.appearance = NSAppearance(named: .darkAqua)
        default: window?.appearance = nil
        }
    }

    func captureForTesting(to url: URL) -> Bool {
        guard let view = window?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        do { try png.write(to: url); return true } catch { return false }
    }

    func close() {
        leaveTask?.cancel(); leaveTask = nil
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor); self.moveMonitor = nil }
        window?.orderOut(nil)
        model?.panelDidClose()
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor); self.outsideMonitor = nil }
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
    }

    private func installMonitors() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in self?.checkExit() }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard !MenuBarEvents.isOwn(event.cgEvent) else { return }
            self?.outsideClick()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard !MenuBarEvents.isOwn(event.cgEvent) else { return event }
            if event.type == .keyDown && event.keyCode == 53 { self?.close(); return nil }
            if event.type != .keyDown, event.window !== self?.window { self?.outsideClick() }
            return event
        }
    }

    private var inside: Bool {
        let point = NSEvent.mouseLocation
        return window?.frame.insetBy(dx: -2, dy: -6).contains(point) == true || anchor?.contains(point) == true
    }

    private func checkExit() {
        guard let model, model.preferences.value.closeOnExit == true, !model.preferences.value.pinned, !inside else {
            leaveTask?.cancel(); leaveTask = nil; return
        }
        guard leaveTask == nil else { return }
        leaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard let self, let model = self.model else { return }
            self.leaveTask = nil
            guard !self.inside, !model.preferences.value.pinned, model.preferences.value.closeOnExit == true,
                  !model.protectsPanel else { return }
            self.close()
        }
    }

    private func outsideClick() {
        guard let model, !model.preferences.value.pinned, model.preferences.value.closeOnOutsideClick,
              !inside, !model.ignoresLayoutClicks, !model.menuIsTracking else { return }
        close()
    }
}

private enum StripMetrics {
    static func height(_ prefs: StoredPreferences) -> CGFloat { max(38, prefs.panelIconSize + 14) }
    static func width(_ item: MenuBarItem, _ prefs: StoredPreferences) -> CGFloat {
        let icon = prefs.panelIconSize
        let ratio = item.frame.width / max(1, item.frame.height)
        return (prefs.capturesMenuBarImages ? min(144, max(icon, ratio * icon)) : icon) + 10
    }
}

private struct StripButton: NSViewRepresentable {
    final class NativeButton: NSButton {
        var activate: ((Bool) -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        @objc func clickIcon() { activate?(NSApp.currentEvent?.modifierFlags.contains(.control) == true) }
        override func rightMouseDown(with event: NSEvent) { }
        override func rightMouseUp(with event: NSEvent) {
            if isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) { activate?(true) }
        }
    }
    let id: String
    let title: String
    let enabled: Bool
    let activate: (Bool) -> Void
    func makeNSView(context: Context) -> NativeButton {
        let button = NativeButton()
        button.isBordered = false
        button.title = ""
        button.target = button
        button.action = #selector(NativeButton.clickIcon)
        button.focusRingType = .none
        return button
    }
    func updateNSView(_ button: NativeButton, context: Context) {
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.isEnabled = enabled
        button.activate = activate
    }
}

private struct StripItem: View {
    @ObservedObject var model: AppModel
    let item: MenuBarItem
    @State private var hovered = false
    var body: some View {
        let prefs = model.preferences.value
        let width = StripMetrics.width(item, prefs)
        ZStack {
            if prefs.capturesMenuBarImages, let image = model.capture.images[item.id] {
                Image(nsImage: image).resizable().scaledToFit().frame(width: width - 8, height: prefs.panelIconSize)
            } else {
                ItemIcon(model: model, item: item, size: prefs.panelIconSize)
            }
            StripButton(id: item.id, title: model.name(of: item) + " · 左键临时显示并打开应用，右键打开原菜单", enabled: !model.busy) { right in
                Task { await model.activate(item, action: right ? .rightMenu : .openApplication) }
            }
        }
        .frame(width: width, height: StripMetrics.height(prefs) - 8)
        .background(Color.primary.opacity(hovered ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
    }
}

private struct CompactPanel: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 6) {
            if model.panelItems.isEmpty {
                Button("还没有收纳图标 · 布局") { model.selection = .layout; model.showSettings() }
                    .buttonStyle(.link).frame(maxWidth: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(model.panelItems) { item in StripItem(model: model, item: item) }
                    }
                }
            }
            Divider().frame(height: 18)
            Button { model.setPinned(!model.preferences.value.pinned) } label: {
                Image(systemName: model.panelError != nil ? "exclamationmark.triangle" : model.preferences.value.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(model.panelError != nil ? Color.orange : model.preferences.value.pinned ? Color.accentColor : Color.secondary)
                    .frame(width: 22, height: 26)
            }.buttonStyle(.plain).help(model.panelError ?? (model.preferences.value.pinned ? "取消固定" : "固定浮窗"))
        }.padding(.horizontal, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false))
    }
}

private struct IconPanelView: View {
    @ObservedObject var model: AppModel
    var close: () -> Void
    @State private var search = ""
    private var filtered: [MenuBarItem] {
        model.panelItems.filter { search.isEmpty || model.name(of: $0).localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        if model.preferences.value.usesStrip { CompactPanel(model: model) }
        else { grid }
    }
    private var grid: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "tray.fill").foregroundStyle(Color.nestAccent)
                Text("小栏").font(.system(size: 13, weight: .semibold))
                Text("\(model.panelItems.count)").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button { close(); model.selection = .layout; model.showSettings() } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("菜单栏布局")
                Button { close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).padding(.leading, 5)
            }
            if let error = model.panelError { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(1).help(error) }
            TextField("搜索收纳的图标", text: $search).textFieldStyle(.roundedBorder).font(.system(size: 11))
            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: search.isEmpty ? "tray" : "magnifyingglass").font(.system(size: 24)).foregroundStyle(.tertiary)
                    Text(search.isEmpty ? "还没有收纳图标" : "没有匹配的图标").font(.system(size: 12)).foregroundStyle(.secondary)
                    if search.isEmpty {
                        Button("前往菜单栏布局") { close(); model.selection = .layout; model.showSettings() }
                            .font(.system(size: 11)).buttonStyle(.link)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: min(model.preferences.value.panelColumns, max(3, model.panelItems.count))), spacing: 8) {
                        ForEach(filtered) { item in
                            Button { Task { await model.activate(item, action: .openApplication) } } label: {
                                VStack(spacing: 6) {
                                    ItemIcon(model: model, item: item, size: model.preferences.value.panelIconSize)
                                    if model.preferences.value.panelShowsNames {
                                        Text(model.name(of: item)).font(.system(size: 9)).multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: .infinity)
                                    }
                                }.frame(maxWidth: .infinity).frame(height: model.preferences.value.panelShowsNames ? 58 : 40)
                                    .padding(3).contentShape(RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(PanelIconButtonStyle()).disabled(model.busy)
                                .help("\(model.name(of: item)) · 临时显示并打开应用")
                                .contextMenu {
                                    Button("打开原应用菜单") { Task { await model.activate(item, action: .menu) } }
                                    Button("打开原应用右键菜单") { Task { await model.activate(item, action: .rightMenu) } }
                                    Divider()
                                    Button("始终显示") { Task { await model.changeGroup(item, to: .visible) } }
                                    Button("始终隐藏") { Task { await model.changeGroup(item, to: .alwaysHidden) } }
                                }
                                .draggable(item.id)
                                .dropDestination(for: String.self) { ids, _ in
                                    guard let id = ids.first, id != item.id else { return false }
                                    Task { await model.reorder(source: id, before: item.id) }
                                    return true
                                }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(GlobalShortcut.label(key: model.preferences.value.shortcutKey, modifiers: model.preferences.value.shortcutModifiers))
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                Spacer()
                if !model.temporaryIDs.isEmpty {
                    Button("收回临时图标") { Task { await model.returnAll() } }.font(.system(size: 10)).buttonStyle(.link)
                } else {
                    Text("点击临时显示并打开应用").font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.1)))
        .tint(.nestAccent)
    }
}

private struct PanelIconButtonStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.12 : hovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
            .onHover { hovered = $0 }
    }
}
