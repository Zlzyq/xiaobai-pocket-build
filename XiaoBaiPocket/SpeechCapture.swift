import AVFoundation
import Speech
import WebKit

/// Industry-benchmark hybrid speech capture:
/// - `.cloud` (default): dual-track hardware-AGC `.voiceChat` recording to AAC `.m4a`
///   (fallback PCM `.wav`) uploaded to the user's server `/api/stt` (SenseVoice / Whisper)
///   for maximum sensitivity and accuracy, while running Apple online `SFSpeechRecognizer`
///   simultaneously for live preview and zero-friction fallback.
/// - `.appleCloud`: Apple online server-assisted recognition with automatic punctuation
///   and silent mid-hold restart on silence (`1110`).
/// - `.onDevice`: pure Apple on-device offline recognition.
///
/// Never pops up nagging re-record modals when no speech was heard — silent taps close cleanly.
final class SpeechCapture {
    typealias Output = (_ callback: String, _ value: Any, _ captureID: String) -> Void

    private final class Turn {
        let id: String
        let locale: String
        let mode: RippleSpeechMode
        let serverOrigin: URL?
        var engine: AVAudioEngine?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var ownsSession = false
        var ending = false
        var heardAudio = false
        var accumulatedPrefix = ""
        var segmentLatest = ""
        var lastPartial: TimeInterval = 0
        var pendingPartial = false
        var published = ""
        var appleRestartCount = 0
        var appleFinished = false
        var waitingAppleFallback = false
        var cloudTask: Task<Void, Never>?
        var audioURL: URL?
        var audioMimeType: String = "audio/mp4"
        var sampleRate: Double = 0

        // Core Audio tap runs on a real-time thread. Never race append vs close.
        private let gate = NSLock()
        private var input: SFSpeechAudioBufferRecognitionRequest?
        private var audioFile: AVAudioFile?
        private var recordedFrames: Int64 = 0
        private var lastMeter: TimeInterval = 0
        private var sawAudio = false

        init(id: String, locale: String, mode: RippleSpeechMode, serverOrigin: URL?) {
            self.id = id
            self.locale = locale
            self.mode = mode
            self.serverOrigin = serverOrigin
        }

        var fullTranscript: String {
            let prefix = accumulatedPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            let seg = segmentLatest.trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.isEmpty { return seg }
            if seg.isEmpty { return prefix }
            return prefix + seg
        }

        var recordedDuration: Double {
            gate.lock()
            let frames = recordedFrames
            gate.unlock()
            return sampleRate > 0 ? Double(frames) / sampleRate : 0
        }

        func accept(_ request: SFSpeechAudioBufferRecognitionRequest?) {
            gate.lock()
            input = request
            gate.unlock()
        }

        func attachFile(_ file: AVAudioFile, url: URL, mimeType: String, sampleRate: Double) {
            self.audioURL = url
            self.audioMimeType = mimeType
            self.sampleRate = sampleRate
            gate.lock()
            audioFile = file
            recordedFrames = 0
            gate.unlock()
        }

        func didHearAudio() -> Bool {
            gate.lock()
            let heard = sawAudio
            gate.unlock()
            return heard
        }

