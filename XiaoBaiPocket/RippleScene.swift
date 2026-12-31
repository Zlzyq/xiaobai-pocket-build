import SwiftUI
import UIKit
import Combine
import ImageIO

struct RippleOption: Decodable, Identifiable, Equatable {
    let id, title: String
    var detail, note, group, remove: String?
    var selected, disabled, active, follow, unavailable: Bool?
    var family, source: String?
    var pinned: Bool?
}

struct RippleLine: Decodable, Identifiable, Equatable {
    let id, files, progress: String
    var text: String
    let user, live, pending, detail: Bool
    let buttons: [RippleOption]
    // Display links contain only row-local IDs. Keep the original Markdown for copying.
    var displayText: String?
    var museKind, museStatus, museProgress, museTitle: String?
    var activity: RippleActivity?
    var media, documents: [RippleOption]?
    var usage: RippleUsage?
}

// UIHostingConfiguration observes each row's model directly so live text,
// thinking steps, completion and toolbar updates mutate in place without ever
// tearing down the UICollectionViewCell or flashing Markdown blank.
@MainActor final class RippleRowModel: ObservableObject {
    @Published var line: RippleLine
    @Published var showToolbar: Bool = false
    @Published var activityState: RippleActivityState = RippleActivityState()
    @Published var fileNotice: String = ""
    @Published var mediaSignature: Int = 0
    @Published var documentSignature: Int = 0
    init(_ line: RippleLine) { self.line = line }
}

struct RippleMeta: Decodable {
    let mode, title, greeting, subtitle, context, accent: String
    let ready, busy, streaming, earlier, approval: Bool
    let panel, panelTitle, toast, banner, queued, wait: String
    let undo, retry, recording, cancel: Bool
    let editing, saving, following, voiceReady, voiceSend, finishing, photo: Bool?
    let preset, current, future, model, level, picker, info: String?
    let ideas: [String]
    var preview, loadingHistory, historyOffline: Bool?
    var running, completed: Int?
    var recentAccess: String?
    var albumBatch: Bool?
    var albumCrop: Bool?
    var watches: [RippleWatch]?
    var taskLinks: Bool?
    var sessionId: String?
    var sessionPinned: Bool?
    var serverOrigin: String?
    var accountKey: String?
    var recoveryScope: String?
    var canRename: Bool?
    var retryLabel: String?
    var checkingDelivery: Bool?
    // Older servers omit enabledModes and continue to offer all three modes.
    static let allModes = ["dsh", "life", "muse"]
    static let displayKey = "RippleCachedAppearance"
    // Match THEME_TOP_COLORS in the phone bridge before WebKit paints its first frame.
    static func backgroundHex(mode: String, accent: String) -> String {
        let light = mode == "light"
        switch accent {
        case "deepseek": return light ? "#F6F6F8" : "#09090B"
        case "mist": return light ? "#EBF1FE" : "#1D222C"
        case "daiqing": return light ? "#E9F2F7" : "#1A2228"
        case "dusk": return light ? "#F2EEF8" : "#221E29"
        case "turquoise": return light ? "#EAF3F1" : "#1A2423"
        case "amber": return light ? "#F6EFE6" : "#25201B"
        default: return light ? "#FFFFFF" : "#161618"
        }
    }
    static let modesKey = "RippleEnabledModes"
    static let remoteEnabledKey = "ripple.phone.remoteEnabled"
    static let voiceEnabledKey = "ripple.voice.enabled"
    static let voiceCallEnabledKey = "ripple.voice.callEnabled"
    var enabledModes: [String]?
    var phoneViews: Bool?
    // RippleScene overlays the device preference on every incoming snapshot.
    var remoteEnabled: Bool?
    // The PC service is a shared prerequisite. Never feed the fourth mode
    // into the three legacy notebook, draft or first-turn protocols.
    var phoneModes: [String] {
        guard phoneViews == true, remoteEnabled == true, modes.contains("dsh") else { return modes }
        return modes + ["remote"]
    }
    var modes: [String] {
        guard let enabledModes else { return Self.allModes }
        return enabledModes.contains("remote") ? enabledModes.filter { $0 != "remote" } : enabledModes
    }
    var desktop: Bool { mode == "dsh" }
    var isChromaticAccent: Bool {
        accent != "deepseek" && accent != "default" && accent != "graphite" && !accent.isEmpty
    }
    // Keep selected rows neutral for the default monochrome theme and softly tinted for chromatic themes.
    var sidebarSelectionFill: Color {
        isChromaticAccent ? tint.opacity(0.14) : Color.primary.opacity(0.085)
    }
    var sidebarSelectionText: Color {
        isChromaticAccent ? tint : RippleInk.text
    }
    var tint: Color {
        isChromaticAccent ? Color(uiColor: Self.sendPalette(for: accent).fill) : .primary
    }

    struct SendPalette {
        let fill: UIColor
        let foreground: UIColor
        let cursor: UIColor
    }

