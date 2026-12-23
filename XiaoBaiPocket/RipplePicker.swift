import SwiftUI

/// The chat shortcut edits the current selection. Settings only changes
/// the preset for future conversations, including when this chat is locked.
struct RipplePicker: View {
    @ObservedObject var scene: RippleScene
    let preset: Bool
    let fromSettings: Bool
    @State private var query = ""
    @State private var expanded = false
    @State private var showDetails = false

    private var rows: [RippleOption] {
        if !fromSettings { return scene.options }
        return preset ? scene.presets : scene.models
    }

    private var filtered: [RippleOption] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if phrase.isEmpty { return rows }
        return rows.filter { row in
            [row.title, row.group, row.detail, row.source].compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(phrase) }
        }
    }

    var body: some View {
        List {
            if rows.isEmpty {
                let info = scene.meta?.info ?? ""
                HStack {
                    if scene.meta?.saving == true || info.hasPrefix("正在") || info.hasPrefix("同步") {
                        if fromSettings { ProgressView().controlSize(.small) } else { RippleSkeleton.small }
                    } else if preset && !fromSettings {
                        Button("重试") { scene.send("syncPresets") }
                            .buttonStyle(RipplePress())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    Text(info.isEmpty ? "暂无可用选项" : info).foregroundStyle(.secondary)
                }
            } else if filtered.isEmpty {
                RippleEmptyState("没有匹配的结果", systemImage: "magnifyingglass", description: "换个关键词试试。")
                    .listRowSeparator(.hidden)
            } else if preset {
                presetOptions
            } else {
                modelOptions
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ChoiceSearch(enabled: preset ? rows.count > 6 : Set(rows.map { $0.family ?? $0.id }).count > 6, query: $query, preset: preset))
        .toolbar {
            if preset {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showDetails.toggle() } label: {
                            if fromSettings { Label(showDetails ? "收起说明" : "展开说明", systemImage: "text.alignleft") }
                            else { RippleLabel(showDetails ? "收起说明" : "展开说明", .text) }
                        }
                        Button { scene.send("syncPresets") } label: {
                            if fromSettings { Label("重新同步", systemImage: "arrow.clockwise") }
                            else { RippleLabel("重新同步", .refresh) }
                        }
                    } label: { if fromSettings { Image(systemName: "ellipsis.circle") } else { RippleIcon(.options).target } }
                    .accessibilityLabel("预设显示与同步")
                }
            }
        }
    }

    @ViewBuilder private var presetOptions: some View {
        let other = filtered.filter { $0.unavailable ?? ($0.disabled == true && scene.meta?.saving != true) }
        let available = filtered.filter { !($0.unavailable ?? ($0.disabled == true && scene.meta?.saving != true)) }
        Section {
            ForEach(available) { row in presetRow(row) }
        } header: {
            if let meta = scene.meta {
                VStack(alignment: .leading, spacing: 5) {
                    if !fromSettings, let name = meta.current, !name.isEmpty {
                        Text("当前对话 · " + name)
                    }
                    if let future = meta.future, !future.isEmpty {
                        Text("新对话 · " + future + (meta.following == true ? "（跟随电脑）" : ""))
                    }
                    if fromSettings {
                        Text("只影响以后新建的对话")
                    } else {
                        Text("同时设为新对话默认值。已锁定的对话不会更改。")
                    }
                }.font(.footnote).textCase(nil).padding(.bottom, 6)
            }
        }
        if !other.isEmpty {
            Section {
                DisclosureGroup(isExpanded: Binding(get: { expanded || !query.isEmpty }, set: { expanded = $0 })) {
                    ForEach(other) { row in presetRow(row) }
                } label: { Text("暂不可选（\(other.count)）").foregroundStyle(.secondary) }
            }
        }
    }

    private func presetRow(_ row: RippleOption) -> some View {
        let selected = fromSettings ? row.selected == true :
            ((scene.meta?.current ?? "").isEmpty ? row.selected == true : row.active == true)
        return Button {
            scene.send(fromSettings ? "defaultPreset" : "select", row.id)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(row.title).font(.body.weight(selected ? .semibold : .regular))
                        if row.selected == true && !selected {
                            Text("默认").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let detail = row.detail, !detail.isEmpty {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(showDetails || !query.isEmpty ? nil : 2)
                    }
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if selected {
                    if fromSettings { Image(systemName: "checkmark").font(.body.weight(.semibold)) }
                    else { RippleIcon(.check, 18) }
                }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .modifier(PickerPress(settings: fromSettings))
        .disabled(row.unavailable == true || row.disabled == true || scene.meta?.saving == true)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private struct Model: Identifiable {
        let id: String
        let name: String
        let provider: String
        var levels: [RippleOption]
    }

    private var models: [Model] {
        var groups: [Model] = []
        var indexes: [String: Int] = [:]
        for row in filtered {
            let key = row.family ?? row.group ?? row.id
            if let existing = indexes[key] {
                groups[existing].levels.append(row)
            } else {
                indexes[key] = groups.count
                groups.append(Model(id: key, name: row.group ?? row.title, provider: row.source ?? "", levels: [row]))
            }
        }
        return groups
    }

    private func effortButtons(_ model: Model) -> some View {
        ForEach(model.levels) { level in
            Button {
                scene.send("select", level.id)
            } label: {
                Text(level.title).font(.subheadline)
                    .padding(.horizontal, 13).padding(.vertical, 6).frame(minHeight: 36)
                    .foregroundStyle(level.selected == true ? Color(uiColor: .systemBackground) : .primary)
                    .background(level.selected == true ? Color.primary : Color.primary.opacity(0.065), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .modifier(PickerPress(settings: fromSettings)).disabled(level.disabled == true || scene.meta?.saving == true)
            .accessibilityLabel(model.name + "，" + level.title)
            .accessibilityAddTraits(level.selected == true ? [.isSelected] : [])
        }
    }

    @ViewBuilder private var modelOptions: some View {
        Section {
            ForEach(models) { model in
                VStack(alignment: .leading, spacing: 4) {
                    let selected = model.levels.first { $0.selected == true }
                    Button {
                        // Retain an already selected effort. The card itself
                        // chooses the configured default for a different model.
                        scene.send("select", selected?.id ?? model.id)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(model.name).font(.body.weight(.medium))
                                if !model.provider.isEmpty {
                                    Text(model.provider).font(.footnote).foregroundStyle(.secondary)
                                }
                            }.multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            if selected != nil {
                                if fromSettings { Image(systemName: "checkmark").font(.subheadline.weight(.semibold)) } else { RippleIcon(.check, 18) }
                            }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.modifier(PickerPress(settings: fromSettings))
                        .disabled(scene.meta?.saving == true || model.levels.allSatisfy { $0.disabled == true })
                        .accessibilityAddTraits(selected != nil ? [.isSelected] : [])
                    if model.levels.count > 1 || model.levels.first?.title != model.name {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 7) { effortButtons(model) }.fixedSize(horizontal: true, vertical: false)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 85), spacing: 6)], alignment: .leading, spacing: 2) {
                                effortButtons(model)
                            }
                        }
                    }
                }.padding(.vertical, 3)
            }
        } header: {
            Text(fromSettings && scene.meta?.desktop == false ? "新对话的默认模型与思考程度" : "点名称切换模型，也可以直接选择思考程度")
                .textCase(nil)
        }
    }
}

private struct ChoiceSearch: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    let preset: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled || !query.isEmpty {
            content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                               prompt: preset ? "搜索预设" : "搜索模型")
        } else { content }
    }
}

private struct PickerPress: ViewModifier {
    let settings: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if settings { content.buttonStyle(.plain) }
        else { content.buttonStyle(RipplePress()) }
    }
}