        func append(_ buffer: AVAudioPCMBuffer) -> Double? {
            guard buffer.frameLength > 0 else { return nil }
            gate.lock()
            let activeInput = input
            let activeFile = audioFile
            if activeInput == nil && activeFile == nil {
                gate.unlock()
                return nil
            }
            activeInput?.append(buffer)
            if let activeFile {
                do {
                    try activeFile.write(from: buffer)
                    recordedFrames += Int64(buffer.frameLength)
                } catch {
                    // Drop file capture on write failure; Apple live track continues.
                    audioFile = nil
                }
            }
            sawAudio = true
            let now = ProcessInfo.processInfo.systemUptime
            let meter = now - lastMeter >= 0.07
            if meter { lastMeter = now }
            gate.unlock()

            guard meter else { return nil }
            let frames = Int(buffer.frameLength)
            let step = max(1, frames / 128)
            var sum: Float = 0
            var count = 0
            if let data = buffer.floatChannelData?[0] {
                for i in stride(from: 0, to: frames, by: step) {
                    let s = data[i]; sum += s * s; count += 1
                }
            } else if let data = buffer.int16ChannelData?[0] {
                let scale = Float(Int16.max)
                for i in stride(from: 0, to: frames, by: step) {
                    let s = Float(data[i]) / scale; sum += s * s; count += 1
                }
            } else if let data = buffer.int32ChannelData?[0] {
                let scale = Float(Int32.max)
                for i in stride(from: 0, to: frames, by: step) {
                    let s = Float(data[i]) / scale; sum += s * s; count += 1
                }
            } else {
                return nil
            }
            guard count > 0 else { return nil }
            return min(1.0, max(0.06, Double(sqrt(sum / Float(count))) * 9.5))
        }

        /// Closes the tap, signals EOF to Apple speech, and deallocates `AVAudioFile`
        /// so MP4/WAV headers are cleanly flushed to disk before cloud upload.
        func endInput() {
            gate.lock()
            let active = input
            input = nil
            audioFile = nil
            gate.unlock()
            active?.endAudio()
            engine?.inputNode.removeTap(onBus: 0)
            if engine?.isRunning == true { engine?.stop() }
            engine = nil
        }

        func removeTempAudio() {
            guard let url = audioURL else { return }
            audioURL = nil
            try? FileManager.default.removeItem(at: url)
        }
    }

    private let queue = DispatchQueue(label: "com.xiaobai.pocket.speech", qos: .userInitiated)
    private let serverOrigin: () -> URL?
    private let output: Output
    private var recognizer: SFSpeechRecognizer?
    private var current: Turn?
    private static let noSpeechDetectedCode = 1110
    private static let maxMidHoldRestarts = 3
    private var configObserver: NSObjectProtocol?
    private var resetObserver: NSObjectProtocol?

