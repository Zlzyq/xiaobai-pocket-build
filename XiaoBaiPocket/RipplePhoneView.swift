import SwiftUI
import UniformTypeIdentifiers

struct RipplePhoneRoute: Identifiable {
    let id = UUID()
    let kind: String
    let target: String
}

private struct PhoneItem: Decodable, Equatable {
    var id, title, detail, art, url, group: String?
    var busy: Bool?
    var name: String { title ?? "" }
    var link: URL? {
        guard let url, let u = URL(string: url),
              ["http","https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil,
              u.user == nil, u.password == nil else { return nil }
        return u
    }
}

private struct PhoneLine: Decodable, Identifiable, Equatable {
    let id, role, text: String
    var title, detail: String?
    var notes: [String]?
    var sources, tools: [PhoneItem]?
    var busy: Bool?
    var version, versions: Int?
}

private struct PhonePage: Decodable {
    var page, title, id, subtitle, detail, notice, draft, memory, art, error: String?
    var ready, busy, canStop, hasMore: Bool?
    var die: Int?
    var stats, choices: [String]?
    var lines: [PhoneLine]?
    var rows, approvals, skills: [PhoneItem]?
    var items: [PhoneItem] { rows ?? [] }
    var messages: [PhoneLine] { lines ?? [] }
    var running: Bool { busy == true }
    var scope: String { (page ?? "") + "/" + (id ?? "") }
}

@MainActor private final class PhoneModel: ObservableObject {
    @Published var data = PhonePage()
    @Published var draft = ""
    @Published var failure = ""
    @Published var waiting = false
    @Published var jump = 0
    @Published var rollCount = 0
    let route: RipplePhoneRoute
    private let scene: RippleScene
    private var drafts = [String:String]()
    private var limit = 40
    private var serial = 0
    private var ended = false
    private var foreground = true

    init(_ scene: RippleScene, _ route: RipplePhoneRoute) {
        self.scene = scene
        self.route = route
    }

    func action(_ op: String, key: String = "", option: String = "", text: String = "") {
        guard !ended, !waiting else { return }
        waiting = true
        Task { await run(op, key: key, option: option, text: text) }
    }

    func observe() async {
        waiting = true
        await run("begin", key: route.target)
        while !Task.isCancelled && !ended {
            let live = data.running || data.ready == false
            do { try await Task.sleep(nanoseconds: live ? 180_000_000 : 850_000_000) } catch { return }
            guard foreground, !waiting, data.page != nil else { continue }
            // Idle views do not cross the JS bridge or request anything on the network.
            if live || (route.kind == "remote" && data.page == "chat") {
                await run("poll")
            }
        }
    }

    func setActive(_ value: Bool) {
        foreground = value
        if value && data.page == "chat" { action("resume") }
    }

    func close() {
        guard !ended else { return }
        ended = true
        serial += 1
        let p = ["op":"close", "owner":route.id.uuidString, "kind":route.kind]
        Task { [scene] in _ = try? await scene.requestPhone(p) }
    }

