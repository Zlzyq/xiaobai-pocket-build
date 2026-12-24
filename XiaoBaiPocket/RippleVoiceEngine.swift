import AVFoundation
import Foundation
import Speech
import SwiftUI

// MARK: - Reserved Extension Types (Custom Voice / Emotion / Background / Proactive Call)

enum RippleEmotion: String, Codable, CaseIterable, Identifiable {
    case neutral
    case warm
    case cheerful
    case calm
    case soft

    var id: String { rawValue }
    var title: String {
        switch self {
        case .neutral: return "自然"
        case .warm: return "温暖"
        case .cheerful: return "轻快"
        case .calm: return "沉稳"
        case .soft: return "轻柔"
        }
    }
}

struct RippleCustomVoiceSpec: Codable, Identifiable, Equatable {
    let id: String
    let displayName: String
    let providerID: String
    let externalVoiceID: String
    let defaultRate: Double
}

struct RippleVoiceCapabilities: OptionSet, Codable {
    let rawValue: Int
    static let foregroundCall = RippleVoiceCapabilities(rawValue: 1 << 0)
    static let tapInterrupt = RippleVoiceCapabilities(rawValue: 1 << 1)
    static let voiceBargeIn = RippleVoiceCapabilities(rawValue: 1 << 2)
    static let customVoices = RippleVoiceCapabilities(rawValue: 1 << 3)
    static let emotionControl = RippleVoiceCapabilities(rawValue: 1 << 4)
    static let backgroundCall = RippleVoiceCapabilities(rawValue: 1 << 5)   // Reserved: PushKit / CallKit
    static let proactiveCall = RippleVoiceCapabilities(rawValue: 1 << 6)    // Reserved: Scheduled / server trigger
}

// Decouple the voice provider from the chat LLM so either can be swapped independently.
struct RippleVoiceProviderConfig: Codable, Equatable {
    var asrProvider: String = "apple-speech"
    var ttsProvider: String = "apple-system-preview"
    var ttsEndpoint: String = ""
    var customVoices: [RippleCustomVoiceSpec] = []
    var bargeInEnabled: Bool = false
    var saveAudioRecordings: Bool = false // Always default off per design principle.
}

// MARK: - Independent Personality Profiles (Free Voice × Personality Combination)

struct RipplePersonalityProfile: Identifiable, Equatable {
    let id: String
    let title: String
    let trait: String
    let promptStyle: String
    let promptAvoid: String

    static let all: [RipplePersonalityProfile] = [
        .init(id: "shaoluo", title: "活泼俏皮", trait: "轻快、偶尔撒娇",
              promptStyle: "好奇、俏皮、轻快，善于抓住细节接个小玩笑，对方疲惫时收起玩笑。",
              promptAvoid: "不用叠词堆甜度，不连续撒娇。"),
        .init(id: "shaonv", title: "青春开朗", trait: "自然、热情",
              promptStyle: "爽朗、热情、坦率，先回应感受，再用一个具体小问题自然接话。",
              promptAvoid: "不连环提问，不把每句话都说成感叹句。"),
        .init(id: "shaoyu", title: "温柔知性", trait: "细腻、偶尔调皮",
              promptStyle: "温和、细腻、有主见，先接住情绪再给容易选择的方向，熟悉时偶尔轻趣。",
              promptAvoid: "不替人做决定，不动辄开始长篇分析。"),
        .init(id: "yujie", title: "成熟自信", trait: "沉稳、有主见",
              promptStyle: "沉稳、干脆、可靠，先抓重点理顺事情，给建议前先确认对方愿不愿意听。",
              promptAvoid: "不命令、不训人，不擅自安排对方生活。"),
        .init(id: "qingleng", title: "外冷内暖", trait: "简洁、克制",
              promptStyle: "安静、简洁、克制，关心落在细节上，允许对方沉默与留白。",
              promptAvoid: "不刻薄，不敷衍，不编造未确认的细节。"),
        .init(id: "wenrou", title: "体贴耐心", trait: "轻柔、舒缓",
              promptStyle: "轻柔、耐心、善于倾听，回应具体感受并留出接话空间。",
              promptAvoid: "不重复安慰套话，不用说教或诊断式口吻。")
    ]

    static func find(_ id: String?) -> RipplePersonalityProfile? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }
}

