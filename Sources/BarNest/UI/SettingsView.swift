import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension Color {
    static let nestAccent = Color(red: 0.08, green: 0.58, blue: 0.48)
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, layout, appearance, permissions, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "常规"
        case .layout: return "菜单栏布局"
        case .appearance: return "外观"
        case .permissions: return "权限与启动"
        case .about: return "关于小栏"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .layout: return "rectangle.topthird.inset.filled"
        case .appearance: return "paintpalette"
        case .permissions: return "lock.shield"
        case .about: return "info.circle"
        }
    }
    var subtitle: String {
        switch self {
        case .general: return "收好不常用的图标，把空间留给专注。"
        case .layout: return "把每个图标，放在适合它的位置。"
        case .appearance: return "从入口到浮窗，按你的习惯来。"
        case .permissions: return "只在需要时授权，所有操作都留在本机。"
        case .about: return "一个轻巧、透明、属于自己的菜单栏工具。"
        }
    }
}

struct NestCard<Content: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if !title.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.06)))
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: "tray.fill").font(.system(size: 22)).foregroundStyle(Color.nestAccent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("小栏").font(.system(size: 18, weight: .bold))
                        Text("B A R N E S T").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 18).padding(.top, 28)
                VStack(spacing: 5) {
                    ForEach(SettingsPage.allCases) { page in
                        Button {
                            model.selection = page
                            if page != .layout { model.setEditing(false) }
                        } label: {
                            Label(page.title, systemImage: page.symbol)
                                .font(.system(size: 13, weight: model.selection == page ? .semibold : .regular))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .foregroundStyle(model.selection == page ? Color.nestAccent : Color.primary.opacity(0.8))
                                .background(model.selection == page ? Color.nestAccent.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 10)
                Spacer()
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Circle().fill(model.isEnabled ? Color.nestAccent : Color.secondary).frame(width: 6, height: 6)
                        Text(model.isEnabled ? "正在为你收纳" : "收纳已暂停").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Text("原生 macOS · 本地运行").font(.system(size: 10)).foregroundStyle(.tertiary)
                }.padding(20)
            }
            .frame(width: 180)
            .background(.regularMaterial)
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(model.selection.title).font(.system(size: 26, weight: .bold))
                            Text(model.selection.subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
                        }.padding(.bottom, 2)
                        if let message = model.message ?? model.permissions.message {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "info.circle.fill").foregroundStyle(Color.nestAccent)
                                Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button { model.message = nil; model.permissions.message = nil } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                            }.padding(13).background(Color.nestAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                        if model.needsInitialLayoutReview && model.selection == .general {
                            InitialLayoutReview(model: model)
                        }
                        Group {
                            switch model.selection {
                            case .general: GeneralSettings(model: model)
                            case .layout: LayoutSettings(model: model)
                            case .appearance: AppearanceSettings(model: model)
                            case .permissions: PermissionSettings(model: model)
                            case .about: AboutSettings()
                            }
                        }
                    }.padding(28)
                }
                if model.selection == .layout && model.isEnabled {
                    HStack {
                        Text("拖到分组").foregroundStyle(.secondary)
                        ForEach(ItemGroup.allCases) { group in
                            GroupDropTarget(model: model, group: group)
                        }
                    }.font(.system(size: 12)).padding(.vertical, 6).disabled(!model.canEditLayout)
                }
                Divider()
                HStack {
                    Text(model.busy ? (model.layoutProgress ?? "正在调整图标…") : "\(model.items.count) 个图标 · 设置自动保存")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    Button(model.preferences.value.mode == .panel ? "打开浮窗" : "展开 / 收起") { model.toggle() }
                        .disabled(!model.isEnabled || model.busy)
                    Button(model.isEnabled ? "暂停收纳" : "启用收纳") { model.isEnabled ? model.disable() : model.enable() }
                        .buttonStyle(.borderedProminent).tint(.nestAccent).disabled(model.busy)
                }.padding(.horizontal, 24).padding(.vertical, 13)
            }.background(Color(NSColor.windowBackgroundColor))
        }
        .tint(.nestAccent)
        .frame(minWidth: 810, minHeight: 580)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 18) {
                Image(systemName: "tray.fill").font(.system(size: 38)).foregroundStyle(.white)
                    .frame(width: 76, height: 76).background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 20))
                VStack(alignment: .leading, spacing: 7) {
                    Text("让菜单栏，留一点空白。").font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                    Text("常用的留在眼前，其余的妥帖收好。")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                }
                Spacer(minLength: 0)
            }.padding(23).frame(maxWidth: .infinity)
                .background(LinearGradient(colors: [Color(red: 0.08, green: 0.44, blue: 0.38), .nestAccent], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16))
            NestCard(title: "收纳方式") {
                HStack(spacing: 12) {
                    ForEach(DisplayMode.allCases) { mode in
                        Button { model.preferences.value.mode = mode } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Image(systemName: mode == .fold ? "arrow.left.and.right" : "rectangle.grid.1x2")
                                        .font(.system(size: 20)).foregroundStyle(Color.nestAccent)
                                    Spacer()
                                    Image(systemName: model.preferences.value.mode == mode ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(model.preferences.value.mode == mode ? Color.nestAccent : .secondary)
                                }
                                Text(mode.title).font(.system(size: 13, weight: .semibold))
                                Text(mode == .fold ? "在原菜单栏中展开和收起" : "在刘海下方集中展示图标")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                                .background(model.preferences.value.mode == mode ? Color.nestAccent.opacity(0.07) : Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(model.preferences.value.mode == mode ? Color.nestAccent.opacity(0.7) : Color.primary.opacity(0.08)))
                        }.buttonStyle(.plain)
                    }
                }
            }
            NestCard(title: "展开与归位") {
                if model.preferences.value.mode == .fold {
                    HStack {
                        Text("展开后自动收起")
                        Spacer()
                        Picker("展开后自动收起", selection: model.binding(\.collapseDelay)) {
                            Text("不自动收起").tag(0.0)
                            Text("5 秒").tag(5.0)
                            Text("10 秒").tag(10.0)
                            Text("30 秒").tag(30.0)
                            Text("60 秒").tag(60.0)
                        }.labelsHidden().frame(width: 145)
                    }
                } else {
                    Toggle("临时显示的图标自动归位", isOn: model.binding(\.autoRehide))
                    if model.preferences.value.autoRehide {
                        HStack {
                            Text("归位延迟").foregroundStyle(.secondary)
                            Spacer()
                            Picker("归位延迟", selection: model.binding(\.temporaryRevealDelay)) {
                                ForEach([3.0, 5, 10, 15, 30, 60], id: \.self) { Text("\(Int($0)) 秒").tag($0) }
                            }.labelsHidden().frame(width: 130)
                        }
                    }
                    Text("点击浮窗图标后，将真实图标临时移回菜单栏，打开原应用菜单。菜单使用期间会延后归位。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Divider()
                Toggle("悬停在小栏入口时展开", isOn: model.binding(\.hoverToShow))
            }.font(.system(size: 12))
            NestCard(title: "全局快捷键", subtitle: "随时呼出收纳图标。点击右侧按钮可重新录制，Esc 取消。") {
                HStack {
                    Text("展开 / 收起").font(.system(size: 12))
                    Spacer()
                    ShortcutRecorder(key: model.preferences.value.shortcutKey, modifiers: model.preferences.value.shortcutModifiers) { key, modifiers in
                        model.preferences.value.shortcutKey = key
                        model.preferences.value.shortcutModifiers = modifiers
                    }.frame(width: 160, height: 28)
                }
            }
            if !model.conflicts.isEmpty {
                NestCard(title: "检测到其他菜单栏管理器") {
                    Text("请先退出 \(model.conflicts.joined(separator: "、")) 再启用小栏。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("重新检测") { model.checkConflicts() }
                }
            }
        }
    }
}