    private func run(_ op: String, key: String = "", option: String = "", text: String = "") async {
        serial += 1
        let ticket = serial
        let quiet = op == "poll"
        if !quiet { failure = "" }
        defer { if !quiet && ticket == serial { waiting = false } }
        let nextLimit = op == "more" ? limit + 40 : (["home","open","create","story"].contains(op) ? 40 : limit)
        let request: [String:Any] = [
            "kind":route.kind, "owner":route.id.uuidString, "op":op,
            "id":data.id ?? "", "key":key, "option":option, "text":text,
            "ticket":UUID().uuidString, "limit":nextLimit
        ]
        do {
            let result = try await scene.requestPhone(request)
            guard !result.isEmpty, !ended, serial == ticket else { return }
            let next = try await Task.detached(priority: .userInitiated) {
                try JSONDecoder().decode(PhonePage.self, from: Data(result.utf8))
            }.value
            guard !ended, serial == ticket else { return }
            if let message = next.error { failure = message; return }
            guard next.page != nil else { throw URLError(.cannotParseResponse) }
            if (op == "send" || (op == "create" && route.kind == "research")) && draft == text { draft = "" }
            let changed = next.scope != data.scope
            if changed {
                drafts[data.scope] = draft
                draft = drafts[next.scope] ?? next.draft ?? ""
            } else if data.running && !next.running && draft.isEmpty && next.notice != nil {
                draft = next.draft ?? ""
            }
            limit = nextLimit
            data = next
            if (changed || op == "send") && next.page == "chat" { jump += 1 }
            if op == "roll" { rollCount += 1; RippleHaptic.medium() }
            if ["save","restore","import"].contains(op) { RippleHaptic.success() }
        } catch is CancellationError { }
        catch {
            if ticket == serial && !ended && !quiet {
                failure = "连接中断，请刷新并核对记录。操作不会自动重发。"
            }
        }
    }
}

private enum PhoneSheet: String, Identifiable {
    case character, roll, sources, memory, world, workspaces, approvals
    var id: String { rawValue }
}

// Artwork is restricted to existing public assets or locally imported card previews.
private struct PhoneArt: View {
    let path: String?
    let origin: String?
    let name: String
    @State private var preview: UIImage?
    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemFill)
            Text(String(name.prefix(1))).font(.title2.weight(.medium)).foregroundStyle(.secondary)
            if let preview { Image(uiImage: preview).resizable().scaledToFill() }
            else if let path, path.hasPrefix("/materials/") || path.hasPrefix("/tavern/"),
                    let origin, let url = URL(string: origin + path), url.scheme == "https" {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
        }.clipped().task(id: path) {
            preview = nil
            guard let path, path.hasPrefix("data:image/"), let comma = path.firstIndex(of: ",") else { return }
            let bytes = await Task.detached { Data(base64Encoded: String(path[path.index(after: comma)...])) }.value
            if !Task.isCancelled, let bytes { preview = UIImage(data: bytes, scale: 2) }
        }
    }
}

@MainActor struct RipplePhoneView: View {
    @ObservedObject private var scene: RippleScene
    @StateObject private var model: PhoneModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var panel: PhoneSheet?
    @State private var sources: [PhoneItem] = []
    @State private var query = ""
    @State private var memory = ""
    @State private var idea = ""
    @State private var hero = ""
    @State private var importCard = false
    @State private var greeting = 0
    @State private var style = "do"
    @State private var depth = "deep"
    @State private var dc = 12
    @State private var check = "insight"
    @State private var followsEnd = true
    @FocusState private var composing: Bool

    init(scene: RippleScene, route: RipplePhoneRoute) {
        self.scene = scene
        _model = StateObject(wrappedValue: PhoneModel(scene, route))
    }
    private var kind: String { model.route.kind }
    private var d: PhonePage { model.data }
    private var home: Bool { d.page == "home" }
    private var chat: Bool { d.page == "chat" }
    private var accent: Color { scene.meta?.tint ?? .primary }
    private var origin: String? { scene.meta?.serverOrigin }

