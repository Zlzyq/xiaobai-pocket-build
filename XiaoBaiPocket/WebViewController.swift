import AVFoundation
import BackgroundTasks
import Network
import SafariServices
import UIKit
import SwiftUI
import UserNotifications
import WebKit

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

final class WebViewController: UIViewController {
    private static let savedURLKey = "pocket_saved_server_url_v1"
    private static let launchStyleKey = "pocket_launch_style_v1"
    private static let launchSkinKey = "pocket_launch_skin_v1"
    private static let launchCustomHexKey = "pocket_launch_custom_hex_v1"
    static func themeBackground(mode: String, accent: String) -> UIColor {
        if mode == "auto" {
            return UIColor { traits in
                let resolved = traits.userInterfaceStyle == .dark ? "dark" : "light"
                return UIColor(pocketHex: RippleMeta.backgroundHex(mode: resolved, accent: accent))
            }
        }
        return UIColor(pocketHex: RippleMeta.backgroundHex(mode: mode, accent: accent))
    }

    private let composer = RippleComposer()
    var loadingRecentThumbnails = false
    var recentRequests = Set<String>()
    private let ripple = RippleScene()
    private var chatHost: UIHostingController<RippleChat>?
    let launchEntry = RippleLaunchEntry()
    private var entryDelay: DispatchWorkItem?
    private var pageReady = false
    private var entryOrigin: URL?
    private(set) var webView: WKWebView!
    private var currentStatusBarStyle: UIStatusBarStyle = .lightContent
    private var lastKeyboardHeight: CGFloat = 0
    private let pathMonitor = NWPathMonitor()
    private var networkRoute: String?
    private var routeChange: DispatchWorkItem?
    private var retryOnConnection = false
    private var spinnerWorkItem: DispatchWorkItem?
    private var frameProbe: CADisplayLink?
    private var probeID = 0
    private var probeStart: CFTimeInterval = 0
    private var probeLast: CFTimeInterval = 0
    private var probeGaps = [Double]()
    private let completionWatch = RippleCompletionWatch()
    private var streamBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundSince: Date?
    private var needsWebReload = false
    // Process recovery lives only in memory. Never put a private draft in UserDefaults.
    private var interruptedChat: (url: URL, account: String, scope: String, mode: String, id: String, text: String)?
    private var terminateTimestamps: [TimeInterval] = []
    private var editingExistingURL = false
    private static let allowedExternalSchemes: Set<String> = [
        "tel", "sms", "mailto", "iosamap", "amapuri", "baidumap",
        "taobao", "tmall", "openapp.jdmobile", "pinduoduo", "weixin",
        "alipays", "imeituan", "dianping"
    ]

    private static let allowedSpeechCallbacks: Set<String> = [
        "__onNativeSpeechLevel", "__onNativeSpeechPartial", "__onNativeSpeechFinal",
        "__onNativeSpeechError", "__onNativeSpeechReady", "__onNativeSpeechEnd"
    ]

