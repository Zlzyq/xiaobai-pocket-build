import AVFoundation
import Foundation
import Speech
import WebKit

/// Rock-solid dictation built strictly on Apple's highest-level public APIs:
/// - `AVAudioRecorder` writes 16 kHz mono AAC `.m4a` straight to disk (zero `AVAudioEngine`
///   tap locks, zero `setVoiceProcessingEnabled` Bluetooth deadlocks, zero 0 Hz format crashes).
/// - On stop, releases `AVAudioSession` immediately so system audio resumes cleanly.
/// - Cloud mode uploads `.m4a` to `/api/stt` with a strict 8 s timeout; if unavailable,
///   falls back seamlessly to iOS 26+ `SpeechAnalyzer`/`SpeechTranscriber` or `SFSpeechURLRecognitionRequest`.
/// - Apple / offline modes use iOS 26+ `SpeechAnalyzer` (`analyzeSequence(from:)`) directly
///   on the flushed file, warming assets in the background without blocking the first tap.
final class SpeechCapture {
    typealias Output = (_ callback: String, _ value: Any, _ captureID: String) -> Void

    private final class Turn {
        let id: String
        let locale: String
        let mode: RippleSpeechMode
        let serverOrigin: URL?
        var recorder: AVAudioRecorder?
        var meterTimer: DispatchSourceTimer?
        var audioURL: URL?
        var ownsSession = false
        var ending = false
        var transcribeTask: Task<Void, Never>?

        init(id: String, locale: String, mode: RippleSpeechMode, serverOrigin: URL?) {
            self.id = id
            self.locale = locale
            self.mode = mode
            self.serverOrigin = serverOrigin
        }

        func stopMeter() {
            meterTimer?.cancel()
            meterTimer = nil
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
    private var current: Turn?
    // Guard against stop/cancel arriving on the queue before start/authorize finishes.
    private var stoppedIDs: [String] = []
    private var resetObserver: NSObjectProtocol?

    private static let cloudTimeoutSeconds: Double = 6.0
    private static let localTimeoutSeconds: Double = 5.0

    private func markStopped(_ id: String) {
        guard !id.isEmpty, !stoppedIDs.contains(id) else { return }
        stoppedIDs.append(id)
        if stoppedIDs.count > 32 { stoppedIDs.removeFirst(stoppedIDs.count - 32) }
    }

    init(serverOrigin: @escaping () -> URL? = { nil }, output: @escaping Output) {
        self.serverOrigin = serverOrigin
        self.output = output
        resetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            self?.queue.async {
                guard let self, let turn = self.current else { return }
                self.fail(turn, "音频服务已重置，请重新按住说话")
            }
        }
    }

    deinit {
        if let resetObserver { NotificationCenter.default.removeObserver(resetObserver) }
    }

    func start(id: String, locale: String) {
        let mode = RippleSpeechMode.current
        let origin = serverOrigin()
        queue.async { [weak self] in
            guard let self else { return }
            if self.stoppedIDs.contains(id) {
                self.output("__onNativeSpeechEnd", true, id)
                return
            }
            if let old = self.current { self.dispose(old) }
            let turn = Turn(id: id, locale: locale, mode: mode, serverOrigin: origin)
            self.current = turn
            self.authorize(turn)
        }
    }

