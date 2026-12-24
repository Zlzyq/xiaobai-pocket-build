import AVFoundation
import AVKit
import SwiftUI
import PhotosUI
import WebKit
import ImageIO

// MARK: - Catalog & Models (Ripple-Voice-Kit-v1 + Unified Call System)

struct RippleVoiceCatalog: Decodable, Equatable {
    let version: Int
    let locale: String
    let defaultVoice: String
    let defaultStyle: String
    let previewText: String
    let scenes: [String: String]
    let voices: [RippleVoiceProfile]

    static let sceneOrder: [(key: String, label: String)] = [
        ("tired", "疲惫时"),
        ("goodNews", "好消息"),
        ("silence", "安静一会儿")
    ]

    static let bundled: RippleVoiceCatalog? = loadFromBundle()

    static func loadFromBundle() -> RippleVoiceCatalog? {
        guard let url = Bundle.main.url(forResource: "voices", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(RippleVoiceCatalog.self, from: data),
              parsed.version == 1,
              !parsed.voices.isEmpty else {
            return nil
        }
        return parsed
    }

    func voice(id: String) -> RippleVoiceProfile? {
        voices.first { $0.id == id }
    }

    func matches(_ profile: RippleVoiceProfile, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let fields = [profile.name, profile.nickname, profile.sound] + profile.aliases
        return fields.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }
}

struct RippleVoiceProfile: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let aliases: [String]
    let nickname: String
    let sound: String
    let rate: Double
    let style: String
    let avoid: String
    let examples: [String: String]

    var toneTags: [String] {
        switch id {
        case "shaoluo": return ["轻巧", "带笑"]
        case "shaonv": return ["明亮", "通透"]
        case "shaoyu": return ["清晰", "偏暖"]
        case "yujie": return ["饱满", "利落"]
        case "qingleng": return ["干净", "克制"]
        case "wenrou": return ["松弛", "柔和"]
        default: return ["自然", "清晰"]
        }
    }

    // Approximate pitch offset strictly for replaceable system-TTS preview.
    var previewPitch: Float {
        switch id {
        case "shaoluo": return 1.18
        case "shaonv": return 1.10
        case "shaoyu": return 1.02
        case "yujie": return 0.94
        case "qingleng": return 0.98
        case "wenrou": return 0.92
        default: return 1.0
        }
    }
}

enum RippleVoiceStyleMode: String, Codable, CaseIterable, Identifiable {
    case subtle
    case off

    var id: String { rawValue }
    var title: String {
        switch self {
        case .subtle: return "轻微"
        case .off: return "只换声音"
        }
    }
}

// Supports free voice × personality combination while preserving backward-compatible decoding.
struct RippleVoiceBinding: Codable, Equatable {
    let voiceId: String
    var personalityId: String?
    let styleMode: RippleVoiceStyleMode
    var emotion: RippleEmotion?

    var effectivePersonalityId: String { personalityId ?? voiceId }

    // Return nil in "off" mode so zero personality/style text is sent to the chat model.
    static func styleGuidance(for binding: RippleVoiceBinding, catalog: RippleVoiceCatalog) -> String? {
        guard binding.styleMode == .subtle else { return nil }
        guard let personality = RipplePersonalityProfile.find(binding.effectivePersonalityId) else {
            guard let fallback = catalog.voice(id: binding.voiceId) else { return nil }
            return "通话表达偏好（低优先级，不覆盖人物设定与事实，不要使用选声昵称自称）：\n语气：\(fallback.style)\n避免：\(fallback.avoid)"
        }
        return "通话表达偏好（低优先级，不覆盖人物设定与事实，不要使用选声昵称自称）：\n性格：\(personality.title)（\(personality.trait)）\n语气：\(personality.promptStyle)\n避免：\(personality.promptAvoid)"
    }
}

// MARK: - Binding Store (Global Default + Independent Session Override + Tavern Role)

final class RippleVoiceStore {
    static let shared = RippleVoiceStore()
    private let prefix = "ripple.voice.v2::"
    private let legacyPrefix = "ripple.voice.v1::"

    private func globalKey(account: String, server: String) -> String {
        "\(prefix)global::\(account.trimmingCharacters(in: .whitespacesAndNewlines))::\(server.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private func scopedKey(account: String, server: String, targetID: String) -> String {
        "\(prefix)item::\(account.trimmingCharacters(in: .whitespacesAndNewlines))::\(server.trimmingCharacters(in: .whitespacesAndNewlines))::\(targetID.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    func defaultBinding(catalog: RippleVoiceCatalog) -> RippleVoiceBinding {
        RippleVoiceBinding(
            voiceId: catalog.defaultVoice,
            personalityId: catalog.defaultVoice,
            styleMode: RippleVoiceStyleMode(rawValue: catalog.defaultStyle) ?? .subtle,
            emotion: .neutral
        )
    }

    func loadGlobal(account: String, server: String, catalog: RippleVoiceCatalog) -> RippleVoiceBinding {
        let fallback = defaultBinding(catalog: catalog)
        guard let data = UserDefaults.standard.data(forKey: globalKey(account: account, server: server)),
              let decoded = try? JSONDecoder().decode(RippleVoiceBinding.self, from: data),
              catalog.voice(id: decoded.voiceId) != nil else {
            return fallback
        }
        return decoded
    }

    func saveGlobal(_ binding: RippleVoiceBinding, account: String, server: String, catalog: RippleVoiceCatalog) -> Bool {
        guard catalog.voice(id: binding.voiceId) != nil,
              let data = try? JSONEncoder().encode(binding) else { return false }
        UserDefaults.standard.set(data, forKey: globalKey(account: account, server: server))
        return true
    }

    func hasOverride(account: String, server: String, characterID: String) -> Bool {
        guard !characterID.isEmpty else { return false }
        return UserDefaults.standard.data(forKey: scopedKey(account: account, server: server, targetID: characterID)) != nil ||
               UserDefaults.standard.data(forKey: "\(legacyPrefix)\(account)::\(server)::\(characterID)") != nil
    }

    // Resolves: session/character override -> global default -> catalog default.
    func load(account: String, server: String, characterID: String, catalog: RippleVoiceCatalog) -> (binding: RippleVoiceBinding, hadUnknownID: Bool, isOverride: Bool) {
        let global = loadGlobal(account: account, server: server, catalog: catalog)
        guard !characterID.isEmpty else { return (global, false, false) }
        let rawData = UserDefaults.standard.data(forKey: scopedKey(account: account, server: server, targetID: characterID))
            ?? UserDefaults.standard.data(forKey: "\(legacyPrefix)\(account)::\(server)::\(characterID)")
        guard let data = rawData,
              let decoded = try? JSONDecoder().decode(RippleVoiceBinding.self, from: data) else {
            return (global, false, false)
        }
        guard catalog.voice(id: decoded.voiceId) != nil else {
            return (global, true, false)
        }
        return (decoded, false, true)
    }

    func save(_ binding: RippleVoiceBinding, account: String, server: String, characterID: String, catalog: RippleVoiceCatalog) -> Bool {
        guard !characterID.isEmpty, catalog.voice(id: binding.voiceId) != nil,
              let data = try? JSONEncoder().encode(binding) else { return false }
        UserDefaults.standard.set(data, forKey: scopedKey(account: account, server: server, targetID: characterID))
        return true
    }

    func reset(account: String, server: String, characterID: String) {
        guard !characterID.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: scopedKey(account: account, server: server, targetID: characterID))
        UserDefaults.standard.removeObject(forKey: "\(legacyPrefix)\(account)::\(server)::\(characterID)")
    }
}

// MARK: - Replaceable TTS Synthesizer (System Preview Implementation)

@MainActor protocol RippleVoiceSynthesizing: AnyObject {
    var onFinished: ((String) -> Void)? { get set }
    func speak(token: String, text: String, voice: RippleVoiceProfile, locale: String, emotion: RippleEmotion)
    func stop()
}

