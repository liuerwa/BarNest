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
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation) }) ?? NSScreen.main
        let available = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1000, height: 700)
        let count = model.panelItems.count
        let cols = min(model.preferences.value.panelColumns, max(3, count))
        let cellWidth = max(58, model.preferences.value.panelIconSize + 32)
        let width = min(available.width - 24, max(330, Double(cols) * cellWidth + 36))
        let rowHeight = model.preferences.value.panelShowsNames ? 72.0 : 52.0
        let rows = ceil(Double(max(1, count)) / Double(cols))
        let height = min(available.height - 36, min(420, max(190, rows * rowHeight + 134)))
        let anchor = anchor ?? CGRect(x: available.maxX - 90, y: available.maxY, width: 28, height: 28)
        let x = max(available.minX + 12, min(anchor.midX - width / 2, available.maxX - width - 12))
        let y = max(available.minY + 12, anchor.minY - height - 8)
        window?.setFrame(CGRect(x: x, y: y, width: width, height: height), display: false)
        window?.makeKeyAndOrderFront(nil)
        installMonitors()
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
        window?.orderOut(nil)
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor); self.outsideMonitor = nil }
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
    }

    private func installMonitors() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard !MenuBarEvents.isOwn(event.cgEvent) else { return }
            Task { @MainActor in
                guard self?.model?.ignoresLayoutClicks != true else { return }
                self?.outsideClick()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard !MenuBarEvents.isOwn(event.cgEvent) else { return event }
            if event.type == .keyDown && event.keyCode == 53 { self?.close(); return nil }
            if event.type != .keyDown, self?.model?.ignoresLayoutClicks != true { self?.outsideClick() }
            return event
        }
    }

    private func outsideClick() {
        guard model?.preferences.value.closeOnOutsideClick == true else { return }
        let location = NSEvent.mouseLocation
        if window?.frame.contains(location) == true || anchor?.contains(location) == true { return }
        close()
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
                            Button { Task { await model.activate(item) } } label: {
                                VStack(spacing: 6) {
                                    ItemIcon(model: model, item: item, size: model.preferences.value.panelIconSize)
                                    if model.preferences.value.panelShowsNames {
                                        Text(model.name(of: item)).font(.system(size: 9)).multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: .infinity)
                                    }
                                }.frame(maxWidth: .infinity).frame(height: model.preferences.value.panelShowsNames ? 58 : 40)
                                    .padding(3).contentShape(RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(PanelIconButtonStyle()).disabled(model.busy)
                                .help("\(model.name(of: item)) · 临时显示并打开原菜单")
                                .contextMenu {
                                    Button("打开原应用菜单") { Task { await model.activate(item) } }
                                    Button("打开原应用右键菜单") { Task { await model.activate(item, right: true) } }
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
                    Text("点击打开原菜单").font(.system(size: 10)).foregroundStyle(.tertiary)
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