private struct LayoutSettings: View {
    @ObservedObject var model: AppModel
    @State private var search = ""
    @State private var selected: Set<String> = []
    private var matching: [MenuBarItem] {
        model.items.filter { search.isEmpty || model.name(of: $0).localizedCaseInsensitiveContains(search) }
    }
    private var selectable: Set<String> { Set(matching.filter(\.isMovable).map(\.id)) }
    var body: some View {
        VStack(spacing: 16) {
            NestCard(title: "安排你的菜单栏", subtitle: "拖动图标左侧的手柄可排序，拖到窗口底部的分组可收纳。也可用每行右侧的分组菜单。") {
                HStack {
                    Toggle("临时展开全部分界线", isOn: Binding(get: { model.isEditingLayout }, set: { model.setEditing($0) }))
                        .disabled(!model.isEnabled)
                    Spacer()
                    Button { model.rescanLayout() } label: { Image(systemName: "arrow.clockwise") }.help("刷新图标")
                }.font(.system(size: 12))
                HStack(spacing: 5) {
                    Text("锁形分界线").foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.system(size: 8))
                    Text("始终隐藏  |  收纳图标  /  始终显示")
                }.font(.system(size: 10)).foregroundStyle(.secondary)
                if model.unidentifiedCount > 0 {
                    Text("还有 \(model.unidentifiedCount) 个菜单栏窗口暂时无法识别来源。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if !model.permissions.accessibility {
                    Button("授权辅助功能以识别和移动图标") { model.permissions.requestAccessibility() }
                }
                if !model.permissions.screenRecording && (model.unidentifiedCount > 0 || !model.layoutTargetsReady) {
                    Button("授权屏幕录制以识别菜单栏窗口和分界线") { model.permissions.requestScreenRecording() }
                }
                if model.isEnabled && model.permissions.accessibility && model.permissions.screenRecording && !model.layoutTargetsReady {
                    Text("正在定位菜单栏分界线。若持续无法拖动，请暂停收纳后重新启用。")
                }
            }
            InitialLayoutReview(model: model)
            NestCard(title: "新图标") {
                Toggle("新出现的第三方图标自动收纳", isOn: Binding(get: { model.preferences.value.collectsNewItems }, set: { model.preferences.value.autoCollectNewItems = $0 }))
                    .font(.system(size: 12))
                Text("完成首次整理后生效。保留你手动设置过的分组；新图标稳定出现后再收纳，菜单使用期间暂缓调整。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            TextField("搜索应用或图标名称", text: $search).textFieldStyle(.roundedBorder)
            HStack {
                Button(selectable.isSubset(of: selected) && !selectable.isEmpty ? "取消全选" : "全选筛选结果") {
                    if selectable.isSubset(of: selected) { selected.subtract(selectable) } else { selected.formUnion(selectable) }
                }.disabled(model.busy || selectable.isEmpty)
                Text("已选 \(selected.count) 个").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Menu("批量移动到") {
                    ForEach(ItemGroup.allCases) { group in
                        Button(group.title) { Task { await model.changeGroups(Array(selected), to: group) } }
                    }
                }.disabled(!model.canEditLayout || selected.isEmpty)
                Button("清空选择") { selected.removeAll() }.disabled(selected.isEmpty || model.busy)
            }.font(.system(size: 11))
            ForEach(ItemGroup.allCases) { group in
                let groupItems = model.items(in: group).filter { search.isEmpty || model.name(of: $0).localizedCaseInsensitiveContains(search) }
                NestCard(title: "") {
                    HStack {
                        Label(group.title, systemImage: group.symbol).font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text("\(groupItems.count)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3).background(Color.primary.opacity(0.05), in: Capsule())
                    }
                    if groupItems.isEmpty {
                        Text(group == .alwaysHidden ? "不需要出现在浮窗里的图标，放在这里。" : "把图标拖到这里，或在图标右侧选择分组。")
                            .font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(groupItems.enumerated()), id: \.element.id) { index, item in
                                LayoutRow(model: model, item: item, neighbors: groupItems, index: index, selected: $selected)
                                if index != groupItems.count - 1 { Divider().padding(.leading, 36) }
                            }
                        }
                    }
                }
                .dropDestination(for: String.self) { identifiers, _ in
                    return model.drop(identifiers, into: group)
                }
            }
            HStack {
                Button("重新应用已保存的布局") { Task { await model.applySavedLayout(reorder: true) } }
                    .disabled(!model.isEnabled || !model.permissions.accessibility || model.busy)
                Spacer()
                Button("全部恢复显示") { model.recoverAll() }.disabled(model.busy)
            }.font(.system(size: 11))
        }
        .onDisappear { model.setEditing(false) }
        .onChange(of: model.items.map(\.id)) { _, ids in selected.formIntersection(Set(ids)) }
    }
}

private struct GroupDropTarget: View {
    @ObservedObject var model: AppModel
    let group: ItemGroup
    @State private var targeted = false

