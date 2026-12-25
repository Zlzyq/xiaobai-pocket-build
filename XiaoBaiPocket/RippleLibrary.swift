import SwiftUI

// Capture a stable identifier before presenting a dialog. A refreshed list
// or another session becoming active must never redirect a confirmed action.
struct RippleSessionTarget: Identifiable {
    let id: String
    let mode: String
    let title: String
    let generation: Int
}

struct RippleRenameSheet: View {
    @ObservedObject var scene: RippleScene
    let target: RippleSessionTarget
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var saving = false
    @State private var failed = false
    @FocusState private var focused: Bool

    init(scene: RippleScene, target: RippleSessionTarget) {
        self.scene = scene
        self.target = target
        _title = State(initialValue: target.title)
    }

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !trimmed.isEmpty && trimmed.utf16.count <= 60 && trimmed.rangeOfCharacter(from: .controlCharacters) == nil && !saving }
    private func save() {
        guard valid else { return }
        guard scene.meta?.mode == target.mode, scene.generation == target.generation else { failed = true; return }
        if trimmed == target.title { dismiss(); return }
        let name = trimmed
        saving = true
        Task { @MainActor in
            let ok = await scene.confirmed("renameSession", value: name, extra: target.id)
            saving = false
            if ok { dismiss() } else { failed = true }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("对话标题", text: $title)
                        .focused($focused).disabled(saving).submitLabel(.done).onSubmit(save)
                        .accessibilityIdentifier("ripple.title")
                } footer: {
                    if trimmed.utf16.count > 60 { Text("标题太长，请缩短后保存").foregroundStyle(.red) }
                }
            }
            .navigationTitle("重命名对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "保存中…" : "保存", action: save).disabled(!valid)
                }
            }
            .onAppear { focused = true }
            .alert("标题未能确认保存", isPresented: $failed) {
                Button("继续编辑", role: .cancel) {}
            } message: { Text("请检查连接和当前对话后再试。输入内容已保留。") }
        }
        .interactiveDismissDisabled(saving)
        .presentationDetents([.medium, .large])
    }
}

/// Industry-standard iOS AI chat sidebar modeled on ChatGPT iOS / Claude iOS & Apple HIG:
/// 1. Top pill search bar + New Chat (`square.and.pencil`) + batch-select (`ellipsis`).
/// 2. Compact pinned workspace / mode entries (`生活助手` / `连接电脑` / `Muse` / `酒馆`).
/// 3. Clean date-grouped conversation list with native iOS swipe actions & context menus.
/// 4. Pinned bottom footer bar with explicit semantic foreground contrast (`已归档` + `设置`).
struct RippleSidebar: View {
    @ObservedObject var scene: RippleScene
    let meta: RippleMeta
    let close: () -> Void
    let settings: () -> Void
    var openTavern: (() -> Void)? = nil
    var openRpg: (() -> Void)? = nil
    var openResearch: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var searchText = ""
    @State private var editing = false
    @State private var selected = Set<String>()
    @State private var confirming = false
    @State private var single: RippleOption?
    @State private var renaming: RippleSessionTarget?
    @State private var showingArchive = false

