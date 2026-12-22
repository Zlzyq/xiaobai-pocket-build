import SwiftUI

struct RippleSidebar: View {
    @ObservedObject var scene: RippleScene
    let meta: RippleMeta
    let close: () -> Void
    let settings: () -> Void
    @State private var editing = false
    @State private var selected = Set<String>()
    @State private var confirming = false
    @State private var single: RippleOption?
    @State private var showingArchive = false

    private func confirmArchive(_ item: RippleOption) {
        // Use a stable session ID. The list can refresh under an open menu.
        guard meta.desktop, !editing, let key = item.family, available.contains(key),
              let data = try? JSONEncoder().encode([key]) else { return }
        scene.send("removeMany", "dsh", String(decoding: data, as: UTF8.self))
    }
    private var available: Set<String> {
        Set(scene.sessions.filter { $0.remove != nil && $0.note != "运行中" }.compactMap(\.family))
    }
    private var chosen: Set<String> { selected.intersection(available) }
    private var verb: String { meta.desktop ? "归档" : "删除" }

    private func finishSelection() {
        editing = false
        selected.removeAll()
    }

    private var selectionToggle: some View {
        Button {
            if editing { finishSelection() } else { editing = true }
        } label: {
            if editing {
                Text("取消").font(.subheadline).foregroundStyle(RippleInk.accent)
                    .frame(minWidth: 44, minHeight: 44)
            } else {
                RippleIcon(.checklist, 23).target.foregroundStyle(RippleInk.text)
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
            Spacer()
            Button(role: .destructive) { confirming = true } label: {
                RippleLabel(verb + " \(chosen.count)", meta.desktop ? .archive : .trash)
                    .foregroundStyle(.red)
            }.disabled(chosen.isEmpty)
        }.font(.subheadline).frame(minHeight: 44).padding(.horizontal, 19)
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
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("对话").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !scene.local && (!available.isEmpty || editing) { selectionToggle }
            }.frame(minHeight: 44).padding(.leading, 19).padding(.trailing, 8).padding(.top, 4)
            if editing { selectionBar }
            List {
                if scene.sessions.isEmpty {
                    Text("还没有对话").foregroundStyle(.secondary)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ForEach(rippleGroups(scene.sessions)) { group in
                    Section {
                        ForEach(group.items) { item in
                            Button {
                                if editing, let key = item.family {
                                    guard available.contains(key) else { return }
                                    if !selected.insert(key).inserted { selected.remove(key) }
                                    return
                                }
                                scene.send("select", item.id)
                                if item.remove != nil || item.source == "local" { close() }
                            } label: {
                                HStack(spacing: 6) {
                                    if editing, let key = item.family {
                                        RippleIcon(selected.contains(key) ? .checked : .circle)
                                            .foregroundStyle(selected.contains(key) ? RippleInk.accent : .secondary)
                                    }
                                    Text(item.title).lineLimit(1).font(.body.weight(item.selected == true ? .medium : .regular))
                                        .foregroundStyle(item.selected == true ? RippleInk.accent : RippleInk.text)
                                    Spacer(minLength: 0)
                                    if item.note == "运行中" {
                                        RippleRunningMark().accessibilityLabel("运行中")
                                    } else if item.note == "已完成" {
                                        Circle().fill(Color.green).frame(width: 8, height: 8)
                                            .frame(width: 18, height: 18).accessibilityLabel("已完成，有新回复")
                                    }
                                }
                                .frame(minHeight: 45).padding(.horizontal, 12)
                                .background(item.selected == true ? RippleInk.chip : .clear,
                                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RipplePress())
                            .disabled(editing && (item.source == "local" || (item.family != nil && !available.contains(item.family ?? ""))))
                            .listRowInsets(EdgeInsets(top: 1, leading: 7, bottom: 1, trailing: 7))
                            .listRowBackground(Color.clear).listRowSeparator(.hidden)
                            .contextMenu {
                                if let note = item.note, !note.isEmpty, note != "运行中" { Text(note) }
                                if meta.desktop, !editing, let id = item.family, available.contains(id) {
                                    Button { single = item } label: {
                                        RippleLabel("归档对话", .archive)
                                    }
                                }
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                if !editing, item.note != "运行中", let key = item.remove {
                                    Button(role: .destructive) {
                                        if meta.desktop { single = item }
                                        else { scene.send("select", key) }
                                    } label: {
                                        RippleLabel(meta.desktop ? "归档" : "移除", meta.desktop ? .archive : .trash)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text(group.title).textCase(nil).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            .listRowInsets(EdgeInsets(top: 6, leading: 19, bottom: 6, trailing: 12))
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.immediately)
            HStack(spacing: 0) {
                if meta.modes.count > 1 {
                    RippleMode(scene: scene, mode: meta.mode, modes: meta.modes)
                        .frame(width: CGFloat(meta.modes.count) * 50)
                }
                if meta.desktop && !scene.local {
                    Button { showingArchive = true } label: {
                        ViewThatFits(in: .horizontal) {
                            RippleLabel("已归档", .archive).font(.subheadline.weight(.medium)).fixedSize()
                            RippleIcon(.archive).target
                        }.frame(minWidth: 44, minHeight: 44).padding(.horizontal, 4).contentShape(Rectangle())
                    }.disabled(editing).accessibilityLabel("已归档").accessibilityIdentifier("ripple.archive")
                }
                Spacer(minLength: 2)
                if !meta.desktop {
                    Button {
                        close()
                        scene.send("tap", "new-chat-btn")
                    } label: {
                        RippleIcon(.newChat).target
                    }.accessibilityLabel("新对话")
                }
                Button(action: settings) { Image(systemName: "gearshape").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("设置")
                    .accessibilityIdentifier("ripple.settings")
            }.font(.title3).padding(.horizontal, 8).padding(.bottom, 5)
        }
        .buttonStyle(RipplePress())
        .alert("归档这条对话？", isPresented: Binding(get: { single != nil }, set: { if !$0 { single = nil } }),
               presenting: single) { item in
            Button("取消", role: .cancel) {}
            Button("归档") { confirmArchive(item) }
        } message: { item in
            Text("「\(item.title)」会移到“已归档”，可随时恢复。")
        }
        .sheet(isPresented: $showingArchive) { RippleArchiveList(scene: scene) }
        .onValueChange(of: meta.mode) { _ in single = nil; showingArchive = false; finishSelection() }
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
                        Button(restoreID.isEmpty ? "重试" : "刷新列表") { request() }.buttonStyle(RipplePress())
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

// Keep the four centers fixed. Only the active dot changes, in reading order.
private struct RippleRunningMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if reduceMotion {
                dots(active: nil)
            } else {
                TimelineView(.periodic(from: .now, by: 0.24)) { tick in
                    let step = Int(tick.date.timeIntervalSinceReferenceDate / 0.24) % 4
                    dots(active: step)
                        .animation(.easeInOut(duration: 0.13), value: step)
                }
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityElement(children: .ignore)
    }

    private func dots(active: Int?) -> some View {
        ZStack {
            ForEach(0..<4, id: \.self) { i in
                Circle().fill(Color.secondary)
                    .frame(width: 5, height: 5)
                    .opacity(active == nil || active == i ? 1 : 0.16)
                    .offset(x: i % 2 == 0 ? -4 : 4, y: i < 2 ? -4 : 4)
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
            if active { RippleSkeleton.small }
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
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(RipplePress()).disabled(row.disabled == true)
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
            }.navigationTitle(scene.meta?.panel == "tasks" ? "" : (scene.meta?.panelTitle ?? ""))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { scene.send("close", scene.meta?.panel ?? "") }
                    }
                }
                .overlay {
                    if let meta = scene.meta, !meta.toast.isEmpty { RippleToast(scene: scene, meta: meta) }
                }
        }
    }
}
