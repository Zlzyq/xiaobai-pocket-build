import SwiftUI
import UIKit

// Measure one launch across retries, keeping only durations in memory.
struct RippleLaunchClock {
    static let pageTimeout: TimeInterval = 8
    static let scriptTimeout: TimeInterval = 12
    private var first: TimeInterval = 0
    private var current: TimeInterval = 0
    private(set) var committed: TimeInterval?
    private(set) var attempts = 0
    var retryDelay: TimeInterval { [0.6, 1.2, 2.4, 4.8, 8][min(max(0, attempts - 1), 4)] }

    mutating func start(at now: TimeInterval) {
        if attempts == 0 { first = now }
        current = now
        committed = nil
        attempts += 1
    }

    mutating func commit(at now: TimeInterval) { committed = now }

    func report(at now: TimeInterval) -> String {
        guard let committed else { return "" }
        func seconds(_ value: TimeInterval) -> String { String(format: "%.2f 秒", max(0, value)) }
        var rows = ["合计 " + seconds(now - first)]
        if attempts > 1 { rows.append("前 \(attempts - 1) 次尝试及等待 " + seconds(current - first)) }
        rows.append("等待首页响应 " + seconds(committed - current))
        rows.append("加载页面与验证登录 " + seconds(now - committed))
        return rows.joined(separator: "\n")
    }
}