    private static func dynamicColor(dark: Int, light: Int) -> UIColor {
        UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1
            )
        }
    }

    static func sendPalette(for accent: String) -> SendPalette {
        switch accent {
        case "mist":
            return SendPalette(
                fill: dynamicColor(dark: 0x5E83E6, light: 0x4B67B4),
                foreground: .white,
                cursor: dynamicColor(dark: 0x89A8F5, light: 0x4B67B4)
            )
        case "daiqing":
            return SendPalette(
                fill: dynamicColor(dark: 0x4592B8, light: 0x236185),
                foreground: .white,
                cursor: dynamicColor(dark: 0x74B4D6, light: 0x236185)
            )
        case "dusk":
            return SendPalette(
                fill: dynamicColor(dark: 0x937DC2, light: 0x726291),
                foreground: .white,
                cursor: dynamicColor(dark: 0xB4A3DB, light: 0x726291)
            )
        case "turquoise":
            return SendPalette(
                fill: dynamicColor(dark: 0x44A396, light: 0x34766F),
                foreground: .white,
                cursor: dynamicColor(dark: 0x76C4B9, light: 0x34766F)
            )
        case "amber":
            return SendPalette(
                fill: dynamicColor(dark: 0xC28D4A, light: 0x8D6636),
                foreground: .white,
                cursor: dynamicColor(dark: 0xD9AB6F, light: 0x8D6636)
            )
        default:
            // Monochrome "墨白": high-contrast inverted pill matching Apple/DeepSeek dark & light standards.
            return SendPalette(
                fill: dynamicColor(dark: 0xFFFFFF, light: 0x141416),
                foreground: dynamicColor(dark: 0x0A0A0A, light: 0xFFFFFF),
                cursor: dynamicColor(dark: 0xEAEAEC, light: 0x141416)
            )
        }
    }
}

struct RippleWatch: Decodable, Equatable {
    let mode, id, run: String
    var receipt, title: String?
}

/// Industry-standard hybrid speech engine preference shared across dictation,
/// voice calls, Settings, and Preview targets.
enum RippleSpeechMode: String, CaseIterable, Identifiable {
    /// Dual-track: upload audio to server `/api/stt` (SenseVoice / Whisper) while
    /// streaming Apple online captions, with seamless Apple online fallback.
    case cloud
    /// Apple server-assisted online recognition (`requiresOnDeviceRecognition = false`).
    case appleCloud
    /// Pure Apple on-device offline recognition (`requiresOnDeviceRecognition = true`).
    case onDevice

    static let storageKey = "ripple.speech.mode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cloud: return "云端高精度（推荐）"
        case .appleCloud: return "Apple 联网识别"
        case .onDevice: return "仅本机离线"
        }
    }

    var shortTitle: String {
        switch self {
        case .cloud: return "云端高精度"
        case .appleCloud: return "Apple 联网"
        case .onDevice: return "本机离线"
        }
    }

    var detail: String {
        switch self {
        case .cloud:
            return "松手后由云端模型（SenseVoice / Whisper）精转，轻声、方言和长句更灵敏准确；云端不可用时自动无缝回退 Apple 联网识别。"
        case .appleCloud:
            return "使用 Apple 云端语音识别，比本机离线更灵敏，支持实时上屏与自动标点。"
        case .onDevice:
            return "语音仅在本机识别，不上传音频，适合断网或注重离线隐私时使用。"
        }
    }

    static var current: RippleSpeechMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: storageKey),
                  let mode = RippleSpeechMode(rawValue: raw) else {
                return .cloud
            }
            return mode
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: storageKey)
        }
    }
}

struct RippleArchiveResult: Decodable {
    let ticket, error: String
    let restored: Bool
    let items: [RippleOption]
}

struct RippleCallBridgeEvent: Decodable, Equatable {
    let callId: String
    let turnId: Int
    let kind: String      // "delta" | "done" | "error"
    let text: String?
    let message: String?
    let runId: String?
    let sessionId: String?
}

private struct RipplePatch: Decodable {
    let archive: RippleArchiveResult?
    let token: String
    let generation: Int
    let meta: RippleMeta?
    let order: [String]?
    let lines: [RippleLine]?
    let append: Append?
    struct Append: Decodable {
        let id: String
        let offset: Int
        let text: String
    }
    let sessions, options, models, presets, attachments: [RippleOption]?
    let services, album, memory, recent: [RippleOption]?
    let thumbnail, profile, attachmentThumb, attachmentPreview: [String]?
    let messageThumb, messagePreview, wallpaperFull: [String]?
    let prefs: [String: String]?
    let focus: String?
    let callEvent: RippleCallBridgeEvent?
}

// Keep input, selection and undo history outside the SwiftUI update cycle.
@MainActor final class RippleEditorFocus: ObservableObject {
    @Published var active = false
    @Published var trayOpen = false
}

@MainActor final class RippleInput: ObservableObject {
    let field = RippleComposer()
    let submitted = PassthroughSubject<Void, Never>()
    @Published var height: CGFloat = 44
    @Published var hasText = false
    let focus = RippleEditorFocus()

    init() {
        field.focusChanged = { [weak self] value in self?.focus.active = value }
        field.trayChanged = { [weak self] value in self?.focus.trayOpen = value }
        field.onHeightChange = { [weak self] nextHeight in
            guard let self, self.height != nextHeight else { return }
            withTransaction(Transaction(animation: nil)) {
                self.height = nextHeight
            }
        }
    }
    private var pending: [String: Any]?

