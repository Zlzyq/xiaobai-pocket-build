import Defaults
import SwiftUI
import UIKit

// MARK: - Native DSH views for Ripple's remote session bridge

private enum DSHSheet: String, Identifiable {
    case workspaces, directory, models, sessionInfo, filePreview
    var id: String { rawValue }
}

private struct DSHSlashCommand: Identifiable {
    let id: String
    let name: String
    let command: String
    let hint: String
    let icon: String
}

private let dshSlashCatalog: [DSHSlashCommand] = [
    .init(id: "compact", name: "压缩", command: "/compact", hint: "确认后由电脑压缩本对话的上下文", icon: "arrow.down.right.and.arrow.up.left"),
    .init(id: "status", name: "状态", command: "/status", hint: "查看当前对话、工作区和模型", icon: "gauge.medium"),
    .init(id: "diff", name: "改动", command: "/diff", hint: "把检查 Git 改动的请求填入草稿", icon: "doc.text.magnifyingglass"),
    .init(id: "model", name: "模型", command: "/model", hint: "打开模型与思考深度选择器", icon: "sparkles"),
    .init(id: "new", name: "新对话", command: "/new", hint: "选择工作区，保留原对话", icon: "square.and.pencil"),
    .init(id: "help", name: "帮助", command: "/help", hint: "查看当前入口支持的操作", icon: "questionmark.circle")
]

@MainActor struct RippleNativeDSHView: View {
    @ObservedObject var scene: RippleScene
    @ObservedObject var model: RipplePhoneStore

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheet: DSHSheet?
    @State private var searchText = ""
    @Default(.preferredDSHWorkspaceID) private var savedWorkspaceID
    @Default(.preferredDSHWorkspacePath) private var savedWorkspacePath
    @State private var selectedWorkspaceId: String? = nil
    @State private var followsEnd = true
    @State private var renameDraft = ""
    @State private var showRenameAlert = false
    @State private var showArchiveConfirm = false
    @State private var pendingArchiveId: String?
    @State private var previewPayload: PhoneItem?
    @State private var commandsVisible = false
    @State private var showHelp = false
    @FocusState private var composing: Bool

    private var d: PhonePage { model.data }
    private var isHome: Bool { d.page == "home" }
    private var isChat: Bool { d.page == "chat" }
    private var workspaces: [PhoneItem] { d.items.filter { $0.group == "workspace" } }
    private var sessions: [PhoneItem] { d.items.filter { $0.group != "workspace" } }

    private var filteredSessions: [PhoneItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return sessions.filter { item in
            let matchWS = selectedWorkspaceId == nil || item.group == selectedWorkspaceId
            let matchQ = q.isEmpty
                || item.name.localizedCaseInsensitiveContains(q)
                || (item.detail?.localizedCaseInsensitiveContains(q) ?? false)
            return matchWS && matchQ
        }
    }

    private var activeWorkspaceTitle: String {
        guard let wid = selectedWorkspaceId,
              let ws = workspaces.first(where: { $0.id == wid }) else { return "全部工作区" }
        return ws.name
    }

    private var matchingSlashCommands: [DSHSlashCommand] {
        if commandsVisible { return dshSlashCatalog }
        let raw = model.draft.trimmingCharacters(in: .whitespaces)
        guard raw.hasPrefix("/"), !raw.contains("\n"), !raw.contains(" ") else { return [] }
        let query = String(raw.dropFirst()).lowercased()
        if query.isEmpty { return dshSlashCatalog }
        return dshSlashCatalog.filter {
            $0.id.hasPrefix(query) || $0.command.lowercased().contains(query) || $0.name.contains(query)
        }
    }

    var body: some View {
        Group {
            if d.page == nil && model.failure.isEmpty {
                connectingView
            } else if isChat {
                chatTranscript
            } else {
                workspaceHome
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RippleInk.canvas.ignoresSafeArea()
        }
        .rippleSafeAreaBar(edge: .top) { floatingHeader }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomDock }
        .sheet(item: $sheet) { activeSheet in
            sheetContent(activeSheet)
        }
        .alert("可用操作", isPresented: $showHelp) {
            Button("好", role: .cancel) {}
        } message: {
            Text(dshSlashCatalog.map { $0.command + "  " + $0.hint }.joined(separator: "\n"))
        }
        .alert("重命名对话", isPresented: $showRenameAlert) {
            TextField("输入新标题", text: $renameDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { model.action("rename", text: trimmed) }
            }
        }
        .confirmationDialog("归档这条电脑对话？", isPresented: $showArchiveConfirm, titleVisibility: .visible) {
            Button("归档", role: .destructive) {
                let target = pendingArchiveId ?? d.id ?? ""
                pendingArchiveId = nil
                if !target.isEmpty { model.action("archive", key: target) }
            }
            Button("取消", role: .cancel) { pendingArchiveId = nil }
        } message: {
            Text("归档后这条对话会从列表隐藏，当前入口暂时不能恢复。电脑上的工作区文件会保留。")
        }
        .onAppear {
            if selectedWorkspaceId == nil && !savedWorkspaceID.isEmpty {
                selectedWorkspaceId = savedWorkspaceID
            }
        }
        .onValueChange(of: d.items.count) { _ in
            guard selectedWorkspaceId == nil else { return }
            if !savedWorkspaceID.isEmpty, workspaces.contains(where: { $0.id == savedWorkspaceID }) {
                selectedWorkspaceId = savedWorkspaceID
            } else if !savedWorkspacePath.isEmpty,
                      let byPath = workspaces.first(where: { ($0.detail ?? "").caseInsensitiveCompare(savedWorkspacePath) == .orderedSame }),
                      let id = byPath.id {
                selectedWorkspaceId = id
                savedWorkspaceID = id
            }
        }
        .onValueChange(of: d.scope) { _ in
            commandsVisible = false
            composing = false
            followsEnd = true
            searchText = ""
        }
        .onValueChange(of: d.previewFile) { file in
            if let file {
                previewPayload = file
                sheet = .filePreview
            }
        }
    }