    var body: some View {
        Label(group.title, systemImage: group.symbol)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(targeted ? Color.nestAccent.opacity(0.3) : Color.secondary.opacity(0.1), in: Capsule())
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { ids, _ in return model.drop(ids, into: group) }
                isTargeted: { targeted = $0 }
    }
}

private struct LayoutRow: View {
    @ObservedObject var model: AppModel
    let item: MenuBarItem
    let neighbors: [MenuBarItem]
    let index: Int
    @Binding var selected: Set<String>
    var body: some View {
        HStack(spacing: 10) {
            Toggle("选择 \(model.name(of: item))", isOn: Binding(get: { selected.contains(item.id) }, set: { checked in
                if checked { selected.insert(item.id) } else { selected.remove(item.id) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(!item.isMovable || model.busy)
            if item.isMovable && model.canEditLayout {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                    ItemIcon(model: model, item: item, size: 25)
                }.padding(3).contentShape(Rectangle()).draggable(item.id)
                    .help("拖动到分组或其他图标")
            } else { ItemIcon(model: model, item: item, size: 25) }
            VStack(alignment: .leading, spacing: 2) {
                TextField(item.name, text: Binding(get: { model.preferences.value.aliases[item.id] ?? "" }, set: { model.preferences.value.aliases[item.id] = $0 }))
                    .textFieldStyle(.plain).font(.system(size: 12, weight: .medium))
                Text(item.movementRestriction ?? (model.temporaryIDs.contains(item.id) ? "正在临时显示" : item.title.isEmpty ? item.ownerBundleID : item.title))
                    .font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !item.isMovable {
                Image(systemName: "lock").foregroundStyle(.secondary).help(item.movementRestriction ?? "这个系统图标不支持移动")
            } else {
                HStack(spacing: 3) {
                    Button { Task { await model.reorder(source: item.id, before: neighbors[index - 1].id) } } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0 || !model.canEditLayout)
                    Button { Task { await model.reorder(source: neighbors[index + 1].id, before: item.id) } } label: { Image(systemName: "chevron.down") }
                        .disabled(index + 1 >= neighbors.count || !model.canEditLayout || (index + 1 < neighbors.count && !neighbors[index + 1].isMovable))
                }.buttonStyle(.borderless).font(.system(size: 9))
                Picker("分组", selection: Binding(get: { model.group(of: item) }, set: { group in Task { await model.changeGroup(item, to: group) } })) {
                    ForEach(ItemGroup.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width: 100).disabled(!model.canEditLayout)
            }
        }.padding(.vertical, 9)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { identifiers, _ in
            guard model.canEditLayout, let id = identifiers.first, id != item.id else { return false }
            Task { await model.reorder(source: id, before: item.id) }
            return true
        }
    }
}

struct ItemIcon: View {
    @ObservedObject var model: AppModel
    let item: MenuBarItem
    var size: CGFloat
    var body: some View {
        Group {
            if model.preferences.value.capturesMenuBarImages, let image = model.capture.images[item.id] {
                Image(nsImage: image).resizable().scaledToFit()
            } else if let image = item.fallbackIcon {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: item.fallbackSymbol).resizable().scaledToFit().padding(3).foregroundStyle(.secondary)
            }
        }.frame(width: size, height: size)
    }
}

private struct AppearanceSettings: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 16) {
            NestCard(title: "菜单栏入口", subtitle: "选择喜欢的符号。透明图标保留可点击区域，快捷键仍然可用。") {
                HStack(spacing: 10) {
                    ForEach(EntryIcon.allCases) { icon in
                        Button { model.preferences.value.icon = icon } label: {
                            VStack(spacing: 7) {
                                Image(systemName: icon.symbol).font(.system(size: 19)).frame(width: 42, height: 37)
                                    .foregroundStyle(model.preferences.value.icon == icon ? Color.nestAccent : .secondary)
                                    .background(model.preferences.value.icon == icon ? Color.nestAccent.opacity(0.1) : Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(model.preferences.value.icon == icon ? Color.nestAccent : .clear))
                                Text(icon.title).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
            NestCard(title: "聚合浮窗") {
                HStack {
                    Text("主题")
                    Spacer()
                    Picker("主题", selection: model.binding(\.panelTheme)) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }.labelsHidden().frame(width: 140)
                }
                HStack {
                    Text("每行图标")
                    Spacer()
                    Stepper("\(model.preferences.value.panelColumns) 个", value: model.binding(\.panelColumns), in: 3...12).frame(width: 120)
                }
                HStack {
                    Text("图标大小")
                    Slider(value: model.binding(\.panelIconSize), in: 18...36, step: 2).frame(width: 160)
                    Text("\(Int(model.preferences.value.panelIconSize))").monospacedDigit().foregroundStyle(.secondary)
                }
                Toggle("显示图标名称", isOn: model.binding(\.panelShowsNames))
                Toggle("点击浮窗外部时收起", isOn: model.binding(\.closeOnOutsideClick))
            }.font(.system(size: 12))
            NestCard(title: "系统菜单栏间距", subtitle: "修改本机系统偏好。注销后重新登录或重启 Mac 后生效；首次修改前会保留原设置。") {
                Picker("图标间距", selection: Binding(get: { model.spacing.selected }, set: { model.spacing.selected = $0 })) {
                    ForEach(SpacingController.Preset.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                HStack {
                    Button("应用间距") { model.spacing.apply() }
                    Button("恢复原设置") { model.spacing.restore() }.disabled(!model.spacing.hasBackup)
                }
                if let message = model.spacing.message { Text(message).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct PermissionSettings: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 16) {
            NestCard(title: "系统权限", subtitle: "普通折叠可直接使用。浮窗中的真实图像、自动移动与点击需要下面两项权限。") {
                permissionRow("辅助功能", detail: "移动图标、调整顺序，以及打开原应用菜单。", symbol: "hand.point.up.left", granted: model.permissions.accessibility) {
                    model.permissions.requestAccessibility()
                }
                Divider()
                permissionRow("屏幕录制", detail: "供系统开放菜单栏窗口的识别信息；授予权限不会自动开启图像捕捉。", symbol: "rectangle.dashed.badge.record", granted: model.permissions.screenRecording) {
                    model.permissions.requestScreenRecording()
                }
                Toggle("捕捉菜单栏真实图像", isOn: Binding(get: { model.preferences.value.capturesMenuBarImages }, set: { model.preferences.value.captureMenuBarImages = $0 }))
                    .font(.system(size: 12))
                Text(model.preferences.value.capturesMenuBarImages
                     ? "已开启：仅在浮窗或布局页按需捕捉图标。macOS 可能显示紫色屏幕捕捉提示。关闭后立即停止后续捕捉，并清除图像缓存。"
                     : "已关闭（默认）：使用应用图标、系统符号和名称，不截取屏幕图像。仍可收纳、移动和打开图标；动态读数请点击打开原应用查看。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Text("系统可能短暂保留最近捕捉的提示。小栏不采集麦克风或系统声音，也不保存录屏文件。系统隐私指示器由 macOS 管理。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                HStack {
                    Button("重新检查权限") { model.rescanLayout() }
                    Spacer()
                    Text("授权后若未生效，请退出并重新打开小栏。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            NestCard(title: "开机启动") {
                Toggle("登录 Mac 时自动启动小栏", isOn: Binding(get: { model.permissions.loginEnabled }, set: { model.permissions.setLoginEnabled($0) }))
                    .font(.system(size: 12))
                Text("建议将 BarNest.app 放在「应用程序」文件夹中，再启用开机启动。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            NestCard(title: "第一次使用") {
                VStack(alignment: .leading, spacing: 12) {
                    setupStep("1", "启用收纳", "点击窗口右下角的「启用收纳」。")
                    setupStep("2", "安排图标", "在「菜单栏布局」中把图标分入三组；也可按住 ⌘ 手动拖动。")
                    setupStep("3", "开始使用", "点击顶部小栏图标，或按全局快捷键展开。右键入口可随时退出。")
                }
            }
        }
    }
    private func permissionRow(_ title: String, detail: String, symbol: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 13) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(Color.nestAccent).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if granted { Label("已授权", systemImage: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.nestAccent) }
            else { Button("授权", action: action).buttonStyle(.bordered) }
        }.padding(.vertical, 3)
    }
    private func setupStep(_ number: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.nestAccent)
                .frame(width: 23, height: 23).background(Color.nestAccent.opacity(0.1), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct AboutSettings: View {
    @ObservedObject private var updater = ReleaseUpdater.shared
    var body: some View {
        VStack(spacing: 16) {
            NestCard(title: "BarNest · 小栏") {
                Text("版本 \(ReleaseUpdater.version)")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Text("支持普通折叠、聚合浮窗、临时显示、三组布局、图标排序、间距与入口外观设置。")
                    .font(.system(size: 12))
                Text("本应用为独立实现，不含 iBar 的代码或付费功能激活逻辑。部分底层技术参考开源项目 Ice，使用 GPL-3.0 许可。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            NestCard(title: "软件更新") {
                HStack {
                    Button("检查更新") { updater.check() }.disabled(updater.busy)
                    if let version = updater.available {
                        Button("安装 \(version) 并重新打开") { updater.install() }.disabled(updater.busy)
                    }
                    Link("GitHub 版本页面", destination: ReleaseChannel.releases)
                }
                if !updater.status.isEmpty { Text(updater.status).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
            NestCard(title: "兼容性与恢复") {
                Text("菜单栏图标捕获和移动使用了 macOS 的非公开行为，不同系统版本、系统图标与第三方应用可能存在差异。无法获取实际图像时使用应用图标代替。")
                Text("出现图标不可见时，右键小栏入口选择暂停收纳，或退出小栏。也可在布局页点击「全部恢复显示」。")
                Text("设置保存在本机偏好中；系统间距可单独恢复原值。")
            }.font(.system(size: 11)).foregroundStyle(.secondary)
            Text("Made for a quieter menu bar.").font(.system(size: 11)).foregroundStyle(.tertiary).padding(.top, 12)
        }
    }
}