    func setAccent(_ accent: String) {
        field.setAccent(accent)
    }

    func receive(_ packet: [String: Any]) {
        pending = field.window == nil ? packet : nil
        apply(packet)
    }

    private func apply(_ packet: [String: Any]) {
        field.apply(packet, in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        let filled = field.hasContent
        if filled != hasText { hasText = filled }
    }

    func attach() {
        guard let packet = pending else { return }
        pending = nil
        apply(packet)
    }

    func reset() {
        field.reset()
        pending = nil
        height = 44
        hasText = false
    }
}

// Meter updates redraw only the waveform, never the transcript or the editor.
@MainActor final class RippleMeter: ObservableObject {
    @Published var level: Double = 0
    @Published var transcript = ""
    var captureID = ""
}

// One tap owns the entire operation, including the WebKit and cookie lookups.
// A late completion cannot present a file after cancellation or a chat change.
@MainActor final class RippleDocumentLoad: ObservableObject {
    @Published private(set) var active: String?
    @Published private(set) var failure: (id: String, message: String, share: Bool)?
    private(set) var ticket: String?
    private(set) var shareOnly = false
    private var task: URLSessionDownloadTask?
    private var deadline: Task<Void, Never>?

    func begin(_ id: String, share: Bool = false) -> String? {
        guard active != id else { return nil }
        cancel()
        let request = UUID().uuidString
        shareOnly = share
        ticket = request
        active = id
        // Only bound the wait for the bridge. URLSession handles the download.
        deadline = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled { self?.finish(request, error: "响应超时，点按重试") }
        }
        return request
    }

    func start(_ download: URLSessionDownloadTask, for request: String) -> Bool {
        guard ticket == request, task == nil else { return false }
        deadline?.cancel()
        deadline = nil
        task = download
        return true
    }

    func finish(_ request: String, error: String? = nil) {
        guard ticket == request, let id = active else { return }
        task = nil
        let share = shareOnly
        cancel()
        if let error { failure = (id, error, share) }
    }

    func cancel() {
        ticket = nil
        shareOnly = false
        deadline?.cancel()
        deadline = nil
        task?.cancel()
        task = nil
        if active != nil { active = nil }
        if failure != nil { failure = nil }
    }
}

struct RippleCropPayload: Identifiable {
    let id: String
    let image: UIImage
}

@MainActor final class RippleScene: ObservableObject {
    var local = false
    var launchTiming = ""

    // Measure on the phone's monotonic clock, from the actual tap to the
    // first body text delivered to native UI. The hidden web view may never
    // paint a frame. No timer, chat text or server clock is needed.
    private struct PendingReply {
        let start: ContinuousClock.Instant
        let mode: String
        let priorUser: String?
        var generation: Int?
        var user: String?
        var thought: ContinuousClock.Instant?
    }
    private var pendingReply: PendingReply?
    private(set) var replyTiming: String?

    func beginReplyTiming(mode: String, launch: ContinuousClock.Instant? = nil) {
        pendingReply = nil
        guard mode == "life" || mode == "dsh",
              launch != nil || meta?.streaming == false else { return }
        pendingReply = PendingReply(start: launch ?? ContinuousClock().now, mode: mode,
                                    priorUser: lines.last(where: { $0.user })?.id,
                                    generation: launch == nil ? generation : nil)
    }

    func cancelReplyTiming() { pendingReply = nil }

