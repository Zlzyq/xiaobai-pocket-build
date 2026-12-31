import Defaults
import SwiftUI
import WebKit

private struct RippleWorkspaceItem: Decodable, Identifiable, Equatable {
    let workspaceId: String
    let title: String?
    let path: String
    var id: String { workspaceId }
}

private struct RippleWorkspaceListResponse: Decodable {
    let ok: Bool?
    let preferredWorkspaceId: String?
    let preferredWorkspacePath: String?
    let workspaces: [RippleWorkspaceItem]?
    let message: String?
}

private struct RippleFolderEntry: Decodable, Identifiable {
    let name: String
    let path: String
    var id: String { path }
}

private struct RippleFolderListing: Decodable {
    let path: String?
    let crumbs: [RippleFolderEntry]?
    let entries: [RippleFolderEntry]?
    let message: String?
}

/// Native DSH working directory (`cwd`) switcher and PC folder browser.
/// Lets the user browse any safe local directory on the PC, register it as a DSH
/// workspace (`POST /api/dsh/workspaces`), and optionally open a fresh session inside it.
struct RippleDSHWorkspacePicker: View {
    let serverOrigin: String
    var currentWorkspaceTitle: String = ""
    var onCreatedSession: ((_ workspaceId: String, _ path: String, _ createNewSession: Bool) -> Void)? = nil

    @Default(.preferredDSHWorkspaceID) private var preferredID
    @Default(.preferredDSHWorkspacePath) private var preferredPath

    @State private var workspaces: [RippleWorkspaceItem] = []
    @State private var currentPath = ""
    @State private var crumbs: [RippleFolderEntry] = []
    @State private var entries: [RippleFolderEntry] = []
    @State private var loading = false
    @State private var busy = false
    @State private var status = ""
    @State private var error = ""

    var body: some View {
        List {
            if !preferredPath.isEmpty || !currentWorkspaceTitle.isEmpty {
                Section("当前工作目录") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preferredPath.isEmpty ? currentWorkspaceTitle : preferredPath)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                        Text("切换工作目录后，点击「在此目录新建对话」即可让新会话的初始 cwd 落在该目录；已开始的旧会话不能原地变更 cwd。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !preferredID.isEmpty {
                            Button {
                                RippleHaptic.light()
                                onCreatedSession?(preferredID, preferredPath, true)
                            } label: {
                                Label("在此目录新建对话", systemImage: "square.and.pencil")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .padding(.top, 4)
                        }
                    }
                }
            }

            if !status.isEmpty {
                Section {
                    Label(status, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(RippleInk.done)
                }
            }

            if !error.isEmpty {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(RippleInk.warning)
                    Button("重试") {
                        Task { await loadAll(path: currentPath) }
                    }
                }
            }