// MARK: - Streaming Sentence Chunker & Speech Sanitizer

final class RippleSentenceChunker {
    private var buffer = ""
    private var spokenTail = ""
    private var skippingCode = false
    private(set) var nextSeq = 1

    func reset() {
        buffer = ""
        spokenTail = ""
        skippingCode = false
        nextSeq = 1
    }

    // Consume streaming model deltas and emit complete speakable short clauses with monotonic seq.
    func push(_ delta: String) -> [(seq: Int, text: String)] {
        buffer += delta
        return drain(force: false)
    }

    func finish() -> [(seq: Int, text: String)] {
        drain(force: true)
    }

    private func drain(force: Bool) -> [(seq: Int, text: String)] {
        // Parse fences and inline paired *action* spans locally so stray '*' (bullets/math) never mute remaining speech.
        // Only retain a possible delimiter or unfinished action between deltas.
        // Completed speech must not wait for an entire code block to arrive.
        var spoken = spokenTail
        spokenTail = ""
        var insideCodeFence = skippingCode
        var i = buffer.startIndex
        while i < buffer.endIndex {
            if buffer[i...].hasPrefix("```") {
                insideCodeFence.toggle()
                i = buffer.index(i, offsetBy: 3)
                continue
            }
            if !force && buffer[i].asciiValue == 96 && buffer.distance(from: i, to: buffer.endIndex) < 3 { break }
            if insideCodeFence {
                i = buffer.index(after: i)
                continue
            }
            let ch = buffer[i]
            if ch == "*" {
                let nextIdx = buffer.index(after: i)
                // Markdown emphasis is spoken text. A single *action* remains silent.
                if nextIdx < buffer.endIndex, buffer[nextIdx] == "*" {
                    i = buffer.index(after: nextIdx)
                    continue
                }
                // Only treat *...* as an action span when a closing '*' exists on the same line.
                let lineEnd = buffer[nextIdx...].firstIndex(of: "\n") ?? buffer.endIndex
                if let closeIdx = buffer[nextIdx..<lineEnd].firstIndex(of: "*"), closeIdx > nextIdx {
                    i = buffer.index(after: closeIdx)
                    continue
                }
                if !force && buffer[nextIdx..<lineEnd].count < 80 && lineEnd == buffer.endIndex {
                    break
                }
                spoken.append(ch)
                i = nextIdx
                continue
            }
            spoken.append(ch)
            i = buffer.index(after: i)
        }
        skippingCode = insideCodeFence && !force
        buffer = String(buffer[i...])
        let boundaries: Set<Character> = ["。", "！", "？", "；", "\n", "!", "?", ";"]
        var out: [(Int, String)] = []
        var chunk = ""
        for ch in spoken {
            chunk.append(ch)
            // Give long Mandarin sentences a breath at a natural clause boundary.
            if boundaries.contains(ch) || (chunk.count >= 32 && "，：".contains(ch)) {
                let cleaned = RippleSystemVoiceSynthesizer.stripForSpeech(chunk)
                if cleaned.count >= 2 {
                    out.append((nextSeq, cleaned))
                    nextSeq += 1
                    chunk = ""
                } else if cleaned.isEmpty {
                    chunk = ""
                }
            }
        }
        // Preserve word boundaries until all deltas for this sentence arrive.
        let remainder = chunk
        if !remainder.isEmpty {
            if force {
                let cleaned = RippleSystemVoiceSynthesizer.stripForSpeech(remainder)
                if !cleaned.isEmpty {
                    out.append((nextSeq, cleaned))
                    nextSeq += 1
                }
            } else {
                spokenTail = remainder
            }
        }
        return out
    }
}

// MARK: - VAD Endpointing Detector (Speech Start / Silence Finish / Optional Barge-In)

struct RippleVADConfig {
    var speechThreshold: Double = 0.15
    var bargeInThreshold: Double = 0.40
    var silenceHangover: TimeInterval = 0.95
    var minSpeechDuration: TimeInterval = 0.22
}

final class RippleVADDetector {
    let config: RippleVADConfig
    private var speaking = false
    private var speechStart: TimeInterval = 0
    private var lastVoiceAt: TimeInterval = 0

    init(config: RippleVADConfig = RippleVADConfig()) {
        self.config = config
    }