    // MARK: - Connecting Placeholder

    private var connectingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.regular)
            Text("正在连接电脑 DSH")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - dsh-Go Floating Glass Chrome Header

    private var headerStatusTone: PhoneStatusTone {
        if !(d.approvals ?? []).isEmpty { return .attention }
        if d.ready == false && isChat { return .error }
        if d.running { return .running }
        return .online
    }

    private var headerStatusText: String {
        if let first = d.approvals?.first { return "待审批 · \(first.name)" }
        if isChat {
            if d.ready == false { return d.notice?.isEmpty == false ? (d.notice ?? "") : "正在连接电脑" }
            if d.running { return d.messages.last?.detail ?? "生成中" }
            return [d.subtitle, "已连接"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return d.subtitle?.isEmpty == false ? (d.subtitle ?? "") : "电脑连接"
    }

    private func dismissKeyboard() {
        composing = false
        PhoneKeyboard.dismiss()
    }

    private var floatingHeader: some View {
        PhoneFloatingHeader(onTapBackground: dismissKeyboard) {
            RippleBackGuardButton(
                systemImage: isHome || d.page == nil ? "xmark" : "chevron.backward",
                label: isHome || d.page == nil ? "关闭" : "返回工作区列表",
                confirmTitle: isHome || d.page == nil ? "关闭原生 DSH？" : "返回工作区列表？",
                confirmActionTitle: isHome || d.page == nil ? "关闭" : "返回",
                armedHint: isHome || d.page == nil ? "再点关闭" : "再点返回"
            ) {
                dismissKeyboard()
                if isHome || d.page == nil { scene.phone = nil }
                else { model.action("home") }
            }
        } center: {
            Button {
                RippleHaptic.selection()
                if isChat {
                    renameDraft = d.title ?? ""
                    sheet = .sessionInfo
                } else {
                    sheet = .workspaces
                }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(d.title ?? "原生 DSH")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            PhoneStatusDot(tone: headerStatusTone, pulsing: d.running || !(d.approvals ?? []).isEmpty)
                            Text(headerStatusText)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 13)
                .frame(minHeight: 44)
                .rippleHeaderGlassCapsule(interactive: true, titleContainer: true)
            }
            .buttonStyle(RipplePress())
        } trailing: {
            HStack(spacing: 6) {
                if isChat {
                    Button {
                        RippleHaptic.selection()
                        if d.models == nil { model.performImmediate("models") }
                        sheet = .models
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color(red: 0.30, green: 0.42, blue: 1.0))
                            Text(shortModelLabel)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 44)
                        .rippleHeaderGlassCapsule(interactive: true)
                    }
                    .buttonStyle(RipplePress())
                    .accessibilityLabel("切换模型与思考深度")
                }

                Menu {
                    if let meta = scene.meta {
                        Section("切换模式") {
                            ForEach(meta.phoneModes, id: \.self) { val in
                                Button {
                                    if val != "remote" {
                                        scene.phone = nil
                                        if val != meta.mode { scene.send("switch", val) }
                                    }
                                } label: {
                                    Label(
                                        ["dsh": "连接电脑", "life": "生活助手", "muse": "Muse", "remote": "原生 DSH"][val] ?? val,
                                        systemImage: val == "remote" ? "checkmark" : "circle"
                                    )
                                }
                            }
                        }
                    }
                    Divider()
                    if isChat {
                        Button {
                            renameDraft = d.title ?? ""
                            showRenameAlert = true
                        } label: { Label("重命名对话", systemImage: "pencil") }
                        Button {
                            sheet = .workspaces
                        } label: { Label("新建电脑对话", systemImage: "square.and.pencil") }
                        Button(role: .destructive) {
                            pendingArchiveId = d.id
                            showArchiveConfirm = true
                        } label: { Label("归档对话", systemImage: "archivebox") }
                        Divider()
                    }
                    Button {
                        model.action(isHome ? "home" : "resume")
                    } label: { Label("刷新同步", systemImage: "arrow.clockwise") }
                } label: {
                    Image(systemName: isHome ? "network" : "ellipsis")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .rippleHeaderGlassCircle(interactive: true)
                }
                .accessibilityLabel(isHome ? "切换模式" : "更多操作")
            }
        }
    }

    private var shortModelLabel: String {
        let raw = d.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty { return "模型" }
        let parts = raw.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first else { return "模型" }
        var compact = first
            .replacingOccurrences(of: "DeepSeek ", with: "DS ", options: .caseInsensitive)
            .replacingOccurrences(of: "Claude ", with: "C ", options: .caseInsensitive)
            .replacingOccurrences(of: "Gemini ", with: "G ", options: .caseInsensitive)
            .replacingOccurrences(of: "Thinking", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
        if compact.count > 8 {
            compact = String(compact.prefix(7)) + "…"
        }
        if parts.count > 1, !parts[1].isEmpty {
            let effort = parts[1].prefix(2)
            return "\(compact)·\(effort)"
        }
        return compact
    }

    // MARK: - Workspaces & Sessions Home (dsh-Go WorkspacesPage + WorkspaceSwitcher)

    private var workspaceHome: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                sakuraConnectionBanner

                HStack(spacing: 10) {
                    Button {
                        RippleHaptic.selection()
                        sheet = .workspaces
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: selectedWorkspaceId == nil ? "tray.full" : "folder.fill")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(activeWorkspaceTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), in: Capsule())
                    }
                    .buttonStyle(RipplePress())

                    Spacer(minLength: 4)

                    Button {
                        RippleHaptic.light()
                        // Never guess the target directory when multiple roots are available.
                        if let wid = selectedWorkspaceId ?? (workspaces.count == 1 ? workspaces.first?.id : nil),
                           workspaces.contains(where: { $0.id == wid }) {
                            model.action("create", key: wid)
                        } else {
                            sheet = .workspaces
                        }
                    } label: {
                        Label("新建对话", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 40)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(scheme == .dark && scene.meta?.isChromaticAccent != true ? Color.black : Color.white)
                    }
                    .buttonStyle(RipplePress())
                    .disabled(model.waiting)
                }

                if sessions.count >= 3 || !searchText.isEmpty {
                    PhoneSearchCapsule(prompt: "搜索电脑对话或工作区", text: $searchText)
                }

                let runningRows = filteredSessions.filter { $0.busy == true }
                let idleRows = filteredSessions.filter { $0.busy != true }

                if !runningRows.isEmpty {
                    sectionHeader("运行中", count: runningRows.count)
                    sessionCardGroup(runningRows)
                }

                if !idleRows.isEmpty {
                    sectionHeader(selectedWorkspaceId == nil ? "工作区对话" : activeWorkspaceTitle, count: idleRows.count)
                    sessionCardGroup(idleRows)
                }

                if filteredSessions.isEmpty {
                    dshEmptyHomeCard
                }

                if !workspaces.isEmpty {
                    sectionHeader("电脑工作区", count: workspaces.count)
                    workspaceCardGroup
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .rippleScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture(perform: dismissKeyboard)
        .refreshable { model.action("home") }
    }

    private var sakuraConnectionBanner: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(RippleInk.done.opacity(scheme == .dark ? 0.16 : 0.12))
                    .frame(width: 40, height: 40)
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(RippleInk.done)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("电脑原生 DSH")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("HTTPS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RippleInk.done)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RippleInk.done.opacity(0.14), in: Capsule())
                }
                Text(d.subtitle?.isEmpty == false ? (d.subtitle ?? "") : "端到端 HTTPS 隧道已就绪")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                RippleHaptic.light()
                model.performImmediate("dirs", key: "")
                sheet = .directory
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RipplePress())
            .accessibilityLabel("浏览电脑目录并添加工作区")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.96), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.09 : 0.06), lineWidth: 0.7))
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }

    private func sessionCardGroup(_ rows: [PhoneItem]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.stableId) { idx, row in
                Button {
                    RippleHaptic.selection()
                    model.action("open", key: row.id ?? "")
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(row.busy == true
                                      ? RippleInk.accent.opacity(0.16)
                                      : Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                                .frame(width: 36, height: 36)
                            if row.busy == true {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "terminal")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                if let detail = row.detail, !detail.isEmpty {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if let badge = row.badge, !badge.isEmpty {
                                    Text("· " + badge)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        Spacer(minLength: 4)
                        let rel = PhoneTimeFormat.relative(row.meta)
                        if !rel.isEmpty {
                            Text(rel)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.quaternary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RipplePress())
                .contextMenu {
                    Button {
                        model.action("open", key: row.id ?? "")
                    } label: { Label("打开对话", systemImage: "arrow.right.circle") }
                    Button(role: .destructive) {
                        pendingArchiveId = row.id
                        showArchiveConfirm = true
                    } label: { Label("归档", systemImage: "archivebox") }
                }
                if idx < rows.count - 1 {
                    Divider().padding(.leading, 62).opacity(0.55)
                }
            }
        }
        .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.965), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), lineWidth: 0.6))
    }

    private var workspaceCardGroup: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(Array(workspaces.enumerated()), id: \.element.stableId) { idx, ws in
                Button {
                    RippleHaptic.light()
                    model.action("create", key: ws.id ?? "")
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ws.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let path = ws.detail, !path.isEmpty {
                                Text(path)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 4)
                        Text("新建")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RipplePress())
                if idx < workspaces.count - 1 {
                    Divider().padding(.leading, 54).opacity(0.55)
                }
            }
        }
        .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.965), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), lineWidth: 0.6))
    }

    private var dshEmptyHomeCard: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(spacing: 12) {
            Image(systemName: "terminal")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.secondary)
            Text(searchText.isEmpty ? "还没有原生 DSH 对话" : "没有找到匹配的对话")
                .font(.headline)
            Text(searchText.isEmpty ? "选择电脑上的工作区，开始一段独立对话。" : "换个关键词试试，或切换到「全部工作区」。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if searchText.isEmpty {
                Button {
                    sheet = .workspaces
                } label: {
                    Label("选择工作区并开始", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .frame(height: 42)
                        .rippleGlassCapsule(interactive: true)
                }
                .buttonStyle(RipplePress())
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .background(scheme == .dark ? Color(white: 0.10) : Color(white: 0.965), in: shape)
    }

    // MARK: - dsh-Go Chat Transcript

    private var chatTranscript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if d.hasMore == true {
                        Button("查看更早记录") {
                            followsEnd = false
                            model.action("more")
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                    }

                    if d.messages.isEmpty && !d.running {
                        dshEmptyChatState
                    } else {
                        ForEach(d.messages) { line in
                            dshMessageRow(line)
                        }
                    }

                    // Inline dsh-Go ApprovalCard directly in the stream!
                    if let approvals = d.approvals, !approvals.isEmpty {
                        ForEach(approvals, id: \.stableId) { req in
                            DSHApprovalCard(
                                item: req,
                                busy: model.waiting,
                                onDecision: { decision in
                                    model.action("approve", key: req.id ?? "", option: decision)
                                }
                            )
                        }
                    }

                    Color.clear.frame(height: 1).id("dsh-bottom")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .rippleScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture(perform: dismissKeyboard)
            .simultaneousGesture(DragGesture(minimumDistance: 18).onChanged { val in
                if val.translation.height > 18 && abs(val.translation.height) > abs(val.translation.width) {
                    followsEnd = false
                }
            })
            .overlay(alignment: .bottomTrailing) {
                if !followsEnd {
                    Button {
                        RippleHaptic.light()
                        followsEnd = true
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                            proxy.scrollTo("dsh-bottom", anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .rippleGlassCircle(interactive: true)
                    }
                    .buttonStyle(RipplePress())
                    .accessibilityLabel("回到最新消息")
                    .padding(14)
                }
            }
            .onAppear {
                DispatchQueue.main.async { proxy.scrollTo("dsh-bottom", anchor: .bottom) }
            }
            .onValueChange(of: model.jump) { _ in
                followsEnd = true
                proxy.scrollTo("dsh-bottom", anchor: .bottom)
            }
            .onValueChange(of: d.messages.last?.text.count) { _ in
                if followsEnd { proxy.scrollTo("dsh-bottom", anchor: .bottom) }
            }
            .onValueChange(of: d.messages.last?.reasoning?.count) { _ in
                if followsEnd { proxy.scrollTo("dsh-bottom", anchor: .bottom) }
            }
            .onValueChange(of: d.approvals?.count) { _ in
                if followsEnd { proxy.scrollTo("dsh-bottom", anchor: .bottom) }
            }
        }
    }

    private var dshEmptyChatState: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "terminal.fill")
                        .font(.title3)
                        .foregroundStyle(Color(red: 0.30, green: 0.42, blue: 1.0))
                    Text(d.subtitle?.isEmpty == false ? (d.subtitle ?? "电脑工作区") : "原生 DSH")
                        .font(.title3.weight(.semibold))
                }
                if let cwd = d.cwd, !cwd.isEmpty {
                    Text(cwd)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
                Text("电脑按当前权限执行任务。需要你确认时，审批请求会显示在对话里。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 28)

            VStack(spacing: 8) {
                ForEach(["帮我梳理这个工作区的目录结构与最近改动", "检查当前 Git 状态和未提交的修改", "帮我运行测试并分析可能的报错"], id: \.self) { prompt in
                    Button {
                        RippleHaptic.selection()
                        model.appendSuggestion(prompt)
                        composing = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkle")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(prompt)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.up.left")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(
                            Color.primary.opacity(scheme == .dark ? 0.07 : 0.045),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                    .buttonStyle(RipplePress())
                }
            }
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder private func dshMessageRow(_ line: PhoneLine) -> some View {
        if line.role == "user" {
            HStack {
                Spacer(minLength: 40)
                Text(line.text)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(RippleInk.summaryFill, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
                    .contextMenu {
                        Button { UIPasteboard.general.string = line.text } label: { Label("复制", systemImage: "doc.on.doc") }
                    }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                let tools = line.tools ?? []
                let notes = line.notes ?? []
                let reasoning = line.reasoning ?? ""
                let hasProcess = !reasoning.isEmpty || !tools.isEmpty || !notes.isEmpty

                if hasProcess {
                    if line.busy == true {
                        // Live turn: keep thinking ticker & tool rows visible in real time
                        if !reasoning.isEmpty {
                            DSHThinkingPill(reasoning: reasoning, active: line.text.isEmpty, streaming: true)
                        }
                        ForEach(notes.indices, id: \.self) { i in
                            Text(notes[i])
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 30)
                        }
                        ForEach(tools, id: \.stableId) { t in
                            DSHToolRow(tool: t)
                        }
                    } else if !notes.isEmpty || tools.count >= 2 || (!reasoning.isEmpty && !tools.isEmpty) {
                        // dsh-Go TurnProcess whole-turn fold for settled multi-step turns
                        DSHTurnProcessFold(reasoning: reasoning, notes: notes, tools: tools)
                    } else {
                        if !reasoning.isEmpty {
                            DSHThinkingPill(reasoning: reasoning, active: false, streaming: false)
                        }
                        ForEach(tools, id: \.stableId) { t in
                            DSHToolRow(tool: t)
                        }
                    }
                }

                if line.busy == true && line.text.isEmpty && !hasProcess {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(line.detail?.isEmpty == false ? (line.detail ?? "思考中…") : "电脑 DSH 思考中…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else if !line.text.isEmpty {
                    RippleMarkdown(source: line.text, streaming: line.busy == true)
                        .equatable()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }

                if let files = line.files, !files.isEmpty {
                    DSHDeliverablesCard(files: files) { file in
                        model.performImmediate("readFile", key: file.id ?? "")
                    }
                }

                if line.busy != true && (!line.text.isEmpty || !(line.detail ?? "").isEmpty) {
                    HStack(spacing: 10) {
                        if let foot = line.detail, !foot.isEmpty {
                            Text(foot)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if !line.text.isEmpty {
                            RippleCopyButton(text: line.text, compact: true)
                        }
                    }
                    .padding(.top, -4)
                }
            }
            .contextMenu {
                if !line.text.isEmpty {
                    Button { UIPasteboard.general.string = line.text } label: { Label("复制回复", systemImage: "doc.on.doc") }
                }
            }
        }
    }

    // MARK: - Floating Composer Dock (dsh-Go Composer + SlashPalette + SendMode + PermissionPill)

    @ViewBuilder private var bottomDock: some View {
        VStack(spacing: 8) {
            if !model.failure.isEmpty || !(d.notice ?? "").isEmpty {
                PhoneNoticeStrip(
                    message: model.failure.isEmpty ? (d.notice ?? "") : model.failure,
                    isError: !model.failure.isEmpty
                ) {
                    model.action(d.page == nil ? "begin" : (isChat ? "resume" : "home"))
                }
            }

            if isChat {
                if !matchingSlashCommands.isEmpty {
                    slashPaletteView(matchingSlashCommands)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                statusChipRow

                dshComposerBar
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .phoneComposerDragDismiss(active: composing, onDismiss: dismissKeyboard)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88), value: matchingSlashCommands.count)
    }

    private var statusChipRow: some View {
        HStack(spacing: 8) {
            if d.running {
                HStack(spacing: 6) {
                    PhoneStatusDot(tone: .running, pulsing: true)
                    Text(d.messages.last?.detail?.isEmpty == false ? (d.messages.last?.detail ?? "执行中") : "电脑执行中")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .frame(height: 30)
                .rippleGlassCapsule()
            } else if !composing {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.shield")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RippleInk.done)
                    Text("权限由电脑端控制")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Color.primary.opacity(scheme == .dark ? 0.065 : 0.045), in: Capsule())
            }
            Spacer(minLength: 4)
            if let approvals = d.approvals, !approvals.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "hand.raised.fill")
                        .font(.caption2)
                    Text("待审批 \(approvals.count)")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(RippleInk.warning)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(RippleInk.warning.opacity(0.14), in: Capsule())
            }
            if composing {
                PhoneDismissKeyboardPill(action: dismissKeyboard)
            }
        }
        .padding(.horizontal, 4)
    }

    private func slashPaletteView(_ commands: [DSHSlashCommand]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(commands.enumerated()), id: \.element.id) { idx, cmd in
                Button {
                    RippleHaptic.selection()
                    chooseCommand(cmd, replacingToken: !commandsVisible)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: cmd.icon)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(cmd.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(cmd.command)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Text(cmd.hint)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "return")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RipplePress())
                if idx < commands.count - 1 {
                    Divider().padding(.leading, 50).opacity(0.5)
                }
            }
        }
        .rippleSurface(24)
    }

    private var dshComposerBar: some View {
        let canSend = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.waiting && d.ready != false
        return HStack(alignment: .bottom, spacing: 6) {
            Button {
                RippleHaptic.selection()
                if model.draft == "/" { model.draft = ""; commandsVisible = false }
                else { commandsVisible.toggle() }
            } label: {
                Image(systemName: "command")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(commandsVisible || model.draft.hasPrefix("/") ? Color.accentColor : Color.secondary)
                    .frame(width: 40, height: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RipplePress())
            .accessibilityLabel("斜杠指令")

            TextField(d.running ? "插话补充指令，或留空点停止…" : "给电脑上的 DSH 发消息", text: $model.draft, axis: .vertical)
                .font(.body)
                .lineLimit(1...6)
                .focused($composing)
                .padding(.vertical, 10)
                .accessibilityIdentifier("ripple.phone.input")

            if d.running && model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    RippleHaptic.medium()
                    model.action("stop")
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                }
                .disabled(d.canStop != true || model.waiting)
                .accessibilityLabel("停止执行")
            } else if d.running {
                Menu {
                    Button { sendPrompt(mode: "steer") } label: {
                        Label("插话引导（不中断当前步骤）", systemImage: "arrow.turn.up.right")
                    }
                    Button { sendPrompt(mode: "interrupt") } label: {
                        Label("停下先处理这条", systemImage: "bolt.fill")
                    }
                    Button { sendPrompt(mode: "queue") } label: {
                        Label("加入排队（本轮结束后执行）", systemImage: "text.badge.plus")
                    }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
                        .frame(width: 44, height: 44)
                } primaryAction: {
                    if canSend { sendPrompt(mode: "steer") }
                }
                .disabled(!canSend)
                .accessibilityLabel("引导当前任务")
                .accessibilityIdentifier("ripple.phone.send")
            } else {
                Button {
                    sendPrompt(mode: "queue")
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
                        .frame(width: 44, height: 44)
                }
                .disabled(!canSend)
                .accessibilityLabel("发送")
                .accessibilityIdentifier("ripple.phone.send")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .rippleSurface(27)
    }

    private func chooseCommand(_ cmd: DSHSlashCommand, replacingToken: Bool) {
        guard !model.waiting else { return }
        commandsVisible = false
        // Opening the palette with a draft must not replace it or submit it.
        if replacingToken { model.draft = "" }
        switch cmd.id {
        case "model":
            if d.models == nil { model.action("models") }
            sheet = .models
        case "status": sheet = .sessionInfo
        case "new": sheet = .workspaces
        case "diff":
            model.appendSuggestion("请只查看当前工作区的 Git 改动并列出差异，不要修改文件。")
            composing = true
        case "compact": model.action("compact")
        default: showHelp = true
        }
    }

    private func sendPrompt(mode: String) {
        let trimmed = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let command = dshSlashCatalog.first(where: { $0.command == trimmed }) {
            chooseCommand(command, replacingToken: true)
            return
        }
        commandsVisible = false
        dismissKeyboard()
        RippleHaptic.light()
        model.action("send", option: mode, text: model.draft)
    }

    // MARK: - Sheets

    @ViewBuilder private func sheetContent(_ active: DSHSheet) -> some View {
        NavigationStack {
            switch active {
            case .workspaces:
                List {
                    if isHome {
                        Section("筛选对话") {
                            Button {
                                selectedWorkspaceId = nil
                                sheet = nil
                            } label: {
                                HStack {
                                    Label("全部工作区", systemImage: "tray.full")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if selectedWorkspaceId == nil {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                        }
                    }
                    Section("在工作区新建电脑对话") {
                        if workspaces.isEmpty {
                            Text("请在电脑 DSH 中先打开一个工作区，或点下方浏览电脑目录。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(workspaces, id: \.stableId) { ws in
                            HStack(spacing: 12) {
                                Button {
                                    if let id = ws.id, !id.isEmpty {
                                        selectedWorkspaceId = id
                                        savedWorkspaceID = id
                                        if let path = ws.detail, !path.isEmpty { savedWorkspacePath = path }
                                    }
                                    sheet = nil
                                    model.action("create", key: ws.id ?? "")
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder.fill")
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(ws.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if let path = ws.detail, !path.isEmpty {
                                                Text(path)
                                                    .font(.system(size: 11.5, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                if isHome {
                                    Button("筛选") {
                                        selectedWorkspaceId = ws.id
                                        if let id = ws.id, !id.isEmpty { savedWorkspaceID = id }
                                        if let path = ws.detail, !path.isEmpty { savedWorkspacePath = path }
                                        sheet = nil
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                    Section {
                        Button {
                            model.performImmediate("dirs", key: "")
                            sheet = .directory
                        } label: {
                            Label("浏览电脑目录并添加工作区", systemImage: "folder.badge.plus")
                        }
                    }
                }
                .navigationTitle("电脑工作区")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { sheet = nil } }
                }

            case .directory:
                List {
                    if let dir = d.dir {
                        if let crumbs = dir.crumbs, !crumbs.isEmpty {
                            Section("路径") {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        Button("根目录") { model.performImmediate("dirs", key: "") }
                                            .font(.caption.weight(.semibold))
                                            .buttonStyle(.bordered)
                                        ForEach(crumbs, id: \.stableId) { c in
                                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                                            Button(c.name) { model.performImmediate("dirs", key: c.id ?? "") }
                                                .font(.caption.weight(.medium))
                                                .buttonStyle(.bordered)
                                        }
                                    }
                                }
                                if let cur = dir.path, !cur.isEmpty {
                                    Button {
                                        sheet = nil
                                        model.action("addWorkspace", key: cur)
                                    } label: {
                                        Label("将当前目录添加为工作区", systemImage: "plus.circle.fill")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                }
                            }
                        }
                        Section("子目录") {
                            let entries = dir.entries ?? []
                            if entries.isEmpty {
                                Text("该目录下没有可访问的子文件夹")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(entries, id: \.stableId) { e in
                                Button {
                                    model.performImmediate("dirs", key: e.id ?? "")
                                } label: {
                                    HStack {
                                        Image(systemName: "folder").foregroundStyle(.secondary)
                                        Text(e.name).foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                    }
                                }
                            }
                        }
                    } else {
                        ProgressView("正在读取电脑目录…")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                }
                .navigationTitle("浏览电脑目录")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("关闭") { sheet = nil } }
                }

            case .models:
                List {
                    let catalog = d.models ?? []
                    if catalog.isEmpty && model.waiting {
                        ProgressView("正在读取电脑模型目录…")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else if catalog.isEmpty {
                        Text(model.failure.isEmpty ? "电脑没有返回可用模型，请检查模型配置。" : model.failure)
                            .foregroundStyle(.secondary)
                        Button("重新读取") { model.action("models") }
                    } else {
                        let groups = Dictionary(grouping: catalog, by: { $0.group ?? "可用模型" })
                        ForEach(groups.keys.sorted(), id: \.self) { groupName in
                            Section(groupName) {
                                ForEach(groups[groupName] ?? [], id: \.stableId) { m in
                                    let efforts = (m.detail ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty }
                                    VStack(alignment: .leading, spacing: 8) {
                                        Button {
                                            sheet = nil
                                            model.action("selectModel", key: m.id ?? "")
                                        } label: {
                                            HStack {
                                                Text(m.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                Spacer()
                                            if let id = m.id, id == d.selectedModelID {
                                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                                }
                                            }
                                        }
                                        if !efforts.isEmpty {
                                            HStack(spacing: 6) {
                                                ForEach(efforts, id: \.self) { eff in
                                                    Button(eff) {
                                                        sheet = nil
                                                        model.action("selectModel", key: m.id ?? "", option: eff)
                                                    }
                                                    .font(.caption.weight(.medium))
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 4)
                                                    .background(Color.primary.opacity(0.08), in: Capsule())
                                                }
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderless)
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                    }
                }
                .navigationTitle("模型与思考深度")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { sheet = nil } }
                }

            case .sessionInfo:
                List {
                    Section("连接与工作区") {
                        LabeledContent("连接地址", value: d.host ?? "HTTPS")
                        LabeledContent("工作区", value: d.subtitle ?? "默认工作区")
                        if let cwd = d.cwd, !cwd.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("电脑目录").font(.caption).foregroundStyle(.secondary)
                                Text(cwd).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                        if let modelInfo = d.detail, !modelInfo.isEmpty {
                            LabeledContent("当前模型", value: modelInfo)
                        }
                    }
                    Section("操作") {
                        Button {
                            sheet = nil
                            renameDraft = d.title ?? ""
                            showRenameAlert = true
                        } label: { Label("重命名对话", systemImage: "pencil") }
                        Button {
                            sheet = nil
                            model.action("resume")
                        } label: { Label("重新同步会话流", systemImage: "arrow.clockwise") }
                        Button(role: .destructive) {
                            sheet = nil
                            pendingArchiveId = d.id
                            showArchiveConfirm = true
                        } label: { Label("归档此对话", systemImage: "archivebox") }
                    }
                }
                .navigationTitle("对话详情")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { sheet = nil } }
                }

            case .filePreview:
                let content = previewPayload?.detail ?? ""
                ScrollView {
                    Text(content.isEmpty ? "（文件为空或不可读取文本）" : content)
                        .font(.system(size: 12.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(16)
                }
                .navigationTitle(previewPayload?.name ?? "文件预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        RippleCopyButton(text: content, compact: true)
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { sheet = nil } }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - dsh-Go ThinkingPill (Brand-Blue Squircle + 3-Line Rolling Ticker)

private struct DSHThinkingPill: View {
    let reasoning: String
    let active: Bool
    let streaming: Bool

    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false
    @State private var userToggled = false

    private var brandBlue: Color {
        scheme == .dark ? Color(red: 0.50, green: 0.60, blue: 1.0) : Color(red: 0.30, green: 0.42, blue: 1.0)
    }

    private var firstLinePreview: String {
        let trimmed = reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = trimmed.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? trimmed
        return first.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
    }

    private var rollingTail: String {
        let lines = reasoning.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.suffix(3).joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                RippleHaptic.selection()
                userToggled = true
                withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(brandBlue.opacity(scheme == .dark ? 0.20 : 0.11))
                            .frame(width: 24, height: 24)
                        if active {
                            ProgressView().controlSize(.mini).tint(brandBlue)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(brandBlue)
                        }
                    }
                    Text(active ? "思考中" : "思考")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if !active && !expanded && !firstLinePreview.isEmpty {
                        Text("·")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                        Text(firstLinePreview)
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(RipplePress())

            if expanded {
                streamRail {
                    let display = reasoning.count > 3200 ? "…\n" + String(reasoning.suffix(3200)) : reasoning
                    ScrollView(.vertical) {
                        Text(verbatim: display)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 200)
                }
            } else if active && !rollingTail.isEmpty {
                streamRail {
                    Text(rollingTail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onValueChange(of: active) { thinking in
            if !thinking && !userToggled {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.90)) {
                    expanded = false
                }
            }
        }
        .onValueChange(of: streaming) { live in
            if !live && !userToggled {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.90)) {
                    expanded = false
                }
            }
        }
    }

    private func streamRail<C: View>(@ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.primary.opacity(0.14))
                .frame(width: 2)
                .padding(.leading, 11)
            content()
        }
    }
}

// MARK: - dsh-Go ToolRow (Compact 32pt Row + Monospaced Command Well)

private struct DSHToolRow: View {
    let tool: PhoneItem
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false
    @State private var userToggled = false

    private var iconAndTint: (String, Color) {
        let name = (tool.toolName ?? tool.name).lowercased()
        if tool.group == "error" { return ("exclamationmark.triangle.fill", Color(uiColor: .systemRed)) }
        if name.contains("bash") || name.contains("pwsh") || name.contains("shell") || name.contains("终端") {
            return ("terminal", Color(red: 0.30, green: 0.42, blue: 1.0))
        }
        if name.contains("edit") || name.contains("write") || name.contains("编辑") || name.contains("写入") {
            return ("pencil", Color(red: 0.85, green: 0.56, blue: 0.16))
        }
        if name.contains("read") || name.contains("读取") {
            return ("doc.text", Color(red: 0.24, green: 0.64, blue: 0.58))
        }
        if name.contains("grep") || name.contains("find") || name.contains("search") || name.contains("搜索") {
            return ("magnifyingglass", Color(red: 0.58, green: 0.44, blue: 0.82))
        }
        if name.contains("web") || name.contains("fetch") || name.contains("联网") {
            return ("globe", Color(red: 0.22, green: 0.58, blue: 0.84))
        }
        return ("wrench.and.screwdriver", Color.secondary)
    }

    private var summaryText: String {
        if let args = tool.args, !args.isEmpty { return args }
        if let desc = tool.description, !desc.isEmpty { return desc }
        return ""
    }

    private var fullDetail: String {
        let parts = [tool.description, tool.args, tool.result].compactMap { $0 }.filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: "\n\n") }
        return tool.detail ?? ""
    }

    var body: some View {
        let pair = iconAndTint
        VStack(alignment: .leading, spacing: 6) {
            Button {
                RippleHaptic.selection()
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(pair.1.opacity(scheme == .dark ? 0.18 : 0.11))
                            .frame(width: 24, height: 24)
                        Image(systemName: pair.0)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(pair.1)
                    }

                    Text(tool.name)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !summaryText.isEmpty {
                        Text("·")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                        Text(summaryText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(tool.group == "error" ? Color(uiColor: .systemRed) : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    if tool.busy == true {
                        ProgressView().controlSize(.mini)
                    } else if tool.group == "error" {
                        Text("失败")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .systemRed))
                    } else if let elapsed = tool.elapsed, !elapsed.isEmpty {
                        Text(elapsed)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(RippleInk.done.opacity(0.85))
                    }

                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(RipplePress())

            if expanded && !fullDetail.isEmpty {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(tool.toolName ?? "执行详情")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        RippleCopyButton(text: fullDetail, compact: true)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 2)
                    .frame(height: 34)
                    Divider().opacity(0.5)
                    ScrollView {
                        Text(fullDetail)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    .frame(maxHeight: 220)
                }
                .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.955), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.6))
                .padding(.leading, 32)
            }
        }
    }
}

// MARK: - dsh-Go TurnProcess Whole-Turn Fold

private struct DSHTurnProcessFold: View {
    let reasoning: String
    let notes: [String]
    let tools: [PhoneItem]
    @State private var open = false

    private var summaryLabel: String {
        var parts = ["已完成"]
        if !tools.isEmpty { parts.append("\(tools.count) 次工具调用") }
        if !notes.isEmpty { parts.append("\(notes.count) 条过程说明") }
        if !reasoning.isEmpty && tools.isEmpty { parts.append("含深度思考") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                RippleHaptic.selection()
                withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) { open.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                    Text(summaryLabel)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(RipplePress())

            if open {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 2)
                        .padding(.leading, 11)
                    VStack(alignment: .leading, spacing: 8) {
                        if !reasoning.isEmpty {
                            DSHThinkingPill(reasoning: reasoning, active: false, streaming: false)
                        }
                        ForEach(notes.indices, id: \.self) { i in
                            Text(notes[i])
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(tools, id: \.stableId) { tool in
                            DSHToolRow(tool: tool)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - dsh-Go Inline ApprovalCard (1px Amber Hairline + Command Well + Equal-Width Buttons)

private struct DSHApprovalCard: View {
    let item: PhoneItem
    let busy: Bool
    let onDecision: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    private var heading: String {
        let name = (item.toolName ?? item.name).lowercased()
        if name.contains("bash") || name.contains("pwsh") || name.contains("终端") { return "允许运行这条命令？" }
        if name.contains("write") || name.contains("写入") { return "允许写入此文件？" }
        if name.contains("edit") || name.contains("编辑") { return "允许修改此文件？" }
        if name.contains("web_fetch") || name.contains("抓取") { return "允许访问此网页？" }
        return "允许执行 \(item.name)？"
    }

    private var commandText: String {
        let cmd = item.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cmd.isEmpty { return cmd }
        return item.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var isShellCommand: Bool {
        let name = (item.toolName ?? item.name).lowercased()
        return name.contains("bash") || name.contains("pwsh") || name.contains("终端")
    }

    var body: some View {
        PhoneChatCard(icon: "checkmark.shield.fill", title: heading, tone: .attention, titleMaxLines: 2) {
            VStack(alignment: .leading, spacing: 10) {
                if let reason = item.reason, !reason.isEmpty, reason != commandText {
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                if !commandText.isEmpty {
                    let wellShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                    ScrollView {
                        HStack(alignment: .top, spacing: 4) {
                            if isShellCommand {
                                Text("$")
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(commandText)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    }
                    .frame(maxHeight: 140)
                    .background(scheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.045), in: wellShape)
                    .overlay(wellShape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.6))
                }

                HStack(spacing: 12) {
                    Button {
                        RippleHaptic.warning()
                        onDecision("reject")
                    } label: {
                        Text("拒绝")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.24), lineWidth: 1)
                            )
                    }
                    .buttonStyle(RipplePress())
                    .disabled(busy)

                    Button {
                        RippleHaptic.success()
                        onDecision("once")
                    } label: {
                        Text("允许本次")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color(red: 0.30, green: 0.42, blue: 1.0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(RipplePress())
                    .disabled(busy)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }
}

// MARK: - dsh-Go Deliverables / Changed Files Card

private struct DSHDeliverablesCard: View {
    let files: [PhoneItem]
    let onTap: (PhoneItem) -> Void

    var body: some View {
        PhoneChatCard(icon: "doc.on.doc", title: "关联文件（\(files.count)）", tone: .neutral) {
            VStack(spacing: 0) {
                ForEach(files, id: \.stableId) { file in
                    Button {
                        RippleHaptic.light()
                        onTap(file)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let detail = file.detail, !detail.isEmpty {
                                    Text(detail)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RipplePress())
                }
            }
            .padding(.bottom, 6)
        }
    }
}
