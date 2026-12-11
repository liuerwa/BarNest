import SwiftUI

struct InitialLayoutReview: View {
    @ObservedObject var model: AppModel
    @State private var expanded = false
    @State private var draft: [String: ItemGroup] = [:]
    private var plan: [String: ItemGroup] { model.recommendedGroups(overrides: draft) }

    var body: some View {
        NestCard(title: model.needsInitialLayoutReview ? "首次整理菜单栏" : "分组建议",
                 subtitle: "系统图标保留显示，第三方图标建议收纳；已保存的选择优先。预览不会移动图标。") {
            HStack(alignment: .top, spacing: 12) {
                ForEach(ItemGroup.allCases) { group in
                    let members = model.items.filter { plan[$0.id] == group }
                    VStack(alignment: .leading, spacing: 8) {
                        Label(group.title, systemImage: group.symbol).font(.system(size: 12, weight: .medium))
                        Text("\(members.count) 个").font(.system(size: 22, weight: .semibold)).monospacedDigit()
                        Text(members.prefix(3).map { model.name(of: $0) }.joined(separator: "、").isEmpty ? "暂无图标" : members.prefix(3).map { model.name(of: $0) }.joined(separator: "、"))
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if model.items.isEmpty {
                Text("正在检测菜单栏图标。完成授权后，可在这里预览并一键整理。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if model.unidentifiedCount > 0 {
                Text("另外有 \(model.unidentifiedCount) 个窗口暂未识别来源，不会自动移动。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if expanded {
                LazyVStack(spacing: 8) {
                    ForEach(model.items) { item in
                        HStack(spacing: 10) {
                            ItemIcon(model: model, item: item, size: 22)
                            Text(model.name(of: item)).font(.system(size: 12)).lineLimit(1)
                            Spacer()
                            if item.isMovable {
                                Picker("建议分组", selection: Binding(get: { plan[item.id] ?? .visible }, set: { draft[item.id] = $0 })) {
                                    ForEach(ItemGroup.allCases) { Text($0.title).tag($0) }
                                }.labelsHidden().frame(width: 110).disabled(model.busy)
                            } else {
                                Label("系统固定", systemImage: "lock").font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 3)
                    }
                }
            }
            HStack {
                Button(expanded ? "收起预览" : "手动调整预览") { expanded.toggle() }.disabled(model.busy)
                if model.needsInitialLayoutReview {
                    Button("保留当前分组") { Task { await model.keepCurrentLayout() } }.disabled(!model.canApplyRecommendations)
                }
                Spacer(minLength: 0)
                Button(model.isEnabled ? "一键应用推荐分组" : "启用并应用推荐分组") {
                    Task { await model.applyRecommendedLayout(overrides: draft) }
                }.buttonStyle(.borderedProminent).disabled(!model.canApplyRecommendations)
            }.font(.system(size: 11))
            if !model.permissions.accessibility || !model.permissions.screenRecording {
                HStack {
                    Text("应用分组前，请先完成系统授权。").font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("前往授权") { model.selection = .permissions }.font(.system(size: 11))
                }
            }
        }
    }
}