    var body: some View {
        NavigationStack {
            Group {
                if d.page == nil && model.failure.isEmpty { ProgressView("正在连接") }
                else if chat { transcript }
                else if d.page == "card" { character }
                else if home { library }
                else { Color.clear }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RippleInk.canvas.ignoresSafeArea())
            .navigationTitle(d.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .rippleSafeAreaBar(edge: .bottom) { dock }
            .overlay(alignment: .top) {
                if model.waiting && d.page != nil { ProgressView().padding(10).rippleGlassCircle() }
            }
        }
        .tint(accent)
        .sheet(item: $panel) { sheet in sheetBody(sheet) }
        .fileImporter(isPresented: $importCard, allowedContentTypes: [.png,.json]) { result in
            guard case let .success(url) = result else { return }
            Task {
                do {
                    let encoded = try await Task.detached { () throws -> String in
                        let scope = url.startAccessingSecurityScopedResource()
                        defer { if scope { url.stopAccessingSecurityScopedResource() } }
                        let input = try FileHandle(forReadingFrom: url)
                        defer { try? input.close() }
                        guard let bytes = try input.read(upToCount: 16_777_217), bytes.count <= 16_777_216
                        else { throw URLError(.dataLengthExceedsMaximum) }
                        return bytes.base64EncodedString()
                    }.value
                    model.action("import", option: url.pathExtension.lowercased(), text: encoded)
                } catch { model.failure = "请选用不超过 16 MB 的 PNG 或 JSON 人物卡" }
            }
        }
        .task { await model.observe() }
        .onValueChange(of: phase) { model.setActive($0 == .active) }
        .onValueChange(of: d.scope) { _ in
            composing = false
            followsEnd = true
            greeting = 0
            query = ""
        }
        .onValueChange(of:scene.meta?.phoneModes) { modes in
            if kind == "remote" && modes?.contains("remote") != true { scene.phone = nil }
        }
        .onDisappear { model.close() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button {
                if home || d.page == nil { scene.phone = nil }
                else { model.action(kind == "tavern" && chat ? "card" : "home") }
            } label: {
                Image(systemName: home || d.page == nil ? "xmark" : "chevron.backward")
            }.accessibilityLabel(home ? "关闭" : "返回")
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(d.title ?? "").font(.headline).lineLimit(1)
                if let subtitle = d.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                }
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            if kind == "remote" {
                Menu {
                    if let meta = scene.meta {
                        ForEach(meta.phoneModes, id:\.self) { val in
                            Button {
                                if val != "remote" {
                                    scene.phone = nil
                                    if val != meta.mode { scene.send("switch", val) }
                                }
                            } label: {
                                Label(["dsh":"连接电脑","life":"生活助手","muse":"Muse","remote":"原生 DSH"][val] ?? val,
                                      systemImage: val == "remote" ? "checkmark" : "circle")
                            }
                        }
                    }
                    Divider()
                    Button("刷新") { model.action(home ? "home" : "resume") }
                } label: { Image(systemName:"network") }.accessibilityLabel("切换模式")
            } else if kind == "rpg" {
                Button { panel = home ? .world : .character } label: {
                    Image(systemName: home ? "plus" : "person.text.rectangle")
                }.accessibilityLabel(home ? "自建世界" : "角色与存档")
            } else if kind == "tavern" && home {
                Button { importCard = true } label: { Image(systemName:"square.and.arrow.down") }
                    .accessibilityLabel("导入人物卡")
            } else if kind == "tavern" && chat {
                Button { memory = d.memory ?? ""; panel = .memory } label: {
                    Image(systemName:"book")
                }.accessibilityLabel("故事记忆与风格")
            } else if kind == "research" && chat {
                ShareLink(item: d.messages.map { ($0.title ?? "") + "\n\n" + $0.text }.joined(separator:"\n\n"))
            }
        }
    }