    private func authorize(_ turn: Turn) {
        guard current === turn, !turn.ending, !stoppedIDs.contains(turn.id) else { return }
        let cloudCapable = turn.mode == .cloud && turn.serverOrigin != nil

        // Request Speech permission only when local Apple recognition is required;
        // cloud `/api/stt` needs microphone access alone.
        if !cloudCapable {
            let speechStatus = SFSpeechRecognizer.authorizationStatus()
            if speechStatus == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                    self?.queue.async { self?.authorize(turn) }
                }
                return
            }
            if speechStatus != .authorized {
                fail(turn, "请在系统设置中允许 Ripple 使用语音识别")
                return
            }
        }

        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                beginRecording(turn)
            case .undetermined:
                AVAudioApplication.requestRecordPermission { [weak self] _ in
                    self?.queue.async { self?.authorize(turn) }
                }
            default:
                fail(turn, "请在系统设置中允许 Ripple 使用麦克风")
            }
        } else {
            let session = AVAudioSession.sharedInstance()
            switch session.recordPermission {
            case .granted:
                beginRecording(turn)
            case .undetermined:
                session.requestRecordPermission { [weak self] _ in
                    self?.queue.async { self?.authorize(turn) }
                }
            default:
                fail(turn, "请在系统设置中允许 Ripple 使用麦克风")
            }
        }
    }

    private func beginRecording(_ turn: Turn) {
        guard current === turn, !turn.ending, !stoppedIDs.contains(turn.id) else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            #if compiler(>=6.2)
            let options: AVAudioSession.CategoryOptions = [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP]
            #else
            let options: AVAudioSession.CategoryOptions = [.duckOthers, .defaultToSpeaker, .allowBluetooth]
            #endif
            guard try RippleAudioSessionCoordinator.activate("dictation", configure: {
                try session.setCategory(.playAndRecord, mode: .default, options: options)
                try session.setActive(true)
            }) else {
                fail(turn, "通话中暂不支持语音输入")
                return
            }
            turn.ownsSession = true

            let fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("ripple-stt-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
                AVEncoderBitRateKey: 32_000
            ]
            let recorder = try AVAudioRecorder(url: fileURL, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord(), recorder.record() else {
                try? FileManager.default.removeItem(at: fileURL)
                fail(turn, "启动录音失败，请检查麦克风权限")
                return
            }
            turn.audioURL = fileURL
            turn.recorder = recorder

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.07, repeating: 0.07)
            timer.setEventHandler { [weak self, weak turn] in
                guard let self, let turn, self.current === turn, !turn.ending,
                      let rec = turn.recorder, rec.isRecording else { return }
                rec.updateMeters()
                let db = max(-60.0, Double(rec.averagePower(forChannel: 0)))
                let normalized = min(1.0, max(0.06, pow(10.0, db / 36.0)))
                self.output("__onNativeSpeechLevel", normalized, turn.id)
            }
            turn.meterTimer = timer
            timer.resume()
            output("__onNativeSpeechReady", true, turn.id)
        } catch {
            fail(turn, "启动录音失败，请检查麦克风或音频设备")
        }
    }

    /// Stops whichever recording is currently active right away (zero JS round-trip).
    func stopCurrentImmediately(cancel: Bool) {
        queue.async { [weak self] in
            guard let self, let turn = self.current else { return }
            self.markStopped(turn.id)
            if cancel {
                self.output("__onNativeSpeechEnd", true, turn.id)
                self.dispose(turn)
                return
            }
            self.finishRecording(turn)
        }
    }

    func stop(id: String, cancel: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.markStopped(id)
            guard let turn = self.current, turn.id == id else { return }
            if cancel {
                self.output("__onNativeSpeechEnd", true, turn.id)
                self.dispose(turn)
                return
            }
            self.finishRecording(turn)
        }
    }

    private func finishRecording(_ turn: Turn) {
        guard !turn.ending else { return }
        turn.ending = true
        turn.stopMeter()

        let duration = turn.recorder?.currentTime ?? 0
        turn.recorder?.stop()
        turn.recorder = nil
        releaseSession(turn)
        output("__onNativeSpeechEnd", true, turn.id)

        guard let fileURL = turn.audioURL, duration >= 0.22 else {
            output("__onNativeSpeechError", "", turn.id)
            dispose(turn)
            return
        }
        turn.audioURL = nil // Ownership transferred to transcribeTask.

        let mode = turn.mode
        let origin = turn.serverOrigin
        let localeID = turn.locale
        turn.transcribeTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer { try? FileManager.default.removeItem(at: fileURL) }
            let text = await Self.transcribe(fileURL: fileURL, localeID: localeID, mode: mode, origin: origin)
            guard !Task.isCancelled, let self else { return }
            self.queue.async {
                guard self.current === turn else { return }
                if let text, !text.isEmpty {
                    self.output("__onNativeSpeechFinal", text, turn.id)
                } else {
                    self.output("__onNativeSpeechError", "", turn.id)
                }
                self.dispose(turn)
            }
        }
    }

    func interrupt(notify: Bool) {
        queue.async { [weak self] in
            guard let self, let turn = self.current else { return }
            if notify { self.fail(turn, "录音被中断，请重新按住说话") }
            else { self.dispose(turn) }
        }
    }

    private func fail(_ turn: Turn, _ message: String) {
        output("__onNativeSpeechError", message, turn.id)
        dispose(turn)
    }

    private func releaseSession(_ turn: Turn) {
        guard turn.ownsSession else { return }
        turn.ownsSession = false
        RippleAudioSessionCoordinator.release("dictation")
    }

    private func dispose(_ turn: Turn) {
        if current === turn { current = nil }
        turn.transcribeTask?.cancel()
        turn.transcribeTask = nil
        turn.stopMeter()
        turn.recorder?.stop()
        turn.recorder = nil
        turn.removeTempAudio()
        releaseSession(turn)
    }

    // MARK: - Bounded Transcription Pipeline

    private static func transcribe(fileURL: URL, localeID: String, mode: RippleSpeechMode, origin: URL?) async -> String? {
        if mode == .cloud, let origin {
            if let cloud = await withTimeout(seconds: cloudTimeoutSeconds, {
                await transcribeViaCloudSTT(fileURL: fileURL, origin: origin)
            }) {
                return cloud
            }
            guard !Task.isCancelled else { return nil }
            // Seamless local fallback if cloud `/api/stt` times out or is unavailable.
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return nil }
        }
        return await withTimeout(seconds: localTimeoutSeconds) {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                if let modern = await transcribeWithSpeechAnalyzer(fileURL: fileURL, localeID: localeID) {
                    return modern
                }
            }
            #endif
            return await transcribeWithLegacyURLRequest(fileURL: fileURL, localeID: localeID, onDeviceOnly: mode == .onDevice)
        }
    }

    private static func withTimeout(seconds: Double, _ operation: @escaping @Sendable () async -> String?) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private static func transcribeWithSpeechAnalyzer(fileURL: URL, localeID: String) async -> String? {
        let requested = Locale(identifier: localeID)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            return nil
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let status = await AssetInventory.status(forModules: [transcriber])
        if status != .installed {
            if status == .supported {
                // Warm Apple's on-device model in the background; never stall this turn.
                Task.detached(priority: .utility) {
                    let bgTranscriber = SpeechTranscriber(locale: locale, preset: .transcription)
                    if let req = try? await AssetInventory.assetInstallationRequest(supporting: [bgTranscriber]) {
                        try? await req.downloadAndInstall()
                    }
                }
            }
            return nil
        }
        guard let audioFile = try? AVAudioFile(forReading: fileURL) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task<String, Never> {
            var finalized: [String] = []
            var latest = ""
            do {
                for try await result in transcriber.results {
                    let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty {
                        latest = piece
                        if result.isFinal { finalized.append(piece) }
                    }
                }
            } catch {
                // Cancellation or EOF returns whatever text was already recognized.
            }
            let joined = finalized.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? latest : joined
        }
        do {
            _ = try await analyzer.analyzeSequence(from: audioFile)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            return nil
        }
        let text = await collector.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
    #endif

    private static func transcribeWithLegacyURLRequest(fileURL: URL, localeID: String, onDeviceOnly: Bool) async -> String? {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
              recognizer.isAvailable || recognizer.supportsOnDeviceRecognition else {
            return nil
        }
        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = onDeviceOnly && recognizer.supportsOnDeviceRecognition
        if localeID.lowercased().hasPrefix("zh") {
            request.contextualStrings = ["小白", "酒馆", "人物卡", "工作区", "DeepSeek", "Ripple", "白璃", "星霜书屋"]
        }
        return await withCheckedContinuation { continuation in
            var resumed = false
            let lock = NSLock()
            let finish: (String?) -> Void = { value in
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: value)
            }
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(text.isEmpty ? nil : text)
                } else if error != nil {
                    let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish((text?.isEmpty == false) ? text : nil)
                }
            }
            if Task.isCancelled {
                task.cancel()
                finish(nil)
            }
        }
    }

    private static func transcribeViaCloudSTT(fileURL: URL, origin: URL) async -> String? {
        guard let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = origin.host, !host.isEmpty,
              origin.user == nil, origin.password == nil else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = origin.port
        comps.path = "/api/stt"
        guard let endpoint = comps.url,
              let audioData = try? Data(contentsOf: fileURL),
              audioData.count >= 300, audioData.count <= 15_000_000,
              !Task.isCancelled else { return nil }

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
        guard let body = try? JSONSerialization.data(withJSONObject: [
            "audioBase64": audioData.base64EncodedString(),
            "mimeType": "audio/mp4"
        ]) else { return nil }

        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: cloudTimeoutSeconds)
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
            return nil
        }
    }
}