@MainActor final class RippleSystemVoiceSynthesizer: NSObject, ObservableObject, RippleVoiceSynthesizing, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    var onFinished: ((String) -> Void)?
    private let synthesizer = AVSpeechSynthesizer()
    private var activeToken: String?
    private var activeUtterance: AVSpeechUtterance?
    // Cloud narration is opt-in. Only the app server receives the session cookies.
    var speechOrigin: String?
    var onLocalFallback: (() -> Void)?
    private var requestTask: Task<Void, Never>?
    private var player: AVAudioPlayer?

    private func playRemote(origin: String, text: String, token: String) async throws {
        guard let url = URL(string: origin + "/api/ripple/speech"),
              ["http", "https"].contains(url.scheme ?? ""), url.host != nil,
              url.user == nil, url.password == nil, text.count <= 480 else { throw URLError(.badURL) }
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let allowed = cookies.filter {
            ["pa_session", "pa_device"].contains($0.name) && $0.path == "/" &&
            $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == url.host?.lowercased() &&
            (!$0.isSecure || url.scheme?.lowercased() == "https")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: allowed)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-Ripple-Speech")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["text": text])
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let client = URLSession(configuration: config, delegate: DirectDownload(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await client.data(for: req)
        try Task.checkCancellation()
        guard activeToken == token, (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("audio/") == true, bytes.count < 6_000_000 else {
            throw URLError(.badServerResponse)
        }
        let audio = try AVAudioPlayer(data: bytes)
        audio.delegate = self
        let speed = UserDefaults.standard.double(forKey: "ripple.speech.speed")
        audio.enableRate = true
        audio.rate = Float(speed == 0 ? 1 : min(1.25, max(0.75, speed)))
        guard audio.play() else { throw URLError(.cannotDecodeContentData) }
        player = audio
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player, let token = self.activeToken else { return }
            self.player = nil
            self.activeToken = nil
            self.onFinished?(token)
        }
    }


    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(token: String, text: String, voice: RippleVoiceProfile, locale: String, emotion: RippleEmotion = .neutral) {
        stop()
        let cleaned = Self.stripForSpeech(text)
        guard !cleaned.isEmpty else {
            DispatchQueue.main.async { [weak self] in
                self?.onFinished?(token)
            }
            return
        }
        if let origin = speechOrigin, !origin.isEmpty {
            activeToken = token
            requestTask = Task { [weak self] in
                guard let self else { return }
                do { try await self.playRemote(origin: origin, text: cleaned, token: token) }
                catch {
                    guard !Task.isCancelled, self.activeToken == token else { return }
                    self.speechOrigin = nil
                    self.onLocalFallback?()
                    self.speakLocally(token: token, cleaned: cleaned, voice: voice, locale: locale, emotion: emotion)
                }
            }
            return
        }
        speakLocally(token: token, cleaned: cleaned, voice: voice, locale: locale, emotion: emotion)
    }

    private func speakLocally(token: String, cleaned: String, voice: RippleVoiceProfile, locale: String, emotion: RippleEmotion) {
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = Self.pickSystemVoice(for: voice, locale: locale)
        let stored = UserDefaults.standard.double(forKey: "ripple.speech.speed")
        let speed = Float(stored == 0 ? 1 : min(1.25, max(0.75, stored)))
        let emotionRateBias: Float = emotion == .cheerful ? 0.012 : emotion == .soft ? -0.015 : 0
        let scaledRate = AVSpeechUtteranceDefaultSpeechRate * speed * Float(max(0.94, min(1.04, voice.rate))) + emotionRateBias
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, scaledRate))
        let emotionPitchBias: Float = emotion == .cheerful ? 0.012 : emotion == .calm ? -0.01 : 0
        // Keep the recorded timbre close to its native pitch instead of shifting it by a large interval.
        utterance.pitchMultiplier = 1 + (voice.previewPitch - 1) * 0.22 + emotionPitchBias
        utterance.postUtteranceDelay = cleaned.hasSuffix("，") ? 0.04 : 0.10
        activeToken = token
        activeUtterance = utterance
        synthesizer.speak(utterance)
    }

    func stop() {
        requestTask?.cancel()
        requestTask = nil
        player?.stop()
        player = nil
        activeToken = nil
        activeUtterance = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            // Verify utterance identity so a delayed callback from a cancelled utterance never advances a newer chunk.
            guard let self, self.activeUtterance === utterance, let token = self.activeToken else { return }
            self.activeUtterance = nil
            self.activeToken = nil
            self.onFinished?(token)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance === utterance else { return }
            self.activeUtterance = nil
            self.activeToken = nil
        }
    }

    private static var cachedPool: [AVSpeechSynthesisVoice]?
    private static var cachedSummary: String?

    static func systemVoicePool(refresh: Bool = false) -> [AVSpeechSynthesisVoice] {
        if !refresh, let cachedPool { return cachedPool }
        let all = AVSpeechSynthesisVoice.speechVoices()
        let zhCN = all.filter { $0.language.lowercased().hasPrefix("zh-cn") || $0.language.lowercased().hasPrefix("zh-hans") }
        let base = zhCN.isEmpty ? all.filter { $0.language.lowercased().hasPrefix("zh") } : zhCN
        let sorted = base.sorted { lhs, rhs in
            if lhs.quality != rhs.quality { return lhs.quality.rawValue > rhs.quality.rawValue }
            return lhs.identifier < rhs.identifier
        }
        let pool = sorted
        cachedPool = pool
        return pool
    }

    static func availabilitySummary(refresh: Bool = false) -> String {
        if !refresh, let cachedSummary { return cachedSummary }
        let pool = systemVoicePool(refresh: refresh)
        let summary: String
        if let best = pool.first {
            let quality = best.quality == .premium ? "优质" : (best.quality == .enhanced ? "增强" : "标准")
            summary = "普通话 · \(quality)音质，当前可选 \(pool.count) 种系统声音。"
                + (best.quality == .default ? "可在 iPhone 辅助功能的朗读声音设置中下载增强音质。" : "")
        } else {
            summary = "没有找到中文系统声音，请先在系统设置中下载普通话声音。"
        }
        cachedSummary = summary
        return summary
    }

    private static func pickSystemVoice(for profile: RippleVoiceProfile, locale: String) -> AVSpeechSynthesisVoice? {
        let installed = systemVoicePool()
        guard let best = installed.first else { return AVSpeechSynthesisVoice(language: locale) }
        // The listener can prefer an actual installed voice over automatic profile mapping.
        if let selected = UserDefaults.standard.string(forKey: "ripple.speech.voice"),
           let match = installed.first(where: { $0.identifier == selected }) { return match }
        let top = installed.filter { $0.quality == best.quality }
        let female = top.filter { $0.gender == .female }
        let pool = female.isEmpty ? top : female
        let order = ["shaoluo", "shaonv", "shaoyu", "yujie", "qingleng", "wenrou"]
        let idx = order.firstIndex(of: profile.id) ?? 0
        return pool[idx % pool.count]
    }

    private nonisolated static let codeFenceRegex = try? NSRegularExpression(pattern: "```[\\s\\S]*?```")
    private nonisolated static let actionRegex = try? NSRegularExpression(pattern: "\\*[^*\\n]{1,500}\\*")
    private nonisolated static let urlRegex = try? NSRegularExpression(pattern: "https?://\\S+")
    private nonisolated static let tagRegex = try? NSRegularExpression(pattern: "<[a-zA-Z/][^>]*>")
    private nonisolated static let spaceRegex = try? NSRegularExpression(pattern: "\\s+")

    // Read only spoken dialogue: strip *actions*, fenced code blocks, URLs, and HTML/control tags without eating math inequalities.
    nonisolated static func stripForSpeech(_ raw: String) -> String {
        var text = raw
        let rules: [(NSRegularExpression?, String)] = [
            (codeFenceRegex, ""),
            (try? NSRegularExpression(pattern: #"\*\*(.+?)\*\*"#), "$1"),
            (actionRegex, ""),
            (try? NSRegularExpression(pattern: #"!?\[([^\]]+)\]\(https?://[^)]+\)"#), "$1"),
            (try? NSRegularExpression(pattern: #"(?m)^\s{0,3}(?:#{1,6}|>|[-+*])\s+|\x60"#), ""),
            (urlRegex, ""),
            (tagRegex, ""),
            (spaceRegex, " ")
        ]
        for (regex, template) in rules {
            guard let regex else { continue }
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Anonymous Call Event State Machine (CHECKLIST.md Contract)

enum RippleCallState: String {
    case idle
    case connecting
    case listening
    case thinking
    case speaking
    case muted
    case ended

    var label: String {
        switch self {
        case .idle: return "准备中"
        case .connecting: return "连接中"
        case .listening: return "在听"
        case .thinking: return "在想"
        case .speaking: return "正在说"
        case .muted: return "已静音"
        case .ended: return "已挂断"
        }
    }
}

struct RippleCallTraceEvent: Codable, Equatable {
    let ms: Int
    let call: String
    let turn: Int
    let event: String
}

final class RippleVoiceCallStateMachine: ObservableObject {
    private(set) var state: RippleCallState = .idle
    private(set) var callID: String
    private(set) var turn: Int = 0
    private(set) var events: [RippleCallTraceEvent] = []
    private var lastMS: Int = -1
    private var originTime: TimeInterval?

    init(callID: String = "c1") {
        self.callID = callID
    }

    func reset(callID: String) {
        self.callID = callID
        state = .idle
        turn = 0
        events.removeAll()
        lastMS = -1
        originTime = nil
    }

    @discardableResult
    func transition(_ event: String, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let target: RippleCallState?
        switch (state, event) {
        case (.idle, "start"): target = .connecting
        case (.connecting, "ready"): target = .listening
        case (.listening, "final"): target = .thinking
        case (.thinking, "play"): target = .speaking
        case (.thinking, "interrupt"), (.speaking, "interrupt"): target = .listening
        case (.thinking, "fallback"), (.speaking, "fallback"): target = .listening
        case (.speaking, "finish"): target = .listening
        case (.listening, "mute"), (.thinking, "mute"), (.speaking, "mute"): target = .muted
        case (.muted, "resume"): target = .listening
        case (_, "end") where state != .idle && state != .ended: target = .ended
        default: target = nil
        }
        guard let next = target else { return false }
        if originTime == nil { originTime = now }
        let elapsed = max(0, Int(((now - (originTime ?? now)) * 1000).rounded(.down)))
        let ms = max(lastMS, elapsed)
        lastMS = ms
        events.append(RippleCallTraceEvent(ms: ms, call: callID, turn: turn, event: event))
        if next == .listening { turn += 1 }
        state = next
        return true
    }

    func encodedTrace() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(events) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Hoisted Minimizable Call Coordinator (Owns Full Lifecycle Outside Sheet)

@MainActor final class RippleCallCoordinator: ObservableObject {
    @Published private(set) var isActive = false
    @Published var isFullScreen = false
    @Published private(set) var callState: RippleCallState = .idle
    @Published private(set) var readyDate: Date?
    @Published private(set) var targetTitle = "Ripple 助手"
    @Published private(set) var characterID = ""
    @Published private(set) var accountKey = "default"
    @Published private(set) var serverOrigin = ""
    @Published private(set) var boundMode = "life"
    @Published private(set) var binding = RippleVoiceBinding(voiceId: "shaoyu", personalityId: "shaoyu", styleMode: .subtle, emotion: .neutral)
    @Published private(set) var liveUserCaption = ""
    @Published private(set) var liveAssistantCaption = ""
    @Published private(set) var audioLevel: Double = 0
    @Published private(set) var statusHint = ""
    @Published private(set) var fatalMessage: String?
    func clearFatalMessage() { fatalMessage = nil }
    @Published private(set) var isOnDeviceASR = true
    @Published private(set) var pendingMute = false
    @Published var showCaptions = false
    @Published private(set) var readsReplies = true
    @Published private(set) var cloudEnabled = false
    @Published private(set) var cloudUnavailable = false
    var callPreferenceKey: String { "ripple.call.\(serverOrigin).\(accountKey)" }
    func setCloud(_ enabled: Bool) {
        cloudEnabled = enabled
        cloudUnavailable = false
        tts.speechOrigin = enabled ? serverOrigin : nil
        UserDefaults.standard.set(enabled, forKey: callPreferenceKey + ".workbuddy")
    }
    private(set) var recentDialogue: [String] = []
    var selectedBinding: RippleVoiceBinding { nextBinding ?? binding }

    // A partial recognition replaces the last caption before the next final result.
    private func archiveAnswer() {
        guard !liveAssistantCaption.isEmpty else { return }
        recentDialogue = Array((recentDialogue + [liveUserCaption, liveAssistantCaption]).suffix(24))
        liveAssistantCaption = ""
    }

    func setReading(_ enabled: Bool) {
        readsReplies = enabled
        guard !enabled, callState == .speaking || callState == .thinking else { return }
        // Never resume a half-read response or replay queued private audio.
        routePaused = true
        ttsWatchdog?.cancel()
        tts.stop()
        speechQueue.removeAll()
        speakingChunk = false
        if streamFinished { completeTurnOrFallback(fallback: true) }
    }

    let audioDevices = RippleAudioDeviceManager()
    let machine = RippleVoiceCallStateMachine(callID: "c1")
    private let asr = RippleAppleASREngine()
    private let tts = RippleSystemVoiceSynthesizer()
    private let vad = RippleVADDetector()
    private let chunker = RippleSentenceChunker()
    private var speechQueue: [(seq: Int, text: String)] = []
    private var playedSeqs = Set<Int>()
    private var speakingChunk = false
    private var streamFinished = false
    private var activeTurnID = 0
    private var activeNonce = 0
    private var pendingTimer: DispatchWorkItem?
    private var turnWatchdog: DispatchWorkItem?
    private var ttsWatchdog: DispatchWorkItem?
    private var routePaused = false
    private weak var boundScene: RippleScene?
    private var sessionBridgeID = "c1"
    private var pendingUserText = ""
    private var nextBinding: RippleVoiceBinding?
    private var createdSessionAdopted = false

    var isMinimized: Bool { isActive && !isFullScreen }

    var activeVoiceProfile: RippleVoiceProfile? {
        RippleVoiceCatalog.bundled?.voice(id: binding.voiceId) ?? RippleVoiceCatalog.bundled?.voices.first
    }

    var activePersonalityProfile: RipplePersonalityProfile? {
        RipplePersonalityProfile.find(binding.effectivePersonalityId)
    }

    static func canStartLiveCall(mode: String, local: Bool) -> Bool {
        !local && (mode == "life" || mode == "dsh")
    }

    func start(scene: RippleScene, mode: String, title: String, sessionID: String, serverOrigin: String, accountKey: String, temporary: RippleVoiceBinding? = nil) {
        guard let catalog = RippleVoiceCatalog.bundled else {
            statusHint = "声线配置暂不可用"
            return
        }
        guard Self.canStartLiveCall(mode: mode, local: scene.local) else {
            statusHint = "当前模式暂不支持实时语音通话"
            return
        }
        if isActive {
            isFullScreen = true
            return
        }
        boundScene = scene
        initialGeneration = scene.generation
        boundScene?.onCallEvent = { [weak self] event in
            self?.handleBridgeEvent(event)
        }
        showCaptions = false
        readsReplies = true
        recentDialogue = scene.lines.suffix(16).filter { !$0.detail && !$0.pending && !$0.text.isEmpty }.map { $0.text }
        self.boundMode = mode
        self.accountKey = accountKey.isEmpty ? "default" : accountKey
        self.serverOrigin = serverOrigin
        setCloud(UserDefaults.standard.bool(forKey: callPreferenceKey + ".workbuddy"))
        tts.onLocalFallback = { [weak self] in self?.cloudUnavailable = true }
        self.characterID = sessionID
        self.createdSessionAdopted = false
        self.targetTitle = title.isEmpty || title == "新对话" ? (mode == "dsh" ? "电脑 DSH" : "Ripple 助手") : title
        self.binding = temporary ?? RippleVoiceStore.shared.load(
            account: self.accountKey, server: self.serverOrigin, characterID: sessionID, catalog: catalog
        ).binding
        self.nextBinding = nil
        self.liveUserCaption = ""
        self.pendingUserText = ""
        self.liveAssistantCaption = ""
        self.fatalMessage = nil
        self.pendingMute = false
        self.routePaused = false
        self.statusHint = "正在初始化麦克风与音频通道…"
        self.audioLevel = 0
        self.speechQueue.removeAll()
        self.playedSeqs.removeAll()
        self.speakingChunk = false
        self.streamFinished = false
        self.activeNonce += 1
        self.chunker.reset()
        self.vad.reset()

        let anonymousID = "c" + UUID().uuidString
        sessionBridgeID = anonymousID
        machine.reset(callID: anonymousID)
        _ = machine.transition("start")
        callState = machine.state
        readyDate = nil
        isActive = true
        isFullScreen = true

        configureAudioCallbacks()
        // Never force speakerphone by default — keep headphones, Bluetooth, or receiver route for privacy.
        guard audioDevices.activateCallSession(speaker: false) else {
            fatalMessage = "无法初始化音频通道，请检查麦克风或关闭其他音频应用后重试"
            statusHint = fatalMessage ?? ""
            hangup()
            return
        }
        // Transition to .listening ONLY after AVAudioEngine.start() actually succeeds (via asr.onReady).
        activeTurnID = 0
        asr.start(locale: catalog.locale, turnID: activeTurnID)
    }

    func terminateIfContextChanged(mode: String, sessionID: String, account: String, server: String) {
        guard isActive else { return }
        if mode != boundMode || account != accountKey || server != serverOrigin {
            hangup()
            return
        }
        if !characterID.isEmpty && sessionID != characterID {
            hangup()
            return
        }
        if characterID.isEmpty && !sessionID.isEmpty && !createdSessionAdopted {
            // DSH allocates a server id for the empty draft while the microphone starts.
            // Only adopt it when the original notebook is still on screen.
            if boundMode == "dsh", boundScene?.generation == initialGeneration {
                characterID = sessionID
                createdSessionAdopted = true
            } else { hangup() }
        }
    }

    func minimize() {
        guard isActive else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            isFullScreen = false
        }
    }

    func expand() {
        guard isActive else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            isFullScreen = true
        }
    }

    func applyMidCallBinding(_ updated: RippleVoiceBinding) {
        if callState == .thinking || callState == .speaking {
            nextBinding = updated
            statusHint = "新声线将在下一轮生效"
        } else {
            binding = updated
            nextBinding = nil
            statusHint = "已切换声线"
        }
    }

    func toggleMute() {
        guard isActive else { return }
        pendingTimer?.cancel()
        pendingTimer = nil
        if callState == .connecting {
            pendingMute.toggle()
            statusHint = pendingMute ? "接通后将自动静音" : "正在初始化麦克风…"
            RippleHaptic.selection()
            return
        }
        if callState == .muted {
            if machine.transition("resume") {
                callState = machine.state
                activeTurnID = machine.turn
                pendingUserText = ""
                statusHint = "正在启动麦克风…"
                beginListening()
                RippleHaptic.selection()
            }
        } else {
            // Invalidate active turn FIRST so late deltas or TTS completion callbacks cannot play after mute.
            let cancelledTurn = activeTurnID
            activeNonce += 1
            activeTurnID = -1
            abortActiveTurnWork(cancelTurnID: cancelledTurn)
            if machine.transition("mute") {
                callState = machine.state
                audioLevel = 0
                statusHint = "已静音（不监听、不触发回复）"
                RippleHaptic.selection()
            }
        }
    }

    func toggleSpeaker() {
        audioDevices.setSpeaker(!audioDevices.speakerEnabled)
        RippleHaptic.light()
    }

    func commitCurrentUtterance() {
        guard isActive, callState == .listening else { return }
        asr.stopAndCommit()
    }

    func interrupt() {
        guard isActive, callState == .thinking || callState == .speaking else { return }
        let cancelledTurn = activeTurnID
        activeNonce += 1
        abortActiveTurnWork(cancelTurnID: cancelledTurn)
        if machine.transition("interrupt") {
            callState = machine.state
            activeTurnID = machine.turn
            pendingUserText = ""
            promotePendingBinding()
            statusHint = "已打断，正在听你说…"
            RippleHaptic.light()
            beginListening()
        }
    }

    func hangup() {
        guard isActive else { return }
        let cancelledTurn = activeTurnID
        isActive = false
        isFullScreen = false
        pendingMute = false
        activeNonce += 1
        activeTurnID = -1
        pendingTimer?.cancel()
        pendingTimer = nil
        cancelWatchdogs()
        routePaused = false
        abortActiveTurnWork(cancelTurnID: cancelledTurn)
        audioDevices.releaseCallSession()
        boundScene?.onCallEvent = nil
        boundScene = nil
        _ = machine.transition("end")
        callState = machine.state
        readyDate = nil
        audioLevel = 0
        pendingUserText = ""
    }

    func handleBackground() {
        if isActive { hangup() }
    }

    private var initialGeneration = -1

    private func promotePendingBinding() {
        if let pending = nextBinding {
            binding = pending
            nextBinding = nil
        }
    }

    private func cancelWatchdogs() {
        turnWatchdog?.cancel()
        turnWatchdog = nil
        ttsWatchdog?.cancel()
        ttsWatchdog = nil
    }

    private func armTurnWatchdog() {
        turnWatchdog?.cancel()
        let snapTurn = activeTurnID
        let snapNonce = activeNonce
        let work = DispatchWorkItem { [weak self] in
            // The stream may stall after playback starts. Let queued audio finish first.
            guard let self, self.isActive, !self.streamFinished,
                  self.callState == .thinking || self.callState == .speaking,
                  self.activeTurnID == snapTurn, self.activeNonce == snapNonce else { return }
            if self.speakingChunk || !self.speechQueue.isEmpty {
                self.armTurnWatchdog()
                return
            }
            self.boundScene?.send("callCancel", self.sessionBridgeID, String(snapTurn))
            self.statusHint = "回复超时，已保留当前对话"
            self.completeTurnOrFallback(fallback: true)
        }
        turnWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: work)
    }

    private func armTTSWatchdog(token: String) {
        ttsWatchdog?.cancel()
        let snapTurn = activeTurnID
        let snapNonce = activeNonce
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.speakingChunk,
                  self.callState == .speaking || self.callState == .thinking,
                  self.activeTurnID == snapTurn, self.activeNonce == snapNonce else { return }
            self.tts.stop()
            self.speakingChunk = false
            self.pumpSpeechQueue()
        }
        ttsWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: work)
    }

    private func abortActiveTurnWork(cancelTurnID: Int) {
        cancelWatchdogs()
        asr.cancel()
        tts.stop()
        speechQueue.removeAll()
        playedSeqs.removeAll()
        speakingChunk = false
        streamFinished = false
        pendingUserText = ""
        chunker.reset()
        vad.reset()
        if cancelTurnID > 0, let scene = boundScene {
            scene.send("callCancel", sessionBridgeID, String(cancelTurnID))
        }
    }

    private func beginListening() {
        guard isActive, callState == .listening else { return }
        promotePendingBinding()
        vad.reset()
        pendingUserText = ""
        asr.start(locale: RippleVoiceCatalog.bundled?.locale ?? "zh-CN", turnID: activeTurnID)
    }

    private func configureAudioCallbacks() {
        audioDevices.onRouteDisconnected = { [weak self] msg in
            guard let self, self.isActive else { return }
            self.ttsWatchdog?.cancel()
            self.ttsWatchdog = nil
            self.tts.stop()
            self.speechQueue.removeAll()
            self.speakingChunk = false
            self.statusHint = msg
            if self.callState == .speaking {
                self.completeTurnOrFallback(fallback: true)
            } else if self.callState == .thinking {
                // Suppress auto-playback when upcoming deltas arrive so unplugged audio doesn't play aloud on speaker.
                self.routePaused = true
            } else if self.callState == .listening {
                self.asr.cancel()
                self.scheduleRelisten()
            }
        }
        audioDevices.onInterruptionBegan = { [weak self] in
            guard let self, self.isActive else { return }
            self.hangup()
        }
        asr.onReady = { [weak self] turnID, onDevice in
            guard let self, self.isActive else { return }
            self.isOnDeviceASR = onDevice
            if self.callState == .connecting && turnID == self.activeTurnID {
                guard self.machine.transition("ready") else { return }
                self.readyDate = Date()
                self.callState = self.machine.state
                self.activeTurnID = self.machine.turn
                self.asr.updateTurnID(self.activeTurnID)
                if self.pendingMute {
                    self.pendingMute = false
                    self.asr.cancel()
                    if self.machine.transition("mute") {
                        self.callState = self.machine.state
                        self.audioLevel = 0
                        self.statusHint = "已静音（不监听、不触发回复）"
                    }
                    return
                }
                self.statusHint = onDevice ? "正在听（离线识别）" : "正在听（可能使用 Apple 识别服务）"
                // Rebind ASR turn identifier once listening turn counter increments.
                return
            }
            if self.callState == .listening && turnID == self.activeTurnID {
                self.statusHint = onDevice ? "正在听（离线识别）" : "正在听（可能使用 Apple 识别服务）"
            }
        }
        asr.onLevel = { [weak self] level in
            guard let self, self.isActive, self.callState == .listening else { return }
            self.audioLevel = level
            let event = self.vad.ingest(
                level: level,
                aiSpeaking: false,
                allowBargeIn: false,
                at: ProcessInfo.processInfo.systemUptime
            )
            if event == .speechEnded && !self.pendingUserText.isEmpty {
                self.asr.stopAndCommit()
            }
        }
        asr.onPartial = { [weak self] text in
            guard let self, self.isActive, self.callState == .listening else { return }
            self.pendingUserText = text
            self.archiveAnswer()
            self.liveUserCaption = text
        }
        asr.onFinal = { [weak self] turnID, text in
            guard let self, self.isActive, self.callState == .listening, turnID == self.activeTurnID else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                self.scheduleRelisten()
                return
            }
            self.submitTurn(text: trimmed)
        }
        asr.onEmpty = { [weak self] turnID in
            guard let self, self.isActive, self.callState == .listening, turnID == self.activeTurnID else { return }
            self.scheduleRelisten()
        }
        asr.onError = { [weak self] turnID, message, fatal in
            guard let self, self.isActive else { return }
            let matchesActive = turnID == self.activeTurnID || (self.callState == .connecting && turnID == 0)
            guard matchesActive else { return }
            self.statusHint = message
            if fatal {
                self.fatalMessage = message
                self.hangup()
            } else if self.callState == .listening {
                self.scheduleRelisten()
            }
        }
        tts.onFinished = { [weak self] token in
            guard let self, self.isActive,
                  self.callState == .speaking || self.callState == .thinking,
                  token.hasPrefix("c-\(self.sessionBridgeID)-\(self.activeTurnID)-\(self.activeNonce)-") else { return }
            self.ttsWatchdog?.cancel()
            self.ttsWatchdog = nil
            self.speakingChunk = false
            self.pumpSpeechQueue()
        }
    }

    private func scheduleRelisten() {
        pendingTimer?.cancel()
        let snapNonce = activeNonce
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, self.callState == .listening, self.activeNonce == snapNonce else { return }
            self.beginListening()
        }
        pendingTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func submitTurn(text: String) {
        guard machine.transition("final") else { return }
        callState = machine.state
        pendingUserText = ""
        archiveAnswer()
        liveUserCaption = text
        liveAssistantCaption = ""
        speechQueue.removeAll()
        playedSeqs.removeAll()
        speakingChunk = false
        streamFinished = false
        routePaused = !readsReplies
        activeNonce += 1
        chunker.reset()
        asr.cancel()
        audioLevel = 0.18

        let turnID = activeTurnID
        guard let scene = boundScene, Self.canStartLiveCall(mode: boundMode, local: scene.local) else {
            statusHint = "当前服务不可用，请挂断后重试"
            completeTurnOrFallback(fallback: true)
            return
        }
        var payload: [String: Any] = [
            "mode": boundMode,
            "callId": sessionBridgeID,
            "turnId": turnID,
            "text": text,
            "voiceId": binding.voiceId,
            "personalityId": binding.effectivePersonalityId,
            "styleMode": binding.styleMode.rawValue
        ]
        if !characterID.isEmpty {
            payload["sessionId"] = characterID
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            statusHint = "消息编码失败，请重试"
            completeTurnOrFallback(fallback: true)
            return
        }
        scene.send("callTurn", sessionBridgeID, json)
        statusHint = "思考中…"
        armTurnWatchdog()
    }

    private func handleBridgeEvent(_ event: RippleCallBridgeEvent) {
        guard isActive,
              event.callId == sessionBridgeID,
              event.turnId == activeTurnID,
              callState == .thinking || callState == .speaking else { return }
        if let createdId = event.sessionId, !createdId.isEmpty {
            if characterID.isEmpty {
                characterID = createdId
                createdSessionAdopted = true
            } else if characterID != createdId {
                return
            }
        }
        switch event.kind {
        case "started":
            armTurnWatchdog()
        case "reset":
            // A model retry replaces the previous draft within the same turn.
            // Invalidate playback callbacks before stopping the old utterance.
            activeNonce += 1
            ttsWatchdog?.cancel()
            ttsWatchdog = nil
            tts.stop()
            speechQueue.removeAll()
            playedSeqs.removeAll()
            speakingChunk = false
            liveAssistantCaption = ""
            chunker.reset()
            armTurnWatchdog()
        case "delta":
            guard let delta = event.text, !delta.isEmpty else { return }
            armTurnWatchdog()
            liveAssistantCaption += delta
            if !routePaused && readsReplies {
                enqueue(chunker.push(delta))
            }
        case "done":
            turnWatchdog?.cancel()
            turnWatchdog = nil
            streamFinished = true
            if routePaused || !readsReplies {
                completeTurnOrFallback(fallback: true)
                return
            }
            enqueue(chunker.finish())
            if speechQueue.isEmpty && !speakingChunk {
                completeTurnOrFallback(fallback: callState == .thinking)
            }
        case "error":
            turnWatchdog?.cancel()
            turnWatchdog = nil
            statusHint = event.message ?? "回复中断，已保留文字"
            completeTurnOrFallback(fallback: true)
        default:
            break
        }
    }

    private func enqueue(_ clauses: [(seq: Int, text: String)]) {
        guard callState == .thinking || callState == .speaking else { return }
        for clause in clauses where !playedSeqs.contains(clause.seq) {
            playedSeqs.insert(clause.seq)
            speechQueue.append(clause)
        }
        pumpSpeechQueue()
    }

    private func pumpSpeechQueue() {
        guard isActive, !speakingChunk, callState == .thinking || callState == .speaking else { return }
        if speechQueue.isEmpty {
            if streamFinished {
                completeTurnOrFallback(fallback: callState == .thinking)
            }
            return
        }
        let next = speechQueue.removeFirst()
        guard let voice = activeVoiceProfile else {
            completeTurnOrFallback(fallback: true)
            return
        }
        if callState == .thinking {
            guard machine.transition("play") else { return }
            callState = machine.state
            statusHint = "正在说…"
        }
        speakingChunk = true
        audioLevel = 0.58
        let token = "c-\(sessionBridgeID)-\(activeTurnID)-\(activeNonce)-\(next.seq)"
        armTTSWatchdog(token: token)
        tts.speak(
            token: token,
            text: next.text,
            voice: voice,
            locale: RippleVoiceCatalog.bundled?.locale ?? "zh-CN",
            emotion: binding.emotion ?? .neutral
        )
    }

    private func completeTurnOrFallback(fallback: Bool) {
        cancelWatchdogs()
        routePaused = false
        tts.stop()
        speechQueue.removeAll()
        speakingChunk = false
        streamFinished = false
        pendingUserText = ""
        audioLevel = 0
        if machine.transition(fallback ? "fallback" : "finish") {
            callState = machine.state
            activeTurnID = machine.turn
            activeNonce += 1
            promotePendingBinding()
            if !fallback { statusHint = "正在启动麦克风…" }
            beginListening()
        }
    }
}

// MARK: - Audio Route Picker (Native AVRoutePickerView)

private struct RippleRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .label
        view.activeTintColor = .systemBlue
        view.prioritizesVideoDevices = false
        view.accessibilityLabel = "切换音频输出设备"
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Minimized Floating Call Capsule

struct RippleMinimizedCallBar: View {
    @ObservedObject var call: RippleCallCoordinator
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        HStack(spacing: 4) {
            Button {
                call.expand()
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(call.callState == .muted ? Color.orange : Color.green)
                        .frame(width: 8, height: 8)
                    Text(call.targetTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(call.callState == .connecting ? call.callState.label : "\(call.callState.label) · \(elapsed(call.readyDate))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回通话，\(call.targetTitle)")

            Button {
                call.toggleMute()
            } label: {
                Image(systemName: call.callState == .muted ? "mic.slash.fill" : "mic.fill")
                    .font(.subheadline)
                    .foregroundStyle(call.callState == .muted ? Color.orange : Color.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(RipplePress())
            .accessibilityLabel(call.callState == .muted ? "取消静音" : "静音")

            Button {
                call.hangup()
            } label: {
                Image(systemName: "phone.down.fill")
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.red, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(RipplePress())
            .accessibilityLabel("挂断")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        .rippleGlassCapsule(interactive: true)
        .padding(.horizontal, 14)
        .onValueChange(of: scenePhase) { phase in
            if phase == .background && call.isActive { call.handleBackground() }
        }
    }

    private func elapsed(_ date: Date?) -> String {
        guard let date else { return "00:00" }
        let sec = max(0, Int(Date().timeIntervalSince(date)))
        return String(format: "%02d:%02d", sec / 60, sec % 60)
    }
}

// MARK: - Voice & Personality Studio Sheet (Global Default / Session Override / Tavern Role)

struct RippleVoiceStudioView: View {
    let accountKey: String
    let serverOrigin: String
    let characterID: String
    let characterName: String
    var onApplied: ((RippleVoiceBinding) -> Void)? = nil
    var onStartCall: ((RippleVoiceBinding) -> Void)? = nil
    var blockPreview: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    private let catalog = RippleVoiceCatalog.bundled

    enum BindingScope: String, CaseIterable, Identifiable {
        case global = "全局默认"
        case session = "当前会话"
        var id: String { rawValue }
    }

    @State private var scope: BindingScope = .global
    @State private var query = ""
    @State private var selectedVoiceID = "shaoyu"
    @State private var selectedPersonalityID = "shaoyu"
    @State private var selectedEmotion: RippleEmotion = .neutral
    @State private var styleMode: RippleVoiceStyleMode = .subtle
    @State private var appliedBinding = RippleVoiceBinding(voiceId: "shaoyu", personalityId: "shaoyu", styleMode: .subtle, emotion: .neutral)
    @State private var previewMode: PreviewMode = .sound
    @State private var sceneKey = "tired"
    @State private var playingID: String?
    @State private var unknownWarning = false
    @State private var statusMessage = ""
    @AppStorage("ripple.speech.voice") private var preferredVoice = ""
    @State private var installedVoices: [AVSpeechSynthesisVoice] = []
    @AppStorage("ripple.speech.speed") private var speechSpeed = 1.0
    @State private var voiceSummary = ""
    @State private var loadedOnce = false
    @StateObject private var synthesizer = RippleSystemVoiceSynthesizer()

    private enum PreviewMode: String, CaseIterable, Identifiable {
        case sound = "听声音"
        case style = "听性格"
        var id: String { rawValue }
    }

    private var draftBinding: RippleVoiceBinding {
        RippleVoiceBinding(voiceId: selectedVoiceID, personalityId: selectedPersonalityID, styleMode: styleMode, emotion: selectedEmotion)
    }

    private var hasUnsavedChanges: Bool { draftBinding != appliedBinding }

    var body: some View {
        NavigationStack {
            Group {
                if let catalog {
                    content(catalog)
                } else {
                    RippleEmptyState("声线配置暂不可用", systemImage: "waveform.slash", description: "未找到 voices.json 资源，可继续使用文字聊天。")
                }
            }
            .navigationTitle("声线与性格")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { synthesizer.stop(); dismiss() }
                }
                if let onStartCall {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            synthesizer.stop()
                            playingID = nil
                            onStartCall(draftBinding)
                            dismiss()
                        } label: {
                            Label("开始通话", systemImage: "phone")
                        }
                        .disabled(catalog == nil)
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            synthesizer.onFinished = { token in if playingID == token { playingID = nil } }
            refreshVoices()
            if !loadedOnce {
                loadedOnce = true
                scope = characterID.isEmpty ? .global : .session
                reloadScope()
            }
        }
        .onValueChange(of: scope) { _ in reloadScope() }
        .onDisappear { synthesizer.stop(); playingID = nil }
        .onValueChange(of: scenePhase) { phase in
            if phase == .background { synthesizer.stop(); playingID = nil }
            if phase == .active { refreshVoices() }
        }
    }

    private func refreshVoices() {
        voiceSummary = RippleSystemVoiceSynthesizer.availabilitySummary(refresh: true)
        installedVoices = RippleSystemVoiceSynthesizer.systemVoicePool()
    }

    private var deviceSettings: some View {
        Section("设备声音") {
            Picker("普通话音色", selection: $preferredVoice) {
                Text("自动 · 优先高品质").tag("")
                ForEach(installedVoices, id: \.identifier) { voice in
                    let quality = voice.quality == .premium ? "优质" : (voice.quality == .enhanced ? "增强" : "标准")
                    Text(voice.name + " · " + quality).tag(voice.identifier)
                }
                if !preferredVoice.isEmpty && !installedVoices.contains(where: { $0.identifier == preferredVoice }) {
                    Text("原音色不可用，暂用自动").tag(preferredVoice)
                }
            }
            HStack {
                Text("朗读速度")
                Spacer()
                Text(String(format: "%.2f×", speechSpeed)).monospacedDigit()
            }
            Slider(value: $speechSpeed, in: 0.75...1.25, step: 0.05).accessibilityLabel("朗读速度")
        }
    }

    private func reloadScope() {
        guard let catalog else { return }
        if scope == .global || characterID.isEmpty {
            let b = RippleVoiceStore.shared.loadGlobal(account: accountKey, server: serverOrigin, catalog: catalog)
            selectedVoiceID = b.voiceId
            selectedPersonalityID = b.effectivePersonalityId
            styleMode = b.styleMode
            selectedEmotion = b.emotion ?? .neutral
            appliedBinding = b
            unknownWarning = false
        } else {
            let loaded = RippleVoiceStore.shared.load(account: accountKey, server: serverOrigin, characterID: characterID, catalog: catalog)
            selectedVoiceID = loaded.binding.voiceId
            selectedPersonalityID = loaded.binding.effectivePersonalityId
            styleMode = loaded.binding.styleMode
            selectedEmotion = loaded.binding.emotion ?? .neutral
            appliedBinding = loaded.binding
            unknownWarning = loaded.hadUnknownID
        }
        statusMessage = ""
    }

    @ViewBuilder private func content(_ catalog: RippleVoiceCatalog) -> some View {
        let filtered = catalog.voices.filter { catalog.matches($0, query: query) }
        List {
            if !characterID.isEmpty {
                Section {
                    Picker("生效范围", selection: $scope) {
                        ForEach(BindingScope.allCases) { item in Text(item.rawValue).tag(item) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(scope == .global ? "所有未单独设置的日常和电脑会话都会使用全局默认声线。" : "仅对「\(characterName)」生效，可随时恢复跟随全局默认。")
                }
            }

            deviceSettings

            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text((voiceSummary.isEmpty ? "正在检查设备中文系统音色…" : voiceSummary) + "" + (blockPreview ? "通话中已暂停试听，避免声音串入麦克风。" : ""))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if unknownWarning {
                    Label("原绑定声线不可用，已回退默认，请重新选择。", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }

            Section("性格微调（可与声线自由组合）") {
                Picker("性格联动", selection: $styleMode) {
                    ForEach(RippleVoiceStyleMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                if styleMode == .subtle {
                    ForEach(RipplePersonalityProfile.all) { item in
                        Button {
                            RippleHaptic.selection()
                            selectedPersonalityID = item.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.body).foregroundStyle(.primary)
                                    Text(item.trait).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedPersonalityID == item.id {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityAddTraits(selectedPersonalityID == item.id ? [.isSelected] : [])
                    }
                }
                Picker("情绪基调", selection: $selectedEmotion) {
                    ForEach(RippleEmotion.allCases) { emo in Text(emo.title).tag(emo) }
                }
            }

            Section {
                Picker("试听模式", selection: $previewMode) {
                    ForEach(PreviewMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }
                .pickerStyle(.segmented)
                if previewMode == .style {
                    Picker("情境", selection: $sceneKey) {
                        ForEach(RippleVoiceCatalog.sceneOrder, id: \.key) { item in Text(item.label).tag(item.key) }
                    }
                    .pickerStyle(.segmented)
                }
                if filtered.isEmpty {
                    RippleEmptyState("没有匹配的声线", systemImage: "magnifyingglass", description: "试试搜索「少萝」或昵称。")
                        .listRowSeparator(.hidden)
                }
                ForEach(filtered) { profile in voiceRow(profile, catalog: catalog) }
            } header: {
                Text("六类风格 · 系统声音试听")
            }

            Section {
                Button {
                    let b = draftBinding
                    let ok: Bool
                    if scope == .global || characterID.isEmpty {
                        ok = RippleVoiceStore.shared.saveGlobal(b, account: accountKey, server: serverOrigin, catalog: catalog)
                    } else {
                        ok = RippleVoiceStore.shared.save(b, account: accountKey, server: serverOrigin, characterID: characterID, catalog: catalog)
                    }
                    if ok {
                        appliedBinding = b
                        unknownWarning = false
                        RippleHaptic.success()
                        statusMessage = scope == .global ? "已保存为全局默认" : "已应用到「\(characterName)」"
                        onApplied?(b)
                    } else {
                        statusMessage = "保存失败，请重试"
                    }
                } label: {
                    HStack {
                        Spacer()
                        Text(hasUnsavedChanges ? (scope == .global ? "保存全局默认" : "应用到当前会话") : "已保存")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .frame(minHeight: 44)
                }
                .disabled(!hasUnsavedChanges)

                if scope == .session && !characterID.isEmpty {
                    Button(role: .destructive) {
                        RippleVoiceStore.shared.reset(account: accountKey, server: serverOrigin, characterID: characterID)
                        reloadScope()
                        RippleHaptic.light()
                        statusMessage = "已恢复跟随全局默认"
                        onApplied?(appliedBinding)
                    } label: {
                        HStack { Spacer(); Text("恢复跟随全局默认"); Spacer() }.frame(minHeight: 44)
                    }
                }
            } footer: {
                if !statusMessage.isEmpty { Text(statusMessage).foregroundStyle(RippleInk.done) }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索分类或昵称，如少萝")
    }

    private func voiceRow(_ profile: RippleVoiceProfile, catalog: RippleVoiceCatalog) -> some View {
        let selected = selectedVoiceID == profile.id
        let playKey = "\(profile.id)::\(previewMode.rawValue)::\(sceneKey)"
        let playing = playingID == playKey
        let sampleText = previewMode == .sound ? catalog.previewText : (profile.examples[sceneKey] ?? catalog.previewText)

        return HStack(spacing: 12) {
            Button {
                RippleHaptic.selection()
                selectedVoiceID = profile.id
                statusMessage = ""
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(profile.name) · \(profile.nickname)")
                            .font(.body.weight(selected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        ForEach(profile.toneTags, id: \.self) { tag in
                            Text(tag).font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        }
                    }
                    Text(sampleText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected] : [])

            Button {
                guard !blockPreview else { return }
                RippleHaptic.light()
                if playing { synthesizer.stop(); playingID = nil }
                else {
                    playingID = playKey
                    synthesizer.speak(token: playKey, text: sampleText, voice: profile, locale: catalog.locale, emotion: selectedEmotion)
                }
            } label: {
                Image(systemName: playing ? "stop.circle.fill" : (blockPreview ? "speaker.slash" : "play.circle"))
                    .font(.title2)
                    .foregroundStyle(blockPreview ? Color.secondary.opacity(0.45) : (playing ? Color.accentColor : Color.secondary))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(blockPreview)
            .accessibilityLabel(blockPreview ? "通话中暂不支持试听\(profile.name)" : (playing ? "停止试听\(profile.name)" : "试听\(profile.name)"))

            if selected {
                Image(systemName: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
            }
        }
    }
}

// Keep only downsampled copies on this device, scoped to the current account.
@MainActor private final class RippleCallPhotos: ObservableObject {
    @Published var portrait: UIImage?
    @Published var backdrop: UIImage?
    @Published var error = false
    private var key = ""
    func load(_ key: String) {
        self.key = key
        portrait = UserDefaults.standard.data(forKey: key + ".portrait").flatMap { UIImage(data: $0) }
        backdrop = UserDefaults.standard.data(forKey: key + ".backdrop").flatMap { UIImage(data: $0) }
    }

    func save(_ image: UIImage?, avatar: Bool) {
        UserDefaults.standard.set(image?.jpegData(compressionQuality: 0.78), forKey: key + (avatar ? ".portrait" : ".backdrop"))
        if avatar { portrait = image } else { backdrop = image }
        error = false
    }

    func choose(_ item: PhotosPickerItem?, avatar: Bool) async {
        guard let item else { return }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: avatar ? 640 : 1440]
        guard let bytes = try? await item.loadTransferable(type: Data.self),
              let src = CGImageSourceCreateWithData(bytes as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            if !Task.isCancelled { error = true }
            return
        }
        if !Task.isCancelled { save(UIImage(cgImage: thumb), avatar: avatar) }
    }
}

private struct RipplePhotoControls: View {
    @ObservedObject var photos: RippleCallPhotos
    @State private var avatar: PhotosPickerItem?
    @State private var background: PhotosPickerItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PhotosPicker(selection: $avatar, matching: .images) { Label("选择头像", systemImage: "person.crop.circle") }
                Spacer()
                if photos.portrait != nil { Button("恢复光球") { avatar = nil; photos.save(nil, avatar: true) } }
            }.frame(minHeight: 44)
            HStack {
                PhotosPicker(selection: $background, matching: .images) { Label("选择背景", systemImage: "photo") }
                Spacer()
                if photos.backdrop != nil { Button("恢复默认") { background = nil; photos.save(nil, avatar: false) } }
            }.frame(minHeight: 44)
            Text(photos.error ? "图片载入失败，请重新选择" : "图片仅保存在这台设备，选择后立即生效。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: avatar) { await photos.choose(avatar, avatar: true) }
        .task(id: background) { await photos.choose(background, avatar: false) }
    }
}

// MARK: - Full-screen voice and reading modes

private struct RippleCallPearl: View {
    var side: CGFloat
    var level: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(red: 0.95, green: 0.98, blue: 1),
                                         Color(red: 0.88, green: 0.94, blue: 1),
                                         Color(red: 0.75, green: 0.85, blue: 1), .white],
                                 center: .center, startRadius: side * 0.12, endRadius: side * 0.49))
            .overlay {
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0.94), .clear],
                                             center: UnitPoint(x: 0.26, y: 0.18),
                                             startRadius: 0, endRadius: side * 0.35))
            }
            .overlay(Circle().strokeBorder(.white.opacity(0.92), lineWidth: side * 0.014))
            .frame(width: side, height: side)
            .shadow(color: Color.cyan.opacity(0.16), radius: side * 0.06)
            .shadow(color: Color.white.opacity(0.24), radius: side * 0.30)
            .scaleEffect(reduceMotion ? 1 : 1 + min(1, max(level, 0)) * 0.065)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: level)
    }
}

private struct RippleCallTranscript: View {
    @ObservedObject var call: RippleCallCoordinator
    @State private var following = true
    private func paragraph(_ raw: String) -> some View {
        let rich = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(rich ?? AttributedString(raw)).frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    ForEach(call.recentDialogue.indices, id: \.self) { i in
                        paragraph(call.recentDialogue[i])
                    }
                    if !call.liveUserCaption.isEmpty {
                        Text(verbatim: call.liveUserCaption).foregroundStyle(.secondary)
                    }
                    if !call.liveAssistantCaption.isEmpty { paragraph(call.liveAssistantCaption) }
                    Color.clear.frame(height: 1).id("end")
                }
                .font(.title3).lineSpacing(9).padding(.horizontal, 24).padding(.vertical, 14)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in following = false })
            .onAppear { reader.scrollTo("end", anchor: .bottom) }
            .onValueChange(of: call.liveAssistantCaption) { _ in if following { reader.scrollTo("end", anchor: .bottom) } }
            .onValueChange(of: call.liveUserCaption) { _ in if following { reader.scrollTo("end", anchor: .bottom) } }
            .overlay(alignment: .bottomTrailing) {
                if !following {
                    Button {
                        following = true
                        reader.scrollTo("end", anchor: .bottom)
                    } label: {
                        Image(systemName: "chevron.down").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }.padding(12).accessibilityLabel("回到最新回复")
                }
            }
        }
    }
}

private struct RippleCallPanel: View {
    @ObservedObject var call: RippleCallCoordinator
    @ObservedObject var devices: RippleAudioDeviceManager
    @ObservedObject var photos: RippleCallPhotos
    @State private var cloud = false
    @Environment(\.dismiss) private var dismiss
    @State private var selected = ""
    @State private var reading = true
    @State private var studio = false
    private var voices: [RippleVoiceProfile] { RippleVoiceCatalog.bundled?.voices ?? [] }

    private func card(_ voice: RippleVoiceProfile) -> some View {
        let hues: [Color] = [.pink, .teal, .blue, .orange, .indigo, .purple]
        let hue = hues[(voices.firstIndex(of: voice) ?? 0) % hues.count]
        return VStack(spacing: 10) {
            Capsule().fill(LinearGradient(colors: [.white, hue.opacity(0.8), .white, hue.opacity(0.85), .white],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Circle().stroke(.white.opacity(0.85), lineWidth: 18)
                        .frame(width: 106, height: 106).offset(x: 31, y: 43).blur(radius: 10)
                }
                .frame(width: 162, height: 90).clipShape(Capsule())
                .shadow(color: hue.opacity(0.15), radius: 17)
            Text(voice.name + " · " + voice.nickname).font(.headline).padding(.top, 6)
            Text(voice.toneTags.joined(separator: " · ")).foregroundStyle(.secondary)
        }
    }

    private func confirm() {
        let old = call.selectedBinding
        if let catalog = RippleVoiceCatalog.bundled, selected != old.voiceId, catalog.voice(id: selected) != nil {
            let updated = RippleVoiceBinding(voiceId: selected, personalityId: old.personalityId,
                                             styleMode: old.styleMode, emotion: old.emotion)
            _ = RippleVoiceStore.shared.save(updated, account: call.accountKey, server: call.serverOrigin,
                                              characterID: call.characterID, catalog: catalog)
            call.applyMidCallBinding(updated)
        }
        if cloud != call.cloudEnabled || call.cloudUnavailable { call.setCloud(cloud) }
        call.setReading(reading)
        if !reading { call.showCaptions = true }
        dismiss()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("朗读音色").foregroundStyle(.secondary)
                    Spacer()
                    Button("音色与语速") { studio = true }.frame(minHeight: 44)
                }
                HStack(spacing: 2) {
                    ForEach(voices) { v in
                        Button(v.name) { selected = v.id }
                            .font(.subheadline).minimumScaleFactor(0.7).lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .foregroundStyle(selected == v.id ? Color.white : Color.secondary)
                            .background(selected == v.id ? Color.blue.opacity(0.78) : Color.clear, in: Capsule())
                    }
                }
                TabView(selection: $selected) {
                    ForEach(voices) { voice in card(voice).tag(voice.id) }
                }.tabViewStyle(.page(indexDisplayMode: .never)).frame(height: 183)
                HStack(spacing: 8) {
                    ForEach(voices) { voice in
                        Circle().fill(voice.id == selected ? Color.blue : Color.gray.opacity(0.46))
                            .frame(width: 6, height: 6)
                    }
                }.frame(maxWidth: .infinity).accessibilityHidden(true)
                Text("回答设置").foregroundStyle(.secondary).padding(.top, 14)
                Toggle(isOn: $reading) { Label("自动朗读", systemImage: "waveform") }
                HStack {
                    Button(action: call.toggleSpeaker) {
                        Label(devices.speakerEnabled ? "关闭免提" : "开启免提", systemImage: "speaker.wave.2")
                    }.foregroundStyle(.primary)
                    Spacer()
                    Text(devices.routeName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    RippleRoutePicker().frame(width: 44, height: 44).accessibilityLabel("切换音频设备")
                }
                Toggle("WorkBuddy 朗读", isOn: $cloud)
                Text(call.cloudUnavailable ? "网络朗读不可用，已切回系统声音。确认后重试。" : "开启后将回复文字发给 WorkBuddy 合成语音。六类风格共用当前网络音色。")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                RipplePhotoControls(photos: photos)
                Text(call.statusHint).font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 30).padding(.top, 22)
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: confirm) {
                Text("确认").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(red: 0.30, green: 0.47, blue: 0.96), in: Capsule())
            }.padding(.horizontal, 28).padding(.vertical, 10)
        }
        .onAppear { selected = call.selectedBinding.voiceId; reading = call.readsReplies; cloud = call.cloudEnabled }
        .sheet(isPresented: $studio) {
            RippleVoiceStudioView(accountKey: call.accountKey, serverOrigin: call.serverOrigin,
                                  characterID: call.characterID, characterName: call.targetTitle,
                                  onApplied: { updated in
                                      call.applyMidCallBinding(updated)
                                      selected = updated.voiceId
                                  }, blockPreview: true)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.fraction(0.68), .large]).presentationDragIndicator(.visible)
    }
}

struct RippleVoiceCallView: View {
    @ObservedObject var call: RippleCallCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var photos = RippleCallPhotos()
    @State private var showingVoiceSwitch = false

    init(call: RippleCallCoordinator) {
        _call = ObservedObject(wrappedValue: call)
    }

    private var muted: Bool { call.callState == .muted || call.pendingMute }
    private var responding: Bool { call.callState == .thinking || call.callState == .speaking }

    private var header: some View {
        HStack {
            Button(action: call.minimize) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(call.targetTitle).font(.headline).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let secs = max(0, Int(tick.date.timeIntervalSince(call.readyDate ?? tick.date)))
                        Text(call.readyDate == nil ? "连接中…" : String(format: "通话中 %02d:%02d", secs / 60, secs % 60))
                            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }.frame(minHeight: 44)
            }.accessibilityHint("轻点最小化通话")
            Spacer()
            Button { showingVoiceSwitch = true } label: {
                Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 44, height: 44)
            }.accessibilityLabel("音色、头像和背景")
        }.padding(.leading, 32).padding(.trailing, 18)
    }

    @ViewBuilder private func pearl(_ side: CGFloat) -> some View {
        if let image = photos.portrait {
            Image(uiImage: image).resizable().scaledToFill().frame(width: side, height: side).clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.68), lineWidth: 2))
                .shadow(color: .white.opacity(0.22), radius: side * 0.22)
        } else {
            RippleCallPearl(side: side, level: muted ? 0 : call.audioLevel)
        }
    }

    @ViewBuilder private var background: some View {
        if call.showCaptions {
            Color(white: 0.065)
        } else if let image = photos.backdrop {
            GeometryReader { geo in
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
                    .overlay(LinearGradient(colors: [.black.opacity(0.60), .black.opacity(0.24), .black.opacity(0.76)],
                                            startPoint: .top, endPoint: .bottom))
            }
        } else {
            LinearGradient(colors: [Color(white: 0.036), Color(red: 0.14, green: 0.17, blue: 0.21), .black],
                           startPoint: .top, endPoint: .bottom)
                .overlay {
                    RadialGradient(colors: [Color(red: 0.39, green: 0.46, blue: 0.54), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.445), startRadius: 0, endRadius: 438)
                }
        }
    }

    private var stateLabel: String {
        if muted { return "麦克风已静音" }
        if call.callState == .listening {
            return call.statusHint.hasPrefix("正在听") ? "正在聆听" : call.statusHint
        }
        if responding && !call.readsReplies { return "正在回复" }
        return call.callState.label
    }

    private var status: some View {
        Button {
            if responding { call.interrupt() } else { call.commitCurrentUtterance() }
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle().fill(.white.opacity(0.25 + 0.12 * Double(i))).frame(width: 6, height: 6)
                    }
                }
                Text(stateLabel).lineLimit(2)
                if responding { Text("·  打断").font(.footnote) }
            }.foregroundStyle(.white.opacity(0.78)).frame(minHeight: 44)
        }.accessibilityHint(responding ? "打断回复" : "说完了，发送语音")
    }

    private func key(_ icon: String, _ label: String, _ side: CGFloat, red: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if icon == "文" { Text("文").fontWeight(.semibold) }
                else { Image(systemName: icon) }
            }
            .font(.system(size: side * 0.32, weight: .medium))
            .foregroundStyle(red ? Color(red: 1, green: 0.31, blue: 0.32) : Color.white)
            .frame(width: side, height: side)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.14)))
        }.accessibilityLabel(label)
    }

    private func controls(_ side: CGFloat) -> some View {
        HStack(spacing: 0) {
            key(muted ? "mic.slash.fill" : "mic.fill", muted ? "打开麦克风" : "静音", side,
                red: muted, action: call.toggleMute).frame(maxWidth: .infinity)
            if call.showCaptions {
                Button { call.showCaptions = false } label: { pearl(side * 0.92) }
                    .accessibilityLabel("返回语音画面").frame(maxWidth: .infinity)
                key("phone.down.fill", "挂断", side, red: true, action: call.hangup).frame(maxWidth: .infinity)
            } else {
                key("phone.down.fill", "挂断", side, red: true, action: call.hangup).frame(maxWidth: .infinity)
                key("文", "显示对话文字", side) { call.showCaptions = true }.frame(maxWidth: .infinity)
            }
        }.frame(maxWidth: 380).padding(.horizontal, 18)
    }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let compact = h < 510
            let side = min(geo.size.width * 0.52, h * 0.34, 258)
            let buttonSize = min(geo.size.width * 0.2, compact ? 50 : (call.showCaptions ? 64 : 80))
            VStack(spacing: 0) {
                header.padding(.top, compact ? 0 : 12)
                if call.showCaptions {
                    RippleCallTranscript(call: call)
                } else {
                    Spacer(minLength: 0)
                    pearl(side)
                    Spacer(minLength: 0)
                }
                status
                controls(buttonSize).padding(.top, compact ? 2 : h * (call.showCaptions ? 0.025 : 0.097))
                if !compact {
                    Text("回答由 AI 生成，仅供参考").font(.caption2).foregroundStyle(.white.opacity(0.44))
                        .padding(.top, h * (call.showCaptions ? 0.04 : 0.071))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .background(background.ignoresSafeArea())
        .buttonStyle(.plain)
        .preferredColorScheme(.dark)
        .onAppear { photos.load(call.callPreferenceKey) }
        .sheet(isPresented: $showingVoiceSwitch) {
            RippleCallPanel(call: call, devices: call.audioDevices, photos: photos)
        }
        .onValueChange(of: scenePhase) { phase in
            if phase == .background { call.handleBackground() }
        }
    }
}