            if !workspaces.isEmpty {
                Section("已有电脑工作区") {
                    ForEach(workspaces) { ws in
                        let selected = ws.workspaceId == preferredID ||
                            (!preferredPath.isEmpty && ws.path.caseInsensitiveCompare(preferredPath) == .orderedSame)
                        Button {
                            selectWorkspace(ws)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected ? "folder.fill.badge.gearshape" : "folder.fill")
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ws.title?.isEmpty == false ? (ws.title ?? ws.path) : ws.path)
                                        .font(.subheadline.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(ws.path)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 6)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section {
                if !currentPath.isEmpty {
                    Button {
                        Task { await addAndSelect(path: currentPath) }
                    } label: {
                        HStack {
                            Label(busy ? "正在切换…" : "添加当前文件夹为工作区并切换", systemImage: "folder.badge.plus")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(busy)
                }

                if !crumbs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Button("根目录") { Task { await loadDirectories(path: "") } }
                                .font(.caption.weight(.medium))
                            ForEach(crumbs) { crumb in
                                Text("/").font(.caption).foregroundStyle(.tertiary)
                                Button(crumb.name) { Task { await loadDirectories(path: crumb.path) } }
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                if loading && entries.isEmpty {
                    ProgressView("正在浏览电脑磁盘…")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                } else if entries.isEmpty {
                    Text(currentPath.isEmpty ? "没有读取到磁盘目录，请检查电脑连接。" : "此文件夹下没有可选的子文件夹。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entries) { entry in
                        Button {
                            Task { await loadDirectories(path: entry.path) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder")
                                    .foregroundStyle(.secondary)
                                Text(entry.name)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            } header: {
                Text("浏览电脑文件夹")
            } footer: {
                Text("支持浏览电脑磁盘（自动屏蔽系统关键目录与凭据文件）。选定具体项目文件夹后点击「添加当前文件夹为工作区并切换」。")
            }
        }
        .navigationTitle("DSH 工作目录")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadAll(path: "") }
        .refreshable { await loadAll(path: currentPath) }
    }

    private func selectWorkspace(_ ws: RippleWorkspaceItem) {
        preferredID = ws.workspaceId
        preferredPath = ws.path
        status = "已记住默认工作目录：\(ws.path)"
        error = ""
        RippleHaptic.success()
        Task { await persistPreferredToServer(id: ws.workspaceId, path: ws.path) }
        onCreatedSession?(ws.workspaceId, ws.path, false)
    }

    private func persistPreferredToServer(id: String, path: String) async {
        guard let url = endpoint("/api/settings"),
              let req = await makeRequest(
                url: url,
                method: "PUT",
                body: ["dshDefaultWorkspaceId": id, "dshDefaultWorkspacePath": path]
              ) else { return }
        _ = try? await perform(req)
    }

    private func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL? {
        guard let origin = URL(string: serverOrigin),
              let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = origin.host, !host.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = origin.port
        comps.path = path
        if !query.isEmpty { comps.queryItems = query }
        return comps.url
    }

    private func makeRequest(url: URL, method: String = "GET", body: [String: Any]? = nil) async -> URLRequest? {
        guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased() else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = method
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
                    continuation.resume(returning: list)
                }
            }
        }
        let allowed = cookies.filter {
            ["pa_session", "pa_device"].contains($0.name) && $0.path == "/" &&
            $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == host &&
            (!$0.isSecure || scheme == "https")
        }
        for (k, v) in HTTPCookie.requestHeaderFields(with: allowed) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private func perform(_ req: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let client = URLSession(configuration: config, delegate: DirectDownload(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        return try await client.data(for: req)
    }

    private func loadAll(path: String) async {
        await loadWorkspaces()
        await loadDirectories(path: path)
    }

    private func loadWorkspaces() async {
        guard let url = endpoint("/api/dsh/workspaces"),
              let req = await makeRequest(url: url) else {
            error = "当前未连接到电脑服务"
            return
        }
        do {
            let (data, _) = try await perform(req)
            let decoded = try JSONDecoder().decode(RippleWorkspaceListResponse.self, from: data)
            let list = decoded.workspaces ?? []
            workspaces = list
            // Keep local preferred workspace ID in sync if DSH rotated IDs or server holds a saved choice.
            if let byId = list.first(where: { $0.workspaceId == preferredID }) {
                if preferredPath != byId.path { preferredPath = byId.path }
            } else if !preferredPath.isEmpty,
                      let byPath = list.first(where: { $0.path.caseInsensitiveCompare(preferredPath) == .orderedSame }) {
                preferredID = byPath.workspaceId
                preferredPath = byPath.path
            } else if preferredID.isEmpty,
                      let serverId = decoded.preferredWorkspaceId, !serverId.isEmpty,
                      let serverMatch = list.first(where: { $0.workspaceId == serverId }) {
                preferredID = serverMatch.workspaceId
                preferredPath = serverMatch.path
            }
        } catch {
            self.error = "未能读取电脑工作区列表"
        }
    }

    private func loadDirectories(path: String) async {
        loading = true
        defer { loading = false }
        var query = [URLQueryItem(name: "all", value: "1")]
        if !path.isEmpty { query.append(URLQueryItem(name: "path", value: path)) }
        guard let url = endpoint("/api/dsh/directories", query: query),
              let req = await makeRequest(url: url) else {
            error = "当前未连接到电脑服务"
            return
        }
        do {
            let (data, response) = try await perform(req)
            let decoded = try JSONDecoder().decode(RippleFolderListing.self, from: data)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                error = decoded.message ?? "无权访问该目录"
                return
            }
            error = ""
            currentPath = decoded.path ?? path
            crumbs = decoded.crumbs ?? []
            entries = decoded.entries ?? []
        } catch {
            self.error = "读取电脑文件夹失败，请检查连接后重试"
        }
    }

    private func addAndSelect(path: String) async {
        busy = true
        status = ""
        error = ""
        defer { busy = false }
        guard let url = endpoint("/api/dsh/workspaces"),
              let req = await makeRequest(url: url, method: "POST", body: ["path": path]) else {
            error = "当前未连接到电脑服务"
            return
        }
        do {
            let (data, response) = try await perform(req)
            let decoded = try JSONDecoder().decode(RippleWorkspaceListResponse.self, from: data)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                error = decoded.message ?? "无法添加该目录为工作区"
                return
            }
            let list = decoded.workspaces ?? []
            workspaces = list
            if let matched = list.first(where: { $0.path.caseInsensitiveCompare(path) == .orderedSame }) ?? list.first {
                selectWorkspace(matched)
            } else {
                preferredPath = path
                status = "已添加工作区：\(path)"
                RippleHaptic.success()
            }
        } catch {
            self.error = "添加工作区失败，请检查连接后重试"
        }
    }
}