    private lazy var speech = SpeechCapture(serverOrigin: { [weak self] in self?.resolvedServerURL() }) { [weak self] callback, value, id in
        guard Self.allowedSpeechCallbacks.contains(callback),
              let data = try? JSONSerialization.data(withJSONObject: [value, id]),
              let args = String(data: data, encoding: .utf8) else { return }
        let js = "window.\(callback)?.(...\(args));"
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Never let a late callback paint over the next recording or cross-origin page.
            if !id.isEmpty, self.ripple.meter.captureID == id {
                if callback == "__onNativeSpeechLevel", let level = value as? NSNumber {
                    self.ripple.meter.level = min(1, max(0, level.doubleValue))
                } else if callback == "__onNativeSpeechPartial" || callback == "__onNativeSpeechFinal" {
                    self.ripple.meter.transcript = value as? String ?? ""
                }
            }
            guard let url = self.webView?.url, RippleOrigin.matches(url, self.resolvedServerURL()) else { return }
            self.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // Offline / First-Run Overlay
    private let overlayView = UIView()
    private let overlayCard = UIView()
    private let overlayTitle = UILabel()
    private let overlaySubtitle = UILabel()
    private let urlField = UITextField()
    private let primaryButton = UIButton(type: .system)
    private let secondaryButton = UIButton(type: .system)

    // Customizable 120Hz Native Launch Transition Screen
    private let launchOverlay = UIView()
    private let launchCanvas = LaunchAnimationView()
    private var launchClock = RippleLaunchClock()
    private var launchDeadline: DispatchWorkItem?
    private var launchNavigation: WKNavigation?
    private var launchSequence = 0
    private var launchDismissed = false
    private var suppressLaunchMotion: Bool {
        resolvedLaunchStyle() == "none" || UIAccessibility.isReduceMotionEnabled
    }
    var pickerRequestID: String?

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return currentStatusBarStyle
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        ripple.trimPreviews()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let display = UserDefaults.standard.dictionary(forKey: RippleMeta.displayKey) as? [String: String]
        let savedMode = display?["mode"] ?? "dark"
        let accent = display?["accent"] ?? "deepseek"
        overrideUserInterfaceStyle = savedMode == "light" ? .light : (savedMode == "auto" ? .unspecified : .dark)
        currentStatusBarStyle = savedMode == "light" ? .darkContent : (savedMode == "auto" ? .default : .lightContent)
        view.backgroundColor = Self.themeBackground(mode: savedMode, accent: accent)

        setupWebView(savedMode: savedMode, accent: accent)
        view.addSubview(composer)
        composer.output = { [weak self] packet in
            guard let self, let url = self.webView.url,
                  RippleOrigin.matches(url, self.resolvedServerURL()) else { return }
            self.webView.callAsyncJavaScript("window.__rippleEditor?.(packet)",
                arguments: ["packet":packet], in: nil, in: .page, completionHandler: nil)
        }
        ripple.output = { [weak self] packet in
            self?.sendSceneCommand(packet)
        }
        ripple.phoneTransport = { [weak self] packet in
            guard let self, let origin = self.resolvedServerURL(), let url = self.webView.url,
                  RippleOrigin.matches(url, origin) else { throw URLError(.badURL) }
            let result = try await self.webView.callAsyncJavaScript(
                "return await window.__rippleSceneAction?.(packet)",
                arguments: ["packet":packet], in: nil, contentWorld: .page)
            guard let result = result as? String, let current = self.webView.url,
                  RippleOrigin.matches(current, origin), self.resolvedServerURL() == origin else {
                throw URLError(.networkConnectionLost)
            }
            return result
        }
        ripple.stopVoiceNow = { [weak self] cancel in
            guard let self else { return }
            self.ripple.meter.captureID = ""
            self.speech.stopCurrentImmediately(cancel: cancel)
        }
        ripple.transfer = { [weak self] packet in
            guard let self, let url = self.webView.url,
                  RippleOrigin.matches(url, self.resolvedServerURL()) else { return false }
            guard !Task.isCancelled else { return false }
            // AsyncStream finishes once, including when cancellation races the JS callback.
            let stream = AsyncStream<Bool>(bufferingPolicy: .bufferingOldest(1)) { reply in
                let timeout = Task { @MainActor in
                    do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
                    reply.finish()
                }
                reply.onTermination = { _ in timeout.cancel() }
                self.webView.callAsyncJavaScript("return await window.__rippleSceneAction?.(packet)",
                    arguments: ["packet":packet], in: nil, in: .page) { result in
                    if case let .success(value) = result { reply.yield(value as? Bool == true) }
                    reply.finish()
                }
            }
            for await ok in stream { return ok && !Task.isCancelled }
            return false
        }
        ripple.input.field.output = { [weak self] packet in
            guard let self else { return }
            if packet["event"] as? String == "submit" {
                if packet["stop"] as? Bool == true {
                    self.ripple.cancelReplyTiming()
                } else if let mode = self.ripple.meta?.mode {
                    self.ripple.beginReplyTiming(mode: mode)
                }
                self.ripple.input.submitted.send(())
            }
            if packet["event"] as? String == "height", let h = packet["height"] as? CGFloat {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ripple.meta != nil, self.ripple.input.field.matches(packet) else { return }
                    if self.ripple.input.height != h {
                        withTransaction(Transaction(animation: nil)) {
                            self.ripple.input.height = h
                        }
                    }
                }
                return
            }
            if packet["event"] as? String == "edit" {
                let input = self.ripple.input
                if input.hasText != input.field.hasContent { input.hasText = input.field.hasContent }
            }
            self.composer.output?(packet)
        }
        setupOverlay()
        setupLaunchTransition()
        setupKeyboardObservers()
        setupLifecycleObservers()
        bootApp()
        observeNetworkRoute()
    }

    deinit {
        stopProbe()
        launchDeadline?.cancel()
        routeChange?.cancel()
        pathMonitor.cancel()
        NotificationCenter.default.removeObserver(self)
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "pocketNative")
    }

    // MARK: - Setup

    // Only sample during an explicit measurement. Keep frame traffic off the JS bridge.
    private func stopProbe() {
        frameProbe?.invalidate()
        frameProbe = nil
        probeGaps.removeAll(keepingCapacity: false)
    }

    private func startProbe(id: Int) {
        stopProbe()
        probeID = id
        probeStart = CACurrentMediaTime() + 0.4
        probeLast = 0
        let proxy = RippleDisplayLinkProxy(target: self) { [weak self] link in
            self?.sampleFrame(link)
        }
        let link = CADisplayLink(target: proxy, selector: #selector(RippleDisplayLinkProxy.tick(_:)))
        let maxFPS = Float(view.window?.windowScene?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maxFPS), maximum: maxFPS, preferred: maxFPS)
        frameProbe = link
        link.add(to: .main, forMode: .common)
    }

    private func sampleFrame(_ link: CADisplayLink) {
        guard link === frameProbe, link.timestamp >= probeStart else { return }
        if probeLast > 0 { probeGaps.append((link.timestamp - probeLast) * 1000) }
        probeLast = link.timestamp
        guard link.timestamp - probeStart >= 12, !probeGaps.isEmpty else { return }
        let sorted = probeGaps.sorted()
        stopProbe()
        let result: [String: Any] = [
            "id": probeID, "median": sorted[sorted.count / 2],
            "p95": sorted[sorted.count * 95 / 100],
            "maximum": view.window?.windowScene?.screen.maximumFramesPerSecond ?? 60,
            "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: result),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__onNativeFrames?.(\(json))", completionHandler: nil)
    }

    private static func jsStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let raw = String(data: data, encoding: .utf8),
              raw.count >= 2 else { return "\"\"" }
        return String(raw.dropFirst().dropLast())
    }

    private func setupWebView(savedMode: String, accent: String) {
        let bootBgLine = savedMode == "auto" ? "" : "document.documentElement.style.backgroundColor = '\(RippleMeta.backgroundHex(mode: savedMode, accent: accent))';"
        let savedWsID = UserDefaults.standard.string(forKey: "ripple.dsh.preferredWorkspaceID") ?? ""
        let savedWsPath = UserDefaults.standard.string(forKey: "ripple.dsh.preferredWorkspacePath") ?? ""
        let expandThinking = UserDefaults.standard.bool(forKey: "ripple.progress.expand") ? 1 : 0
        let userContent = WKUserContentController()
        let bootScript = WKUserScript(
            source: """
            window.__XIAOBAI_NATIVE_IOS__ = true;
            window.__RIPPLE_NATIVE_EDITOR__ = 1;
            window.__RIPPLE_UI__ = 1;
            window.__RIPPLE_V2__ = 1;
            window.__RIPPLE_FILE_LINKS__ = 1;
            window.__RIPPLE_NATIVE_USAGE__ = 1;
            window.__RIPPLE_HISTORY__ = 1;
            window.__RIPPLE_PHONE_FLOW__ = 1;
            window.__RIPPLE_MESSAGE_MENU__ = 1;
            window.__RIPPLE_DELTA__ = 1;
            window.__RIPPLE_TEXT_APPEND__ = 1;
            window.__RIPPLE_RECENT_IDS__ = 1;
            window.__RIPPLE_RECEIPTS__ = 1;
            window.__RIPPLE_TASK_LINKS__ = 1;
            window.__RIPPLE_VOICE_SEND__ = \(UserDefaults.standard.object(forKey: "ripple.voice.release") as? Bool == false ? 0 : 1);
            window.__RIPPLE_PREFERRED_DSH_WS_ID__ = \(Self.jsStringLiteral(savedWsID));
            window.__RIPPLE_PREFERRED_DSH_WS_PATH__ = \(Self.jsStringLiteral(savedWsPath));
            window.__RIPPLE_EXPAND_THINKING__ = \(expandThinking);
            window.__RIPPLE_LOCAL_CHAT__ = 1;
            window.__RIPPLE_FRESH_CHAT__ = 1;
            window.__RIPPLE_PICKER_VERSION__ = 2;
            window.__RIPPLE_BODY_SIZE__ = \(readingSize);
            window.__XIAOBAI_FRAME_PROBE__ = true;
            window.__XIAOBAI_NATIVE_FILE_SHARE__ = true;
            window.__XIAOBAI_NATIVE_PHOTO_PICKER__ = true;
            window.__XIAOBAI_NATIVE_NOTIFY__ = true;
            window.__XIAOBAI_NATIVE_RECENT_PHOTOS__ = true;
            window.__XIAOBAI_NATIVE_SPEECH__ = true;
            window.__XIAOBAI_SPEECH_VERSION__ = 2;
            window.__RIPPLE_CLOUD_SPEECH__ = 1;
            if (document.documentElement) {
              document.documentElement.classList.add('native-ios-app');
              \(bootBgLine)
            }
            (function () {
              var s = document.createElement('style');
              s.id = 'ripple-ios-nozoom';
              s.textContent = 'html.native-ios-app :is(input,textarea,select){font-size:max(16px,1em)!important;-webkit-text-size-adjust:100%}';
              (document.head || document.documentElement).appendChild(s);
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContent.addUserScript(bootScript)
        userContent.add(WeakScriptMessageProxy(self), name: "pocketNative")

        let config = WKWebViewConfiguration()
        config.userContentController = userContent
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.ignoresViewportScaleLimits = false
        // Require user gesture for media playback so WebKit never grabs AVAudioSession on boot & kills background music!
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // Non-opaque WebView + adaptive underPageBackgroundColor + alpha=0 until first frame commits = zero flash.
        let initialBg = view.backgroundColor
        webView.isOpaque = false
        webView.alpha = 0
        webView.backgroundColor = initialBg
        webView.scrollView.backgroundColor = initialBg
        if #available(iOS 15.0, *) {
            webView.underPageBackgroundColor = initialBg
        }
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.scrollView.bouncesZoom = false
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 1.0
        webView.scrollView.keyboardDismissMode = .interactive
        webView.scrollView.delaysContentTouches = false
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.delegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        if #available(iOS 16.4, *) {
            #if DEBUG
            webView.isInspectable = true
            #else
            webView.isInspectable = false
            #endif
        }

        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    private func setupOverlay() {
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.backgroundColor = .systemBackground
        overlayView.isHidden = true

        overlayCard.translatesAutoresizingMaskIntoConstraints = false
        overlayCard.backgroundColor = .secondarySystemBackground
        overlayCard.layer.cornerRadius = 22
        overlayCard.layer.borderWidth = 0

        overlayTitle.font = .preferredFont(forTextStyle: .headline)
        overlayTitle.adjustsFontForContentSizeCategory = true
        overlayTitle.textColor = .label
        overlayTitle.textAlignment = .center
        overlayTitle.numberOfLines = 0

        overlaySubtitle.font = .preferredFont(forTextStyle: .subheadline)
        overlaySubtitle.adjustsFontForContentSizeCategory = true
        overlaySubtitle.textColor = .secondaryLabel
        overlaySubtitle.textAlignment = .center
        overlaySubtitle.numberOfLines = 0

        urlField.backgroundColor = .tertiarySystemFill
        urlField.textColor = .label
        urlField.tintColor = .label
        urlField.font = .preferredFont(forTextStyle: .body)
        urlField.adjustsFontForContentSizeCategory = true
        urlField.layer.cornerRadius = 12
        urlField.layer.borderWidth = 0
        urlField.keyboardType = .URL
        urlField.textContentType = .URL
        urlField.accessibilityLabel = "访问地址"
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.clearButtonMode = .whileEditing
        urlField.returnKeyType = .go
        urlField.attributedPlaceholder = NSAttributedString(
            string: "https://你的访问地址",
            attributes: [.foregroundColor: UIColor.placeholderText]
        )
        urlField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        urlField.leftViewMode = .always
        urlField.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        urlField.rightViewMode = .unlessEditing
        urlField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        urlField.addTarget(self, action: #selector(handlePrimaryAction), for: .editingDidEndOnExit)

        primaryButton.backgroundColor = .label
        primaryButton.setTitleColor(.systemBackground, for: .normal)
        primaryButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        primaryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        primaryButton.layer.cornerRadius = 14
        primaryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        primaryButton.addTarget(self, action: #selector(handlePrimaryAction), for: .touchUpInside)

        secondaryButton.setTitleColor(.secondaryLabel, for: .normal)
        secondaryButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        secondaryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        secondaryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        secondaryButton.addTarget(self, action: #selector(handleSecondaryAction), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            overlayTitle,
            overlaySubtitle,
            urlField,
            primaryButton,
            secondaryButton
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(18, after: overlaySubtitle)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let overlayScroll = UIScrollView()
        overlayScroll.translatesAutoresizingMaskIntoConstraints = false
        overlayScroll.keyboardDismissMode = .interactive
        overlayScroll.alwaysBounceVertical = false

        overlayCard.addSubview(stack)
        overlayScroll.addSubview(overlayCard)
        overlayView.addSubview(overlayScroll)
        view.addSubview(overlayView)

        let centerCard = overlayCard.centerYAnchor.constraint(equalTo: overlayScroll.frameLayoutGuide.centerYAnchor, constant: -16)
        centerCard.priority = .defaultLow
        NSLayoutConstraint.activate([
            overlayView.topAnchor.constraint(equalTo: view.topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            overlayScroll.topAnchor.constraint(equalTo: overlayView.safeAreaLayoutGuide.topAnchor),
            overlayScroll.bottomAnchor.constraint(equalTo: overlayView.keyboardLayoutGuide.topAnchor),
            overlayScroll.leadingAnchor.constraint(equalTo: overlayView.safeAreaLayoutGuide.leadingAnchor),
            overlayScroll.trailingAnchor.constraint(equalTo: overlayView.safeAreaLayoutGuide.trailingAnchor),

            overlayCard.topAnchor.constraint(greaterThanOrEqualTo: overlayScroll.contentLayoutGuide.topAnchor, constant: 16),
            overlayCard.bottomAnchor.constraint(lessThanOrEqualTo: overlayScroll.contentLayoutGuide.bottomAnchor, constant: -16),
            centerCard,
            overlayCard.centerXAnchor.constraint(equalTo: overlayScroll.frameLayoutGuide.centerXAnchor),
            overlayCard.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            overlayCard.leadingAnchor.constraint(greaterThanOrEqualTo: overlayScroll.frameLayoutGuide.leadingAnchor, constant: 20),
            overlayCard.trailingAnchor.constraint(lessThanOrEqualTo: overlayScroll.frameLayoutGuide.trailingAnchor, constant: -20),

            stack.topAnchor.constraint(equalTo: overlayCard.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: overlayCard.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: overlayCard.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: overlayCard.trailingAnchor, constant: -20)
        ])
    }

    private func resolvedLaunchStyle() -> String {
        let raw = UserDefaults.standard.string(forKey: Self.launchStyleKey) ?? "pistons"
        let valid: Set<String> = ["pistons", "voxels", "matrix", "ribbon", "none"]
        return valid.contains(raw) ? raw : "pistons"
    }

    private func resolvedLaunchSkin() -> String {
        let raw = UserDefaults.standard.string(forKey: Self.launchSkinKey) ?? "mono"
        let valid: Set<String> = ["ice", "mono", "sakura", "emerald", "amber", "violet", "custom"]
        return valid.contains(raw) ? raw : "mono"
    }

    private static func validLaunchHex(_ value: String) -> Bool {
        value.utf8.count == 7 && value.first == "#" && value.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    private func resolvedLaunchCustomHex() -> String {
        let raw = (UserDefaults.standard.string(forKey: Self.launchCustomHexKey) ?? "#4D6BFE").trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.validLaunchHex(raw) ? raw : "#4D6BFE"
    }

    private func setupLaunchTransition() {
        launchOverlay.translatesAutoresizingMaskIntoConstraints = false
        launchOverlay.backgroundColor = view.backgroundColor
        launchOverlay.isOpaque = true
        launchOverlay.isUserInteractionEnabled = false

        launchCanvas.translatesAutoresizingMaskIntoConstraints = false
        launchCanvas.styleId = resolvedLaunchStyle()
        launchCanvas.skinId = resolvedLaunchSkin()
        launchCanvas.customHex = resolvedLaunchCustomHex()

        // The launch scene uses exactly the same chat view as the connected page.
        launchCanvas.alpha = 0.16
        launchOverlay.addSubview(launchCanvas)
        view.addSubview(launchOverlay)
        launchEntry.translatesAutoresizingMaskIntoConstraints = false
        launchOverlay.addSubview(launchEntry)
        launchEntry.install(in: self)
        launchEntry.historyServer = { [weak self] in self?.resolvedServerURL() }
        launchEntry.pickPhotos = { [weak self] limit, id in
            self?.pickerRequestID = "local:" + id
            self?.presentNativePhotoPicker(limit: limit)
        }
        launchEntry.onChange = { [weak self] in
            guard let self else { return }
            self.finishLaunchIfReady()
        }
        launchEntry.onTimeout = { [weak self] in self?.offerLaunchExit() }
        launchEntry.retryConnection = { [weak self] in self?.retryInitialLoad(manual: true) }
        launchEntry.editAddress = { [weak self] in
            self?.retryOnConnection = false
            self?.handleSecondaryAction()
        }
        NSLayoutConstraint.activate([
            launchEntry.topAnchor.constraint(equalTo: launchOverlay.topAnchor),
            launchEntry.bottomAnchor.constraint(equalTo: launchOverlay.bottomAnchor),
            launchEntry.leadingAnchor.constraint(equalTo: launchOverlay.leadingAnchor),
            launchEntry.trailingAnchor.constraint(equalTo: launchOverlay.trailingAnchor),
            launchOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            launchOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            launchOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            launchOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            launchCanvas.topAnchor.constraint(equalTo: launchOverlay.topAnchor),
            launchCanvas.bottomAnchor.constraint(equalTo: launchOverlay.bottomAnchor),
            launchCanvas.leadingAnchor.constraint(equalTo: launchOverlay.leadingAnchor),
            launchCanvas.trailingAnchor.constraint(equalTo: launchOverlay.trailingAnchor)
        ])

        startLaunchAnimations()
    }

    private func startLaunchAnimations() {
        let style = resolvedLaunchStyle()
        launchCanvas.styleId = style
        launchCanvas.skinId = resolvedLaunchSkin()
        launchCanvas.customHex = resolvedLaunchCustomHex()
        // The local chat already covers the loading page. No hidden display link.
        launchCanvas.isHidden = true
        launchOverlay.isHidden = false
        launchOverlay.alpha = 1
        launchDismissed = false
        launchCanvas.stop()
    }

    private func setupKeyboardObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    // Use the user's iOS reading size for Chinese and Latin body text.
    // Keep the composer large enough to avoid automatic zoom when focused.
    private var readingSize: CGFloat {
        min(48, max(15, UIFont.preferredFont(forTextStyle: .body).pointSize))
    }

    @objc private func updateReadingSize() {
        let script = "document.documentElement.style.setProperty('--ios-body', '\(readingSize)px')"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    // A Wi-Fi to cellular handoff may not emit WebKit's online event. Collapse
    // transient route changes, then resume the existing turn without reloading.
    private func observeNetworkRoute() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let route: String
            if path.status != .satisfied { route = "offline" }
            else if path.usesInterfaceType(.wifi) { route = "wifi" }
            else if path.usesInterfaceType(.cellular) { route = "cellular" }
            else { route = "other" }
            DispatchQueue.main.async { self?.routeChanged(to: route) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.xiaobai.pocket.route"))
    }

    private func routeChanged(to route: String) {
        let previous = networkRoute
        guard previous != route else { return }
        networkRoute = route
        routeChange?.cancel()
        guard previous != nil, route != "offline" else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.networkRoute == route,
                  UIApplication.shared.applicationState == .active else { return }
            if self.retryOnConnection && self.overlayView.isHidden {
                self.retryInitialLoad()
                return
            }
            // A pending TCP/TLS handshake cannot move to the new route.
            if self.awaitingLaunch && self.launchClock.committed == nil,
               let url = self.resolvedServerURL() {
                self.load(url: url)
                return
            }
            guard self.overlayView.isHidden, !self.webView.isLoading,
                  let url = self.webView.url, RippleOrigin.matches(url, self.resolvedServerURL()) else { return }
            self.webView.evaluateJavaScript("window.__onNativeRouteChange?.()", completionHandler: nil)
        }
        routeChange = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
    }

    private func retryInitialLoad(manual: Bool = false) {
        guard retryOnConnection, overlayView.isHidden, !pageReady,
              !launchEntry.handoff, let url = resolvedServerURL() else { return }
        if !manual && (networkRoute == "offline" || UIApplication.shared.applicationState != .active) { return }
        load(url: url)
    }

    private var awaitingLaunch: Bool {
        !launchDismissed && overlayView.isHidden && !pageReady && !retryOnConnection && !launchEntry.handoff
    }

    // URLRequest's timeout alone doesn't cover stalled subresources or a
    // missing bridge callback. Only the initial, unsent page may be stopped.
    private func setLaunchDeadline(_ seconds: TimeInterval) {
        launchDeadline?.cancel()
        let sequence = launchSequence
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.launchSequence == sequence, self.awaitingLaunch else { return }
            self.scheduleReconnect()
            self.webView.stopLoading()
        }
        launchDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: deadline)
    }

    private func scheduleReconnect() {
        guard awaitingLaunch else { return }
        launchDeadline?.cancel()
        spinnerWorkItem?.cancel()
        entryDelay?.cancel()
        retryOnConnection = true
        launchEntry.connection(ready: false, failed: true)
        guard backgroundSince == nil, networkRoute != "offline" else { return }
        let retry = DispatchWorkItem { [weak self] in self?.retryInitialLoad() }
        entryDelay = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + launchClock.retryDelay, execute: retry)
    }

    private func setupLifecycleObservers() {
        NotificationCenter.default.addObserver(self, selector: #selector(openTasksIfRequested),
            name: Notification.Name("ripple.openTasks"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(prepareCompletionWatch),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(endCompletionWatch),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateReadingSize),
            name: UIContentSizeCategory.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCallAudioAcquired),
            name: Notification.Name("ripple.callAudioAcquired"),
            object: nil
        )
    }

    @objc private func handleCallAudioAcquired() {
        speech.interrupt(notify: true)
    }

    @objc private func handleAudioInterruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              raw == AVAudioSession.InterruptionType.began.rawValue else { return }
        speech.interrupt(notify: true)
    }

    @objc private func prepareCompletionWatch() {
        RippleReceipts.shared.cancel()
        completionWatch.stop()
        guard let url = webView.url, RippleOrigin.matches(url, resolvedServerURL()),
              let watches = ripple.meta?.watches, !watches.isEmpty else { return }
        let fallback = RippleReceipts.shared.begin(Array(watches.prefix(12)), url: url)
        if !fallback.isEmpty {
            completionWatch.prepare(fallback, url: url, webView: webView, deviceToken: resolvedDeviceToken(for: url))
        }
    }

    @objc private func endCompletionWatch() {
        RippleReceipts.shared.cancel()
        completionWatch.stop()
        if retryOnConnection { retryInitialLoad() }
        openTasksIfRequested()
    }

    @objc private func openTasksIfRequested() {
        guard let pending = AppDelegate.pendingTask, chatHost != nil, let meta = ripple.meta,
              let url = webView.url, RippleOrigin.matches(url, resolvedServerURL()),
              UIApplication.shared.applicationState == .active else { return }
        AppDelegate.pendingTask = nil
        guard Date().timeIntervalSince(pending.date) < 120 else { return }
        ripple.input.field.endEditing(true)
        if meta.taskLinks == true, let target = RippleTaskNotice.destination(pending.info, server: url) {
            if meta.phoneViews == true, ["research", "rpg", "tavern"].contains(target.mode) {
                ripple.openPhone(target.mode, target: target.id)
            } else {
                ripple.phone = nil
                ripple.send("openTask", target.mode, target.id)
            }
        } else if meta.panel != "tasks" {
            ripple.send("tap", "tasks-btn")
        }
    }

    private func endStreamBackgroundTask() {
        if streamBackgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(streamBackgroundTask)
            streamBackgroundTask = .invalid
        }
    }

    @objc private func handleDidEnterBackground() {
        ripple.cancelReplyTiming()
        ripple.input.field.flushEdit()
        launchEntry.scene.input.field.flushEdit()
        if backgroundSince == nil { backgroundSince = Date() }
        // Claim the official UIKit background execution grace window whenever any
        // chat, DSH, Deep Research, RPG or Tavern task is active so short turns
        // complete live while RippleReceipts (nsurlsessiond) watches long jobs.
        let hasActiveWork = !(ripple.meta?.watches ?? []).isEmpty ||
            (ripple.meta?.running ?? 0) > 0 ||
            ripple.meta?.streaming == true
        if hasActiveWork && streamBackgroundTask == .invalid {
            streamBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "RippleActiveStream") { [weak self] in
                DispatchQueue.main.async { self?.endStreamBackgroundTask() }
            }
            let refresh = BGAppRefreshTaskRequest(identifier: "com.xiaobai.pocket.refresh")
            refresh.earliestBeginDate = Date(timeIntervalSinceNow: 45)
            try? BGTaskScheduler.shared.submit(refresh)
        }
        completionWatch.start { notice in
            let request = UNNotificationRequest(identifier: "ripple-done-\(UUID().uuidString)",
                                                content: notice.content(), trigger: nil)
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        }
        stopProbe()
        speech.interrupt(notify: false)
        routeChange?.cancel()
        entryDelay?.cancel()
        webView.evaluateJavaScript("window.__onNativeBackground?.()", completionHandler: nil)
    }

    @objc private func handleWillEnterForeground() {
        endStreamBackgroundTask()
        RippleReceipts.shared.cancel()
        completionWatch.stop()
        let elapsed = backgroundSince.map { max(0, -$0.timeIntervalSinceNow) } ?? 0
        backgroundSince = nil
        guard overlayView.isHidden else { return }
        if elapsed >= 600 { launchEntry.startFresh() }
        if needsWebReload || webView.url == nil {
            if let url = resolvedServerURL() { load(url: url) }
            return
        }
        if retryOnConnection { retryInitialLoad(manual: true); return }
        if !launchDismissed { finishLaunchIfReady() }
        // WebKit may have suspended before receiving the background callback.
        webView.evaluateJavaScript("window.__onNativeForeground?.(\(Int(elapsed * 1000)))", completionHandler: nil)
    }

    private func resolvedDeviceToken(for url: URL) -> String? {
        // A preconfigured device token belongs only to the server it shipped with.
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "PocketAppURL") as? String,
              let configured = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              RippleOrigin.matches(url, configured) else { return nil }
        if let token = Bundle.main.object(forInfoDictionaryKey: "PocketDeviceToken") as? String {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.contains("$(") {
                return trimmed
            }
        }
        return nil
    }

    // MARK: - Boot & URL Management

    func resolvedServerURL() -> URL? {
        if let saved = UserDefaults.standard.string(forKey: Self.savedURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty,
           let url = URL(string: saved),
           let scheme = url.scheme?.lowercased(),
           scheme == "https", RippleOrigin.matches(url, url) {
            return url
        }
        if let bundled = Bundle.main.object(forInfoDictionaryKey: "PocketAppURL") as? String {
            let trimmed = bundled.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               !trimmed.contains("$("),
               let url = URL(string: trimmed),
               let scheme = url.scheme?.lowercased(),
               scheme == "https", RippleOrigin.matches(url, url) {
                return url
            }
        }
        return nil
    }

    private func bootApp() {
        if let url = resolvedServerURL() {
            load(url: url)
        } else {
            showOverlay(
                title: "连接 Ripple",
                subtitle: "首次使用请输入你的专属访问地址，之后将自动直连。",
                showURLInput: true,
                primaryTitle: "连接并保存",
                secondaryTitle: nil
            )
        }
    }

    private func scheduleSpinner() {
        spinnerWorkItem?.cancel()
        launchDismissed = false
        launchOverlay.isHidden = false
        launchOverlay.alpha = 1
        launchOverlay.transform = .identity
        launchOverlay.isUserInteractionEnabled = true
        startLaunchAnimations()
    }

    private func acceptReadyPage() {
        guard awaitingLaunch, launchClock.committed != nil else { return }
        launchDeadline?.cancel()
        ripple.launchTiming = launchClock.report(at: CACurrentMediaTime())
        launchClock = RippleLaunchClock()
        pageReady = true
        finishLaunchIfReady()
    }

    private func finishLaunchIfReady() {
        guard pageReady, !launchDismissed, backgroundSince == nil else { return }
        entryDelay?.cancel()
        retryOnConnection = false
        launchEntry.connection(ready: true)
        guard !launchEntry.busy else { return }
        if !launchEntry.hasInput && launchEntry.ticket == nil {
            launchEntry.reset()
            hideSpinner()
            return
        }
        // Never replace an active editor or implicitly send unfinished text.
        guard let url = webView.url, RippleOrigin.matches(url, entryOrigin),
              RippleOrigin.matches(url, resolvedServerURL()),
              let packet = launchEntry.beginHandoff(), let ticket = launchEntry.ticket else { return }
        if packet["draftOnly"] as? Bool == false, let start = launchEntry.submittedAt,
           let mode = packet["mode"] as? String {
            ripple.beginReplyTiming(mode: mode, launch: start)
        }
        webView.callAsyncJavaScript("return await window.__rippleFirstTurn?.(packet)",
            arguments: ["packet":packet], in: nil, in: .page) { [weak self] result in
            guard let self, self.launchEntry.ticket == ticket else { return }
            if case .success(let value) = result, value as? Bool == true {
                self.launchEntry.reset()
                self.hideSpinner()
            } else {
                self.ripple.cancelReplyTiming()
                self.launchEntry.retry()
                self.offerLaunchExit()
            }
        }
    }

    private func offerLaunchExit() {
        guard !launchDismissed, pageReady, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "未能确认首条消息", message: "可以返回草稿核对，或放弃启动页草稿进入对话。不会自动重发。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "返回草稿", style: .cancel))
        alert.addAction(UIAlertAction(title: "放弃草稿并进入", style: .destructive) { [weak self] _ in
            self?.launchEntry.reset()
            self?.hideSpinner()
        })
        present(alert, animated: true)
    }

    private func hideSpinner() {
        launchDeadline?.cancel()
        entryDelay?.cancel()
        spinnerWorkItem?.cancel()
        spinnerWorkItem = nil
        webView.alpha = 1
        guard !launchDismissed else { return }
        launchDismissed = true
        // The page already signalled its first paint. Never impose an extra minimum hold.
        let isNone = suppressLaunchMotion
        launchOverlay.isUserInteractionEnabled = false
        launchCanvas.stop()
        UIView.animate(
            withDuration: isNone ? 0 : 0.16,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState],
            animations: {
                self.launchOverlay.alpha = 0
            },
            completion: { _ in
                if self.launchDismissed {
                    self.launchOverlay.isHidden = true
                    self.launchOverlay.transform = .identity
                    self.launchCanvas.stop()
                }
            }
        )
    }

    private func sendSceneCommand(_ packet: [String: Any]) {
        guard let url = webView.url, RippleOrigin.matches(url, resolvedServerURL()) else { return }
        webView.callAsyncJavaScript("return await window.__rippleSceneAction?.(packet)",
            arguments: ["packet":packet], in: nil, in: .page, completionHandler: nil)
    }

    private func showNativeChat(_ payload: String) {
        guard overlayView.isHidden else { return }
        guard ripple.consume(payload) else {
            hideNativeChat()
            if let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
               let page = obj["token"] as? String {
                sendSceneCommand(["token":page, "action":"fallback"])
            }
            return
        }
        if ripple.needsSnapshot {
            ripple.send("resyncLines")
            return
        }
        // A late thumbnail alone cannot mount a blank chat over the login screen.
        guard ripple.meta != nil else { return }
        if let saved = interruptedChat, let meta = ripple.meta {
            interruptedChat = nil
            if saved.url == resolvedServerURL(), saved.scope == meta.recoveryScope,
               saved.account == meta.accountKey, !launchEntry.hasInput, launchEntry.ticket == nil {
                ripple.send("recoverChat", saved.mode, saved.text, requestID: saved.id)
            }
        }
        guard chatHost == nil else { return }
        composer.reset()
        let host = UIHostingController(rootView: RippleChat(scene: ripple))
        chatHost = host
        addChild(host)
        host.view.backgroundColor = .clear
        view.insertSubview(host.view, aboveSubview: webView)
        host.pinChat(to: view)
        host.didMove(toParent: self)
        webView.accessibilityElementsHidden = true
        openTasksIfRequested()
    }

    private func hideNativeChat() {
        // A background relaunch can initialize the web controller before the
        // download delegate receives its events. Do not cancel that transfer.
        if chatHost != nil || UIApplication.shared.applicationState == .active {
            RippleReceipts.shared.cancel()
        }
        completionWatch.stop()
        lastKeyboardHeight = 0
        guard let host = chatHost else { return }
        chatHost = nil
        webView.accessibilityElementsHidden = false
        host.view.endEditing(true)
        if host.presentedViewController != nil { host.dismiss(animated: false) }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        ripple.reset()
    }

    private func prepareOrigin(_ url: URL, then: @escaping () -> Void) {
        guard let host = url.host?.lowercased() else { return }
        let key = "ripple.cookiePort." + host
        let defaults = UserDefaults.standard
        let previous = resolvedServerURL()
        let port = url.port ?? 443
        let known = defaults.object(forKey: key) as? Int
        if known == port || (known == nil && RippleOrigin.matches(previous, url)) {
            defaults.set(port, forKey: key)
            then()
            return
        }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let sequence = launchSequence
        store.getAllCookies { [weak self] cookies in
            guard let self, self.launchSequence == sequence else { return }
            let deletes = DispatchGroup()
            for cookie in cookies where ["pa_session", "pa_device"].contains(cookie.name) {
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                guard domain == host || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + domain)) else { continue }
                deletes.enter()
                store.delete(cookie) { deletes.leave() }
            }
            deletes.notify(queue: .main) { [weak self] in
                guard self?.launchSequence == sequence else { return }
                defaults.set(port, forKey: key)
                then()
            }
        }
    }

    private func load(url: URL) {
        guard url.scheme?.lowercased() == "https" else { return }
        prepareOrigin(url) { [weak self] in self?.beginPageLoad(url: url) }
    }

    private func beginPageLoad(url: URL) {
        // A replacement page cannot finish the previous WebKit handoff.
        if launchEntry.handoff { launchEntry.retry(timedOut: true) }
        launchSequence += 1
        let sequence = launchSequence
        launchNavigation = nil
        launchClock.start(at: CACurrentMediaTime())
        setLaunchDeadline(RippleLaunchClock.pageTimeout)
        needsWebReload = false
        hideNativeChat()
        composer.reset()
        retryOnConnection = false
        lastKeyboardHeight = 0
        overlayView.isHidden = true
        if !launchEntry.hasInput { view.endEditing(true) }
        if let prior = entryOrigin, !RippleOrigin.matches(url, prior) { launchEntry.reset() }
        entryOrigin = url
        pageReady = false
        scheduleSpinner()
        entryDelay?.cancel()
        launchEntry.display(defaultMode: UserDefaults.standard.string(forKey: "RippleLastMode") ?? "dsh")

        let startRequest = { [weak self] in
            guard let self, self.launchSequence == sequence, self.awaitingLaunch,
                  RippleOrigin.matches(url, self.resolvedServerURL()) else { return }
            var req = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy,
                                 timeoutInterval: RippleLaunchClock.pageTimeout)
            let clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0"
            req.setValue("Ripple-iOS/\(clientVersion)", forHTTPHeaderField: "X-Pocket-Client")
            self.launchNavigation = self.webView.load(req)
        }

        if let token = resolvedDeviceToken(for: url), let host = url.host {
            var props: [HTTPCookiePropertyKey: Any] = [
                .domain: host,
                .path: "/",
                .name: "pa_device",
                .value: token,
                HTTPCookiePropertyKey(rawValue: "HttpOnly"): "TRUE",
                .expires: Date().addingTimeInterval(365 * 24 * 3600)
            ]
            if url.scheme?.lowercased() == "https" {
                props[.secure] = "TRUE"
            }
            if let cookie = HTTPCookie(properties: props) {
                webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) {
                    DispatchQueue.main.async { startRequest() }
                }
                return
            }
        }
        startRequest()
    }

    private func showOverlay(
        title: String,
        subtitle: String,
        showURLInput: Bool,
        primaryTitle: String,
        secondaryTitle: String?
    ) {
        launchClock = RippleLaunchClock()
        hideNativeChat()
        composer.reset()
        hideSpinner()
        overlayTitle.text = title
        overlaySubtitle.text = subtitle
        urlField.isHidden = !showURLInput
        urlField.text = resolvedServerURL()?.absoluteString ?? ""
        primaryButton.setTitle(primaryTitle, for: .normal)
        if let secondaryTitle {
            secondaryButton.isHidden = false
            secondaryButton.setTitle(secondaryTitle, for: .normal)
        } else {
            secondaryButton.isHidden = true
        }
        overlayView.isHidden = false
    }

    @objc private func handlePrimaryAction() {
        if !urlField.isHidden {
            var raw = (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty && !raw.lowercased().hasPrefix("http://") && !raw.lowercased().hasPrefix("https://") {
                raw = "https://" + raw
            }
            guard let url = URL(string: raw), RippleOrigin.matches(url, url) else {
                overlaySubtitle.text = "地址格式不正确，请输入完整的 https:// 地址"
                return
            }
            guard url.scheme?.lowercased() == "https" else {
                overlaySubtitle.text = "为保护登录信息，请使用 https:// 地址。"
                return
            }
            if !RippleOrigin.matches(url, resolvedServerURL()) { interruptedChat = nil }
            editingExistingURL = false
            // Purge the destination's previous port before recording the new endpoint.
            // A cancelled load or app exit must not skip the purge at next startup.
            prepareOrigin(url) { [weak self] in
                guard let self else { return }
                UserDefaults.standard.set(url.absoluteString, forKey: Self.savedURLKey)
                self.load(url: url)
            }
            return
        } else if let url = resolvedServerURL() {
            load(url: url)
        } else {
            showOverlay(
                title: "设置访问地址",
                subtitle: "输入你的 Ripple 地址",
                showURLInput: true,
                primaryTitle: "连接并保存",
                secondaryTitle: nil
            )
        }
    }

    @objc private func handleSecondaryAction() {
        if editingExistingURL, let url = resolvedServerURL() {
            editingExistingURL = false
            load(url: url)
            return
        }
        let hasSaved = resolvedServerURL() != nil
        editingExistingURL = hasSaved
        showOverlay(
            title: "修改访问地址",
            subtitle: "如果电脑穿透域名或端口有变化，在这里更新即可，无需重新打包。",
            showURLInput: true,
            primaryTitle: "保存并重新连接",
            secondaryTitle: hasSaved ? "取消" : nil
        )
    }

    // MARK: - Native Keyboard Bridge

    @objc private func handleKeyboardWillChange(_ notification: Notification) {
        guard overlayView.isHidden,
              let userInfo = notification.userInfo,
              let endFrame = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let screen = view.window?.windowScene?.screen else {
            return
        }
        let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let endInView: CGRect
        if let window = view.window {
            let inWindow = window.convert(endFrame, from: nil)
            endInView = view.convert(inWindow, from: window)
        } else {
            endInView = screen.coordinateSpace.convert(endFrame, to: view)
        }
        let overlap = view.bounds.intersection(endInView)
        // Floating keyboards must not lift the entire composer off the bottom edge.
        let docked = !overlap.isNull && endInView.maxY >= view.bounds.maxY - 1 &&
            overlap.width >= view.bounds.width * 0.8
        let kbHeight: CGFloat = docked && overlap.height > 20 ? overlap.height : 0
        dispatchKeyboardToWeb(height: kbHeight, duration: duration)
    }

    @objc private func handleKeyboardWillHide(_ notification: Notification) {
        guard overlayView.isHidden else { return }
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        dispatchKeyboardToWeb(height: 0, duration: duration)
    }

    private func dispatchKeyboardToWeb(height: CGFloat, duration: Double) {
        // The visible native scene already follows the system safe area.
        // Do not relayout the hidden HTML chat for the same transition.
        if chatHost != nil || !launchEntry.isHidden && !launchDismissed { return }
        let rounded = Int(height.rounded())
        if Int(lastKeyboardHeight.rounded()) == rounded { return }
        lastKeyboardHeight = height
        let durationMs = max(0, Int((duration * 1000).rounded()))
        let openFlag = rounded > 0 ? "true" : "false"
        let js = "window.__onNativeKeyboard && window.__onNativeKeyboard({height:\(rounded),duration:\(durationMs),open:\(openFlag)});"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

// MARK: - UIScrollViewDelegate (Zero Outer Viewport Panning)

extension WebViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === webView.scrollView && scrollView.contentOffset != .zero {
            scrollView.contentOffset = .zero
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        return nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if scrollView === webView.scrollView && abs(scrollView.zoomScale - 1.0) > 0.001 {
            scrollView.setZoomScale(1.0, animated: false)
        }
    }
}

// MARK: - WKScriptMessageHandler

extension WebViewController: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "pocketNative", message.frameInfo.isMainFrame,
              message.webView === webView,
              RippleOrigin.matches(message.frameInfo.securityOrigin, resolvedServerURL()),
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        switch type {
        case "theme":
            let mode = (body["mode"] as? String) ?? "dark"
            var display = UserDefaults.standard.dictionary(forKey: RippleMeta.displayKey) as? [String: String] ?? [:]
            let accent = body["accent"] as? String ?? display["accent"] ?? "deepseek"
            // Older bridges send only the resolved mode. Don't overwrite a cached auto preference.
            if body["accent"] is String, display["mode"] != mode || display["accent"] != accent {
                display["mode"] = mode
                display["accent"] = accent
                UserDefaults.standard.set(display, forKey: RippleMeta.displayKey)
            }
            let style: UIUserInterfaceStyle = mode == "light" ? .light : (mode == "auto" ? .unspecified : .dark)
            let barStyle: UIStatusBarStyle = mode == "light" ? .darkContent : (mode == "auto" ? .default : .lightContent)
            let bgColor: UIColor
            if mode != "auto", let bg = body["bg"] as? String {
                bgColor = UIColor(pocketHex: bg)
            } else {
                bgColor = Self.themeBackground(mode: mode, accent: accent)
            }

            overrideUserInterfaceStyle = style
            webView.overrideUserInterfaceStyle = style
            view.window?.overrideUserInterfaceStyle = style
            view.window?.backgroundColor = bgColor
            view.backgroundColor = bgColor
            launchOverlay.backgroundColor = bgColor
            webView.backgroundColor = bgColor
            webView.scrollView.backgroundColor = bgColor
            if #available(iOS 15.0, *) {
                webView.underPageBackgroundColor = bgColor
            }
            currentStatusBarStyle = barStyle
            setNeedsStatusBarAppearanceUpdate()

        case "shareImage":
            guard let dataUrl = body["dataUrl"] as? String,
                  let commaIdx = dataUrl.firstIndex(of: ",") else {
                return
            }
            let base64 = String(dataUrl[dataUrl.index(after: commaIdx)...])
            guard base64.utf8.count <= 16_000_000 else { return }
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let data = Data(base64Encoded: base64),
                      let image = RippleScene.displayImage(data, maxPixel: 2400) else { return }
                await MainActor.run { [weak self] in
                    guard let self, let presenter = self.topPresenter else { return }
                    let activity = UIActivityViewController(activityItems: [image], applicationActivities: nil)
                    if let popover = activity.popoverPresentationController {
                        popover.sourceView = presenter.view
                        popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 60, width: 1, height: 1)
                    }
                    presenter.present(activity, animated: true)
                }
            }

        case "shareTextFile":
            guard let content = body["content"] as? String,
                  content.utf8.count <= 16_000_000 else { return }
            let rawName = (body["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "export.txt"
            let safeName = Self.sanitizedFilename(rawName)
            let isBase64 = (body["base64"] as? Bool) == true
            Task.detached(priority: .userInitiated) { [weak self] in
                let data: Data?
                if isBase64 {
                    data = Data(base64Encoded: content)
                } else {
                    data = content.data(using: .utf8)
                }
                guard let data, data.count <= 16_000_000 else { return }
                let files = FileManager.default
                let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let file = folder.appendingPathComponent(safeName)
                do {
                    try files.createDirectory(at: folder, withIntermediateDirectories: false)
                    try data.write(to: file, options: [.atomic])
                } catch {
                    try? files.removeItem(at: folder)
                    return
                }
                await MainActor.run { [weak self] in
                    guard let self, let presenter = self.topPresenter else {
                        try? files.removeItem(at: folder)
                        return
                    }
                    let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                    sheet.completionWithItemsHandler = { _, _, _, _ in try? files.removeItem(at: folder) }
                    if let popover = sheet.popoverPresentationController {
                        popover.sourceView = presenter.view
                        let safe = presenter.view.safeAreaLayoutGuide.layoutFrame
                        popover.sourceRect = CGRect(x: safe.midX, y: max(safe.minY + 1, safe.maxY - 24), width: 1, height: 1)
                        popover.permittedArrowDirections = [.down]
                    }
                    presenter.present(sheet, animated: true)
                }
            }

        case "shareFile", "previewFile":
            let preview = type == "previewFile"
            let ticket = body["requestID"] as? String
            if preview {
                guard let ticket, ticket == ripple.document.ticket else { return }
            }
            guard let urlStr = body["url"] as? String,
                  let fileURL = URL(string: urlStr),
                  !preview || fileURL.path == "/api/dsh/file",
                  RippleOrigin.matches(fileURL, resolvedServerURL()) else {
                if preview, let ticket { ripple.document.finish(ticket, error: "文件已更新，请重新打开会话") }
                return
            }
            let rawName = (body["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "file"
            let safeName = Self.sanitizedFilename(rawName)
            shareLocalFile(fileURL, filename: safeName, deviceToken: resolvedDeviceToken(for: fileURL),
                           load: preview ? ripple.document : nil, ticket: preview ? ticket : nil)

        case "history":
            guard let server = resolvedServerURL() else { return }
            RippleHistory.shared.handle(body, server: server) { [weak self] result in
                guard let self, self.resolvedServerURL() == server,
                      let page = self.webView.url, RippleOrigin.matches(page, server) else { return }
                self.webView.callAsyncJavaScript("window.__rippleHistoryPage?.(page)",
                    arguments: ["page": result], in: nil, in: .page, completionHandler: nil)
            }

        case "scene":
            if let payload = body["payload"] as? String { showNativeChat(payload) }

        case "sceneOff":
            hideNativeChat()

        case "editorReady":
            webView.evaluateJavaScript("window.__rippleEditorReady?.()", completionHandler: nil)

        case "editor":
            guard overlayView.isHidden else { return }
            if body["scene"] as? Bool == true {
                if chatHost != nil { ripple.input.receive(body) }
            } else if chatHost == nil {
                composer.apply(body, in: view.bounds)
            }

        case "prepareSend":
            RippleHaptic.prepareLight()

        case "haptic":
            let style = (body["style"] as? String) ?? "light"
            switch style {
            case "cancel", "soft": RippleHaptic.soft()
            case "success": RippleHaptic.success()
            case "warning": RippleHaptic.warning()
            case "error": RippleHaptic.error()
            case "heavy": RippleHaptic.heavy()
            case "rigid": RippleHaptic.rigid()
            case "medium": RippleHaptic.medium()
            case "selection": RippleHaptic.selection()
            default: RippleHaptic.light()
            }

        case "pickPhotos":
            let rawLimit = (body["limit"] as? Int) ?? 4
            let limit = max(1, min(4, rawLimit))
            pickerRequestID = body["requestId"] as? String
            presentNativePhotoPicker(limit: limit)

        case "preloadRecentPhotos":
            let rawLimit = (body["limit"] as? Int) ?? 20
            let prompt = (body["prompt"] as? Bool) ?? false
            preloadRecentPhotos(limit: max(1, min(24, rawLimit)), promptIfNotDetermined: prompt)

        case "loadRecentPhoto":
            if let assetId = body["id"] as? String, !assetId.isEmpty {
                loadFullRecentPhoto(assetId: assetId)
            }

        case "requestNotifications":
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }

        case "notify":
            if let mode = body["taskMode"] as? String, mode == "life" || mode == "dsh",
               let id = body["taskSession"] as? String, !id.isEmpty,
               let url = webView.url, RippleOrigin.matches(url, resolvedServerURL()) {
                guard UIApplication.shared.applicationState != .active else { return }
                let item = RippleWatch(mode: mode, id: id, run: "", title: body["taskTitle"] as? String)
                let request = UNNotificationRequest(identifier: "ripple-done-\(UUID().uuidString)",
                    content: RippleTaskNotice(item, server: url).content(), trigger: nil)
                UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
                return
            }
            let title = (body["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Ripple 任务已完成"
            let text = (body["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let playSound = (body["sound"] as? Bool) ?? true
            scheduleLocalNotification(title: title, body: text, playSound: playSound)

        case "measureFrames":
            if let id = body["id"] as? Int { startProbe(id: id) }
        case "stopFrames":
            stopProbe()
        case "startSpeech":
            guard UserDefaults.standard.bool(forKey: RippleMeta.voiceEnabledKey),
                  let captureId = body["captureId"] as? String, !captureId.isEmpty else { return }
            ripple.meter.level = 0
            ripple.meter.transcript = ""
            ripple.meter.captureID = captureId
            speech.start(id: captureId, locale: body["locale"] as? String ?? "zh-CN")
        case "stopSpeech", "cancelSpeech":
            guard let captureId = body["captureId"] as? String, !captureId.isEmpty else { return }
            if ripple.meter.captureID == captureId {
                ripple.meter.captureID = ""
                if type == "cancelSpeech" { ripple.meter.transcript = "" }
            }
            speech.stop(id: captureId, cancel: type == "cancelSpeech")

        case "setLaunchStyle":
            if let raw = body["style"] as? String {
                let valid: Set<String> = ["pistons", "voxels", "matrix", "ribbon", "none"]
                let style = valid.contains(raw) ? raw : "pistons"
                UserDefaults.standard.set(style, forKey: Self.launchStyleKey)
                launchCanvas.styleId = style
            }
            if let rawSkin = body["skin"] as? String {
                let validSkins: Set<String> = ["ice", "mono", "sakura", "emerald", "amber", "violet", "custom"]
                let skin = validSkins.contains(rawSkin) ? rawSkin : "mono"
                UserDefaults.standard.set(skin, forKey: Self.launchSkinKey)
                launchCanvas.skinId = skin
            }
            if let rawHex = body["customHex"] as? String, Self.validLaunchHex(rawHex) {
                UserDefaults.standard.set(rawHex, forKey: Self.launchCustomHexKey)
                launchCanvas.customHex = rawHex
            }

        case "rememberMode":
            if let mode = body["mode"] as? String, ["life","dsh","muse"].contains(mode) {
                UserDefaults.standard.set(mode, forKey: "RippleLastMode")
                let modes = body["enabledModes"] as? [String] ?? RippleMeta.allModes
                if modes.contains(mode) {
                    UserDefaults.standard.set(RippleMeta.allModes.filter { modes.contains($0) },
                                              forKey: RippleMeta.modesKey)
                }
            }
        case "launchFailed":
            if launchClock.committed != nil { scheduleReconnect() }
        case "appReady":
            acceptReadyPage()

        case "openConfig":
            handleSecondaryAction()

        default:
            break
        }
    }

    // MARK: - Local Completion Notifications (Background-Only, NEVER pops up while in foreground!)

    private func scheduleLocalNotification(title: String, body: String, playSound: Bool) {
        DispatchQueue.main.async {
            // Double-guard: if user is actively inside the app, NEVER schedule a system notification!
            guard UIApplication.shared.applicationState != .active else { return }
            let center = UNUserNotificationCenter.current()
            center.getNotificationSettings { settings in
                let sendNow = {
                    DispatchQueue.main.async {
                        // Re-verify foreground state on main thread after async settings/permission callbacks.
                        guard UIApplication.shared.applicationState != .active else { return }
                        let content = UNMutableNotificationContent()
                        content.title = title
                        content.body = body.isEmpty ? "点击查看最新回复" : body
                        if playSound {
                            content.sound = .default
                        }
                        let req = UNNotificationRequest(
                            identifier: "ripple-done-\(UUID().uuidString)",
                            content: content,
                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.15, repeats: false)
                        )
                        center.add(req, withCompletionHandler: nil)
                    }
                }
                if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                    sendNow()
                }
            }
        }
    }

}

// MARK: - WKNavigationDelegate

extension WebViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard overlayView.isHidden else { return }
        if !launchDismissed {
            guard navigation === launchNavigation, awaitingLaunch else { return }
            launchClock.commit(at: CACurrentMediaTime())
            setLaunchDeadline(RippleLaunchClock.scriptTimeout)
        }
        hideNativeChat()
        composer.reset()
        stopProbe()
        speech.interrupt(notify: false)
        // NEVER hide launchOverlay on didCommit! The HTML/CSS dark background has NOT painted yet.
        overlayView.isHidden = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard overlayView.isHidden, launchDismissed || (navigation === launchNavigation && !retryOnConnection) else { return }
        overlayView.isHidden = true
        updateReadingSize()
        guard awaitingLaunch else { return }
        // The normal path is appReady. Keep a fallback for older servers.
        spinnerWorkItem?.cancel()
        let fallback = DispatchWorkItem { [weak self] in
            guard let self, self.awaitingLaunch, navigation === self.launchNavigation else { return }
            // WebKit can finish the document even when the application script failed.
            let check = """
            window.__rippleWaitForAuth === true ? 'waiting' :
              document.getElementById('app-shell') && document.getElementById('auth-screen') &&
              (typeof window.__rippleFirstTurn === 'function' ||
               (typeof window.__rippleEditor === 'function' && typeof window.__onNativeForeground === 'function'))
              ? 'ready' : 'missing'
            """
            self.webView.evaluateJavaScript(check) { [weak self] result, _ in
                guard let self, self.awaitingLaunch, navigation === self.launchNavigation else { return }
                if result as? String == "ready" { self.acceptReadyPage() }
                else if result as? String != "waiting" { self.scheduleReconnect() }
            }
        }
        spinnerWorkItem = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: fallback)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard navigation === launchNavigation else { return }
        handleLoadFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard navigation === launchNavigation else { return }
        handleLoadFailure(error)
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let bidiOverrides = Set<UInt32>([0x200E, 0x200F, 0x061C] + Array(0x202A...0x202E) + Array(0x2066...0x2069))
        let stripped = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !bidiOverrides.contains($0.value) }
        var cleaned = String(String.UnicodeScalarView(stripped)).trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty || cleaned == ".." { return "file" }

        // Keep total UTF-8 byte length safely under APFS's 255-byte component limit.
        let maxBytes = 200
        if cleaned.utf8.count > maxBytes {
            var ext = (cleaned as NSString).pathExtension
            if ext.utf8.count > 16 { ext = "" }
            let rawStem = ext.isEmpty ? cleaned : (cleaned as NSString).deletingPathExtension
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            let budget = max(1, maxBytes - suffix.utf8.count)
            var stem = ""
            var used = 0
            for ch in rawStem {
                let len = String(ch).utf8.count
                if used + len > budget { break }
                stem.append(ch)
                used += len
            }
            cleaned = (stem.isEmpty ? "file" : stem) + suffix
        }
        return cleaned
    }

    private func openAllowedExternalScheme(_ url: URL, userInitiated: Bool) {
        guard userInitiated,
              let scheme = url.scheme?.lowercased(),
              Self.allowedExternalSchemes.contains(scheme) else { return }
        guard let presenter = topPresenter else { return }
        let specifier = (url as NSURL).resourceSpecifier.map { String($0.prefix(48)) } ?? ""
        let targetText = "\(scheme)://" + (url.host ?? specifier)
        let alert = UIAlertController(
            title: "打开外部应用？",
            message: "即将离开 Ripple 前往：\(targetText)",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "打开", style: .default) { _ in
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        })
        presenter.present(alert, animated: true)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        speech.interrupt(notify: false)
        if let meta = ripple.meta, let url = resolvedServerURL(), let scope = meta.recoveryScope,
           !scope.isEmpty, !ripple.local, ["dsh", "life"].contains(meta.mode) {
            interruptedChat = (url, meta.accountKey ?? "", scope, meta.mode, meta.sessionId ?? "",
                               meta.editing == true ? "" : ripple.input.field.recoverableText)
        }
        if presentedViewController is UIAlertController {
            dismiss(animated: false)
        }
        let now = CACurrentMediaTime()
        terminateTimestamps = terminateTimestamps.filter { now - $0 < 60 }
        terminateTimestamps.append(now)
        if terminateTimestamps.count >= 3 {
            showOverlay(
                title: "页面反复重启",
                subtitle: "可能是当前对话图片过多或服务异常导致内存压力过大。请稍后点击重试，或检查服务地址。",
                showURLInput: false,
                primaryTitle: "重新连接",
                secondaryTitle: "修改地址"
            )
            return
        }
        if backgroundSince != nil || !overlayView.isHidden { needsWebReload = true; return }
        if let url = resolvedServerURL() {
            load(url: url)
        }
    }

    private func handleLoadFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        // Only the initial page GET may retry. Never replay an in-flight send.
        guard !launchDismissed, !launchEntry.handoff else { return }
        scheduleReconnect()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()

        if navigationAction.targetFrame?.isMainFrame == false {
            if scheme == "http" || scheme == "https" {
                decisionHandler(RippleOrigin.matches(url, resolvedServerURL()) ? .allow : .cancel)
            } else if scheme == "about" {
                let lower = url.absoluteString.lowercased()
                decisionHandler(lower == "about:blank" || lower == "about:srcdoc" ? .allow : .cancel)
            } else {
                decisionHandler(["blob", "data"].contains(scheme) ? .allow : .cancel)
            }
            return
        }
        if scheme == "http" || scheme == "https" {
            if RippleOrigin.matches(url, resolvedServerURL()) {
                if navigationAction.targetFrame == nil {
                    decisionHandler(.cancel)
                    webView.load(navigationAction.request)
                } else {
                    decisionHandler(.allow)
                }
            } else {
                decisionHandler(.cancel)
                if navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
                    presentExternalSafari(url)
                } else {
                    handleLoadFailure(URLError(.badURL))
                }
            }
            return
        }
        decisionHandler(.cancel)
        openAllowedExternalScheme(url, userInitiated: navigationAction.navigationType == .linkActivated)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame && !RippleOrigin.matches(navigationResponse.response.url, resolvedServerURL()) {
            decisionHandler(.cancel)
            handleLoadFailure(URLError(.badServerResponse))
            return
        }
        if !launchDismissed, navigationResponse.isForMainFrame,
           let response = navigationResponse.response as? HTTPURLResponse,
           !(200...299).contains(response.statusCode) {
            decisionHandler(.cancel)
            if [401, 403, 404].contains(response.statusCode) {
                let msg = response.statusCode == 404
                    ? "服务地址返回 404，请确认 URL 是否正确。"
                    : "服务器拒绝访问（HTTP \(response.statusCode)），请检查地址或认证配置。"
                showOverlay(
                    title: "无法连接服务",
                    subtitle: msg,
                    showURLInput: false,
                    primaryTitle: "重新连接",
                    secondaryTitle: "修改地址"
                )
            } else {
                scheduleReconnect()
            }
            return
        }
        decisionHandler(.allow)
    }

    private func presentExternalSafari(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return }
        // Prioritize native Universal Links (AMap, Taobao, JD, Meituan, etc.) before falling back to SFSafariViewController
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] opened in
            guard !opened, let self, let presenter = self.topPresenter else { return }
            let safari = SFSafariViewController(url: url)
            safari.dismissButtonStyle = .close
            presenter.present(safari, animated: true)
        }
    }
}

// MARK: - WKUIDelegate

// WebKit requires exactly one reply even if an alert cannot be presented
// or UIKit dismisses it during navigation before the user chooses an action.
private final class DialogReply<Value> {
    private var handler: ((Value) -> Void)?
    private let cancellation: Value

    init(_ handler: @escaping (Value) -> Void, cancel: Value) {
        self.handler = handler
        cancellation = cancel
    }

    func finish(_ value: Value) {
        let reply = handler
        handler = nil
        reply?(value)
    }

    deinit {
        if let reply = handler {
            let value = cancellation
            DispatchQueue.main.async { reply(value) }
        }
    }
}

extension WebViewController: WKUIDelegate {
    var topPresenter: UIViewController? {
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController { presenter = next }
        guard presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed,
              !presenter.isBeingPresented, !(presenter is UIAlertController),
              UIApplication.shared.applicationState == .active else { return nil }
        return presenter
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            let scheme = (url.scheme ?? "").lowercased()
            if scheme == "http" || scheme == "https" {
                if RippleOrigin.matches(url, resolvedServerURL()) {
                    webView.load(navigationAction.request)
                } else {
                    presentExternalSafari(url)
                }
            } else {
                openAllowedExternalScheme(url, userInitiated: navigationAction.navigationType == .linkActivated)
            }
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(frame.isMainFrame && RippleOrigin.matches(origin, resolvedServerURL()) ? .prompt : .deny)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        guard frame.isMainFrame, RippleOrigin.matches(frame.securityOrigin, resolvedServerURL()),
              let presenter = topPresenter else { completionHandler(); return }
        let reply = DialogReply<Void>({ _ in completionHandler() }, cancel: Void())
        let alert = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default) { _ in reply.finish(Void()) })
        presenter.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard frame.isMainFrame, RippleOrigin.matches(frame.securityOrigin, resolvedServerURL()),
              let presenter = topPresenter else { completionHandler(false); return }
        let reply = DialogReply(completionHandler, cancel: false)
        let alert = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in reply.finish(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in reply.finish(true) })
        presenter.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        guard frame.isMainFrame, RippleOrigin.matches(frame.securityOrigin, resolvedServerURL()),
              let presenter = topPresenter else { completionHandler(nil); return }
        let reply = DialogReply(completionHandler, cancel: nil)
        let alert = UIAlertController(title: frame.request.url?.host, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = defaultText
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in reply.finish(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak alert] _ in
            reply.finish(alert?.textFields?.first?.text)
        })
        presenter.present(alert, animated: true)
    }
}

// MARK: - UIColor Hex Helper

extension UIColor {
    convenience init(pocketHex hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var value: UInt64 = 0
        let scanner = Scanner(string: cleaned)
        if cleaned.count == 6, scanner.scanHexInt64(&value), scanner.isAtEnd {
            let r = CGFloat((value & 0xFF0000) >> 16) / 255.0
            let g = CGFloat((value & 0x00FF00) >> 8) / 255.0
            let b = CGFloat(value & 0x0000FF) / 255.0
            self.init(red: r, green: g, blue: b, alpha: 1.0)
        } else {
            self.init(red: 22.0 / 255.0, green: 22.0 / 255.0, blue: 24.0 / 255.0, alpha: 1.0)
        }
    }
}