/// Runs the regular chat scene locally until the trusted page is ready.
/// Nothing from saved conversations is shown before the server authenticates.
@MainActor final class RippleLaunchEntry: UIView {
    private final class Draft {
        let id = UUID().uuidString
        let mode: String
        var text = ""
        var images: [(id: String, data: Data)] = []
        var updatedAt = Date()
        var filled: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty }
        init(_ mode: String) { self.mode = mode }
        var payload: [String: Any] {
            ["id":id, "mode":mode, "text":text, "images":images.map {
                "data:image/jpeg;base64," + $0.data.base64EncodedString()
            }]
        }
    }

    let scene = RippleScene()
    private lazy var host = UIHostingController(rootView: RippleChat(scene: scene))
    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()
    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.setLocalizedDateFormatFromTemplate("Md")
        return f
    }()
    private var active = Draft("life")
    private var drafts: [Draft] = []
    private var version = 0
    private var revision = 0
    private var selectedMode = false
    private var editorFocused = false
    private var drawer = false
    private var tray = false
    private var showingSettings = false
    private var importing = false
    private var failed = false
    private var online = false
    private var hint = ""
    private var notice: DispatchWorkItem?
    private var openedAt: Date?
    private(set) var submittedAt: ContinuousClock.Instant?
    private(set) var ticket: String?
    private(set) var handoff = false
    var onTimeout: (() -> Void)?
    var onChange: (() -> Void)?
    var retryConnection: (() -> Void)?
    var editAddress: (() -> Void)?
    var historyServer: (() -> URL?)?
    var pickPhotos: ((Int, String) -> Void)?
    var hasInput: Bool { selectedMode || busy || active.filled || drafts.contains { $0.filled } }
    var busy: Bool { editorFocused || drawer || tray || showingSettings || importing || host.presentedViewController != nil }

    init() {
        super.init(frame: .zero)
        isHidden = true
        scene.local = true
        scene.input.field.output = { [weak self] packet in self?.edit(packet) }
        scene.output = { [weak self] packet in
            guard let self, let action = packet["action"] as? String else { return }
            self.action(action, packet["value"] as? String ?? "")
        }
        scene.transfer = { [weak self] packet in
            guard let self, packet["value"] as? String == "camera",
                  let raw = packet["extra"] as? String, let data = Data(base64Encoded: raw) else { return false }
            return self.add(data)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func install(in controller: UIViewController) {
        controller.addChild(host)
        host.view.backgroundColor = .clear
        addSubview(host.view)
        host.pinChat(to: self)
        host.didMove(toParent: controller)
    }

    private var enabledModes: [String] {
        UserDefaults.standard.stringArray(forKey: RippleMeta.modesKey) ?? ["dsh"]
    }

    func display(defaultMode: String) {
        if drafts.isEmpty {
            active = Draft(enabledModes.contains(defaultMode) ? defaultMode : (enabledModes.first ?? "dsh"))
            drafts = [active]
            version += 1
        }
        isHidden = false
        connection(ready: false)
    }

    func connection(ready: Bool, failed: Bool = false) {
        online = ready
        self.failed = failed
        render()
    }

    private func edit(_ packet: [String: Any]) {
        guard !handoff, packet["owner"] as? String == active.id else { return }
        switch packet["event"] as? String {
        case "height":
            DispatchQueue.main.async { [weak self] in
                guard let input = self?.scene.input, input.field.matches(packet),
                      let height = packet["height"] as? CGFloat else { return }
                if input.height != height {
                    withTransaction(Transaction(animation: nil)) {
                        input.height = height
                    }
                }
            }
        case "focus": editorFocused = true
        case "blur":
            editorFocused = false
            readyAfterInteraction()
        case "edit", "submit":
            guard let value = packet["text"] as? String, let next = packet["revision"] as? Int,
                  next >= revision, ticket == nil else { return }
            revision = next
            active.text = value
            active.updatedAt = Date()
            let input = scene.input
            if input.hasText != input.field.hasContent { input.hasText = input.field.hasContent }
            if packet["event"] as? String == "submit" && active.filled {
                ticket = UUID().uuidString
                openedAt = Date()
                submittedAt = ContinuousClock().now
                editorFocused = false
                scene.input.field.endEditing(true)
                render()
                if failed { retryConnection?() }
                onChange?()
            }
        default: break
        }
    }

    private func readyAfterInteraction() {
        guard online else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.online, !self.isHidden, !self.busy else { return }
            self.onChange?()
        }
    }

    private func choose(_ draft: Draft) {
        guard draft !== active else { return }
        if ticket != nil { ticket = nil; toast("待发消息已留在原会话草稿中") }
        scene.input.field.endEditing(true)
        selectedMode = true
        active = draft
        UserDefaults.standard.set(active.mode, forKey: "RippleLastMode")
        if !drafts.contains(where: { $0 === draft }) { drafts.insert(draft, at: 0) }
        revision = 0
        version += 1
        render()
    }

    private func action(_ action: String, _ value: String) {
        guard !handoff else { return }
        switch action {
        case "drawer": drawer = true; render()
        case "drawerClosed": drawer = false; readyAfterInteraction()
        case "tray": tray = value == "open"; readyAfterInteraction()
        case "import": importing = value == "open"; readyAfterInteraction()
        case "switch":
            if enabledModes.contains(value), value != active.mode { choose(drafts.first { $0.mode == value } ?? Draft(value)) }
        case "select":
            if value == "offline-history", let server = historyServer?(), host.presentedViewController == nil {
                scene.input.field.endEditing(true)
                let reader = RippleOfflineHistory(server: server).onDisappear { [weak self] in self?.readyAfterInteraction() }
                host.present(UIHostingController(rootView: reader), animated: true)
                return
            }
            if let draft = drafts.first(where: { $0.id == value }) { choose(draft) }
            else if let index = active.images.firstIndex(where: { $0.id == value }) {
                active.images.remove(at: index)
                render()
            }
        case "tap":
            switch value {
            case "new-chat-btn":
                if active.mode == "muse" { toast("Muse 共用一个对话") }
                else { choose(Draft(active.mode)) }
            case "action-photo":
                guard active.images.count < 4 else { toast("最多添加 4 张图片"); return }
                importing = true
                pickPhotos?(4-active.images.count, active.id)
            default: toast("连接后可用")
            }
        case "idea":
            guard !active.filled, let i = Int(value), let ideas = scene.meta?.ideas, ideas.indices.contains(i) else { return }
            active.text = ideas[i]
            render(focus: true)
        case "retry": retryConnection?()
        case "message":
            if ticket != nil { ticket = nil; render(focus: true) }
        case "settings":
            showingSettings = value == "open"
            if !showingSettings { readyAfterInteraction() }
        case "address":
            if drafts.contains(where: { $0.filled }) { toast("请先处理本机草稿，再更改地址") }
            else { editAddress?() }
        case "voice":
            if value == "start" { toast("语音服务连接中，可以先打字") }
        default: break
        }
    }

    func photos(_ values: [String], owner: String) {
        defer { importing = false; readyAfterInteraction() }
        guard active.id == owner else { return }
        for raw in values where active.images.count < 4 {
            if let encoded = raw.split(separator: ",").last,
               let data = Data(base64Encoded: String(encoded)) { _ = add(data) }
        }
    }

    private func add(_ data: Data) -> Bool {
        guard !handoff, ticket == nil, active.images.count < 4,
              let image = RippleScene.displayImage(data, maxPixel: 1800) else { return false }
        let id = UUID().uuidString
        active.images.append((id, data))
        active.updatedAt = Date()
        scene.setLocalPhoto(image, id: id)
        render()
        return true
    }

    private func toast(_ text: String) {
        hint = text
        render()
        notice?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hint = ""; self?.render() }
        notice = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    private func render(focus: Bool = false) {
        guard !isHidden, !handoff else { return }
        let pc = active.mode == "dsh"
        let waiting = ticket != nil
        let wait = !waiting ? "" : online ? "正在发送…" : failed ? "暂时连不上，消息仍在本机" : "连接后发送…"
        let status = online ? "" : failed ? "连接中断，点此重试" : "正在连接…"
        let display = UserDefaults.standard.dictionary(forKey: RippleMeta.displayKey) as? [String:String] ?? [:]
        let meta: [String:Any] = [
            "mode":active.mode,"enabledModes":enabledModes,"title":"新对话","greeting":"","subtitle":status,"context":"选择项目",
            "accent":display["accent"] ?? "deepseek","ready":false,"busy":false,"streaming":false,"earlier":false,
            "approval":false,"panel":"","panelTitle":"","toast":hint,"banner":"","queued":"",
            "wait":wait,"undo":false,"retry":failed,"recording":false,"cancel":false,
            "model":"模型","preset":pc ? "预设" : "",
            "ideas":active.mode == "muse" ? [] : pc ? ["梳理最近改动","查看电脑任务","了解项目"] : ["今天有什么新鲜事？","附近找家好喝的咖啡店","挑件好物，查查价格"]
        ]
        let calendar = Calendar.current
        var sessions: [[String:Any]] = drafts.filter {
            $0.mode == active.mode
        }.map { draft in
            let isToday = calendar.isDateInToday(draft.updatedAt)
            let isYesterday = calendar.isDateInYesterday(draft.updatedAt)
            let group = isToday ? "今天" : isYesterday ? "昨天" : "更早"
            let note = isToday || isYesterday ? Self.timeFmt.string(from: draft.updatedAt) : Self.dateFmt.string(from: draft.updatedAt)
            return ["id":draft.id,"title":draft.text.isEmpty ? "新对话" : String(draft.text.prefix(30)),
                    "group":group,"note":note,"selected":draft === active,"source":"local"]
        }
        if !online && historyServer?() != nil {
            sessions.insert(["id":"offline-history", "title":"查看本机聊天记录", "source":"local",
                             "group":"离线阅读", "detail":"验证身份后只读查看"], at: 0)
        }
        let attachments = active.images.map { ["id":$0.id, "title":"图片", "source":"image"] }
        let line: [String:Any] = ["id":active.id,"user":true,"text":active.text,"files":"","media":attachments,
            "live":false,"pending":true,"detail":false,"progress":"","buttons":[["id":"undo","title":"撤回"]]]
        let patch: [String:Any] = ["token":"local","generation":version,"meta":meta,"prefs":display,
            "order":waiting ? [active.id] : [],"lines":waiting ? [line] : [],"sessions":sessions,
            "attachments":waiting ? [] : attachments]
        guard let data = try? JSONSerialization.data(withJSONObject: patch),
              scene.consume(String(decoding:data,as:UTF8.self)) else { return }
        for item in active.images where scene.attachmentImages[item.id] == nil {
            if let image = RippleScene.displayImage(item.data, maxPixel: 1800) { scene.setLocalPhoto(image, id:item.id) }
        }
        scene.input.receive(["scene":true,"owner":active.id,"text":waiting ? "" : active.text,
            "revision":revision,"rect":[0.0,0.0,280.0,44.0],"ack":true,"focus":focus,
            "attached":!waiting && !attachments.isEmpty])
        scene.input.field.isUserInteractionEnabled = !waiting
    }

    func startFresh() {
        guard !isHidden, !handoff else { return }
        // An old pending message becomes a draft. It must never auto-send later.
        ticket = nil
        if host.presentedViewController != nil { host.dismiss(animated: false) }
        drawer = false
        tray = false
        importing = false
        showingSettings = false
        editorFocused = false
        host.rootView = RippleChat(scene: scene)
        if active.mode != "muse" { choose(Draft(active.mode)) }
        else { render() }
    }

    func beginHandoff(timeout: TimeInterval = RippleLaunchClock.scriptTimeout) -> [String: Any]? {
        guard !handoff, !busy else { return nil }
        if let openedAt, ticket != nil, Date().timeIntervalSince(openedAt) > 300 {
            ticket = nil
            toast("等待超时，已保留草稿")
        }
        let sending = ticket != nil
        if !sending { ticket = UUID().uuidString }
        var packet = active.payload
        packet["id"] = ticket ?? active.id
        packet["draftOnly"] = !sending
        packet["drafts"] = drafts.filter { $0 !== active && $0.filled }.map { $0.payload }
        handoff = true
        isUserInteractionEnabled = false
        // The page deadline ends at appReady. A JS promise can still hang after that.
        // Reset and retry both invalidate this ticket, including any late JS result.
        let pending = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.handoff, self.ticket == pending else { return }
            self.retry(timedOut: true)
            self.onTimeout?()
        }
        return packet
    }

    func retry(timedOut: Bool = false) {
        isUserInteractionEnabled = true
        handoff = false
        ticket = nil
        toast(timedOut ? "连接超时，草稿已保留，请先核对再发送" : "未发送，已保留草稿")
    }

    func reset() {
        isHidden = true
        notice?.cancel()
        if host.presentedViewController != nil { host.dismiss(animated: false) }
        scene.reset()
        submittedAt = nil
        isUserInteractionEnabled = true
        selectedMode = false
        drafts = []
        active = Draft("life")
        version += 1
        revision = 0
        editorFocused = false
        drawer = false
        tray = false
        showingSettings = false
        importing = false
        failed = false
        openedAt = nil
        handoff = false
        ticket = nil
        online = false
        hint = ""
    }
}