    init(serverOrigin: @escaping () -> URL? = { nil }, output: @escaping Output) {
        self.serverOrigin = serverOrigin
        self.output = output
        // Preload only the recognizer. Do not activate the microphone at launch.
        queue.async { [weak self] in
            self?.recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        }
        let nc = NotificationCenter.default
        resetObserver = nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: AVAudioSession.sharedInstance(), queue: nil) { [weak self] _ in
            self?.queue.async {
                guard let self, let turn = self.current else { return }
                self.fail(turn, "音频服务已重置，请重新按住说话")
            }
        }
        configObserver = nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] note in
            self?.queue.async {
                guard let self, let turn = self.current, let eng = turn.engine, note.object as AnyObject? === eng else { return }
                if !turn.ending { self.fail(turn, "音频设备已切换，请重新按住说话") }
            }
        }
    }

    deinit {
        let nc = NotificationCenter.default
        if let configObserver { nc.removeObserver(configObserver) }
        if let resetObserver { nc.removeObserver(resetObserver) }
    }

    func start(id: String, locale: String) {
        let mode = RippleSpeechMode.current
        let origin = serverOrigin()
        queue.async { [weak self] in
            guard let self else { return }
            if let old = self.current { self.dispose(old, cancel: true) }
            let turn = Turn(id: id, locale: locale, mode: mode, serverOrigin: origin)
            self.current = turn
            self.authorize(turn)
        }
    }

    private func authorize(_ turn: Turn) {
        guard current === turn else { return }
        let cloudCapable = turn.mode == .cloud && turn.serverOrigin != nil
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        if speechStatus == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.authorize(turn) }
            }
            return
        }
        // In cloud mode, microphone alone is sufficient even if Apple Speech permission was denied.
        if speechStatus != .authorized && !cloudCapable {
            fail(turn, "请在系统设置中允许 Ripple 使用语音识别")
            return
        }
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                begin(turn, retry: false, allowAppleSpeech: speechStatus == .authorized)
            case .undetermined:
                AVAudioApplication.requestRecordPermission { [weak self] _ in
                    guard let self else { return }
                    self.queue.async { self.authorize(turn) }
                }
            default:
                fail(turn, "请在系统设置中允许 Ripple 使用麦克风")
            }
        } else {
            let session = AVAudioSession.sharedInstance()
            switch session.recordPermission {
            case .granted:
                begin(turn, retry: false, allowAppleSpeech: speechStatus == .authorized)
            case .undetermined:
                session.requestRecordPermission { [weak self] _ in
                    guard let self else { return }
                    self.queue.async { self.authorize(turn) }
                }
            default:
                fail(turn, "请在系统设置中允许 Ripple 使用麦克风")
            }
        }
    }

    private func begin(_ turn: Turn, retry: Bool, allowAppleSpeech: Bool) {
        guard current === turn, !turn.ending else { return }
        let cloudEnabled = turn.mode == .cloud && turn.serverOrigin != nil

        var activeRecognizer: SFSpeechRecognizer?
        if allowAppleSpeech {
            if recognizer?.locale.identifier != Locale(identifier: turn.locale).identifier {
                recognizer = SFSpeechRecognizer(locale: Locale(identifier: turn.locale))
            }
            if let rec = recognizer, rec.isAvailable || rec.supportsOnDeviceRecognition {
                activeRecognizer = rec
            }
        }
        if !cloudEnabled && activeRecognizer == nil {
            fail(turn, "语音识别暂不可用，请稍后再试")
            return
        }

        do {
            if !turn.ownsSession {
                let session = AVAudioSession.sharedInstance()
                #if compiler(>=6.2)
                let options: AVAudioSession.CategoryOptions = [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP]
                #else
                let options: AVAudioSession.CategoryOptions = [.duckOthers, .defaultToSpeaker, .allowBluetooth]
                #endif
                guard try RippleAudioSessionCoordinator.activate("dictation", configure: {
                    // `.voiceChat` engages Apple's hardware AGC & noise suppression for much better soft-voice sensitivity.
                    try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
                    try session.setActive(true)
                }) else {
                    fail(turn, "通话中暂不支持语音输入")
                    return
                }
                turn.ownsSession = true
            }
            let engine = AVAudioEngine()
            let node = engine.inputNode
            // Enable Voice Processing I/O before reading outputFormat so format reflects the active hardware graph.
            try? node.setVoiceProcessingEnabled(true)
            let format = node.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                if retry {
                    fail(turn, "麦克风通道尚未就绪，请检查耳机连接后重试")
                } else {
                    queue.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                        self?.begin(turn, retry: true, allowAppleSpeech: allowAppleSpeech)
                    }
                }
                return
            }

            turn.engine = engine

            // Track 1 (Cloud mode): record compressed AAC `.m4a` (fallback PCM `.wav`) for `/api/stt`.
            var fileReady = false
            if cloudEnabled {
                fileReady = prepareAudioFile(for: turn, format: format)
            }
            if !fileReady && activeRecognizer == nil {
                fail(turn, "录音初始化失败，请重试")
                return
            }

            // Track 2: start Apple live recognizer (online for `.cloud`/`.appleCloud`, offline for `.onDevice`).
            if let rec = activeRecognizer {
                startAppleTask(for: turn, recognizer: rec)
            }

            node.removeTap(onBus: 0)
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak turn] buffer, _ in
                guard let self, let turn, let level = turn.append(buffer) else { return }
                self.queue.async {
                    guard self.current === turn, !turn.ending else { return }
                    turn.heardAudio = true
                    self.output("__onNativeSpeechLevel", level, turn.id)
                }
            }
            engine.prepare()
            try engine.start()
            output("__onNativeSpeechReady", true, turn.id)
        } catch {
            fail(turn, "启动录音失败，请检查麦克风或音频设备")
        }
    }

    private func prepareAudioFile(for turn: Turn, format: AVAudioFormat) -> Bool {
        let dir = FileManager.default.temporaryDirectory
        let baseName = "ripple-stt-\(UUID().uuidString)"
        let m4aURL = dir.appendingPathComponent("\(baseName).m4a")
        let bitRate = format.sampleRate <= 16_000 ? 24_000 : (format.sampleRate <= 24_000 ? 32_000 : 48_000)
        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            AVEncoderBitRateKey: bitRate
        ]
        if let file = try? AVAudioFile(forWriting: m4aURL, settings: aacSettings,
                                       commonFormat: format.commonFormat, interleaved: format.isInterleaved) {
            turn.attachFile(file, url: m4aURL, mimeType: "audio/mp4", sampleRate: format.sampleRate)
            return true
        }
        try? FileManager.default.removeItem(at: m4aURL)

        let wavURL = dir.appendingPathComponent("\(baseName).wav")
        if let file = try? AVAudioFile(forWriting: wavURL, settings: format.settings,
                                       commonFormat: format.commonFormat, interleaved: format.isInterleaved) {
            turn.attachFile(file, url: wavURL, mimeType: "audio/wav", sampleRate: format.sampleRate)
            return true
        }
        try? FileManager.default.removeItem(at: wavURL)
        return false
    }

    private func startAppleTask(for turn: Turn, recognizer: SFSpeechRecognizer) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        let useOnDevice = (turn.mode == .onDevice) && recognizer.supportsOnDeviceRecognition
        request.requiresOnDeviceRecognition = useOnDevice
        if turn.locale.lowercased().hasPrefix("zh") {
            request.contextualStrings = ["小白", "酒馆", "人物卡", "工作区", "DeepSeek", "Ripple", "白璃", "星霜书屋"]
        }
        turn.request = request
        turn.segmentLatest = ""
        turn.appleFinished = false
        turn.accept(request)

        turn.task = recognizer.recognitionTask(with: request) { [weak self, weak turn] result, error in
            guard let self, let turn else { return }
            self.queue.async {
                guard self.current === turn, turn.request === request else { return }
                let segText = result?.bestTranscription.formattedString ?? ""
                if !segText.isEmpty { turn.segmentLatest = segText }
                let combined = turn.fullTranscript
                let changed = !combined.isEmpty && combined != turn.published

                if let error = error as NSError? {
                    #if DEBUG
                    print("[SpeechCapture] Apple ASR \(error.domain) \(error.code): \(error.localizedDescription)")
                    #endif
                    // While the user is still holding/speaking, never kill the recording on a brief silence (1110)
                    // or transient Apple hiccup — seamlessly preserve transcript and restart recognition.
                    if !turn.ending {
                        if error.code == Self.noSpeechDetectedCode || turn.mode == .cloud {
                            if !turn.segmentLatest.isEmpty {
                                turn.accumulatedPrefix = turn.fullTranscript
                                turn.segmentLatest = ""
                            }
                            if turn.appleRestartCount < Self.maxMidHoldRestarts, turn.engine?.isRunning == true {
                                turn.appleRestartCount += 1
                                turn.task?.cancel()
                                turn.task = nil
                                self.startAppleTask(for: turn, recognizer: recognizer)
                                return
                            }
                            // Cloud recording keeps running even if Apple preview stops.
                            if turn.mode == .cloud && turn.audioURL != nil {
                                turn.accept(nil)
                                turn.request = nil
                                turn.task = nil
                                turn.appleFinished = true
                                return
                            }
                        }
                        if !combined.isEmpty {
                            self.publishPartial(turn)
                        }
                        // Non-recoverable Apple error in non-cloud mode: silently dismiss if empty, else keep partial.
                        if error.code == Self.noSpeechDetectedCode {
                            self.finishSilentlyOrWithTranscript(turn)
                        } else {
                            let hint = error.domain == NSURLErrorDomain ? "语音服务连接失败，请检查网络" :
                                useOnDevice ? "离线语音识别中断，可在设置切换云端识别" :
                                "语音识别中断，请稍后重试"
                            self.fail(turn, hint)
                        }
                        return
                    }

                    // Ending phase:
                    turn.appleFinished = true
                    if turn.mode == .cloud && turn.cloudTask != nil {
                        // Cloud `/api/stt` upload is in flight; let it decide the final outcome.
                        return
                    }
                    self.finishSilentlyOrWithTranscript(turn)
                    return
                }

                if result?.isFinal == true {
                    turn.appleFinished = true
                    if turn.mode == .cloud && turn.cloudTask != nil {
                        // Cloud upload is still running; hold Apple final as backup.
                        return
                    }
                    if turn.ending || turn.waitingAppleFallback {
                        self.finishSilentlyOrWithTranscript(turn)
                    } else if !combined.isEmpty {
                        // Apple finalized early (e.g. 50s limit) while user still holds mic.
                        if turn.mode == .cloud && turn.audioURL != nil {
                            turn.accumulatedPrefix = combined
                            turn.segmentLatest = ""
                            turn.accept(nil)
                            turn.request = nil
                            turn.task = nil
                            self.publishPartial(turn)
                        } else {
                            self.complete(turn, text: combined)
                        }
                    }
                } else if changed && !turn.ending {
                    self.publishPartial(turn)
                }
            }
        }
    }

    private func publishPartial(_ turn: Turn) {
        guard !turn.pendingPartial else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let remaining = 0.05 - (now - turn.lastPartial)
        if remaining <= 0 {
            let text = turn.fullTranscript
            guard !text.isEmpty else { return }
            turn.lastPartial = now
            turn.published = text
            output("__onNativeSpeechPartial", text, turn.id)
            return
        }
        turn.pendingPartial = true
        queue.asyncAfter(deadline: .now() + remaining) { [weak self] in
            guard let self, self.current === turn, !turn.ending else { return }
            turn.pendingPartial = false
            self.publishPartial(turn)
        }
    }

    func stop(id: String, cancel: Bool) {
        queue.async { [weak self] in
            guard let self, let turn = self.current, turn.id == id else { return }
            if cancel {
                self.dispose(turn, cancel: true)
                return
            }
            guard !turn.ending else { return }
            guard turn.request != nil || turn.audioURL != nil else {
                self.fail(turn, "麦克风尚未就绪，请重新按住说话")
                return
            }
            let liveText = turn.fullTranscript
            if !liveText.isEmpty && liveText != turn.published {
                turn.published = liveText
                self.output("__onNativeSpeechPartial", liveText, turn.id)
            }
            turn.ending = true
            let duration = turn.recordedDuration
            // Closes tap, ends Apple request, and flushes AVAudioFile headers cleanly to disk.
            turn.endInput()

            // Cloud path: upload recorded audio to `/api/stt` (SenseVoice / Whisper) if audio was captured.
            if turn.mode == .cloud, let origin = turn.serverOrigin, let fileURL = turn.audioURL, duration >= 0.22 {
                let mimeType = turn.audioMimeType
                turn.audioURL = nil // Ownership transferred to cloudTask (guaranteed cleanup in defer).
                turn.cloudTask = Task.detached(priority: .userInitiated) { [weak self] in
                    defer { try? FileManager.default.removeItem(at: fileURL) }
                    let cloudText = await Self.transcribeViaCloudSTT(fileURL: fileURL, mimeType: mimeType, origin: origin)
                    guard let self else { return }
                    self.queue.async {
                        guard self.current === turn else { return }
                        turn.cloudTask = nil
                        if let cloudText, !cloudText.isEmpty {
                            self.complete(turn, text: cloudText)
                            return
                        }
                        // Cloud unavailable / 503 / empty -> seamlessly fall back to Apple online result.
                        let fallback = turn.fullTranscript
                        if !fallback.isEmpty {
                            self.complete(turn, text: fallback)
                            return
                        }
                        if turn.task != nil && !turn.appleFinished {
                            turn.waitingAppleFallback = true
                            self.queue.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                                guard let self, self.current === turn else { return }
                                self.finishSilentlyOrWithTranscript(turn)
                            }
                            return
                        }
                        self.finishSilentlyOrWithTranscript(turn)
                    }
                }
                return
            }

            // Short accidental tap or non-cloud mode: remove any temp audio and finalize via Apple track.
            turn.removeTempAudio()
            if turn.task == nil || turn.appleFinished {
                self.finishSilentlyOrWithTranscript(turn)
                return
            }
            let waitSec: TimeInterval = (turn.mode == .onDevice) ? 2.4 : 4.5
            self.queue.asyncAfter(deadline: .now() + waitSec) { [weak self] in
                guard let self, self.current === turn else { return }
                self.finishSilentlyOrWithTranscript(turn)
            }
        }
    }

    private static func transcribeViaCloudSTT(fileURL: URL, mimeType: String, origin: URL) async -> String? {
        guard let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = origin.host, !host.isEmpty,
              origin.user == nil, origin.password == nil else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = origin.port
        comps.path = "/api/stt"
        guard let endpoint = comps.url else { return nil }

        guard let audioData = try? Data(contentsOf: fileURL),
              audioData.count >= 300, audioData.count <= 15_000_000 else { return nil }
        guard !Task.isCancelled else { return nil }

        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
                    continuation.resume(returning: list)
                }
            }
        }
        guard !Task.isCancelled else { return nil }

        let allowed = cookies.filter {
            ["pa_session", "pa_device"].contains($0.name) && $0.path == "/" &&
            $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == host.lowercased() &&
            (!$0.isSecure || scheme == "https")
        }
        let payload: [String: Any] = [
            "audioBase64": audioData.base64EncodedString(),
            "mimeType": mimeType
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        req.httpMethod = "POST"
        for (k, v) in HTTPCookie.requestHeaderFields(with: allowed) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let client = URLSession(configuration: config, delegate: DirectDownload(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }

        do {
            let (data, response) = try await client.data(for: req)
            guard !Task.isCancelled,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["ok"] as? Bool == true,
                  let text = (json["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return nil
            }
            return text
        } catch {
            #if DEBUG
            print("[SpeechCapture] /api/stt fallback triggered: \(error.localizedDescription)")
            #endif
            return nil
        }
    }

    func interrupt(notify: Bool) {
        queue.async { [weak self] in
            guard let self, let turn = self.current else { return }
            if notify { self.fail(turn, "录音被中断，请重新按住说话") }
            else { self.dispose(turn, cancel: true) }
        }
    }

    /// Delivers any recognized text; if genuinely silent, closes the recording HUD cleanly
    /// with an empty error string so no fallback dictation popup or nagging alert appears.
    private func finishSilentlyOrWithTranscript(_ turn: Turn) {
        let text = turn.fullTranscript
        if !text.isEmpty {
            complete(turn, text: text)
        } else {
            output("__onNativeSpeechError", "", turn.id)
            dispose(turn, cancel: true)
        }
    }

    private func fail(_ turn: Turn, _ message: String) {
        let text = turn.fullTranscript
        if !text.isEmpty && text != turn.published {
            output("__onNativeSpeechPartial", text, turn.id)
        }
        output("__onNativeSpeechError", message, turn.id)
        dispose(turn, cancel: true)
    }

    private func complete(_ turn: Turn, text: String) {
        // Hand off the transcript before AVAudioSession restores background audio.
        output("__onNativeSpeechFinal", text, turn.id)
        dispose(turn, cancel: false)
    }

    private func dispose(_ turn: Turn, cancel: Bool) {
        current = nil
        turn.cloudTask?.cancel()
        turn.cloudTask = nil
        turn.endInput()
        if cancel { turn.task?.cancel() }
        turn.task = nil
        turn.request = nil
        turn.removeTempAudio()
        guard turn.ownsSession else { return }
        turn.ownsSession = false
        RippleAudioSessionCoordinator.release("dictation")
    }
}