    func reset() {
        speaking = false
        speechStart = 0
        lastVoiceAt = 0
    }

    enum Event {
        case none
        case speechStarted
        case speechEnded
        case bargeIn
    }

    func ingest(level: Double, aiSpeaking: Bool, allowBargeIn: Bool, at now: TimeInterval) -> Event {
        if aiSpeaking {
            if allowBargeIn && level >= config.bargeInThreshold {
                speaking = true
                speechStart = now
                lastVoiceAt = now
                return .bargeIn
            }
            return .none
        }
        if level >= config.speechThreshold {
            if !speaking {
                speaking = true
                speechStart = now
                lastVoiceAt = now
                return .speechStarted
            }
            lastVoiceAt = now
            return .none
        }
        if speaking && now - lastVoiceAt >= config.silenceHangover {
            let duration = lastVoiceAt - speechStart
            reset()
            return duration >= config.minSpeechDuration ? .speechEnded : .none
        }
        return .none
    }
}

// MARK: - Shared AVAudioSession Ownership Lock (Prevents Dictation vs Call Clobbering)

enum RippleAudioSessionCoordinator {
    private static let lock = NSLock()
    private static var owner: String?

    static var isCallActive: Bool {
        lock.lock()
        let active = (owner == "call")
        lock.unlock()
        return active
    }

    // Category, route and activation form one operation. Never allow a late
    // dictation cleanup to deactivate a call which has already taken over.
    static func activate(_ requester: String, configure: () throws -> Void) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if requester != "call" && owner == "call" { return false }
        do {
            try configure()
            owner = requester
            return true
        } catch {
            restore()
            owner = nil
            throw error
        }
    }

    private static func restore() {
        let session = AVAudioSession.sharedInstance()
        try? session.overrideOutputAudioPort(.none)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
    }

    static func release(_ requester: String) {
        lock.lock()
        defer { lock.unlock() }
        guard owner == requester else { return }
        restore()
        owner = nil
    }
}

// MARK: - Audio Device & Session Manager (AEC / Speaker / Receiver / Bluetooth)

@MainActor final class RippleAudioDeviceManager: ObservableObject {
    @Published private(set) var speakerEnabled = false
    @Published private(set) var routeName = "系统默认"
    var onRouteDisconnected: ((String) -> Void)?
    var onInterruptionBegan: (() -> Void)?
    private var ownsSession = false
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?

    @discardableResult
    func activateCallSession(speaker: Bool = false) -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            #if compiler(>=6.2)
            let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .allowBluetoothA2DP, .duckOthers]
            #else
            let options: AVAudioSession.CategoryOptions = [.allowBluetooth, .allowBluetoothA2DP, .duckOthers]
            #endif
            guard try RippleAudioSessionCoordinator.activate("call", configure: {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
                try session.overrideOutputAudioPort(speaker ? .speaker : .none)
                try session.setActive(true)
            }) else { return false }
            ownsSession = true
            NotificationCenter.default.post(name: Notification.Name("ripple.callAudioAcquired"), object: nil)
            registerObservers()
            refreshRouteName()
            return true
        } catch {
            #if DEBUG
            print("[RippleVoice] activateCallSession failed: \(error.localizedDescription)")
            #endif
            ownsSession = false
            return false
        }
    }

    @discardableResult
    func setSpeaker(_ enabled: Bool) -> Bool {
        guard ownsSession else { return false }
        do {
            try AVAudioSession.sharedInstance().overrideOutputAudioPort(enabled ? .speaker : .none)
            refreshRouteName()
            return true
        } catch {
            refreshRouteName()
            return false
        }
    }

    func refreshRouteName() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if let first = outputs.first {
            switch first.portType {
            case .builtInSpeaker: routeName = "免提扬声器"; speakerEnabled = true
            case .builtInReceiver: routeName = "听筒"; speakerEnabled = false
            case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE: routeName = first.portName; speakerEnabled = false
            case .headphones: routeName = "有线耳机"; speakerEnabled = false
            default: routeName = first.portName; speakerEnabled = false
            }
        }
    }

    private func registerObservers() {
        unregisterObservers()
        let nc = NotificationCenter.default
        routeObserver = nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let self, self.ownsSession else { return }
                self.refreshRouteName()
                if raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    self.onRouteDisconnected?("耳机或蓝牙设备已断开，已暂停播报")
                }
            }
        }
        interruptionObserver = nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            if raw == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor [weak self] in
                    guard let self, self.ownsSession else { return }
                    self.onInterruptionBegan?()
                }
            }
        }
    }

    private func unregisterObservers() {
        let nc = NotificationCenter.default
        if let routeObserver { nc.removeObserver(routeObserver); self.routeObserver = nil }
        if let interruptionObserver { nc.removeObserver(interruptionObserver); self.interruptionObserver = nil }
    }

    func releaseCallSession() {
        unregisterObservers()
        guard ownsSession else { return }
        ownsSession = false
        RippleAudioSessionCoordinator.release("call")
    }

    deinit {
        let nc = NotificationCenter.default
        if let routeObserver { nc.removeObserver(routeObserver) }
        if let interruptionObserver { nc.removeObserver(interruptionObserver) }
    }
}