    private func measureReply() {
        guard var sample = pendingReply else { return }
        let now = ContinuousClock().now
        guard sample.start.duration(to: now) < .seconds(300),
              sample.generation == nil || sample.generation == generation else {
            pendingReply = nil
            return
        }
        guard meta?.mode == sample.mode, meta?.preview != true,
              let user = lines.last(where: { $0.user && !$0.pending }),
              user.id != sample.priorUser else { return }
        guard sample.user == nil || sample.user == user.id else {
            pendingReply = nil
            return
        }
        sample.user = user.id
        sample.generation = generation
        pendingReply = sample
        guard let reply = lines.last, !reply.user, !reply.pending else { return }
        if reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if sample.thought == nil, reply.activity?.tools.contains(where: {
                $0.kind == "thinking" && $0.status == "running"
            }) == true {
                pendingReply?.thought = now
            }
            return
        }
        func seconds(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> String {
            let parts = start.duration(to: end).components
            return String(format: "%.2f 秒", Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
        }
        var result = (sample.mode == "dsh" ? "电脑" : "生活") + " · 从发送到收到正文 " + seconds(sample.start, now)
        if let thought = sample.thought {
            result += "\n发送到收到思考内容 " + seconds(sample.start, thought)
            result += "\n收到思考内容到正文 " + seconds(thought, now)
        }
        replyTiming = result
        pendingReply = nil
    }

    func setLocalPhoto(_ image: UIImage, id: String) {
        if attachmentImages.count >= 24 && attachmentImages[id] == nil, let oldest = attachmentImages.keys.first {
            attachmentImages.removeValue(forKey: oldest)
        }
        attachmentImages[id] = image
        if local { messageImages[id] = image }
    }
    private var imageOrder: [String] = []
    private(set) var messageImages: [String: UIImage] = [:]
    private(set) var missingImages = Set<String>()
    private var mediaIDs = Set<String>()
    private var previewID: String?
    func enlarge(_ item: RippleOption) {
        previewID = item.id
        if !local { send("previewAttachment", item.id) }
    }
    let input = RippleInput()
    let meter = RippleMeter()
    let document = RippleDocumentLoad()

    func openDocument(line: String, item: RippleOption, share: Bool = false) {
        guard !token.isEmpty, item.disabled != true,
              let request = document.begin(item.id, share: share) else { return }
        output?(["token":token, "generation":generation, "action":"document",
                 "value":line, "extra":item.id, "requestID":request])
    }
    init() {
        setVoiceEnabled(UserDefaults.standard.bool(forKey: RippleMeta.voiceEnabledKey))
    }

    func setVoiceEnabled(_ enabled: Bool) {
        if enabled {
            input.field.voice = { [weak self] phase, delta in
                self?.send("voice", phase, delta)
            }
        } else {
            input.field.voice = nil
        }
    }
    private static let decoder = JSONDecoder()
    private var token = ""
    var cropRequest: String?
    private(set) var dockRevision = 0
    private var lookup: [String: RippleLine] = [:]
    private var positions: [String: Int] = [:]
    private var rowModels: [String: RippleRowModel] = [:]

    func rowModel(for line: RippleLine) -> RippleRowModel {
        if let model = rowModels[line.id] { return model }
        let model = RippleRowModel(lookup[line.id] ?? line)
        rowModels[line.id] = model
        return model
    }
    private(set) var generation = 0
    @Published private(set) var meta: RippleMeta?
    private(set) var lines: [RippleLine] = []

    // Older servers appended a status label to the cache as a fake reply.
    // Never strip matching text from a real message in the current protocol.
    private var legacyHistoryHint: String? {
        guard meta?.preview == true, meta?.historyOffline == nil,
              let tail = lines.last, !tail.user else { return nil }
        return tail.text
    }

    var transcriptLines: [RippleLine] {
        guard let hint = legacyHistoryHint,
              hint == "本机预览 · 正在同步" || hint == "本机记录 · 电脑暂时离线" else { return lines }
        return Array(lines.dropLast())
    }

    var historyOffline: Bool {
        meta?.historyOffline ?? (legacyHistoryHint == "本机记录 · 电脑暂时离线")
    }

    private(set) var sessions: [RippleOption] = []
    private(set) var archive: RippleArchiveResult?
    private(set) var options: [RippleOption] = []
    private(set) var models: [RippleOption] = []
    private(set) var presets: [RippleOption] = []
    private(set) var attachments: [RippleOption] = []
    private(set) var attachmentImages: [String: UIImage] = [:]
    private(set) var attachmentPreview: (id: String, image: UIImage)?
    private(set) var prefs: [String: String] = [:]
    private(set) var services: [RippleOption] = []
    private(set) var memory: [RippleOption] = []
    private(set) var recent: [RippleOption] = []
    private(set) var recentImages: [String: UIImage] = [:]
    private var recentBatchID = 0
    private(set) var album: [RippleOption] = []
    private(set) var profile: [String] = []
    private(set) var thumbs: [String: UIImage] = [:]
    private var thumbOrder: [String] = []
    @Published private(set) var cropPhoto: RippleCropPayload?
    func clearCropPhoto() { cropPhoto = nil }
    var transfer: (([String: Any]) async -> Bool)?

    private var previewDecodeTask: Task<Void, Never>?
    private var wallpaperDecodeTask: Task<Void, Never>?
    private var recentDecodeTask: Task<Void, Never>?
    private var thumbDecodeTasks: [String: Task<Void, Never>] = [:]

    private var smallDecodes: [String: Task<Void, Never>] = [:]
    private func decodeThumbnail(_ pair: [String], albumPhoto: Bool) {
        let id = pair[0], encoded = pair[1], owner = generation, source = token
        let key = (albumPhoto ? "album:" : "chat:") + id
        smallDecodes[key]?.cancel()
        smallDecodes[key] = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let image = Data(base64Encoded: encoded).flatMap { data -> UIImage? in
                guard !Task.isCancelled, data.count <= 150_000 else { return nil }
                return Self.displayImage(data, maxPixel: albumPhoto ? 320 : 560)
            }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.token == source, self.generation == owner else { return }
                self.smallDecodes[key] = nil
                if albumPhoto {
                    guard let image, self.album.contains(where: { $0.id == id }) else { return }
                    self.objectWillChange.send()
                    self.thumbs[id] = image
                    self.thumbOrder.removeAll { $0 == id }
                    self.thumbOrder.append(id)
                    if self.thumbOrder.count > 40 { self.thumbs.removeValue(forKey: self.thumbOrder.removeFirst()) }
                } else {
                    guard self.mediaIDs.contains(id) else { return }
                    self.objectWillChange.send()
                    guard let image else { self.missingImages.insert(id); return }
                    self.messageImages[id] = image
                    self.missingImages.remove(id)
                    self.imageOrder.removeAll { $0 == id }
                    self.imageOrder.append(id)
                    if self.imageOrder.count > 32 { self.messageImages.removeValue(forKey: self.imageOrder.removeFirst()) }
                }
            }
        }
    }

    private func cancelThumbDecodes() {
        for task in smallDecodes.values { task.cancel() }
        smallDecodes.removeAll()
        for task in thumbDecodeTasks.values { task.cancel() }
        thumbDecodeTasks.removeAll()
    }

    // Bind imports to the chat that opened the picker. Do not silently
    // deliver late attachment reads to another conversation.
    func asset(_ value: String, data: Data, owner: Int) async -> Bool {
        // Keep the decoded size in sync with the phone asset handler.
        guard data.count <= 15 * 1024 * 1024, generation == owner, !token.isEmpty, let transfer else { return false }
        let source = token
        let encoded = await Task.detached(priority: .userInitiated) { data.base64EncodedString() }.value
        guard generation == owner, token == source else { return false }
        return await transfer(["token":source, "generation":owner, "action":"asset",
                              "value":value, "extra":encoded])
    }
    func confirmed(_ action: String, value: String, extra: String = "") async -> Bool {
        guard !token.isEmpty, let transfer else { return false }
        let source = token, owner = generation
        let saved = await transfer(["token":source, "generation":owner, "action":action, "value":value, "extra":extra])
        return saved && source == token && generation == owner && !Task.isCancelled
    }
    private(set) var focus: String?

    // A search result is a one-shot navigation request. Several append
    // packets can arrive before SwiftUI presents the first matching frame.
    func takeFocus(_ id: String) -> Bool {
        guard focus == id else { return false }
        focus = nil
        return true
    }

    @Published private(set) var revision = 0
    @Published var phone: RipplePhoneRoute?
    // Keep B79's default on upgrade. The shared DSH process and its saved
    // sessions belong to the PC and must not be stopped by a phone preference.
    private(set) var remoteEnabled = UserDefaults.standard.object(forKey: RippleMeta.remoteEnabledKey) as? Bool ?? true

    func setRemoteEnabled(_ enabled: Bool) {
        guard enabled != remoteEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: RippleMeta.remoteEnabledKey)
        remoteEnabled = enabled
        dockRevision &+= 1
        meta?.remoteEnabled = enabled
        if !enabled && phone?.kind == "remote" { phone = nil }
    }

    var phoneTransport: (([String: Any]) async throws -> String)?
    /// Direct hardware mic cutoff called on finger lift before any JS round-trip.
    var stopVoiceNow: ((Bool) -> Void)?
    func openPhone(_ kind: String, target: String = "") {
        guard !local, let meta, meta.phoneViews == true,
              meta.recording == false, meta.finishing != true,
              ["remote","tavern","research","rpg"].contains(kind),
              kind != "remote" || meta.phoneModes.contains(kind) else { return }
        input.field.closeTray()
        input.field.endEditing(true)
        phone = RipplePhoneRoute(kind: kind, target: target)
    }

    func requestPhone(_ value: [String: Any]) async throws -> String {
        // Permit teardown after disabling so the JS reader can abort its stream.
        if value["kind"] as? String == "remote", value["op"] as? String != "close" {
            guard meta?.phoneModes.contains("remote") == true, phone?.kind == "remote",
                  let owner = value["owner"] as? String, owner == phone?.id.uuidString else { throw CancellationError() }
        }
        guard !token.isEmpty, let phoneTransport else { throw URLError(.notConnectedToInternet) }
        let epoch = token
        let reply = try await phoneTransport(["token":epoch, "generation":generation,
                                              "action":"phone", "value":value])
        guard epoch == token else { throw CancellationError() }
        return reply
    }

    var output: (([String: Any]) -> Void)?
    var onCallEvent: ((RippleCallBridgeEvent) -> Void)?

    func send(_ action: String, _ value: String = "", _ extra: String = "", requestID: String = "") {
        if action == "switch", value == "remote" { openPhone(value); return }
        guard !token.isEmpty else { return }
        var packet: [String: Any] = ["token":token, "generation":generation, "action":action, "value":value, "extra":extra]
        if !requestID.isEmpty { packet["requestID"] = requestID }
        output?(packet)
    }

    func closePhoto() {
        previewDecodeTask?.cancel()
        previewDecodeTask = nil
        previewID = nil
        if attachmentPreview != nil {
            objectWillChange.send()
            attachmentPreview = nil
        }
    }

    // Compressed byte counts alone don't bound the decoded bitmap size.
    // ImageIO applies orientation while decoding only the needed resolution.
    nonisolated static func displayImage(_ data: Data, maxPixel: Int) -> UIImage? {
        let settings = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, settings) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: bitmap)
    }

    func trimPreviews() {
        previewDecodeTask?.cancel(); previewDecodeTask = nil
        wallpaperDecodeTask?.cancel(); wallpaperDecodeTask = nil
        recentDecodeTask?.cancel(); recentDecodeTask = nil
        cancelThumbDecodes()
        // Preserve only the currently viewed photo and recent thumbnails under memory pressure.
        let keep = Set(imageOrder.suffix(6)).union([previewID].compactMap { $0 })
        imageOrder.removeAll { !keep.contains($0) }
        messageImages = messageImages.filter { keep.contains($0.key) }
        attachmentImages = attachmentImages.filter { previewID == $0.key }
        if attachmentPreview?.id != previewID { attachmentPreview = nil }
        cropPhoto = nil
        recentImages.removeAll()
        recentBatchID += 1
        thumbs.removeAll()
        thumbOrder.removeAll()
    }

    private(set) var needsSnapshot = false
    func consume(_ payload: String) -> Bool {
        needsSnapshot = false
        guard let patch = try? Self.decoder.decode(RipplePatch.self, from: Data(payload.utf8)) else {
            return false
        }
        let changed = token != patch.token || generation != patch.generation
        // A delayed thumbnail or archive response can outlive its conversation.
        // It must not tear down the newer scene or trigger the fallback UI.
        // A token belongs to one document. Navigation calls reset before a new one mounts.
        if !local && !token.isEmpty && token != patch.token { return true }
        if token == patch.token && patch.generation < generation { return true }
        if changed && (patch.meta == nil || patch.order == nil) {
            return patch.meta == nil && patch.order == nil && patch.lines == nil
        }

        // Append only to the expected live line. The phone can request a full
        // snapshot after a missed packet without replaying a user action.
        if let delta = patch.append {
            guard !changed, patch.order == nil, patch.lines == nil,
                  let index = positions[delta.id], lines.indices.contains(index),
                  lines[index].live, lines[index].text.utf16.count == delta.offset else {
                needsSnapshot = true
                return true
            }
            let firstText = lines[index].text.isEmpty
            lines[index].text.append(delta.text)
            lookup[delta.id] = lines[index]
            measureReply()
            // The first chunk can close a progress section. Subsequent chunks
            // only change this row, including its copy and selection actions.
            if !firstText, let row = rowModels[delta.id], lines[index].displayText == nil {
                row.line = lines[index]
            } else {
                if let row = rowModels[delta.id] {
                    row.line = lines[index]
                }
                revision += 1
            }
        }

        // Validate the entire order before changing any published state. If an
        // incremental patch references an unknown row ID, ask for a clean snapshot
        // instead of tearing down the native chat view.
        if let order = patch.order {
            var next = changed ? [:] : lookup
            for line in patch.lines ?? [] { next[line.id] = line }
            var indexes: [String: Int] = [:]
            var rows: [RippleLine] = []
            rows.reserveCapacity(order.count)
            for id in order {
                guard !id.isEmpty, indexes[id] == nil, let line = next[id] else {
                    needsSnapshot = true
                    return true
                }
                indexes[id] = rows.count
                rows.append(line)
            }
            lookup = next.count == rows.count ? next : next.filter { indexes[$0.key] != nil }
            positions = indexes
            lines = rows
        } else if let updates = patch.lines {
            for line in updates {
                guard let index = positions[line.id], lines.indices.contains(index),
                      lines[index].id == line.id else {
                    needsSnapshot = true
                    return true
                }
            }
        }
        if changed {
            previewDecodeTask?.cancel(); previewDecodeTask = nil
            wallpaperDecodeTask?.cancel(); wallpaperDecodeTask = nil
            recentDecodeTask?.cancel(); recentDecodeTask = nil
            cancelThumbDecodes()
            document.cancel()
            mediaIDs.removeAll()
            imageOrder.removeAll()
            messageImages.removeAll()
            missingImages.removeAll()
            attachmentImages.removeAll()
            attachmentPreview = nil
            cropPhoto = nil
            recent = []
            recentImages.removeAll()
            recentBatchID += 1
            thumbs.removeAll()
            thumbOrder.removeAll()
            closePhoto()
        }
        // Skip global SwiftUI invalidation for callEvent-only patches so live call deltas never redraw the transcript.
        let onlyCallEvent = patch.meta == nil && patch.order == nil && patch.lines == nil && patch.focus == nil &&
            patch.archive == nil && patch.sessions == nil && patch.options == nil && patch.models == nil &&
            patch.presets == nil && patch.attachments == nil && patch.messageThumb == nil &&
            patch.messagePreview == nil && patch.attachmentThumb == nil && patch.attachmentPreview == nil &&
            patch.prefs == nil && patch.services == nil && patch.album == nil && patch.thumbnail == nil &&
            patch.wallpaperFull == nil && patch.recent == nil && patch.memory == nil && patch.profile == nil
        if onlyCallEvent {
            generation = patch.generation
            token = patch.token
            if let event = patch.callEvent { onCallEvent?(event) }
            return true
        }
        if patch.meta == nil && patch.order == nil && patch.lines == nil && patch.focus == nil { objectWillChange.send() }
        generation = patch.generation
        token = patch.token
        if changed || patch.meta != nil || patch.attachments != nil || patch.recent != nil {
            dockRevision &+= 1
        }
        if var next = patch.meta {
            next.remoteEnabled = remoteEnabled
            meta = next
            input.setAccent(next.accent)
        }
        var mediaChanged = patch.order != nil
        if patch.order == nil, let updates = patch.lines {
            for line in updates {
                guard let i = positions[line.id] else { continue }
                if lines[i].media != line.media { mediaChanged = true }
                lines[i] = line
                lookup[line.id] = line
            }
        }
        if patch.order != nil || patch.lines != nil { measureReply() }
        // Keep row models alive across streaming -> completion so Markdown cells
        // update in place without rebuilding UIHostingConfiguration. Only clear on conversation switch.
        if changed {
            rowModels.removeAll()
        } else if patch.order != nil || patch.lines != nil {
            for (id, row) in rowModels {
                guard let next = lookup[id] else {
                    rowModels[id] = nil
                    continue
                }
                if row.line != next { row.line = next }
            }
        }
        if mediaChanged {
            let nextIDs = Set(lines.flatMap { ($0.media ?? []).map(\.id) })
            if mediaIDs != nextIDs {
                imageOrder.removeAll { !nextIDs.contains($0) }
                messageImages = messageImages.filter { nextIDs.contains($0.key) }
                missingImages.formIntersection(nextIDs)
                mediaIDs = nextIDs
            }
        }
        if changed || patch.focus != nil { focus = patch.focus }
        if let target = focus, positions[target] == nil { focus = nil }
        if patch.order != nil || patch.lines != nil || patch.focus != nil { revision += 1 }
        if changed { archive = nil }
        if let result = patch.archive { archive = result }
        if let rows = patch.sessions { sessions = rows }
        if let rows = patch.options { options = rows }
        if let rows = patch.models { models = rows }
        if let rows = patch.presets { presets = rows }
        if let rows = patch.attachments {
            attachments = rows
            let kept = Set(rows.map(\.id))
            for id in thumbDecodeTasks.keys where !kept.contains(id) {
                thumbDecodeTasks.removeValue(forKey: id)?.cancel()
            }
            attachmentImages = attachmentImages.filter { kept.contains($0.key) }
            if let preview = attachmentPreview, !kept.contains(preview.id), !mediaIDs.contains(preview.id) { closePhoto() }
        }
        if let pair = patch.messageThumb ?? patch.messagePreview, pair.count == 2, mediaIDs.contains(pair[0]) {
            let large = patch.messagePreview != nil
            if !large {
                if pair[1].utf8.count <= 200_000 { decodeThumbnail(pair, albumPhoto: false) }
                else { missingImages.insert(pair[0]) }
            } else if previewID == pair[0], pair[1].utf8.count <= 6_000_000 {
                // Decode full-size previews off the main thread to avoid tap hitches.
                let encoded = pair[1]
                let targetID = pair[0]
                let ownerToken = token
                let ownerGen = generation
                previewDecodeTask?.cancel()
                previewDecodeTask = Task.detached(priority: .userInitiated) { [weak self] in
                    guard !Task.isCancelled,
                          let data = Data(base64Encoded: encoded),
                          !Task.isCancelled,
                          let image = Self.displayImage(data, maxPixel: 1800) else { return }
                    await MainActor.run { [weak self] in
                        guard !Task.isCancelled, let self, self.token == ownerToken, self.generation == ownerGen,
                              self.previewID == targetID else { return }
                        self.objectWillChange.send()
                        self.attachmentPreview = (targetID, image)
                    }
                }
            }
        }
        if let pair = patch.attachmentThumb ?? patch.attachmentPreview, pair.count == 2,
           attachments.contains(where: { $0.id == pair[0] && $0.source == "image" }),
           patch.attachmentThumb != nil || previewID == pair[0],
           pair[1].utf8.count <= (patch.attachmentThumb == nil ? 6_000_000 : 160_000) {
            if patch.attachmentThumb != nil {
                let encoded = pair[1]
                let targetID = pair[0]
                let ownerToken = token
                let ownerGen = generation
                // Different attachments can arrive together. Replace only a duplicate ID.
                thumbDecodeTasks[targetID]?.cancel()
                thumbDecodeTasks[targetID] = Task.detached(priority: .userInitiated) { [weak self] in
                    guard !Task.isCancelled else { return }
                    let image = Data(base64Encoded: encoded).flatMap {
                        Task.isCancelled ? nil : Self.displayImage($0, maxPixel: 224)
                    }
                    await MainActor.run { [weak self] in
                        guard !Task.isCancelled, let self, self.token == ownerToken, self.generation == ownerGen else { return }
                        self.thumbDecodeTasks[targetID] = nil
                        guard let image,
                              self.attachments.contains(where: { $0.id == targetID }) else { return }
                        if self.attachmentImages.count >= 24 && self.attachmentImages[targetID] == nil,
                           let oldest = self.attachmentImages.keys.first {
                            self.attachmentImages.removeValue(forKey: oldest)
                        }
                        self.objectWillChange.send()
                        self.attachmentImages[targetID] = image
                    }
                }
            } else {
                let encoded = pair[1]
                let targetID = pair[0]
                let ownerToken = token
                let ownerGen = generation
                previewDecodeTask?.cancel()
                previewDecodeTask = Task.detached(priority: .userInitiated) { [weak self] in
                    guard !Task.isCancelled,
                          let data = Data(base64Encoded: encoded),
                          !Task.isCancelled,
                          let image = Self.displayImage(data, maxPixel: 1800) else { return }
                    await MainActor.run { [weak self] in
                        guard !Task.isCancelled, let self, self.token == ownerToken, self.generation == ownerGen,
                              self.previewID == targetID else { return }
                        self.objectWillChange.send()
                        self.attachmentPreview = (targetID, image)
                    }
                }
            }
        }
        if let values = patch.prefs {
            prefs = values
            // Keep only display choices for the bundled pre-login screen.
            if !local {
                let display = values.filter { ["mode", "accent", "notify", "launch", "skin"].contains($0.key) }
                let defaults = UserDefaults.standard
                if defaults.dictionary(forKey: RippleMeta.displayKey) as? [String: String] != display {
                    defaults.set(display, forKey: RippleMeta.displayKey)
                }
            }
        }
        if let rows = patch.services { services = rows }
        if let rows = patch.album {
            album = rows
            let kept = Set(rows.map(\.id))
            thumbs = thumbs.filter { kept.contains($0.key) }
            thumbOrder.removeAll { !kept.contains($0) }
        }
        if let pair = patch.thumbnail, pair.count == 2, pair[1].utf8.count <= 200_000,
           album.contains(where: { $0.id == pair[0] }) {
            decodeThumbnail(pair, albumPhoto: true)
        }
        if let pair = patch.wallpaperFull, pair.count == 3, pair[2] == cropRequest, pair[1].utf8.count <= 6_000_000,
           album.contains(where: { $0.id == pair[0] }) {
            let id = pair[0]
            let encoded = pair[1]
            let ownerToken = token
            let ownerGen = generation
            wallpaperDecodeTask?.cancel()
            wallpaperDecodeTask = Task.detached(priority: .userInitiated) { [weak self] in
                guard !Task.isCancelled,
                      let data = Data(base64Encoded: encoded),
                      !Task.isCancelled,
                      let image = Self.displayImage(data, maxPixel: 2400) else { return }
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let self, self.token == ownerToken, self.generation == ownerGen else { return }
                    guard self.cropRequest == pair[2], self.album.contains(where: { $0.id == id }) else { return }
                    self.cropRequest = nil
                    self.cropPhoto = RippleCropPayload(id: id, image: image)
                }
            }
        }
        if let rows = patch.recent {
            // A selection change carries only stable IDs. Keep the bytes
            // through a pending decode, including rapid successive taps.
            let previous = recent
            var batch = Array(rows.prefix(24))
            for i in batch.indices where batch[i].detail == nil {
                let identifier = batch[i].id
                batch[i].detail = previous.first { $0.id == identifier }?.detail
            }
            recent = batch
            recentBatchID += 1
            let currentBatch = recentBatchID
            let ownerToken = token
            let ownerGen = generation
            let kept = Set(batch.map(\.id))
            let existing = recentImages.filter { kept.contains($0.key) }
            recentImages = existing
            let pending = batch.compactMap { row -> (String, String)? in
                guard existing[row.id] == nil, let value = row.detail, value.utf8.count <= 160_000 else { return nil }
                return (row.id, value)
            }
            recentDecodeTask?.cancel()
            recentDecodeTask = nil
            if !pending.isEmpty {
                recentDecodeTask = Task.detached(priority: .userInitiated) { [weak self] in
                    var decoded: [String: UIImage] = [:]
                    for (id, value) in pending {
                        if Task.isCancelled { return }
                        if let data = Data(base64Encoded: value), let photo = Self.displayImage(data, maxPixel: 220) {
                            decoded[id] = photo
                        }
                    }
                    await MainActor.run { [weak self, decoded] in
                        guard !Task.isCancelled, let self, self.token == ownerToken, self.generation == ownerGen,
                              self.recentBatchID == currentBatch else { return }
                        self.objectWillChange.send()
                        for (id, photo) in decoded { self.recentImages[id] = photo }
                    }
                }
            }
        }
        if let rows = patch.memory { memory = rows }
        if let values = patch.profile { profile = values }
        if let event = patch.callEvent { onCallEvent?(event) }
        return true
    }

    func reset() {
        previewDecodeTask?.cancel(); previewDecodeTask = nil
        wallpaperDecodeTask?.cancel(); wallpaperDecodeTask = nil
        recentDecodeTask?.cancel(); recentDecodeTask = nil
        cancelThumbDecodes()
        phone = nil
        token = ""
        cropRequest = nil
        generation = 0
        pendingReply = nil
        replyTiming = nil
        revision = 0
        onCallEvent = nil
        meter.level = 0
        meter.transcript = ""
        meter.captureID = ""
        document.cancel()
        meta = nil
        lookup.removeAll()
        rowModels.removeAll()
        positions.removeAll()
        lines.removeAll()
        sessions = []
        archive = nil
        options = []
        models = []
        presets = []
        attachments = []
        attachmentImages = [:]
        missingImages.removeAll()
        mediaIDs.removeAll()
        imageOrder.removeAll()
        messageImages.removeAll()
        closePhoto()
        prefs = [:]
        services = []
        memory = []
        recent = []
        recentImages = [:]
        recentBatchID += 1
        profile = []
        album = []
        thumbs = [:]
        thumbOrder.removeAll()
        cropPhoto = nil
        focus = nil
        input.reset()
    }
}
