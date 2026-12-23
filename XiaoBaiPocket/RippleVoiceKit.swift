import AVFoundation
import AVKit
import SwiftUI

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

@MainActor final class RippleSystemVoiceSynthesizer: NSObject, ObservableObject, RippleVoiceSynthesizing, AVSpeechSynthesizerDelegate {
    var onFinished: ((String) -> Void)?
    private let synthesizer = AVSpeechSynthesizer()
    private var activeToken: String?
    private var activeUtterance: AVSpeechUtterance?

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
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = Self.pickSystemVoice(for: voice, locale: locale)
        let emotionRateBias: Float = emotion == .cheerful ? 0.03 : emotion == .soft ? -0.04 : 0
        let scaledRate = AVSpeechUtteranceDefaultSpeechRate * Float(max(0.85, min(1.15, voice.rate))) + emotionRateBias
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, scaledRate))
        let emotionPitchBias: Float = emotion == .cheerful ? 0.05 : emotion == .calm ? -0.03 : 0
        utterance.pitchMultiplier = max(0.5, min(2.0, voice.previewPitch + emotionPitchBias))
        activeToken = token
        activeUtterance = utterance
        synthesizer.speak(utterance)
    }

    func stop() {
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
        let female = sorted.filter { $0.gender == .female }
        let pool = female.isEmpty ? sorted : female
        cachedPool = pool
        return pool
    }

    static func availabilitySummary(refresh: Bool = false) -> String {
        if !refresh, let cachedSummary { return cachedSummary }
        let pool = systemVoicePool(refresh: refresh)
        let distinct = Set(pool.map(\.identifier)).count
        let summary: String
        if distinct == 0 {
            summary = "当前设备未检测到中文系统音色，仅显示预览文案。"
        } else if distinct < 6 {
            summary = "当前设备可用中文系统音色仅 \(distinct) 种，6 组试听可能复用同一音色并仅做语速/音高微调。"
        } else {
            summary = "已检测到 \(distinct) 种可用中文系统音色（试听预览，非最终定制声线模型）。"
        }
        cachedSummary = summary
        return summary
    }

    private static func pickSystemVoice(for profile: RippleVoiceProfile, locale: String) -> AVSpeechSynthesisVoice? {
        let pool = systemVoicePool()
        guard !pool.isEmpty else { return AVSpeechSynthesisVoice(language: locale) }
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
            (actionRegex, ""),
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
    @Published var showCaptions = true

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
    private var nextCallSeq = 1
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
        !local && mode == "life"
    }

    func start(scene: RippleScene, mode: String, title: String, sessionID: String, serverOrigin: String, accountKey: String) {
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
        boundScene?.onCallEvent = { [weak self] event in
            self?.handleBridgeEvent(event)
        }
        self.boundMode = mode
        self.accountKey = accountKey.isEmpty ? "default" : accountKey
        self.serverOrigin = serverOrigin
        self.characterID = sessionID
        self.createdSessionAdopted = false
        self.targetTitle = title.isEmpty || title == "新对话" ? "Ripple 助手" : title
        self.binding = RippleVoiceStore.shared.load(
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

        let anonymousID = "c\(nextCallSeq)"
        nextCallSeq += 1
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
        if !characterID.isEmpty && !sessionID.isEmpty && sessionID != characterID {
            hangup()
            return
        }
        if characterID.isEmpty && !sessionID.isEmpty && !createdSessionAdopted {
            hangup()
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
        liveUserCaption = text
        liveAssistantCaption = ""
        speechQueue.removeAll()
        playedSeqs.removeAll()
        speakingChunk = false
        streamFinished = false
        routePaused = false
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
        case "delta":
            guard let delta = event.text, !delta.isEmpty else { return }
            armTurnWatchdog()
            liveAssistantCaption += delta
            if !routePaused {
                enqueue(chunker.push(delta))
            }
        case "done":
            turnWatchdog?.cancel()
            turnWatchdog = nil
            streamFinished = true
            if routePaused {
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
        view.tintColor = .white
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
    var onStartCall: (() -> Void)? = nil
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
                            onStartCall()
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
            if voiceSummary.isEmpty {
                voiceSummary = RippleSystemVoiceSynthesizer.availabilitySummary()
            }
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
                    Text(scope == .global ? "所有未单独设置的日常会话都会使用全局默认声线。" : "仅对「\(characterName)」生效，可随时恢复跟随全局默认。")
                }
            }

            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text((voiceSummary.isEmpty ? "正在检查设备中文系统音色…" : voiceSummary) + " 语音服务与聊天模型独立，可随时更换。" + (blockPreview ? "通话中已暂停试听，避免声音串入麦克风。" : ""))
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
                    RippleEmptyState("没有匹配的声线", systemImage: "magnifyingglass", description: "试试搜索「少萝」「少罗」或昵称。")
                        .listRowSeparator(.hidden)
                }
                ForEach(filtered) { profile in voiceRow(profile, catalog: catalog) }
            } header: {
                Text("声线试听（6 组成年女声）")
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
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索声线、昵称或「少罗」")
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

// MARK: - Immersive Full-Screen Call View (Sound-Reactive Ripples + Minimize + Mid-Call Switch)

struct RippleVoiceCallView: View {
    @ObservedObject var call: RippleCallCoordinator
    @ObservedObject var audioDevices: RippleAudioDeviceManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingVoiceSwitch = false
    @State private var traceCopied = false

    init(call: RippleCallCoordinator) {
        self._call = ObservedObject(wrappedValue: call)
        self._audioDevices = ObservedObject(wrappedValue: call.audioDevices)
    }

    var body: some View {
        let tone: Color = call.callState == .muted ? RippleInk.voiceRed :
            (call.callState == .speaking ? Color.cyan : RippleInk.voiceBlue)
        let ringScale = 1.0 + CGFloat(min(1.0, max(0.0, call.audioLevel))) * 0.42

        ZStack {
            Color(white: 0.04).ignoresSafeArea()
            RippleVoiceBackdrop(
                tone: tone,
                cancelling: call.callState == .muted,
                level: call.audioLevel
            )
            .ignoresSafeArea()
            .opacity(0.68)

            VStack(spacing: 14) {
                HStack {
                    Button { call.minimize() } label: {
                        Image(systemName: "chevron.down")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .accessibilityLabel("最小化通话")
                    Spacer()
                    Text(call.isOnDeviceASR ? "实时通话 · 离线识别" : "实时通话")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.14), in: Capsule())
                    Spacer()
                    #if DEBUG
                    Button {
                        UIPasteboard.general.string = call.machine.encodedTrace()
                        traceCopied = true
                        RippleHaptic.light()
                    } label: {
                        Image(systemName: traceCopied ? "checkmark" : "doc.text")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .accessibilityLabel("复制匿名通话记录")
                    #else
                    Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                    #endif
                }
                .padding(.horizontal, 16)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        ZStack {
                            Circle()
                                .strokeBorder(.white.opacity(0.22), lineWidth: 1.5)
                                .frame(width: 140, height: 140)
                                .scaleEffect(reduceMotion ? 1.0 : ringScale)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: ringScale)
                            Circle()
                                .fill(.white.opacity(0.14))
                                .frame(width: 104, height: 104)
                            Text(String(call.targetTitle.prefix(1)))
                                .font(.system(size: 44, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.top, 12)

                        VStack(spacing: 6) {
                            Text(call.targetTitle).font(.title2.bold()).foregroundStyle(.white)
                                .accessibilityAddTraits(.isHeader)
                            if let voice = call.activeVoiceProfile {
                                let pLabel = call.binding.styleMode == .off ? "只换声音" : (call.activePersonalityProfile?.title ?? "轻微")
                                Text("\(voice.name) · \(voice.nickname)（\(pLabel)）")
                                    .font(.footnote).foregroundStyle(.white.opacity(0.84))
                            }
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text(call.callState == .connecting ? call.callState.label : "\(call.callState.label) · \(elapsed(call.readyDate))")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.92))
                            }
                        }

                        if call.showCaptions {
                            VStack(spacing: 8) {
                                if !call.liveUserCaption.isEmpty {
                                    Text("你：\(call.liveUserCaption)")
                                        .font(.footnote)
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                                Text(call.liveAssistantCaption.isEmpty ? call.statusHint : call.liveAssistantCaption)
                                    .font(.subheadline)
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .frame(maxWidth: 420)
                            .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .padding(.horizontal, 16)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                VStack(spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { callPrimaryPills }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) { callPrimaryPills }
                            .padding(.horizontal, 16)
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { callControlButtons }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 10)], spacing: 10) { callControlButtons }
                            .padding(.horizontal, 12)
                    }
                    .padding(.horizontal, 12)

                    Button {
                        withAnimation(reduceMotion ? nil : .default) { call.showCaptions.toggle() }
                    } label: {
                        Text(call.showCaptions ? "隐藏字幕" : "显示字幕")
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                            .frame(minHeight: 44)
                            .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .sheet(isPresented: $showingVoiceSwitch) {
            RippleVoiceStudioView(
                accountKey: call.accountKey,
                serverOrigin: call.serverOrigin,
                characterID: call.characterID,
                characterName: call.targetTitle,
                onApplied: { updated in call.applyMidCallBinding(updated) },
                blockPreview: true
            )
        }
        .onValueChange(of: scenePhase) { phase in
            if phase == .background { call.handleBackground() }
        }
    }

    @ViewBuilder private var callPrimaryPills: some View {
        Button {
            call.commitCurrentUtterance()
        } label: {
            Label("说完了", systemImage: "arrow.up.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(.white.opacity(0.18), in: Capsule())
        }
        .disabled(call.callState != .listening)

        Button {
            call.interrupt()
        } label: {
            Label("打断", systemImage: "hand.raised")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(.white.opacity(0.18), in: Capsule())
        }
        .disabled(call.callState != .thinking && call.callState != .speaking)
    }

    @ViewBuilder private var callControlButtons: some View {
        roundButton(
            title: (call.callState == .muted || call.pendingMute) ? "开麦" : "静音",
            icon: (call.callState == .muted || call.pendingMute) ? "mic.slash.fill" : "mic.fill",
            bg: (call.callState == .muted || call.pendingMute) ? .orange : .white.opacity(0.18)
        ) { call.toggleMute() }

        roundButton(
            title: audioDevices.speakerEnabled ? "免提" : "路由",
            icon: audioDevices.speakerEnabled ? "speaker.wave.2.fill" : "ear.fill",
            bg: audioDevices.speakerEnabled ? .white.opacity(0.32) : .white.opacity(0.14)
        ) { call.toggleSpeaker() }

        roundButton(title: "声线", icon: "waveform", bg: .white.opacity(0.18)) {
            showingVoiceSwitch = true
        }

        VStack(spacing: 4) {
            RippleRoutePicker()
                .frame(width: 48, height: 48)
                .background(.white.opacity(0.18), in: Circle())
            Text("设备").font(.caption2).foregroundStyle(.white.opacity(0.88))
        }

        roundButton(title: "挂断", icon: "phone.down.fill", bg: .red) {
            call.hangup()
        }
    }

    private func roundButton(title: String, icon: String, bg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(bg, in: Circle())
                Text(title).font(.caption2).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
            }
        }
        .buttonStyle(RipplePress())
    }

    private func elapsed(_ date: Date?) -> String {
        guard let date else { return "00:00" }
        let sec = max(0, Int(Date().timeIntervalSince(date)))
        return String(format: "%02d:%02d", sec / 60, sec % 60)
    }
}