    private var sidebarBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.090, green: 0.090, blue: 0.098)
            : Color(red: 0.973, green: 0.973, blue: 0.980)
    }

    private var rowHighlightFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.075)
    }

    private func confirmRemoval(_ item: RippleOption) {
        // Use a stable session ID. The list can refresh under an open menu.
        guard !editing, let key = item.family, available.contains(key),
              let data = try? JSONEncoder().encode([key]) else { return }
        scene.send("removeMany", meta.mode, String(decoding: data, as: UTF8.self))
    }

    private func rename(_ item: RippleOption) {
        guard let key = item.family, item.source != "local", !editing else { return }
        renaming = RippleSessionTarget(id: key, mode: meta.mode, title: item.title, generation: scene.generation)
    }

    private var available: Set<String> {
        Set(scene.sessions.filter { $0.remove != nil && $0.note != "运行中" }.compactMap(\.family))
    }

    private var chosen: Set<String> { selected.intersection(available) }
    private var verb: String { meta.desktop ? "归档" : "删除" }

    private var filteredSessions: [RippleOption] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return scene.sessions }
        return scene.sessions.filter { item in
            item.title.localizedCaseInsensitiveContains(q) ||
                (item.detail?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private func finishSelection() {
        editing = false
        selected.removeAll()
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("搜索", text: $searchText)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

            if !editing {
                Button {
                    RippleHaptic.light()
                    close()
                    scene.send("tap", "new-chat-btn")
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("新对话")
            }

            if !scene.local && (!available.isEmpty || editing) {
                selectionToggle
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var selectionToggle: some View {
        Button {
            RippleHaptic.selection()
            if editing { finishSelection() } else { editing = true }
        } label: {
            if editing {
                Text("取消")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(minWidth: 44, minHeight: 40)
            } else {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 40)
                    .contentShape(Rectangle())
            }
        }
        .contentShape(Rectangle())
        .accessibilityLabel(editing ? "取消多选" : "多选对话")
        .accessibilityIdentifier("ripple.sidebar.select")
    }

    private var selectionBar: some View {
        HStack {
            Button(chosen == available ? "取消全选" : "全选") {
                selected = chosen == available ? [] : available
            }
            .foregroundStyle(.primary)
            .frame(minWidth: 44, minHeight: 40)
            .contentShape(Rectangle())
            Spacer()
            Button(role: .destructive) { confirming = true } label: {
                RippleLabel(verb + " \(chosen.count)", meta.desktop ? .archive : .trash)
                    .foregroundStyle(chosen.isEmpty ? Color.secondary : Color.red)
                    .frame(minWidth: 44, minHeight: 40)
                    .contentShape(Rectangle())
            }
            .disabled(chosen.isEmpty)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .confirmationDialog("确定\(verb)这 \(chosen.count) 个对话？", isPresented: $confirming, titleVisibility: .visible) {
            Button(verb, role: .destructive) {
                if !chosen.isEmpty, let data = try? JSONEncoder().encode(chosen) {
                    scene.send("removeMany", meta.mode, String(decoding: data, as: UTF8.self))
                }
                finishSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(meta.desktop ? "将从电脑会话列表中归档，工作区文件保留。" : "对话将被删除，记忆与资料库副本保留。")
        }
    }

    @ViewBuilder
    private var workspaceSection: some View {
        let showModes = meta.modes.count > 1
        let showTavern = openTavern != nil && !scene.local
        if (showModes || showTavern) && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !editing {
            VStack(spacing: 2) {
                if showModes {
                    if meta.modes.contains("life") {
                        workspaceRow(
                            title: "生活助手",
                            icon: "bubble.left.and.bubble.right.fill",
                            tint: Color.blue,
                            active: meta.mode == "life",
                            identifier: "ripple.mode.life"
                        ) {
                            if meta.mode != "life" {
                                RippleHaptic.selection()
                                scene.send("switch", "life")
                            }
                            close()
                        }
                    }
                    if meta.modes.contains("dsh") {
                        workspaceRow(
                            title: "连接电脑",
                            icon: "terminal.fill",
                            tint: Color.indigo,
                            active: meta.mode == "dsh",
                            identifier: "ripple.mode.dsh"
                        ) {
                            if meta.mode != "dsh" {
                                RippleHaptic.selection()
                                scene.send("switch", "dsh")
                            }
                            close()
                        }
                    }
                    if meta.modes.contains("muse") {
                        workspaceRow(
                            title: "Muse",
                            icon: "sparkles",
                            tint: Color.purple,
                            active: meta.mode == "muse",
                            identifier: "ripple.mode.muse"
                        ) {
                            if meta.mode != "muse" {
                                RippleHaptic.selection()
                                scene.send("switch", "muse")
                            }
                            close()
                        }
                    }
                }
                if let openTavern, showTavern {
                    let tavernRunning = (meta.watches ?? []).filter { $0.mode == "tavern" }.count
                    workspaceRow(
                        title: "酒馆角色",
                        icon: "books.vertical.fill",
                        tint: Color.pink,
                        badge: tavernRunning > 0 ? "运行中" : nil,
                        active: false,
                        identifier: "ripple.sidebar.tavern"
                    ) {
                        RippleHaptic.light()
                        openTavern()
                    }
                }
                if let openRpg, showTavern {
                    let rpgRunning = (meta.watches ?? []).filter { $0.mode == "rpg" }.count
                    workspaceRow(
                        title: "互动跑团",
                        icon: "dice.fill",
                        tint: Color.orange,
                        badge: rpgRunning > 0 ? "推演中" : nil,
                        active: false,
                        identifier: "ripple.sidebar.rpg"
                    ) {
                        RippleHaptic.light()
                        openRpg()
                    }
                }
                if let openResearch, showTavern {
                    let resRunning = (meta.watches ?? []).filter { $0.mode == "research" }.count
                    workspaceRow(
                        title: "深度研究",
                        icon: "doc.text.magnifyingglass",
                        tint: Color.teal,
                        badge: resRunning > 0 ? "并行 \(resRunning)" : nil,
                        active: false,
                        identifier: "ripple.sidebar.research"
                    ) {
                        RippleHaptic.light()
                        openResearch()
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            Divider()
                .opacity(0.6)
                .padding(.horizontal, 14)
        }
    }

    private func workspaceRow(
        title: String,
        icon: String,
        tint: Color,
        badge: String? = nil,
        active: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(active ? 0.24 : 0.15))
                    .frame(width: 26, height: 26)
                    .overlay {
                        Image(systemName: icon)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                Text(title)
                    .font(.subheadline.weight(active ? .semibold : .regular))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(tint.opacity(0.16), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 42)
            .background(active ? rowHighlightFill : Color.clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(RipplePress())
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
    }

    private var footerBar: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.65)
            HStack(spacing: 10) {
                if meta.desktop && !scene.local {
                    Button {
                        showingArchive = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "archivebox")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("已归档")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .disabled(editing)
                    .accessibilityLabel("已归档")
                    .accessibilityIdentifier("ripple.archive")
                } else {
                    HStack(spacing: 9) {
                        Circle()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                            .frame(width: 28, height: 28)
                            .overlay {
                                Image(systemName: "waveform")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.primary)
                            }
                        Text("Ripple")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    .padding(.leading, 6)
                }

                Spacer(minLength: 4)

                Button(action: settings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("设置")
                .accessibilityIdentifier("ripple.settings")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if editing { selectionBar }
            workspaceSection
            List {
                if filteredSessions.isEmpty {
                    Text(searchText.isEmpty ? "还没有对话" : "没有找到匹配的对话")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                ForEach(rippleGroups(filteredSessions)) { group in
                    Section {
                        ForEach(group.items) { item in
                            let rowDisabled = editing && (item.source == "local" || (item.family != nil && !available.contains(item.family ?? "")))
                            let isPicked = editing && item.family.map { selected.contains($0) } == true
                            let isPinned = item.pinned == true || item.group == "置顶"
                            let rowSelected = editing ? isPicked : (item.selected == true)
                            Button {
                                if editing, let key = item.family {
                                    guard available.contains(key) else { return }
                                    if !selected.insert(key).inserted { selected.remove(key) }
                                    return
                                }
                                scene.send("select", item.id)
                                if item.remove != nil || item.source == "local" { close() }
                            } label: {
                                HStack(spacing: 8) {
                                    if editing, let key = item.family {
                                        RippleIcon(selected.contains(key) ? .checked : .circle, 18)
                                            .foregroundStyle(selected.contains(key) ? Color.primary : Color.secondary)
                                    }
                                    if isPinned {
                                        Image(systemName: "pin.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .accessibilityHidden(true)
                                    }
                                    Text(item.title)
                                        .lineLimit(1)
                                        .font(.subheadline.weight(item.selected == true ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 4)
                                    if item.note == "运行中" {
                                        RippleRunningMark().accessibilityLabel("运行中")
                                    } else if item.note == "已完成" {
                                        Circle()
                                            .fill(RippleInk.done)
                                            .frame(width: 7, height: 7)
                                            .frame(width: 16, height: 16)
                                            .accessibilityLabel("已完成，有新回复")
                                    }
                                }
                                .frame(minHeight: 40)
                                .padding(.horizontal, 11)
                                .background(
                                    item.selected == true ? rowHighlightFill : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .opacity(rowDisabled ? 0.45 : 1)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RipplePress())
                            .disabled(rowDisabled)
                            .accessibilityAddTraits(rowSelected ? [.isSelected] : [])
                            .accessibilityValue([isPinned ? "已置顶" : nil, item.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，"))
                            .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .contextMenu {
                                if let note = item.note, !note.isEmpty, note != "运行中" { Text(note) }
                                if !editing, item.source != "local", let key = item.family {
                                    let isPinned = item.pinned == true || item.group == "置顶"
                                    Button {
                                        RippleHaptic.selection()
                                        scene.send("pinSession", meta.mode, key)
                                    } label: {
                                        Label(isPinned ? "取消置顶" : "置顶对话", systemImage: isPinned ? "pin.slash" : "pin")
                                    }
                                }
                                if !editing, item.source != "local", item.family != nil, meta.canRename == true {
                                    Button { rename(item) } label: { Label("重命名", systemImage: "pencil") }
                                }
                                if !editing, let id = item.family, available.contains(id) {
                                    Button(role: .destructive) { single = item } label: {
                                        RippleLabel(meta.desktop ? "归档对话" : "删除对话", meta.desktop ? .archive : .trash)
                                    }
                                }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                if !editing, item.source != "local", let key = item.family {
                                    let isPinned = item.pinned == true || item.group == "置顶"
                                    Button {
                                        RippleHaptic.selection()
                                        scene.send("pinSession", meta.mode, key)
                                    } label: {
                                        Label(isPinned ? "取消置顶" : "置顶", systemImage: isPinned ? "pin.slash" : "pin")
                                    }
                                    .tint(.orange)
                                }
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                if !editing, let id = item.family, available.contains(id) {
                                    Button(role: .destructive) { single = item } label: {
                                        RippleLabel(verb, meta.desktop ? .archive : .trash)
                                    }
                                }
                                if !editing, item.source != "local", item.family != nil, meta.canRename == true {
                                    Button { rename(item) } label: { Label("重命名", systemImage: "pencil") }
                                        .tint(.indigo)
                                }
                            }
                        }
                    } header: {
                        Text(group.title)
                            .textCase(nil)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 4, trailing: 12))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            footerBar
        }
        .background {
            if reduceTransparency {
                sidebarBackground.ignoresSafeArea()
            } else {
                Rectangle().fill(.regularMaterial).ignoresSafeArea()
            }
        }
        .buttonStyle(RipplePress())
        .sheet(item: $renaming) { RippleRenameSheet(scene: scene, target: $0) }
        .alert(meta.desktop ? "归档这条对话？" : "删除这条对话？", isPresented: Binding(get: { single != nil }, set: { if !$0 { single = nil } }),
               presenting: single) { item in
            Button("取消", role: .cancel) {}
            Button(verb, role: .destructive) { confirmRemoval(item) }
        } message: { item in
            Text(meta.desktop ? "「\(item.title)」会移到“已归档”，可随时恢复。" :
                 "将删除「\(item.title)」及其聊天记录，记忆和资料库副本保留。")
        }
        .sheet(isPresented: $showingArchive) { RippleArchiveList(scene: scene) }
        .onValueChange(of: meta.mode) { _ in single = nil; renaming = nil; showingArchive = false; finishSelection() }
        .onValueChange(of: available) { ids in selected.formIntersection(ids) }
    }
}

struct RippleArchiveList: View {
    @ObservedObject var scene: RippleScene
    @Environment(\.dismiss) private var dismiss
    @State private var ticket = UUID().uuidString
    @State private var restoreID = ""
    @State private var timedOut = false

    private var result: RippleArchiveResult? {
        scene.archive?.ticket == ticket ? scene.archive : nil
    }

    private func request(_ id: String = "") {
        timedOut = false
        restoreID = id
        ticket = UUID().uuidString
    }

    var body: some View {
        NavigationStack {
            Group {
                if let result, result.error.isEmpty {
                    let rows = result.items
                    List {
                        if result.restored {
                            RippleLabel("对话已恢复", .checked).foregroundStyle(.secondary)
                        }
                        if rows.isEmpty {
                            RippleEmptyState("暂无已归档对话", systemImage: "archivebox", description: "归档的对话会保留在这里，可随时恢复。")
                                .listRowSeparator(.hidden)
                        }
                        ForEach(rows) { item in
                            HStack(spacing: 12) {
                                Text(item.title).lineLimit(2)
                                    .contextMenu {
                                        if let note = item.note, !note.isEmpty { Text(note) }
                                    }
                                Spacer(minLength: 0)
                                Button("恢复") { request(item.id) }
                                    .buttonStyle(RipplePress()).frame(minWidth: 44, minHeight: 44)
                                    .accessibilityLabel("恢复" + item.title)
                            }
                        }
                    }.listStyle(.plain)
                } else if timedOut || result != nil {
                    VStack(spacing: 16) {
                        Text(result?.error ?? "连接超时，请刷新后重试").foregroundStyle(.secondary)
                        Button(restoreID.isEmpty ? "重试" : "刷新列表") { request() }
                            .buttonStyle(RipplePress())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                } else { RippleSkeleton(rows: 5).padding(24).accessibilityLabel(restoreID.isEmpty ? "正在读取归档" : "正在恢复对话") }
            }
            .navigationTitle("已归档").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .task(id: ticket) {
            scene.send("archives", restoreID, ticket)
            try? await Task.sleep(nanoseconds: 17_000_000_000)
            if !Task.isCancelled && result == nil { timedOut = true }
        }
        .onValueChange(of: scene.generation) { _ in dismiss() }
    }
}

struct RippleToast: View {
    let scene: RippleScene
    let meta: RippleMeta
    var body: some View {
        VStack {
            HStack(spacing: 10) {
                Text(meta.toast).font(.subheadline).lineLimit(3)
                if meta.undo {
                    Button("撤销") { scene.send("undo") }
                        .bold().foregroundStyle(RippleInk.accent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, meta.undo ? 10 : 18)
            .padding(.vertical, meta.undo ? 4 : 13)
            .rippleSurface(22)
            Spacer()
        }.padding(.horizontal).padding(.top, 8).frame(maxWidth: .infinity)
            .onAppear {
                UIAccessibility.post(notification: .announcement, argument: meta.toast)
            }
            .onValueChange(of: meta.toast) { text in
                if !text.isEmpty { UIAccessibility.post(notification: .announcement, argument: text) }
            }
    }
}

private struct RippleGroup: Identifiable {
    let id: String
    let title: String
    var items: [RippleOption]
}

private func rippleGroups(_ rows: [RippleOption]) -> [RippleGroup] {
    var result: [RippleGroup] = []
    var seen: [String: Int] = [:]
    for row in rows {
        let title = row.group ?? ""
        if result.last?.title != title {
            let count = (seen[title] ?? 0) + 1
            seen[title] = count
            result.append(RippleGroup(id: "\(title)#\(count)", title: title, items: []))
        }
        result[result.count - 1].items.append(row)
    }
    return result
}

// Keep the four centers fixed and advance clockwise: TL -> TR -> BR -> BL.
private struct RippleRunningMark: View {
    var tint: Color = .secondary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let offsets: [CGPoint] = [
        CGPoint(x: -4, y: -4), // top-left
        CGPoint(x:  4, y: -4), // top-right
        CGPoint(x:  4, y:  4), // bottom-right
        CGPoint(x: -4, y:  4)  // bottom-left
    ]

    var body: some View {
        Group {
            if reduceMotion {
                dots(active: nil)
            } else {
                TimelineView(.periodic(from: .now, by: 0.20)) { tick in
                    let step = Int((tick.date.timeIntervalSinceReferenceDate / 0.20).rounded(.down)) & 3
                    dots(active: step)
                        .animation(.easeInOut(duration: 0.14), value: step)
                }
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityElement(children: .ignore)
    }

    private func dots(active: Int?) -> some View {
        ZStack {
            ForEach(0..<4, id: \.self) { i in
                let trail = active.map { ($0 - i + 4) & 3 }
                let opacity: Double = {
                    guard let trail else { return 0.72 }
                    switch trail {
                    case 0: return 1.0
                    case 1: return 0.55
                    case 2: return 0.28
                    default: return 0.14
                    }
                }()
                Circle().fill(tint)
                    .frame(width: 5, height: 5)
                    .opacity(opacity)
                    .offset(x: Self.offsets[i].x, y: Self.offsets[i].y)
            }
        }
    }
}

private struct TaskMark: View {
    let status: String
    var body: some View {
        let active = status == "running"
        let done = status == "new" || status == "done"
        let tint = active ? RippleInk.running : done ? RippleInk.done : status == "error" ? .orange : RippleInk.subdued
        let icon: RippleGlyph = done ? .check : status == "error" ? .warning : status == "stopped" ? .stop : .message
        ZStack {
            Circle().fill(tint.opacity(0.12))
            if active { RippleRunningMark(tint: RippleInk.running) }
            else { RippleIcon(icon, 17) }
        }.frame(width: 32, height: 32).accessibilityHidden(true)
    }
}

struct RippleChoices: View {
    let scene: RippleScene
    let rows: [RippleOption]
    @State private var reported = Set<String>()
    var body: some View {
        if rows.isEmpty {
            RippleEmptyState(
                scene.meta?.panel == "tasks" ? "暂无任务记录" : "暂无可用选项",
                systemImage: scene.meta?.panel == "tasks" ? "clock.arrow.circlepath" : "tray",
                description: scene.meta?.panel == "tasks" ? "发出消息后，可以在这里查看进度和结果。" : nil
            )
            .listRowSeparator(.hidden)
        }
        ForEach(rippleGroups(rows)) { section in
            Section {
                ForEach(section.items) { row in
                    Button {
                        scene.send("select", row.id)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            if scene.meta?.panel == "tasks", let status = row.source {
                                TaskMark(status: status)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(row.title).font(.body).foregroundStyle(.primary)
                                if let detail = row.detail, !detail.isEmpty {
                                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                                }
                                if let note = row.note, !note.isEmpty {
                                    Text(note).font(.caption).foregroundStyle(.secondary)
                                }
                            }.multilineTextAlignment(.leading)
                            Spacer(minLength: 2)
                            if scene.meta?.panel == "tasks" {
                                if row.selected == true {
                                    Text("新回复").font(.caption2.weight(.medium)).foregroundStyle(RippleInk.done)
                                        .padding(6).background(RippleInk.done.opacity(0.11), in: Capsule())
                                }
                            } else if row.selected == true { RippleIcon(.check, 17).foregroundStyle(.tint) }
                        }.frame(minHeight: 44).opacity(row.disabled == true ? 0.45 : 1).contentShape(Rectangle())
                    }.buttonStyle(RipplePress()).disabled(row.disabled == true)
                        .accessibilityAddTraits(row.selected == true ? [.isSelected] : [])
                        .onAppear {
                            if scene.meta?.panel == "tasks", reported.insert(row.id).inserted {
                                scene.send("visible", row.id)
                            }
                        }
                }
            } header: {
                if !section.title.isEmpty {
                    Text(section.title + (scene.meta?.panel == "tasks" ? " · \(section.items.count)" : ""))
                        .textCase(nil).font(.subheadline.weight(.semibold))
                }
            }
        }
    }
}

struct RipplePanel: View {
    @ObservedObject var scene: RippleScene
    var body: some View {
        NavigationStack {
            Group {
                if let kind = scene.meta?.picker, kind == "preset" || kind == "thinking" {
                    RipplePicker(scene: scene, preset: kind == "preset", fromSettings: false)
                } else {
                    List { RippleChoices(scene: scene, rows: scene.options) }
                }
            }.navigationTitle(scene.meta?.panel == "tasks" ? "任务记录" : (scene.meta?.panelTitle ?? ""))
                .navigationBarTitleDisplayMode(.inline)
                .overlay(alignment: .top) {
                    if let meta = scene.meta, !meta.toast.isEmpty { RippleToast(scene: scene, meta: meta) }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { scene.send("close", scene.meta?.panel ?? "") }
                    }
                }
        }
    }
}