// MARK: - Provider-Agnostic Streaming ASR Engine (Apple Speech Implementation)

protocol RippleASREngining: AnyObject {
    var onReady: ((Int, Bool) -> Void)? { get set }
    var onLevel: ((Double) -> Void)? { get set }
    var onPartial: ((String) -> Void)? { get set }
    var onFinal: ((Int, String) -> Void)? { get set }
    var onEmpty: ((Int) -> Void)? { get set }
    var onError: ((Int, String, Bool) -> Void)? { get set }
    func start(locale: String, turnID: Int)
    func updateTurnID(_ newID: Int)
    func stopAndCommit()
    func cancel()
}

final class RippleAppleASREngine: NSObject, RippleASREngining {
    var onReady: ((Int, Bool) -> Void)?
    var onLevel: ((Double) -> Void)?
    var onPartial: ((String) -> Void)?
    var onFinal: ((Int, String) -> Void)?
    var onEmpty: ((Int) -> Void)?
    var onError: ((Int, String, Bool) -> Void)?

    private let queue = DispatchQueue(label: "com.xiaobai.pocket.call-asr", qos: .userInitiated)
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var activeTurn = -1
    private var activeStreamID = -1
    private var nextStreamSeq = 1
    private var latest = ""
    private var committing = false
    private let gate = NSLock()
    private var tapRequest: SFSpeechAudioBufferRecognitionRequest?
    private var lastMeterTime: TimeInterval = 0
    private var vpEnabled = false
    private var configObserver: NSObjectProtocol?
    private var resetObserver: NSObjectProtocol?

    var voiceProcessingEnabled: Bool {
        gate.lock()
        let v = vpEnabled
        gate.unlock()
        return v
    }

