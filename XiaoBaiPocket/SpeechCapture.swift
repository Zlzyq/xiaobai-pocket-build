import AVFoundation
import Speech

/// All recording lifecycle changes run on one queue. Permission dialogs, delayed
/// route retries and recognizer callbacks must still belong to the same press.
final class SpeechCapture {
    typealias Output = (_ callback: String, _ value: Any, _ captureID: String) -> Void

    private final class Turn {
        let id: String
        let locale: String
        var engine: AVAudioEngine?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var ownsSession = false
        var ending = false
        var heardAudio = false
        var latest = ""
        var lastPartial: TimeInterval = 0
        var pendingPartial = false
        var published = ""

        // The tap runs on Core Audio's thread. endAudio must never race append.
        private let gate = NSLock()
        private var input: SFSpeechAudioBufferRecognitionRequest?
        private var lastMeter: TimeInterval = 0
        private var sawAudio = false

        init(id: String, locale: String) {
            self.id = id
            self.locale = locale
        }

        func accept(_ request: SFSpeechAudioBufferRecognitionRequest) {
            gate.lock()
            input = request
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
            guard let input else { gate.unlock(); return nil }
            input.append(buffer)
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
            return min(1.0, max(0.06, Double(sqrt(sum / Float(count))) * 8.5))
        }

        func endInput() {
            gate.lock()
            let active = input
            input = nil
            gate.unlock()
            guard let active else { return }
            // Signal the last audio buffer as soon as the append gate is closed.
            active.endAudio()
            engine?.inputNode.removeTap(onBus: 0)
            if engine?.isRunning == true { engine?.stop() }
            engine = nil
        }
    }

    private let queue = DispatchQueue(label: "com.xiaobai.pocket.speech", qos: .userInitiated)
    private let output: Output
    private var recognizer: SFSpeechRecognizer?
    private var current: Turn?
    private static let noSpeechDetectedCode = 1110
    private var configObserver: NSObjectProtocol?
    private var resetObserver: NSObjectProtocol?

    init(output: @escaping Output) {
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
        queue.async { [weak self] in
            guard let self else { return }
            if let old = self.current { self.dispose(old, cancel: true) }
            let turn = Turn(id: id, locale: locale)
            self.current = turn
            self.authorize(turn)
        }
    }