    @ViewBuilder private var library: some View {
        if kind == "tavern" {
            let filtered = d.items.filter { query.isEmpty || ($0.name + ($0.detail ?? "")).localizedCaseInsensitiveContains(query) }
            List {
                ForEach(["recent","library"], id:\.self) { group in
                    let rows = filtered.filter { $0.group == group }
                    if !rows.isEmpty {
                        Section(group == "recent" ? "最近聊天" : "人物卡") {
                            ForEach(rows.indices, id:\.self) { i in
                                Button { model.action("open", key: rows[i].id ?? "") } label: {
                                    HStack(spacing: 14) {
                                        PhoneArt(path: rows[i].art, origin: origin, name: rows[i].name)
                                            .frame(width: 56, height: 56).clipShape(Circle())
                                        summary(rows[i])
                                    }.padding(.vertical, 5)
                                }.buttonStyle(RipplePress())
                            }
                        }
                    }
                }
                if filtered.isEmpty { Text("没有匹配的角色").foregroundStyle(.secondary) }
            }.listStyle(.plain).searchable(text:$query, prompt:"搜索人物卡")
                .scrollDismissesKeyboard(.interactively)
        } else if kind == "rpg" {
            ScrollView {
                LazyVStack(alignment:.leading, spacing:18) {
                    let recent = d.items.filter { $0.group != "world" }
                    if !recent.isEmpty {
                        Text("继续冒险").font(.title2.bold())
                        ForEach(recent.indices, id:\.self) { i in
                            Button { model.action("open", key: recent[i].id ?? "") } label: {
                                HStack(spacing:14) {
                                    PhoneArt(path:recent[i].art, origin:origin, name:recent[i].name)
                                        .frame(width:78, height:58).clipShape(RoundedRectangle(cornerRadius:12))
                                    summary(recent[i])
                                    Image(systemName:"play.fill").foregroundStyle(.secondary)
                                }
                            }.buttonStyle(RipplePress())
                        }
                    }
                    Text("选择世界").font(.title2.bold())
                    let worlds = d.items.filter { $0.group == "world" }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:typeSize.isAccessibilitySize ? 250 : 145),spacing:14)],spacing:22) {
                        ForEach(worlds.indices, id:\.self) { i in
                            let w = worlds[i]
                            Button { model.action("create",key:w.id ?? "") } label: {
                                VStack(alignment:.leading,spacing:8) {
                                    Color.clear.aspectRatio(1.36, contentMode:.fit)
                                        .overlay { PhoneArt(path:w.art,origin:origin,name:w.name) }
                                        .clipShape(RoundedRectangle(cornerRadius:18, style:.continuous))
                                    summary(w)
                                }
                            }.buttonStyle(RipplePress())
                        }
                    }
                    Button { panel = .world } label: {
                        Label("自建世界",systemImage:"plus").frame(maxWidth:.infinity,minHeight:48).rippleGlassCapsule()
                    }.buttonStyle(RipplePress())
                }.padding(18)
            }.rippleScrollEdge()
        } else {
            List {
                if kind == "remote" {
                    Section {
                        Button { panel = .workspaces } label: {
                            Label("新建电脑对话", systemImage:"square.and.pencil").font(.headline)
                                .frame(maxWidth:.infinity,minHeight:46).rippleGlassCapsule()
                        }.buttonStyle(RipplePress()).listRowSeparator(.hidden)
                    } footer: {
                        Text("通过当前 HTTPS 连接访问电脑上的 DSH。")
                    }
                }
                let rows = d.items.filter { $0.group != "workspace" }
                if !rows.isEmpty {
                    Section(kind == "remote" ? "工作区对话" : "最近调研") {
                        ForEach(rows.indices,id:\.self) { i in
                            Button { model.action("open", key:rows[i].id ?? "") } label: {
                                HStack(spacing:14) {
                                    Image(systemName:kind == "remote" ? "terminal" : "doc.text").foregroundStyle(.secondary)
                                    summary(rows[i])
                                    Image(systemName:"chevron.forward").font(.caption).foregroundStyle(.tertiary)
                                }.padding(.vertical,6)
                            }.buttonStyle(RipplePress())
                        }
                    }
                } else if kind == "research" {
                    VStack(spacing:14) {
                        Image(systemName:"doc.text.magnifyingglass").font(.largeTitle)
                        Text("想研究什么？").font(.title2.bold())
                    }.frame(maxWidth:.infinity).padding(.top,90).listRowSeparator(.hidden)
                }
            }.listStyle(.plain)
                .scrollDismissesKeyboard(.interactively)
                .refreshable { model.action("home") }
        }
    }

    private func summary(_ row: PhoneItem) -> some View {
        HStack {
            VStack(alignment:.leading,spacing:5) {
                Text(row.name).font(.headline).foregroundStyle(.primary).lineLimit(2)
                if let detail = row.detail, !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }.multilineTextAlignment(.leading)
            Spacer(minLength:0)
            if row.busy == true { ProgressView().controlSize(.small) }
        }.contentShape(Rectangle())
    }

    private var character: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:20) {
                VStack(spacing:12) {
                    PhoneArt(path:d.art,origin:origin,name:d.title ?? "").frame(width:96,height:96).clipShape(Circle())
                    Text(d.title ?? "").font(.title2.bold())
                }.frame(maxWidth:.infinity)
                if !d.items.isEmpty {
                    Text("继续故事").font(.headline)
                    ForEach(d.items.indices,id:\.self) { i in
                        let row = d.items[i]
                        Button { model.action("story",key:row.id ?? "") } label: { summary(row) }
                            .buttonStyle(RipplePress())
                        Divider()
                    }
                }
                DisclosureGroup("人物设定") {
                    Text(d.detail ?? "").font(.body).lineSpacing(6).padding(.vertical,8).textSelection(.enabled)
                }
                if let choices = d.choices, !choices.isEmpty {
                    Text("选择开场").font(.headline)
                    ForEach(choices.indices, id:\.self) { i in
                        Button { greeting = i; RippleHaptic.selection() } label: {
                            HStack(alignment:.top) {
                                Image(systemName:greeting == i ? "checkmark.circle.fill" : "circle")
                                Text(choices[i]).multilineTextAlignment(.leading).lineLimit(greeting == i ? nil : 3)
                            }.contentShape(Rectangle())
                        }.buttonStyle(RipplePress())
                    }
                }
            }.padding(20)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:20) {
                    if d.hasMore == true {
                        Button("查看更早记录") { followsEnd = false; model.action("more") }
                            .frame(maxWidth:.infinity,minHeight:44)
                    }
                    ForEach(d.messages) { line in
                        message(line, last: line.id == d.messages.last?.id)
                    }
                    if !d.running, let choices = d.choices, !choices.isEmpty {
                        Text(kind == "research" ? "相关问题" : "下一步").font(.headline)
                        ForEach(choices.indices,id:\.self) { i in
                            Button {
                                if model.draft.isEmpty { model.draft = choices[i] }
                                else { model.draft += " " + choices[i] }
                                composing = true
                            } label: {
                                HStack {
                                    Text(choices[i]).multilineTextAlignment(.leading)
                                    Spacer()
                                    Image(systemName:"arrow.up.left").foregroundStyle(.secondary)
                                }.frame(minHeight:44).contentShape(Rectangle())
                            }.buttonStyle(RipplePress())
                            Divider()
                        }
                    }
                    Color.clear.frame(height:1).id("bottom")
                }.padding(.horizontal,19).padding(.vertical,16)
            }
            .rippleScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance:12).onChanged { value in
                if abs(value.translation.height) > abs(value.translation.width) { followsEnd = false }
            })
            .overlay(alignment:.bottomTrailing) {
                if !followsEnd {
                    Button { followsEnd = true; proxy.scrollTo("bottom", anchor:.bottom) } label: {
                        Image(systemName:"arrow.down").frame(width:44,height:44).rippleGlassCircle()
                    }.accessibilityLabel("回到最新消息").padding(12)
                }
            }
            .onAppear {
                DispatchQueue.main.async {
                    if kind == "research" {
                        if let tail = d.messages.last { proxy.scrollTo(tail.id,anchor:.top) }
                    } else { proxy.scrollTo("bottom",anchor:.bottom) }
                }
            }
            .onValueChange(of:model.jump) { _ in
                followsEnd = true
                if kind == "research" {
                    if let tail = d.messages.last { proxy.scrollTo(tail.id, anchor:.top) }
                } else { proxy.scrollTo("bottom",anchor:.bottom) }
            }
            .onValueChange(of:d.messages.last?.text.count) { _ in
                if followsEnd && kind != "research" { proxy.scrollTo("bottom",anchor:.bottom) }
            }
            .onValueChange(of:d.messages.last?.id) { _ in
                if followsEnd && kind != "research" { proxy.scrollTo("bottom",anchor:.bottom) }
            }
        }
        .rippleSafeAreaBar(edge:.top) {
            if kind == "rpg", let stats = d.stats {
                Button { panel = .character } label: {
                    ViewThatFits(in:.horizontal) {
                        Text(stats.joined(separator:"   ")).lineLimit(1).fixedSize()
                        Label(stats.first ?? "角色",systemImage:"heart")
                    }.font(.footnote.weight(.medium)).monospacedDigit()
                        .frame(maxWidth:.infinity,minHeight:44)
                }.background(.bar).accessibilityLabel("角色状态，" + stats.joined(separator:"，"))
            }
        }
    }

    @ViewBuilder private func message(_ m: PhoneLine, last: Bool) -> some View {
        if m.role == "report" {
            VStack(alignment:.leading,spacing:14) {
                Text(m.title ?? "").font(.title2.bold()).textSelection(.enabled)
                if let links = m.sources, !links.isEmpty {
                    Button {
                        sources = links
                        panel = .sources
                    } label: {
                        Label("查看 \(links.count) 个来源",systemImage:"link")
                            .font(.subheadline.weight(.medium)).padding(.horizontal,14)
                            .frame(minHeight:44).rippleGlassCapsule()
                    }.buttonStyle(RipplePress())
                }
                if let notes = m.notes, !notes.isEmpty {
                    DisclosureGroup(m.busy == true ? "正在检索" : "调研过程") {
                        ForEach(notes.indices,id:\.self) { i in
                            Text(notes[i]).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4)
                        }
                    }.font(.subheadline).foregroundStyle(.secondary)
                }
                if let detail = m.detail, !detail.isEmpty { Text(detail).foregroundStyle(.secondary) }
                answer(m)
                if last && !d.running {
                    HStack(spacing:24) {
                        ShareLink(item:m.text) { Image(systemName:"square.and.arrow.up") }
                        Button { model.action("retry") } label: { Image(systemName:"arrow.clockwise") }
                            .accessibilityLabel("重新调研")
                    }.frame(minHeight:44).foregroundStyle(.secondary)
                }
            }
        } else if m.role == "user" {
            if kind == "rpg" {
                Label(m.text, systemImage:"chevron.right").font(.body.weight(.medium))
                    .foregroundStyle(.secondary).textSelection(.enabled)
                if let detail = m.detail, !detail.isEmpty { Text(detail).font(.caption.monospacedDigit()) }
            } else {
                Text(m.text).textSelection(.enabled).padding(.horizontal,16).padding(.vertical,11)
                    .background(RippleInk.summaryFill,in:RoundedRectangle(cornerRadius:21,style:.continuous))
                    .frame(maxWidth:.infinity,alignment:.trailing).padding(.leading,40)
            }
        } else {
            VStack(alignment:.leading,spacing:10) {
                if kind == "tavern" { Text(d.title ?? "").font(.subheadline.bold()).foregroundStyle(.secondary) }
                if let tools = m.tools {
                    ForEach(tools.indices,id:\.self) { i in
                        let t = tools[i]
                        DisclosureGroup {
                            Text(t.detail ?? "").font(.system(.footnote,design:.monospaced))
                                .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                        } label: {
                            Label(t.name, systemImage:t.busy == true ? "hourglass" :
                                    (t.group == "error" ? "exclamationmark.circle" : "checkmark.circle"))
                                .font(.subheadline.weight(.medium))
                        }.padding(14).background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:16))
                    }
                }
                if kind == "rpg" {
                    Text(m.text).font(.system(.body,design:.serif)).lineSpacing(7).textSelection(.enabled)
                    if m.busy == true && m.text.isEmpty { ProgressView("主持人正在回应") }
                    if let detail = m.detail, !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                } else { answer(m) }
                if kind == "tavern", last, !d.running {
                    HStack(spacing:0) {
                        Button { swipe("left") } label: { Image(systemName:"chevron.left").frame(width:44,height:44) }
                            .disabled((m.version ?? 1) == 1).accessibilityLabel("上一条回复")
                        Text("\(m.version ?? 1) / \(m.versions ?? 1)").font(.caption.monospacedDigit())
                        Button { swipe("right") } label: { Image(systemName:"chevron.right").frame(width:44,height:44) }
                            .accessibilityLabel("下一条回复或重新生成")
                        Spacer()
                        Button("续写") { model.action("continue") }.frame(minHeight:44)
                    }.font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance:32).onEnded { v in
                guard kind == "tavern", last, !d.running, abs(v.translation.width) > 2 * abs(v.translation.height) else { return }
                swipe(v.translation.width < 0 ? "right" : "left")
            })
            .contextMenu {
                Button { UIPasteboard.general.string = m.text } label: { Label("复制",systemImage:"doc.on.doc") }
                if kind == "tavern" && !d.running {
                    Button("从这里分支") { model.action("branch",key:m.id) }
                }
            }
        }
    }

    @ViewBuilder private func answer(_ m: PhoneLine) -> some View {
        if m.busy == true && m.text.isEmpty { ProgressView().controlSize(.small) }
        else {
            RippleMarkdown(source:m.text, streaming:m.busy == true).equatable()
                .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
        }
    }

    private func swipe(_ direction:String) {
        if !model.waiting { RippleHaptic.selection(); model.action("swipe",option:direction) }
    }

    @ViewBuilder private var dock: some View {
        VStack(spacing:8) {
            if !model.failure.isEmpty || !(d.notice ?? "").isEmpty {
                HStack {
                    Text(model.failure.isEmpty ? d.notice ?? "" : model.failure)
                        .font(.footnote).frame(maxWidth:.infinity,alignment:.leading)
                    Button("刷新") {
                        model.action(d.page == nil ? "begin" : (chat ? "resume" : "home"))
                    }.frame(minHeight:44)
                }.padding(.horizontal,14).rippleSurface(18)
            }
            if let list = d.approvals, !list.isEmpty {
                Button { panel = .approvals } label: {
                    Label("待审批 · " + list[0].name,systemImage:"hand.raised.fill")
                        .frame(maxWidth:.infinity,minHeight:46).rippleGlassCapsule()
                }.buttonStyle(RipplePress())
            }
            if d.page == "card" {
                Button { model.action("create", option:String(greeting)) } label: {
                    Label("开始新故事",systemImage:"bubble.left.and.bubble.right")
                        .frame(maxWidth:.infinity,minHeight:48).rippleGlassCapsule()
                }.buttonStyle(RipplePress())
            } else if chat || (home && kind == "research") {
                if kind == "rpg", let roll = d.detail, !roll.isEmpty {
                    HStack(spacing:12) {
                        RippleCheckDie(value:d.die ?? 1).id(model.rollCount)
                            .frame(width:68,height:68)
                        Text(roll).font(.footnote.weight(.medium)).monospacedDigit()
                        Spacer()
                    }.padding(.horizontal,12).rippleSurface(18)
                }
                composer
            }
        }.padding(.horizontal,14).padding(.bottom,8)
    }

    private var composer: some View {
        VStack(alignment:.leading,spacing:4) {
            if kind == "research" && home {
                Picker("调研深度",selection:$depth) {
                    Text("快速").tag("fast")
                    Text("深度").tag("deep")
                }.pickerStyle(.segmented).padding(.horizontal,8).padding(.top,6)
            }
            HStack(alignment:.bottom,spacing:6) {
                if kind == "rpg" {
                    Menu {
                        Picker("输入方式",selection:$style) {
                            Text("行动").tag("do")
                            Text("说话").tag("say")
                        }
                    } label: {
                        Text(style == "do" ? "行动" : "说话").font(.subheadline.weight(.medium))
                            .frame(minWidth:44,minHeight:44)
                    }
                    Button { composing = false; panel = .roll } label: {
                        Image(systemName:"dice").font(.title3).frame(width:44,height:44)
                    }.disabled(d.running).accessibilityLabel("掷骰检定")
                }
                TextField(placeholder, text:$model.draft,axis:.vertical)
                    .lineLimit(1...6).focused($composing)
                    .padding(.vertical,11).padding(.leading,kind == "rpg" ? 0 : 10)
                    .accessibilityIdentifier("ripple.phone.input")
                if d.running && (kind != "remote" || model.draft.isEmpty) {
                    Button { model.action("stop") } label: {
                        Image(systemName:"stop.circle.fill").font(.system(size:34)).frame(width:44,height:44)
                    }.disabled(d.canStop != true || model.waiting).accessibilityLabel("停止")
                } else {
                    Button { submit() } label: {
                        Image(systemName:"arrow.up.circle.fill").font(.system(size:36)).frame(width:44,height:44)
                    }.disabled(model.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                               model.waiting || d.ready == false)
                        .accessibilityLabel(d.running ? "引导当前任务" : "发送")
                        .accessibilityIdentifier("ripple.phone.send")
                }
            }
        }.padding(6).rippleSurface(27)
    }

    private var placeholder: String {
        switch kind {
        case "research": return home ? "输入调研问题" : "继续追问"
        case "remote": return d.running ? "补充指令" : "给电脑上的 DSH 发消息"
        case "rpg": return style == "do" ? "你要做什么？" : "你想说什么？"
        default: return "发消息"
        }
    }

    private func submit() {
        let option = kind == "rpg" ? style : kind == "research" ? depth : d.running ? "steer" : "queue"
        if home { composing = false }
        RippleHaptic.light()
        model.action(home ? "create" : "send",option:option,text:model.draft)
    }

    private func sheetBody(_ sheet: PhoneSheet) -> some View {
        NavigationStack {
            List {
                switch sheet {
                case .sources:
                    ForEach(sources.indices,id:\.self) { i in
                        if let link = sources[i].link {
                            Link(destination:link) {
                                VStack(alignment:.leading,spacing:6) {
                                    Text((sources[i].id ?? "") + "  " + sources[i].name).font(.headline)
                                    Text(link.host ?? "").foregroundStyle(.secondary).font(.footnote)
                                }.padding(.vertical,6)
                            }
                        }
                    }
                case .approvals:
                    ForEach(d.approvals ?? [],id:\.id) { item in
                        Section(item.name) {
                            Text(item.detail ?? "").font(.system(.body,design:.monospaced)).textSelection(.enabled)
                            Button("仅允许这一次") { choose("approve",item.id,"once") }
                            Button("拒绝",role:.destructive) { choose("approve",item.id,"reject") }
                        }
                    }
                case .workspaces:
                    let spaces = d.items.filter { $0.group == "workspace" }
                    if spaces.isEmpty { Text("请在电脑 DSH 中先打开一个工作区") }
                    ForEach(spaces.indices,id:\.self) { i in
                        Button { choose("create",spaces[i].id) } label: { summary(spaces[i]) }
                    }
                case .character:
                    Button("保存当前章节") { choose("save") }.disabled(d.running)
                    ForEach(["角色","技能","背包","任务","人物","纪事","存档"],id:\.self) { group in
                        let rows = d.items.filter { $0.group == group }
                        if !rows.isEmpty {
                            Section(group == "存档" ? "从快照另开分支" : group) {
                                ForEach(rows.indices,id:\.self) { i in
                                    if group == "存档" {
                                        Button { choose("restore",rows[i].id) } label: { summary(rows[i]) }
                                            .disabled(d.running)
                                    } else {
                                        VStack(alignment:.leading,spacing:5) {
                                            Text(rows[i].name).font(.headline)
                                            if let detail = rows[i].detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                case .memory:
                    Section("本局备忘") {
                        TextField("需要记住的事情",text:$memory,axis:.vertical).lineLimit(3...10)
                        Button("保存备忘") { panel = nil; model.action("memory",text:memory) }
                            .disabled(d.running || memory.count > 4000)
                    }
                    Section("对话风格") {
                        ForEach(d.items.indices,id:\.self) { i in
                            Button { choose("style",d.items[i].id) } label: {
                                HStack {
                                    summary(d.items[i])
                                    if d.items[i].name == d.subtitle { Image(systemName:"checkmark") }
                                }
                            }.disabled(d.running)
                        }
                    }
                case .world:
                    TextField("世界设定",text:$idea,axis:.vertical).lineLimit(3...8)
                    TextField("角色名（选填）",text:$hero)
                    Button("创建世界") {
                        panel = nil
                        model.action("create",key:"custom",option:hero,text:idea)
                    }.disabled(idea.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                case .roll:
                    Picker("难度",selection:$dc) {
                        ForEach([10,12,15,18],id:\.self) { n in Text("DC \(n)").tag(n) }
                    }.pickerStyle(.segmented).disabled(check == "free")
                    ForEach(d.skills ?? [],id:\.id) { row in
                        Button { check = row.id ?? "free" } label: {
                            HStack { summary(row); if row.id == check { Image(systemName:"checkmark") } }
                        }
                    }
                    Button { choose("roll",check,String(dc)) } label: {
                        Label("掷 D20，附到下一次行动",systemImage:"dice")
                    }.disabled(d.running)
                }
            }.navigationTitle(sheetTitle(sheet)).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.confirmationAction) { Button("关闭") { panel = nil } }
                }
        }.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
    }

    private func choose(_ op:String, _ key:String? = nil, _ option:String = "") {
        panel = nil
        model.action(op,key:key ?? "",option:option)
    }
    private func sheetTitle(_ sheet: PhoneSheet) -> String {
        switch sheet {
        case .sources: return "引用来源"
        case .character: return "角色与存档"
        case .roll: return "技能检定"
        case .memory: return "故事设置"
        case .world: return "自建世界"
        case .workspaces: return "选择工作区"
        case .approvals: return "电脑操作审批"
        }
    }
}