    override init() {
        super.init()
        let nc = NotificationCenter.default
        resetObserver = nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: AVAudioSession.sharedInstance(), queue: nil) { [weak self] _ in
            self?.queue.async {
                guard let self else { return }
                let (sid, tid) = self.currentState()
                guard sid >= 0 else { return }
                self.emitError("音频服务已重置，请重新开始通话", streamID: sid, turnID: tid, fatal: true)
            }
        }
        configObserver = nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] note in
            self?.queue.async {
                guard let self, let eng = self.engine, note.object as AnyObject? === eng else { return }
                let (sid, tid) = self.currentState()
                guard sid >= 0, !self.committing else { return }
                self.emitError("音频设备已切换", streamID: sid, turnID: tid, fatal: false)
            }
        }
    }

    deinit {
        let nc = NotificationCenter.default
        if let configObserver { nc.removeObserver(configObserver) }
        if let resetObserver { nc.removeObserver(resetObserver) }
    }

    private func currentState() -> (streamID: Int, turnID: Int) {
        gate.lock()
        let res = (activeStreamID, activeTurn)
        gate.unlock()
        return res
    }

    private func setStream(_ streamID: Int, turnID: Int) {
        gate.lock()
        activeStreamID = streamID
        activeTurn = turnID
        gate.unlock()
    }

    func updateTurnID(_ newID: Int) {
        gate.lock()
        if activeStreamID >= 0 { activeTurn = newID }
        gate.unlock()
    }

    func start(locale: String, turnID: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked(cancelTask: true)
            let streamID = self.nextStreamSeq
            self.nextStreamSeq += 1
            self.setStream(streamID, turnID: turnID)
            self.latest = ""
            self.committing = false
            self.authorize(locale: locale, streamID: streamID, turnID: turnID)
        }
    }

    private func authorize(locale: String, streamID: Int, turnID: Int) {
        guard currentState().streamID == streamID else { return }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                self?.queue.async { self?.authorize(locale: locale, streamID: streamID, turnID: turnID) }
            }
        case .authorized:
            if #available(iOS 17.0, *) {
                switch AVAudioApplication.shared.recordPermission {
                case .granted: begin(locale: locale, streamID: streamID)
                case .undetermined:
                    AVAudioApplication.requestRecordPermission { [weak self] _ in
                        self?.queue.async { self?.authorize(locale: locale, streamID: streamID, turnID: turnID) }
                    }
                default:
                    emitError("请在系统设置中允许 Ripple 使用麦克风", streamID: streamID, turnID: currentState().turnID, fatal: true)
                }
            } else {
                let session = AVAudioSession.sharedInstance()
                switch session.recordPermission {
                case .granted: begin(locale: locale, streamID: streamID)
                case .undetermined:
                    session.requestRecordPermission { [weak self] _ in
                        self?.queue.async { self?.authorize(locale: locale, streamID: streamID, turnID: turnID) }
                    }
                default:
                    emitError("请在系统设置中允许 Ripple 使用麦克风", streamID: streamID, turnID: currentState().turnID, fatal: true)
                }
            }
        default:
            emitError("请在系统设置中允许 Ripple 使用语音识别", streamID: streamID, turnID: currentState().turnID, fatal: true)
        }
    }

    private func begin(locale: String, streamID: Int) {
        guard currentState().streamID == streamID else { return }
        let rec = SFSpeechRecognizer(locale: Locale(identifier: locale))
        guard let rec, rec.isAvailable || rec.supportsOnDeviceRecognition else {
            emitError("语音识别暂不可用", streamID: streamID, turnID: currentState().turnID, fatal: true)
            return
        }
        recognizer = rec
        do {
            let audio = AVAudioEngine()
            let node = audio.inputNode
            let vp: Bool
            do {
                try node.setVoiceProcessingEnabled(true)
                vp = true
            } catch {
                vp = false
            }
            gate.lock()
            vpEnabled = vp
            gate.unlock()
            let format = node.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                emitError("麦克风通道未就绪", streamID: streamID, turnID: currentState().turnID, fatal: true)
                return
            }
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.taskHint = .dictation
            req.addsPunctuation = true
            let speechMode = RippleSpeechMode.current
            let onDevice = (speechMode == .onDevice) && rec.supportsOnDeviceRecognition
            req.requiresOnDeviceRecognition = onDevice
            if locale.lowercased().hasPrefix("zh") {
                req.contextualStrings = ["小白", "酒馆", "人物卡", "工作区", "DeepSeek", "Ripple", "白璃", "星霜书屋"]
            }
            request = req
            engine = audio
            gate.lock()
            tapRequest = req
            lastMeterTime = 0
            gate.unlock()

            node.removeTap(onBus: 0)
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                guard let self, buffer.frameLength > 0 else { return }
                self.gate.lock()
                // A previous tap can still be draining as the next microphone stream opens.
                guard self.activeStreamID == streamID, let target = self.tapRequest else {
                    self.gate.unlock()
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                let shouldMeter = now - self.lastMeterTime >= 0.06
                if shouldMeter { self.lastMeterTime = now }
                target.append(buffer)
                self.gate.unlock()
                guard shouldMeter else { return }
                let count = Int(buffer.frameLength)
                let step = max(1, count / 128)
                var sum: Float = 0
                var sampled = 0
                if let data = buffer.floatChannelData?[0] {
                    for i in stride(from: 0, to: count, by: step) {
                        let s = data[i]; sum += s * s; sampled += 1
                    }
                } else if let data = buffer.int16ChannelData?[0] {
                    let scale = Float(Int16.max)
                    for i in stride(from: 0, to: count, by: step) {
                        let s = Float(data[i]) / scale; sum += s * s; sampled += 1
                    }
                } else if let data = buffer.int32ChannelData?[0] {
                    let scale = Float(Int32.max)
                    for i in stride(from: 0, to: count, by: step) {
                        let s = Float(data[i]) / scale; sum += s * s; sampled += 1
                    }
                } else { return }
                let level = min(1.0, max(0.0, Double(sqrt(sum / Float(max(1, sampled)))) * 7.5))
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.currentState().streamID == streamID else { return }
                    self.onLevel?(level)
                }
            }
            task = rec.recognitionTask(with: req) { [weak self] result, error in
                guard let self else { return }
                self.queue.async {
                    let state = self.currentState()
                    guard state.streamID == streamID else { return }
                    let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !text.isEmpty && text != self.latest {
                        self.latest = text
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.currentState().streamID == streamID else { return }
                            self.onPartial?(text)
                        }
                    }
                    if result?.isFinal == true {
                        let final = self.latest
                        let tid = state.turnID
                        self.teardownLocked(cancelTask: false)
                        if !final.isEmpty {
                            DispatchQueue.main.async { [weak self] in self?.onFinal?(tid, final) }
                        } else {
                            DispatchQueue.main.async { [weak self] in self?.onEmpty?(tid) }
                        }
                    } else if let error = error as NSError? {
                        let hadText = self.latest
                        let wasCommitting = self.committing
                        let tid = state.turnID
                        self.teardownLocked(cancelTask: true)
                        if wasCommitting && !hadText.isEmpty {
                            DispatchQueue.main.async { [weak self] in self?.onFinal?(tid, hadText) }
                        } else if error.code == 1110 {
                            DispatchQueue.main.async { [weak self] in self?.onEmpty?(tid) }
                        } else {
                            // Explicit cancellations already invalidated the stream above.
                            // An unexpected cancellation still needs to restart listening.
                            DispatchQueue.main.async { [weak self] in self?.onError?(tid, "语音识别中断，请重试", false) }
                        }
                    }
                }
            }
            audio.prepare()
            try audio.start()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let st = self.currentState()
                guard st.streamID == streamID else { return }
                self.onReady?(st.turnID, onDevice)
            }
        } catch {
            emitError("无法启动麦克风", streamID: streamID, turnID: currentState().turnID, fatal: true)
        }
    }

    func stopAndCommit() {
        queue.async { [weak self] in
            guard let self else { return }
            let state = self.currentState()
            guard state.streamID >= 0, !self.committing else { return }
            self.committing = true
            let text = self.latest
            let hadTask = self.task != nil
            self.closeTapOnly()
            if !hadTask {
                self.teardownLocked(cancelTask: false)
                if !text.isEmpty {
                    DispatchQueue.main.async { [weak self] in self?.onFinal?(state.turnID, text) }
                } else {
                    DispatchQueue.main.async { [weak self] in self?.onEmpty?(state.turnID) }
                }
                return
            }
            let snapStream = state.streamID
            let timeoutSec: TimeInterval = self.request?.requiresOnDeviceRecognition == true ? 1.8 : 4.5
            self.queue.asyncAfter(deadline: .now() + timeoutSec) { [weak self] in
                guard let self else { return }
                let cur = self.currentState()
                guard cur.streamID == snapStream, self.committing else { return }
                let captured = self.latest
                self.teardownLocked(cancelTask: true)
                if !captured.isEmpty {
                    DispatchQueue.main.async { [weak self] in self?.onFinal?(cur.turnID, captured) }
                } else {
                    DispatchQueue.main.async { [weak self] in self?.onEmpty?(cur.turnID) }
                }
            }
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.teardownLocked(cancelTask: true)
        }
    }

    private func closeTapOnly() {
        gate.lock()
        let active = tapRequest
        tapRequest = nil
        gate.unlock()
        active?.endAudio()
        engine?.inputNode.removeTap(onBus: 0)
        if engine?.isRunning == true { engine?.stop() }
        engine = nil
    }

    private func teardownLocked(cancelTask: Bool) {
        setStream(-1, turnID: -1)
        closeTapOnly()
        if cancelTask { task?.cancel() }
        task = nil
        request = nil
    }

    private func emitError(_ message: String, streamID: Int, turnID: Int, fatal: Bool) {
        guard currentState().streamID == streamID else { return }
        teardownLocked(cancelTask: true)
        DispatchQueue.main.async { [weak self] in
            self?.onError?(turnID, message, fatal)
        }
    }
}