    private func authorize(_ turn: Turn) {
        guard current === turn else { return }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.authorize(turn) }
            }
        case .authorized:
            if #available(iOS 17.0, *) {
                switch AVAudioApplication.shared.recordPermission {
                case .granted:
                    begin(turn, retry: false)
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
                    begin(turn, retry: false)
                case .undetermined:
                    session.requestRecordPermission { [weak self] _ in
                        guard let self else { return }
                        self.queue.async { self.authorize(turn) }
                    }
                default:
                    fail(turn, "请在系统设置中允许 Ripple 使用麦克风")
                }
            }
        default:
            fail(turn, "请在系统设置中允许 Ripple 使用语音识别")
        }
    }

    private func begin(_ turn: Turn, retry: Bool) {
        guard current === turn, !turn.ending else { return }
        if recognizer?.locale.identifier != Locale(identifier: turn.locale).identifier {
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: turn.locale))
        }
        guard let recognizer, recognizer.isAvailable || recognizer.supportsOnDeviceRecognition else {
            fail(turn, "语音识别暂不可用，请稍后再试")
            return
        }
        do {
            guard RippleAudioSessionCoordinator.acquire("dictation") else {
                fail(turn, "通话中暂不支持语音输入")
                return
            }
            if !turn.ownsSession {
                let session = AVAudioSession.sharedInstance()
                #if compiler(>=6.2)
                let options: AVAudioSession.CategoryOptions = [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP]
                #else
                let options: AVAudioSession.CategoryOptions = [.duckOthers, .defaultToSpeaker, .allowBluetooth]
                #endif
                try session.setCategory(.playAndRecord, mode: .spokenAudio, options: options)
                // dispose must restore the category even if activation fails.
                turn.ownsSession = true
                try session.setActive(true)
            }
            let engine = AVAudioEngine()
            let node = engine.inputNode
            let format = node.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                if retry {
                    fail(turn, "麦克风通道尚未就绪，请检查耳机连接后重试")
                } else {
                    queue.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                        self?.begin(turn, retry: true)
                    }
                }
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            // Never silently downgrade on-device privacy across future turns.
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            if turn.locale.lowercased().hasPrefix("zh") {
                request.contextualStrings = ["小白", "酒馆", "人物卡", "工作区", "DeepSeek", "Ripple"]
            }
            turn.request = request
            turn.engine = engine
            turn.accept(request)
            node.removeTap(onBus: 0)
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak turn] buffer, _ in
                guard let self, let turn, let level = turn.append(buffer) else { return }
                self.queue.async {
                    guard self.current === turn, !turn.ending else { return }
                    turn.heardAudio = true
                    self.output("__onNativeSpeechLevel", level, turn.id)
                }
            }
            turn.task = recognizer.recognitionTask(with: request) { [weak self, weak turn] result, error in
                guard let self, let turn else { return }
                self.queue.async {
                    guard self.current === turn else { return }
                    let text = result?.bestTranscription.formattedString ?? ""
                    let changed = !text.isEmpty && text != turn.latest
                    if changed { turn.latest = text }
                    if let error = error as NSError? {
                        #if DEBUG
                        print("[SpeechCapture] error \(error.domain) \(error.code): \(error.localizedDescription)")
                        #endif
                        let hint = error.domain == NSURLErrorDomain ? "语音服务连接失败，请检查网络" :
                            error.code == Self.noSpeechDetectedCode ? "没听清，请靠近麦克风重试" :
                            turn.request?.requiresOnDeviceRecognition == true ? "离线语音识别中断，请检查系统语言包后重试" :
                            "语音识别中断，请稍后重试"
                        self.fail(turn, hint)
                    } else if result?.isFinal == true && !text.isEmpty {
                        self.complete(turn)
                    } else if result?.isFinal == true {
                        self.fail(turn, "没听清，请再说一次")
                    } else if changed && !turn.ending {
                        self.publishPartial(turn)
                    }
                }
            }
            engine.prepare()
            try engine.start()
            output("__onNativeSpeechReady", true, turn.id)
        } catch {
            // A failed category change leaves only the coordinator to release.
            if !turn.ownsSession { _ = RippleAudioSessionCoordinator.release("dictation") }
            fail(turn, "启动录音失败，请检查麦克风或音频设备")
        }
    }

    private func publishPartial(_ turn: Turn) {
        guard !turn.pendingPartial else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let remaining = 0.05 - (now - turn.lastPartial)
        if remaining <= 0 {
            turn.lastPartial = now
            turn.published = turn.latest
            output("__onNativeSpeechPartial", turn.latest, turn.id)
            return
        }
        // Keep the newest partial even when no more callbacks arrive in this burst.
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
            guard turn.request != nil else {
                self.fail(turn, "麦克风尚未就绪，请重新按住说话")
                return
            }
            // A release may land between two throttled recognition updates.
            if !turn.latest.isEmpty && turn.latest != turn.published {
                turn.published = turn.latest
                self.output("__onNativeSpeechPartial", turn.latest, turn.id)
            }
            turn.ending = true
            turn.endInput()
            // endAudio already signals EOF. Keep consuming the response,
            // including any partial arriving just after the finger lifts.
            self.queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, self.current === turn else { return }
                let heard = turn.heardAudio || turn.didHearAudio()
                self.fail(turn, heard ? "转写超时，请检查网络后重试" : "没有收到录音，请检查麦克风或耳机")
            }
        }
    }

    func interrupt(notify: Bool) {
        queue.async { [weak self] in
            guard let self, let turn = self.current else { return }
            if notify { self.fail(turn, "录音被中断，请重新按住说话") }
            else { self.dispose(turn, cancel: true) }
        }
    }

    private func fail(_ turn: Turn, _ message: String) {
        if !turn.latest.isEmpty && turn.latest != turn.published {
            output("__onNativeSpeechPartial", turn.latest, turn.id)
        }
        output("__onNativeSpeechError", message, turn.id)
        dispose(turn, cancel: true)
    }

    private func complete(_ turn: Turn) {
        // Hand off the transcript before AVAudioSession restores background audio.
        output("__onNativeSpeechFinal", turn.latest, turn.id)
        dispose(turn, cancel: false)
    }

    private func dispose(_ turn: Turn, cancel: Bool) {
        current = nil
        turn.endInput()
        if cancel { turn.task?.cancel() }
        turn.task = nil
        turn.request = nil
        guard turn.ownsSession else { return }
        turn.ownsSession = false
        guard RippleAudioSessionCoordinator.release("dictation") else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            #if DEBUG
            print("[Ripple] AVAudioSession restore failed: \(error.localizedDescription)")
            #endif
        }
    }
}
