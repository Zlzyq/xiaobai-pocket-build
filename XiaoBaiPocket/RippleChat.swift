import AVFoundation
import Defaults
import DSWaveformImage
import DSWaveformImageViews
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Keep the outer scene (drawer, wallpaper and sheets) at its resting size.
extension UIHostingController where Content == RippleChat {
    func pinChat(to container: UIView) {
        if #available(iOS 16.4, *) { safeAreaRegions = .container }
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}

// Only the transcript resizes. Auto Layout moves the intact input bar with
// the keyboard, including IME candidate rows and interactive dismissal.
// https://developer.apple.com/documentation/uikit/adjusting-your-layout-with-keyboard-layout-guide
private struct KeyboardStack<Content: View, Dock: View>: UIViewControllerRepresentable {
    struct DockState: Equatable {
        let revision: Int
        let reading: Bool
        let importing: Bool
        let camera: Bool
        let error: String
        let scheme: ColorScheme
    }
    let dockState: DockState
    let content: Content
    let dock: Dock
    let onDockHeight: (CGFloat) -> Void

    final class Controller: UIViewController {
        let transcript: UIHostingController<Content>
        let bar: UIHostingController<Dock>
        var onDockHeight: ((CGFloat) -> Void)?
        var appliedDockState: DockState?
        private var reportedDockHeight: CGFloat = 0
        private var pendingDockReport = false

        init(content: Content, dock: Dock, onDockHeight: @escaping (CGFloat) -> Void) {
            transcript = UIHostingController(rootView: content)
            bar = UIHostingController(rootView: dock)
            self.onDockHeight = onDockHeight
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError() }

        private func embed<V: View>(_ host: UIHostingController<V>, preserveContainerSafeArea: Bool = false) {
            addChild(host)
            if #available(iOS 16.4, *) {
                host.safeAreaRegions = preserveContainerSafeArea ? .container : []
            }
            host.view.backgroundColor = .clear
            host.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            host.didMove(toParent: self)
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            bar.sizingOptions = .intrinsicContentSize
            // Preserve container top safe area on the transcript so the floating
            // header clears the Dynamic Island while messages scroll behind both.
            embed(transcript, preserveContainerSafeArea: true)
            embed(bar, preserveContainerSafeArea: false)
            bar.view.setContentHuggingPriority(.required, for: .vertical)
            bar.view.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
            transcript.view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            // Extend the transcript behind the floating glass dock while keeping
            // keyboardLayoutGuide in full control of both keyboard motion and bounds.
            NSLayoutConstraint.activate([
                transcript.view.topAnchor.constraint(equalTo: view.topAnchor),
                transcript.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
                transcript.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
                bar.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
            ])
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let height = max(0, bar.view.bounds.height)
            guard abs(height - reportedDockHeight) > 0.5, !pendingDockReport else { return }
            pendingDockReport = true
            // Defer publishing outside UIKit's layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingDockReport = false
                let latest = max(0, self.bar.view.bounds.height)
                guard abs(latest - self.reportedDockHeight) > 0.5 else { return }
                self.reportedDockHeight = latest
                self.onDockHeight?(latest)
            }
        }
    }

    // The outer scene proposes the full viewport even when history is empty.
    // Never let the transcript's ideal height determine the keyboard guide.
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller(content: content, dock: dock, onDockHeight: onDockHeight)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onDockHeight = onDockHeight
        controller.transcript.rootView = content
        // Stream-only revisions update the transcript. The input observes its own text and images.
        if controller.appliedDockState != dockState {
            controller.appliedDockState = dockState
            controller.bar.rootView = dock
        }
    }
}

struct RippleChat: View {
    @ObservedObject var scene: RippleScene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var drawer = false
    @State private var settings = false
    @State private var pendingFeature: String? = nil
    @State private var pendingStartCall: RippleVoiceBinding?
    @State private var voiceStudio = false
    @State private var removal: RippleSessionTarget?
    @State private var renaming: RippleSessionTarget?
    @StateObject private var call = RippleCallCoordinator()
    @State private var sheet = ""
    @State private var dockHeight: CGFloat = 0
    @State private var transcriptHeaderHeight: CGFloat = 55
    @State private var timelineFollow = TimelineNavigation()
    @State private var sharePayload: RippleShareText?
    @State private var handsFreeVoice = false
    @State private var voiceFinishingLocal = false
    @State private var workspaceSheet = false
    @State private var handsFreeGuard: Task<Void, Never>?
    @State private var camera = false
    @State private var importer = false
    @State private var readingImport = false
    @State private var importError = ""
    @State private var cameraDenied = false
    @State private var importOwner = 0
    @State private var attachmentPreview: RippleOption?
    @AppStorage(RippleMeta.voiceEnabledKey) private var voiceEnabled = false
    @AppStorage(RippleMeta.voiceCallEnabledKey) private var voiceCallEnabled = true

    private func dismissInput() {
        scene.input.field.closeTray()
        scene.input.field.endEditing(true)
    }

    private func pickAttachment(_ choice: String) {
        dismissInput()
        guard !importer, !readingImport, !camera else { return }
        importOwner = scene.generation
        switch choice {
        case "file":
            guard !scene.local else { importError = "连接后可添加文件"; return }
            let targetOwner = scene.generation
            Task { @MainActor in
                // Yield while UIKit dismisses the tray, including interactive transitions.
                await Task.yield()
                for _ in 0..<40 {
                    guard scene.generation == targetOwner else { return }
                    if !scene.input.focus.active && !scene.input.focus.trayOpen { break }
                    try? await Task.sleep(nanoseconds: 16_000_000)
                }
                guard scene.generation == targetOwner, !importer, !readingImport, !camera else { return }
                importer = true
            }
        case "camera":
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                camera = true
            case .notDetermined:
                let requestOwner = scene.generation
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    DispatchQueue.main.async {
                        guard scene.generation == requestOwner else { return }
                        if granted { camera = true } else { cameraDenied = true }
                    }
                }
            default:
                cameraDenied = true
            }
        default:
            scene.send("tap", choice)
        }
    }

    private func showDrawer(_ flag: Bool) {
        if flag { scene.input.field.closeTray(); scene.send("drawer") }
        else if scene.local { scene.send("drawerClosed") }
        scene.input.field.endEditing(true)
        withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.31, dampingFraction: 0.91)) {
            drawer = flag
        }
    }

    private func configure() {
        showDrawer(false)
        scene.send("settings", "open")
        settings = true
    }

    var body: some View {
        Group {
            if let meta = scene.meta {
                ZStack {
                    GeometryReader { geo in
                        let side = horizontalSizeClass == .regular
                            ? min(340, max(280, geo.size.width * 0.40))
                            : min(328, max(260, geo.size.width * 0.82))
                        RippleDrawerScaffold(
                            side: side,
                            drawer: drawer,
                            enabled: meta.mode != "muse",
                            reduceMotion: reduceMotion,
                            onToggle: showDrawer,
                            main: chat(meta),
                            sidebar: RippleSidebar(
                                scene: scene,
                                meta: meta,
                                close: { showDrawer(false) },
                                settings: configure
                            )
                        )
                    }
                    // Full-bleed drawer container behind status bar & home indicator (ChatGPT iOS standard).
                    // mainHost also spans behind the status bar so chat messages scroll softly under it,
                    // while its bottom stays pinned to safeAreaLayoutGuide inside NativeDrawerBridge.
                    // Keep .ignoresSafeArea(.container) scoped strictly to the drawer layer so
                    // overlays (toasts) and presented sheets always obey safeAreaInsets.
                    .ignoresSafeArea(.container)
                }
                // Also suppress SwiftUI keyboard avoidance on iOS 16.0–16.3.
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .overlay(alignment: .top) {
                    if !meta.toast.isEmpty {
                        RippleToast(scene: scene, meta: meta)
                            .padding(.top, drawer ? 10 : 58)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: meta.toast)
                .overlay(alignment: .bottom) {
                    if meta.recording {
                        RippleRecording(
                            meta: meta,
                            meter: scene.meter,
                            handsFree: handsFreeVoice,
                            finishingOverride: voiceFinishingLocal,
                            onCancel: {
                                handsFreeVoice = false
                                voiceFinishingLocal = false
                                scene.stopVoiceNow?(true)
                                scene.send("voice", "cancel")
                            },
                            onFinish: {
                                handsFreeVoice = false
                                voiceFinishingLocal = true
                                scene.stopVoiceNow?(false)
                                scene.send("voice", "end")
                            }
                        )
                        .ignoresSafeArea(edges: .bottom)
                        .transition(.opacity)
                        .allowsHitTesting(handsFreeVoice)
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.88), value: meta.recording)
                .background {
                    if meta.photo == true {
                        let darkAlpha = reduceTransparency ? 0.72 : 0.24
                        let lightAlpha = reduceTransparency ? 0.78 : 0.22
                        (scheme == .dark ? Color.black.opacity(darkAlpha) : Color.white.opacity(lightAlpha)).ignoresSafeArea()
                    } else if meta.accent == "deepseek" {
                        RippleInk.canvas.ignoresSafeArea()
                    }
                }
                .tint(meta.accent == "deepseek" ? RippleInk.accent : meta.tint)
                .onAppear {
                    sheet = meta.panel
                    scene.setVoiceEnabled(voiceEnabled)
                }
                .onValueChange(of: voiceEnabled) { enabled in
                    scene.setVoiceEnabled(enabled)
                    if !enabled {
                        handsFreeVoice = false
                        voiceFinishingLocal = false
                        voiceStudio = false
                        pendingStartCall = nil
                        scene.stopVoiceNow?(true)
                        scene.send("voice", "cancel")
                        if call.isActive { call.hangup() }
                    }
                }
                .onValueChange(of: meta.panel) { value in
                    if !value.isEmpty { showDrawer(false) }
                    sheet = value
                }
                .onValueChange(of: meta.recording) { active in
                    if active {
                        handsFreeGuard?.cancel()
                        handsFreeGuard = nil
                    } else {
                        voiceFinishingLocal = false
                        if handsFreeVoice { handsFreeVoice = false }
                    }
                }
                .onValueChange(of: handsFreeVoice) { enabled in
                    handsFreeGuard?.cancel()
                    handsFreeGuard = nil
                    guard enabled, scene.meta?.recording != true else { return }
                    handsFreeGuard = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard !Task.isCancelled else { return }
                        if handsFreeVoice && scene.meta?.recording != true {
                            handsFreeVoice = false
                        }
                        handsFreeGuard = nil
                    }
                }
                .onValueChange(of: scene.generation) { _ in
                    attachmentPreview = nil
                    readingImport = false
                    importer = false
                    camera = false
                    importError = ""
                    voiceFinishingLocal = false
                    handsFreeGuard?.cancel()
                    handsFreeGuard = nil
                    if handsFreeVoice {
                        handsFreeVoice = false
                        scene.stopVoiceNow?(true)
                        scene.send("voice", "cancel")
                    }
                }
                .onDisappear {
                    handsFreeGuard?.cancel()
                    handsFreeGuard = nil
                }
                .onValueChange(of: voiceCallEnabled) { enabled in
                    if !enabled {
                        voiceStudio = false
                        pendingStartCall = nil
                        if call.isActive { call.hangup() }
                    }
                }
                .onValueChange(of: camera || importer || readingImport || attachmentPreview != nil) { busy in
                    if scene.local { scene.send("import", busy ? "open" : "close") }
                }
                .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ripple.openTasks"))) { _ in
                    if !scene.local {
                        settings = false
                        if drawer { showDrawer(false) }
                    }
                }
                .fullScreenCover(isPresented: $settings, onDismiss: {
                    scene.send("settings", "close")
                    if let feature = pendingFeature {
                        pendingFeature = nil
                        if meta.phoneViews == true { scene.openPhone(feature) }
                        else { scene.send(feature) }
                    }
                }) {
                    RippleSettings(
                        scene: scene,
                        openTavern: { pendingFeature = "tavern" },
                        openRpg: { pendingFeature = "rpg" },
                        openResearch: { pendingFeature = "research" }
                    )
                }
                .sheet(isPresented: $workspaceSheet) {
                    NavigationStack {
                        RippleDSHWorkspacePicker(
                            serverOrigin: meta.serverOrigin ?? "",
                            currentWorkspaceTitle: meta.context.isEmpty ? meta.title : meta.context
                        ) { wsID, wsPath, inNew in
                            if inNew {
                                scene.send("selectWorkspace", wsID, "new")
                                workspaceSheet = false
                            } else {
                                scene.send("selectWorkspace", wsID, wsPath)
                            }
                        }
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { workspaceSheet = false }
                            }
                        }
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
                .fullScreenCover(item: $scene.phone) { route in
                    RipplePhoneView(scene: scene, route: route).id(route.id)
                }
                .fullScreenCover(item: $attachmentPreview, onDismiss: { scene.closePhoto() }) { item in
                    RipplePhotoPreview(scene: scene, item: item)
                }
                .alert("需要相机权限", isPresented: $cameraDenied) {
                    Button("取消", role: .cancel) {}
                    Button("前往设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                } message: {
                    Text("开启相机权限后即可直接拍照识图与比价。")
                }
                .modifier(RipplePickerModifier(
                    scene: scene,
                    camera: $camera,
                    importer: $importer,
                    reading: $readingImport,
                    importError: $importError,
                    owner: importOwner
                ))
                .sheet(isPresented: $voiceStudio, onDismiss: {
                    if let selection = pendingStartCall {
                        pendingStartCall = nil
                        if RippleCallCoordinator.canStartLiveCall(mode: meta.mode, local: scene.local) {
                            call.start(
                                scene: scene,
                                mode: meta.mode,
                                title: meta.title,
                                sessionID: currentSessionID(meta) ?? "",
                                serverOrigin: meta.serverOrigin ?? "",
                                accountKey: meta.accountKey ?? "default", temporary: selection
                            )
                        }
                    }
                }) {
                    RippleVoiceStudioView(
                        accountKey: meta.accountKey ?? "default",
                        serverOrigin: meta.serverOrigin ?? "",
                        characterID: currentSessionID(meta) ?? "",
                        characterName: meta.title.isEmpty || meta.title == "新对话" ? "Ripple 助手" : meta.title,
                        onStartCall: RippleCallCoordinator.canStartLiveCall(mode: meta.mode, local: scene.local) ? { selected in
                            pendingStartCall = selected
                        } : nil,
                        blockPreview: call.isActive
                    )
                }
                .fullScreenCover(isPresented: $call.isFullScreen) {
                    RippleVoiceCallView(call: call)
                }
                .onValueChange(of: "\(meta.mode)::\(meta.serverOrigin ?? "")::\(meta.accountKey ?? "default")::\(currentSessionID(meta) ?? "")") { _ in
                    call.terminateIfContextChanged(
                        mode: meta.mode,
                        sessionID: currentSessionID(meta) ?? "",
                        account: meta.accountKey ?? "default",
                        server: meta.serverOrigin ?? ""
                    )
                }
                .onValueChange(of: scenePhase) { phase in
                    if phase != .active {
                        voiceFinishingLocal = false
                        if handsFreeVoice {
                            handsFreeVoice = false
                        }
                        scene.stopVoiceNow?(true)
                        scene.send("voice", "cancel")
                    }
                    if phase == .background && call.isActive {
                        call.handleBackground()
                    }
                }
                .alert("语音通话已结束", isPresented: Binding(
                    get: { call.fatalMessage != nil && !call.isActive },
                    set: { if !$0 { call.clearFatalMessage() } }
                )) {
                    Button("知道了", role: .cancel) {}
                    Button("前往设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                } message: {
                    Text(call.fatalMessage ?? "")
                }
                .sheet(item: $renaming) { RippleRenameSheet(scene: scene, target: $0) }
                .confirmationDialog(
                    meta.desktop ? "归档当前对话？" : "删除当前对话？",
                    isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                    titleVisibility: .visible, presenting: removal
                ) { target in
                    Button(meta.desktop ? "归档" : "删除", role: .destructive) {
                        guard target.mode == meta.mode, target.generation == scene.generation,
                              currentSessionID(meta) == target.id else { return }
                        scene.send("removeCurrent", target.mode, target.id)
                    }
                    Button("取消", role: .cancel) {}
                } message: { target in
                    Text(meta.desktop ? "「\(target.title)」将移至已归档，可随时恢复。工作区文件保留。" :
                         "将删除「\(target.title)」及其聊天记录，记忆和资料库副本保留。")
                }
                .sheet(item: $sharePayload) { item in
                    RippleTextShareSheet(text: item.text)
                }
                .sheet(isPresented: Binding(get: { !sheet.isEmpty }, set: { open in
                    if !open && !sheet.isEmpty {
                        let previous = sheet
                        sheet = ""
                        scene.send("close", previous)
                    }
                })) {
                    RipplePanelSheet(scene: scene, initialPicker: scene.meta?.picker ?? "")
                }
            }
        }
    }

    private func chat(_ meta: RippleMeta) -> some View {
        let tint = meta.accent == "deepseek" ? RippleInk.accent : meta.tint
        return KeyboardStack(
            dockState: .init(revision: scene.dockRevision, reading: readingImport, importing: importer,
                             camera: camera, error: importError, scheme: scheme),
            content: transcript(meta)
                .environment(\.rippleDockInset, dockHeight)
                .tint(tint)
                .ignoresSafeArea(.keyboard),
            dock: RippleDock(
                scene: scene,
                input: scene.input,
                meta: meta,
                handsFreeVoice: $handsFreeVoice,
                voiceFinishingLocal: $voiceFinishingLocal,
                reading: readingImport || importer,
                importError: $importError,
                onPick: pickAttachment,
                onPreviewAttachment: { item in
                    dismissInput()
                    attachmentPreview = item
                },
                onRetryImport: {
                    let photo = importError == "照片未能添加"
                    importError = ""
                    pickAttachment(photo ? "camera" : "file")
                }
            )
                .tint(tint).ignoresSafeArea(.keyboard).accessibilityIdentifier("ripple.dock"),
            onDockHeight: { height in
                if abs(height - dockHeight) > 0.5 {
                    withTransaction(Transaction(animation: nil)) {
                        dockHeight = height
                    }
                }
            }
        )
        .ignoresSafeArea(.container, edges: .top)
    }

    private func transcript(_ meta: RippleMeta) -> some View {
        // Keep the UICollectionView alive across conversation switches so
        // ChatLayout reloads and lands cleanly on the last message without
        // SwiftUI spring-transition blank frames.
        let bar = transcriptHeader(meta)
        return ZStack {
            if meta.loadingHistory == true && scene.lines.isEmpty && !meta.streaming {
                Color.clear.accessibilityLabel("正在同步对话").overlay(alignment: .top) { bar }
            } else if scene.lines.isEmpty && !meta.streaming && !meta.approval && meta.queued.isEmpty && (scene.local || meta.wait.isEmpty) {
                RippleHome(scene: scene, meta: meta)
                    .overlay(alignment: .top) { bar }
            } else {
                RippleTimeline(scene: scene, meta: meta, lines: scene.transcriptLines,
                               revision: scene.revision, focus: scene.focus, headerHeight: transcriptHeaderHeight,
                               follow: timelineFollow, header: AnyView(bar))
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transcriptHeader(_ meta: RippleMeta) -> some View {
        let clearGlass = meta.photo == true
        return VStack(spacing: 6) {
            if meta.mode == "muse" {
                MuseHeader(scene: scene, modes: meta.modes, settings: configure, clearGlass: clearGlass)
            } else {
                header(meta)
            }
            if !meta.banner.isEmpty {
                Button { scene.send("tap", "task-done-banner") } label: {
                    RippleLabel(meta.banner, .checked).font(.subheadline)
                        .lineLimit(1).padding(.horizontal, 14).padding(.vertical, 9)
                        .rippleHeaderGlassCapsule(interactive: true, clear: clearGlass)
                }
                .buttonStyle(RipplePress())
                .padding(.bottom, 6)
            }
            if call.isMinimized {
                RippleMinimizedCallBar(call: call)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if height > 0 { transcriptHeaderHeight = height }
        }
        .background {
            RippleTopFadeBackdrop()
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
    }

    private func currentSessionID(_ meta: RippleMeta) -> String? {
        if let id = meta.sessionId, !id.isEmpty { return id }
        return scene.sessions.first(where: { $0.selected == true && $0.source != "local" })?.family
    }

    private func isCurrentSessionPinned(_ meta: RippleMeta) -> Bool {
        if let pinned = meta.sessionPinned { return pinned }
        guard let row = scene.sessions.first(where: { $0.selected == true && $0.source != "local" }) else { return false }
        return row.pinned == true || row.group == "置顶"
    }

    private func shareTranscript(_ meta: RippleMeta) -> String {
        let heading = meta.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = scene.transcriptLines.compactMap { line -> String? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return (line.user ? "我：" : "助手：") + text
        }.joined(separator: "\n\n")
        guard !body.isEmpty else { return "" }
        return (heading.isEmpty || heading == "新对话") ? body : heading + "\n\n" + body
    }

    private func header(_ meta: RippleMeta) -> some View {
        let home = scene.lines.isEmpty && meta.loadingHistory != true
        let clearGlass = meta.photo == true
        let sessionID = currentSessionID(meta)
        let pinned = isCurrentSessionPinned(meta)
        let canManage = !home && !scene.local && sessionID != nil
        return RippleGlassGroup(spacing: 10) {
            HStack(spacing: 8) {
                Button { showDrawer(true) } label: {
                    RippleIcon(.menu, 24).target.rippleHeaderGlassCapsule(interactive: true, clear: clearGlass)
                }.accessibilityLabel("对话列表").accessibilityIdentifier("ripple.drawer")
                Spacer(minLength: 2)
                if home && scene.local && !meta.subtitle.isEmpty {
                    Button { scene.send("retry") } label: {
                        HStack(spacing: 6) {
                            if meta.retry { RippleIcon(.refresh, 17) }
                            else { RippleSkeleton.small }
                            Text(meta.subtitle).lineLimit(1)
                        }.font(.footnote).foregroundStyle(RippleInk.subdued)
                            .padding(.horizontal, 12).frame(minHeight: 44)
                            .contentShape(Capsule())
                    }.disabled(!meta.retry)
                    Spacer(minLength: 2)
                }
                if !home && !scene.lines.isEmpty {
                    TimelineReturnButton(follow: timelineFollow, clear: clearGlass)
                }
                // Group trailing controls in one continuous Liquid Glass capsule (Apple HIG iOS 26 style).
                HStack(spacing: 0) {
                    if !scene.local {
                        RippleStatusButton(scene: scene, meta: meta, grouped: true)
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 0.5, height: 22)
                            .allowsHitTesting(false)
                    }
                    let canLiveCall = RippleCallCoordinator.canStartLiveCall(mode: meta.mode, local: scene.local)
                    if voiceEnabled && voiceCallEnabled {
                        Button {
                            dismissInput()
                            RippleHaptic.light()
                            if canLiveCall {
                                call.start(
                                    scene: scene,
                                    mode: meta.mode,
                                    title: meta.title,
                                    sessionID: sessionID ?? "",
                                    serverOrigin: meta.serverOrigin ?? "",
                                    accountKey: meta.accountKey ?? "default"
                                )
                            } else {
                                voiceStudio = true
                            }
                        } label: {
                            Image(systemName: call.isActive ? "phone.fill" : (canLiveCall ? "phone" : "phone.badge.waveform"))
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(call.isActive ? RippleInk.done : (canLiveCall ? Color.primary : RippleInk.subdued))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(call.isActive ? "返回通话" : (canLiveCall ? "语音通话" : "声线试听（当前模式暂不支持通话）"))
                        .accessibilityIdentifier("ripple.call")
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 0.5, height: 22)
                            .allowsHitTesting(false)
                    }
                    Menu {
                        Button {
                            dismissInput()
                            scene.send("tap", "new-chat-btn")
                        } label: {
                            Label("新对话", systemImage: "square.and.pencil")
                        }
                        if meta.desktop && !scene.local {
                            Button {
                                dismissInput()
                                scene.send("tap", "empty-dsh-thinking-chip")
                            } label: {
                                Label("模型与思考 · " + (meta.level ?? "选择"), systemImage: "slider.horizontal.3")
                            }
                        }
                        if voiceEnabled && voiceCallEnabled {
                            Button {
                                dismissInput()
                                voiceStudio = true
                            } label: {
                                Label("语音通话与声线", systemImage: "waveform")
                            }
                        }
                        if canManage, let id = sessionID {
                            let target = RippleSessionTarget(id: id, mode: meta.mode, title: meta.title, generation: scene.generation)
                            Divider()
                            if meta.canRename == true {
                                Button { dismissInput(); renaming = target } label: {
                                    Label("编辑标题", systemImage: "pencil")
                                }
                            }
                            Button {
                                RippleHaptic.selection()
                                scene.send("pinSession", meta.mode, id)
                            } label: {
                                Label(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin")
                            }
                            Button {
                                let text = shareTranscript(meta)
                                if !text.isEmpty { sharePayload = RippleShareText(text: text) }
                            } label: {
                                Label("分享对话", systemImage: "square.and.arrow.up")
                            }
                            Button(role: .destructive) {
                                removal = target
                            } label: {
                                Label(meta.desktop ? "归档对话" : "删除对话",
                                      systemImage: meta.desktop ? "archivebox" : "trash")
                            }
                        }
                        Divider()
                        RippleModeMenu(scene: scene, meta: meta, onOpenWorkspace: { workspaceSheet = true })
                    } label: {
                        RippleIcon(.more, 22)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更多选项")
                    .accessibilityIdentifier("ripple.more")
                }
                .rippleHeaderGlassCapsule(interactive: true, clear: clearGlass)
            }
        }
        .background(Color.clear.contentShape(Rectangle()).onTapGesture { dismissInput() })
        .buttonStyle(RipplePress()).padding(.horizontal, 14).padding(.top, 3).padding(.bottom, 8)
    }
}

private struct MuseHeader: View {
    @ObservedObject var scene: RippleScene
    let modes: [String]
    let settings: () -> Void
    let clearGlass: Bool
    @State private var history = false

    var body: some View {
        RippleGlassGroup(spacing: 10) {
            HStack(spacing: 8) {
                if let target = modes.first(where: { $0 != "muse" }) {
                    RippleBackGuardButton(
                        systemImage: "chevron.backward",
                        label: "返回主界面",
                        confirmTitle: "返回主界面？",
                        confirmActionTitle: "返回",
                        armedHint: "再点返回",
                        clear: clearGlass
                    ) {
                        scene.input.field.endEditing(true)
                        scene.send("switch", target)
                    }
                } else {
                    Button(action: settings) {
                        Image(systemName: "gearshape").frame(width: 44, height: 44)
                            .rippleHeaderGlassCapsule(interactive: true, clear: clearGlass)
                            .contentShape(Capsule())
                    }.accessibilityLabel("设置")
                }
                Spacer(minLength: 4)
                if scene.meta?.phoneModes.contains("remote") == true {
                    Button { scene.openPhone("remote") } label: {
                        RippleIcon(.remote).target.rippleHeaderGlassCapsule(interactive: true, clear: clearGlass)
                    }.accessibilityLabel("原生 DSH")
                }
                Text("Muse")
                    .font(.headline)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 40)
                    .rippleHeaderGlassCapsule(clear: clearGlass, titleContainer: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button { history = true } label: {
                    RippleIcon(.history, 23).target.rippleHeaderGlassCapsule(interactive: true, clear: clearGlass)
                }.accessibilityLabel("Muse 历史")
            }
        }
        .buttonStyle(RipplePress())
        .foregroundStyle(RippleInk.text)
        .padding(.horizontal, 14).padding(.top, 3).padding(.bottom, 8)
        .sheet(isPresented: $history) {
            NavigationStack {
                MuseHistory(scene: scene, history: $history)
                    .navigationTitle("Muse 历史")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { history = false } }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}

private struct MuseHistory: View {
    @ObservedObject var scene: RippleScene
    @Binding var history: Bool

    var body: some View {
        let requests = scene.lines.filter { $0.user }
        List {
            if requests.isEmpty { Text(scene.local ? "连接后可查看历史" : "还没有消息").foregroundStyle(.secondary) }
            ForEach(requests.reversed()) { line in
                Button {
                    history = false
                    scene.send("museFocus", line.id)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: line.text.isEmpty ? "图片" : line.text).lineLimit(2)
                        Text(verbatim: [line.museStatus, line.museProgress].compactMap { $0 }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.buttonStyle(RipplePress())
            }
        }
    }
}

private struct RippleStatusButton: View {
    let scene: RippleScene
    let meta: RippleMeta
    var grouped = false

    // The two counts can coexist. Stack them inside the button so updates
    // never move the title, and keep the exact totals available to VoiceOver.
    private func count(_ value: Int, icon: RippleGlyph, tint: Color) -> some View {
        HStack(spacing: 2) {
            RippleIcon(icon, value > 99 ? 11 : 14)
            Text(value > 99 ? "99+" : String(value)).monospacedDigit()
        }
        .foregroundStyle(tint)
    }

    var body: some View {
        let active = meta.running ?? (meta.busy ? 1 : 0)
        let done = meta.completed ?? 0
        let both = active > 0 && done > 0
        // Reserve the full width of "99+" even with a second row and bold digits.
        let countSize: CGFloat = max(active, done) > 99 ? 11 : (both ? 12 : 14)
        Button {
            scene.input.field.closeTray()
            scene.input.field.endEditing(true)
            scene.send("tap", "tasks-btn")
        } label: {
            Group {
                if active > 0 || done > 0 {
                    VStack(alignment: .leading, spacing: 0) {
                        if active > 0 { count(active, icon: .timer, tint: RippleInk.running) }
                        if done > 0 { count(done, icon: .checked, tint: RippleInk.done) }
                    }
                    .font(.system(size: countSize, weight: .semibold))
                    .fixedSize()
                } else {
                    RippleIcon(.history, 22)
                }
            }
            .padding(.horizontal, active > 0 || done > 0 ? 10 : 0)
            .frame(minWidth: 44)
            .frame(height: 44)
            .modifier(GroupedStatusSurface(grouped: grouped, clear: meta.photo == true))
            .contentShape(Rectangle())
        }.accessibilityLabel("任务记录，运行中 \(active) 项，已完成未读 \(done) 项")
            .accessibilityIdentifier("ripple.tasks")
    }
}

private struct GroupedStatusSurface: ViewModifier {
    let grouped: Bool
    let clear: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if grouped { content }
        else { content.rippleGlassCapsule(interactive: true, clear: clear) }
    }
}

struct RippleMode: View {
    let scene: RippleScene
    let mode: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    let modes: [String]
    var clear = false
    private let icons: [String: RippleGlyph] = ["life": .phone, "dsh": .terminal, "muse": .desktop, "remote": .remote]
    private let labels = ["life": "手机生活模式", "dsh": "DSH 模式", "muse": "Muse 模式", "remote": "原生 DSH"]
    var body: some View {
        // Keep the outer pill as Liquid Glass and the sliding lens as a light
        // translucent capsule (never glass nested inside glass).
        RippleGlassGroup(spacing: 2) {
            HStack(spacing: 0) {
                ForEach(modes, id: \.self) { option in
                    Button {
                        if option != mode {
                            RippleHaptic.selection()
                            scene.send("switch", option)
                        }
                    } label: {
                        RippleIcon(icons[option] ?? .phone)
                            .foregroundStyle(mode == option ? RippleInk.text : RippleInk.subdued)
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Capsule())
                    }.buttonStyle(RipplePress()).accessibilityAddTraits(mode == option ? [.isSelected] : [])
                        .accessibilityLabel(labels[option] ?? option)
                        .accessibilityIdentifier("ripple.mode." + option)
                }
            }
            .background(alignment: .leading) {
                GeometryReader { box in
                    let width = box.size.width / CGFloat(max(1, modes.count))
                    Capsule()
                        .fill(reduceTransparency
                              ? (scheme == .dark ? Color(white: 0.30) : Color.white)
                              : (scheme == .dark ? Color.white.opacity(0.20) : Color.white.opacity(0.84)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(scheme == .dark ? 0.14 : 0.45), lineWidth: 0.6))
                        .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.10), radius: 3, y: 1)
                        .frame(width: width)
                        .offset(x: CGFloat(modes.firstIndex(of: mode) ?? 0) * width)
                        .animation(reduceMotion ? nil : .interactiveSpring(response: 0.30, dampingFraction: 0.78), value: mode)
                }
            }
            .padding(3)
            .rippleGlassCapsule(clear: clear)
        }
    }
}

private struct RippleModeMenu: View {
    let scene: RippleScene
    let meta: RippleMeta
    var showModes = true
    var onOpenWorkspace: (() -> Void)? = nil
    var body: some View {
        if showModes && meta.phoneModes.count > 1 {
            Picker("模式", selection: Binding(get: { meta.mode }, set: { scene.send("switch", $0) })) {
                if meta.modes.contains("life") { RippleLabel("生活助手", .phone).tag("life") }
                if meta.modes.contains("dsh") { RippleLabel("连接电脑", .terminal).tag("dsh") }
                if meta.modes.contains("muse") { RippleLabel("Muse", .desktop).tag("muse") }
                if meta.phoneModes.contains("remote") { RippleLabel("原生 DSH", .remote).tag("remote") }
            }.pickerStyle(.inline)
        }
        if meta.desktop {
            if let onOpenWorkspace {
                let savedPath = Defaults[.preferredDSHWorkspacePath]
                let savedFolder = savedPath.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? ""
                let activeFolder = !savedFolder.isEmpty ? savedFolder : (!meta.context.isEmpty && meta.context != "选择项目" ? meta.context : "")
                Button(action: onOpenWorkspace) {
                    Label(activeFolder.isEmpty ? "工作目录" : "工作目录 · " + activeFolder, systemImage: "folder")
                }
            }
            Button { scene.send("tap", "empty-dsh-preset-chip") } label: {
                RippleLabel("预设 · " + (meta.preset ?? "选择预设"), .layers)
            }.disabled(meta.saving == true)
        }
        if meta.mode != "muse" && !meta.desktop {
            Divider()
            Button { scene.send("tap", "empty-dsh-thinking-chip") } label: {
                RippleLabel([meta.model ?? "模型", meta.level ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), .sliders)
            }
        }
    }
}

private struct RippleHome: View {
    let scene: RippleScene
    let meta: RippleMeta
    @Environment(\.rippleDockInset) private var dockInset

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    scene.input.field.closeTray()
                    scene.input.field.endEditing(true)
                }
            if meta.mode != "muse" && meta.phoneModes.count > 1 {
                RippleMode(scene: scene, mode: meta.mode, modes: meta.phoneModes, clear: meta.photo == true)
                    .frame(width: CGFloat(meta.phoneModes.count) * 62)
            }
        }
        .padding(.bottom, dockInset)
    }
}

// Only the rim highlight depends on focus. Opening the keyboard must not rebuild
// the dock, its menus and its attachment strip on the first animation frame.
private struct RippleFocusBorder: View {
    @ObservedObject var focus: RippleEditorFocus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
        shape
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.primary.opacity(focus.active ? 0.16 : 0),
                        Color.primary.opacity(focus.active ? 0.06 : 0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
            .shadow(color: .primary.opacity(focus.active ? 0.06 : 0), radius: 5)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: focus.active)
    }
}

private struct RippleField: UIViewRepresentable {
    let input: RippleInput
    let accent: String
    func makeUIView(context: Context) -> RippleComposer {
        input.field.setAccent(accent)
        DispatchQueue.main.async { input.attach() }
        return input.field
    }
    func updateUIView(_ uiView: RippleComposer, context: Context) {
        uiView.setAccent(accent)
    }
}

private struct RippleDock: View {
    @ObservedObject var scene: RippleScene
    @ObservedObject var input: RippleInput
    let meta: RippleMeta
    @Binding var handsFreeVoice: Bool
    @Binding var voiceFinishingLocal: Bool
    let reading: Bool
    @Binding var importError: String
    let onPick: (String) -> Void
    let onPreviewAttachment: (RippleOption) -> Void
    let onRetryImport: () -> Void
    @Default(.voiceTapToHandsFree) private var tapToHandsFree
    @AppStorage(RippleMeta.voiceEnabledKey) private var voiceEnabled = false
    @State private var tray = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var touching = false
    @State private var cancel = false
    @State private var pressStartedAt: Date?
    @GestureState private var micPressed = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 8) {
            if !importError.isEmpty {
                HStack {
                    Text(importError).font(.footnote).foregroundStyle(RippleInk.warning)
                    Spacer()
                    Button("重试", action: onRetryImport).disabled(reading).frame(minHeight: 44)
                    Button { importError = "" } label: { RippleIcon(.close, 16).target }.accessibilityLabel("关闭提示")
                }.padding(.horizontal, 16)
            }
            if meta.editing == true {
                HStack {
                    RippleLabel("编辑后将保留原对话", .edit)
                    Spacer()
                    Button("取消") { scene.send("tap", "cancel-edit") }
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.font(.footnote).padding(.horizontal, 8)
            }
            if !scene.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(scene.attachments) { item in attachment(item) }
                    }.padding(.horizontal, 16).padding(.top, 6)
                }.transition(.opacity)
            }
            if home && meta.mode == "life" { shortcuts.transition(.opacity) }
            // Keep Add and the trailing action inside the same focus border.
            RippleGlassGroup(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    if meta.mode == "muse" {
                        Button { scene.send("tap", "action-photo") } label: {
                            RippleIcon(.photo, 21).target.foregroundStyle(RippleInk.subdued)
                                .rippleGlassCircle(interactive: true, clear: meta.photo == true)
                        }
                        .accessibilityLabel("添加图片")
                        .padding(.bottom, 6)
                    }
                    HStack(alignment: .bottom, spacing: 0) {
                        if meta.mode != "muse" { additions }
                        RippleField(input: input, accent: meta.accent).frame(height: input.height)
                            .overlay(alignment: .bottomTrailing) {
                                // Only show microphone when voice is enabled in Settings.
                                if voiceEnabled && !input.hasText && !meta.streaming && scene.attachments.isEmpty { microphone }
                            }
                    }
                    .padding(.vertical, 6)
                    .padding(.leading, meta.mode == "muse" ? 10 : 6)
                    .padding(.trailing, 6)
                    .rippleSurface(27)
                    .overlay {
                        RippleFocusBorder(focus: input.focus)
                            .allowsHitTesting(false)
                    }
                }
            }
            .padding(.horizontal, 12)
            .disabled(scene.local && !meta.wait.isEmpty)
        }
        .buttonStyle(RipplePress())
        .frame(maxWidth: 760).padding(.top, 3).padding(.bottom, 8)
        .background {
            if !home {
                RippleBottomFadeBackdrop()
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            }
        }
        .onValueChange(of: phase) { status in
            if status != .active { finish(true); input.field.endHold(cancel: true) }
            if status == .active && tray { scene.send("tray", "open") }
        }
        .onValueChange(of: micPressed) { pressed in
            if !pressed && touching {
                // Defer one beat so a normal onEnded transition to hands-free tap mode completes first.
                DispatchQueue.main.async {
                    if touching && !handsFreeVoice { finish(true) }
                }
            }
        }
        .onValueChange(of: scene.generation) { _ in scene.input.field.closeTray() }
        .onValueChange(of: meta.panel) { if !$0.isEmpty { scene.input.field.closeTray() } }
        .onValueChange(of: meta.recording) { if $0 { scene.input.field.closeTray() } }
        .onDisappear { input.field.closeTray(); finish(true); input.field.endHold(cancel: true) }
    }

    private var home: Bool {
        scene.lines.isEmpty && meta.loadingHistory != true && !meta.streaming && !meta.approval && meta.queued.isEmpty
    }

    @ViewBuilder private func attachment(_ item: RippleOption) -> some View {
        if item.source == "image" {
            ZStack(alignment: .topTrailing) {
                Button {
                    onPreviewAttachment(item)
                } label: {
                    Group {
                        if let image = scene.attachmentImages[item.id] {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            RippleIcon(.photo).foregroundStyle(.secondary)
                        }
                    }.frame(width: 78, height: 78)
                        .background(.thinMaterial).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .contentShape(Rectangle())
                }.accessibilityLabel("预览" + item.title)
                Button { scene.send("select", item.id) } label: {
                    RippleIcon(.remove, 24).background(.black.opacity(0.75), in: Circle())
                        .environment(\.colorScheme, .dark)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.offset(x: 4, y: -4).accessibilityLabel("移除" + item.title)
            }
        } else {
            Button { scene.send("select", item.id) } label: {
                RippleLabel(item.title, .remove)
                    .font(.subheadline).lineLimit(1).padding(12).background(.thinMaterial, in: Capsule())
            }.accessibilityLabel("移除" + item.title)
        }
    }

    private func toggleTray() {
        let field = input.field
        if tray { field.closeTray(); return }
        let content = UIHostingConfiguration {
            RippleTray(scene: scene, pick: onPick)
                .accessibilityAction(.escape) { field.closeTray() }
        }.margins(.all, 0).makeContentView()
        // Only request recent photos while this responder owns the input area.
        if field.openTray(content: content, onDismiss: {
            tray = false
            scene.send("tray", "close")
        }) {
            tray = true
            scene.send("tray", "open")
        }
    }

    private var additions: some View {
        Button(action: toggleTray) {
            Group {
                if reading { RippleSkeleton.small }
                else {
                    RippleIcon(.add, 22)
                        .foregroundStyle(RippleInk.subdued)
                        .rotationEffect(.degrees(tray ? 45 : 0))
                        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: tray)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }.disabled(reading)
            .accessibilityIdentifier("ripple.add")
            .accessibilityLabel(reading ? "正在添加附件" : (tray ? "收起附件" : "添加附件和工具"))
    }

    private func chip(_ title: String, _ icon: RippleGlyph, arrow: Bool = false, selected: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        let highlighted = selected || !home
        return HStack(spacing: 5) {
            RippleIcon(icon, 17)
            Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: title.count > 12 ? (home ? 126 : 85) : nil)
            if arrow {
                RippleIcon(.forward, 13)
            }
        }.font(.subheadline.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(highlighted ? RippleInk.accent : RippleInk.text)
            .padding(.horizontal, home ? 11 : 8).padding(.vertical, 6).frame(minHeight: home ? 38 : 34)
            .background(highlighted ? RippleInk.chip :
                Color(uiColor: .systemBackground).opacity(meta.photo == true ? 0.65 : 0.01), in: shape)
            .overlay(shape.strokeBorder(highlighted ? RippleInk.edge : .primary.opacity(0.16), lineWidth: 0.8))
            .frame(minHeight: 44).contentShape(Rectangle())
    }

    private var shortcuts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if meta.phoneModes.count > 1 {
                    Menu { RippleModeMenu(scene: scene, meta: meta) } label: {
                        RippleIcon(.more)
                            .frame(width: 44, height: 38).overlay(Capsule()
                                .strokeBorder(.primary.opacity(0.15))).frame(height: 44)
                    }
                    .accessibilityLabel("模式与模型")
                }
                model
                ForEach(Array(meta.ideas.enumerated()), id: \.offset) { index, title in
                    let icons: [RippleGlyph] = [.news, .coffee, .bag]
                    let labels = ["今日热点", "附近咖啡", "买前比价"]
                    Button { scene.send("idea", String(index)) } label: {
                        chip(labels.indices.contains(index) ? labels[index] : title, icons[index % icons.count])
                    }.accessibilityLabel(title)
                }
            }.padding(.horizontal, 12)
        }.id(meta.mode)
    }

    private var model: some View {
        let name = meta.model ?? "模型"
        let level = meta.level ?? ""
        return Button { scene.send("tap", "empty-dsh-thinking-chip") } label: {
            chip(name, .sliders, arrow: true)
        }
        .frame(minWidth: 44)
        .accessibilityLabel("模型与思考，" + name + " " + level)
        .accessibilityIdentifier("ripple.model")
    }

    private func finish(_ abort: Bool) {
        guard touching else { return }
        touching = false
        cancel = false
        pressStartedAt = nil
        voiceFinishingLocal = !abort
        // Cut microphone hardware immediately before any WKWebView JS round-trip.
        scene.stopVoiceNow?(abort)
        scene.send("voice", abort ? "cancel" : "end")
    }

    private var microphone: some View {
        let activeColor = cancel ? Color.red : (meta.isChromaticAccent ? meta.tint : RippleInk.accent)
        return RippleIcon(meta.recording && !voiceFinishingLocal ? .micFilled : .mic, 22).target
            .foregroundStyle(meta.recording && !voiceFinishingLocal ? activeColor : RippleInk.subdued)
            .background(meta.recording && !voiceFinishingLocal ? activeColor.opacity(0.16) : .clear, in: Circle())
            .accessibilityIdentifier("ripple.mic")
            .accessibilityLabel(handsFreeVoice ? "结束自主语音输入" : (tapToHandsFree ? "轻点保持录音，或按住说话" : "按住说话，松手立即停止"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: meta.recording ? "结束并转写" : "开始说话") {
                if meta.recording {
                    handsFreeVoice = false
                    voiceFinishingLocal = true
                    scene.stopVoiceNow?(false)
                    scene.send("voice", "end")
                } else {
                    handsFreeVoice = true
                    voiceFinishingLocal = false
                    scene.send("voice", "start")
                }
            }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($micPressed) { _, state, _ in state = true }
                .onChanged { gesture in
                    if handsFreeVoice && meta.recording { return }
                    if !touching {
                        touching = true
                        voiceFinishingLocal = false
                        pressStartedAt = Date()
                        input.field.closeTray()
                        input.field.endEditing(true)
                        scene.send("voice", "start")
                    }
                    let abort = gesture.translation.height < -56
                    if abort != cancel {
                        cancel = abort
                        scene.send("voice", "move", abort ? "-80" : "0")
                    }
                }
                .onEnded { gesture in
                    if handsFreeVoice && meta.recording {
                        handsFreeVoice = false
                        voiceFinishingLocal = true
                        scene.stopVoiceNow?(false)
                        scene.send("voice", "end")
                        return
                    }
                    let elapsed = pressStartedAt.map { Date().timeIntervalSince($0) } ?? 0
                    let moved = hypot(gesture.translation.width, gesture.translation.height)
                    pressStartedAt = nil
                    if tapToHandsFree && elapsed < 0.28 && moved < 14 && !cancel {
                        // Only enter hands-free mode when explicitly enabled in Settings.
                        touching = false
                        cancel = false
                        handsFreeVoice = true
                        RippleHaptic.light()
                    } else {
                        finish(gesture.translation.height < -56)
                    }
                })
    }
}

private struct RipplePickerModifier: ViewModifier {
    let scene: RippleScene
    @Binding var camera: Bool
    @Binding var importer: Bool
    @Binding var reading: Bool
    @Binding var importError: String
    let owner: Int
    func body(content: Content) -> some View {
        content
        .fullScreenCover(isPresented: $camera) {
            RippleCamera { photo in
                camera = false
                guard let photo, scene.generation == owner else { return }
                reading = true
                Task {
                    let bytes = await Task.detached(priority: .userInitiated) { () -> Data? in
                        autoreleasepool {
                            let longest = max(photo.size.width, photo.size.height)
                            guard longest > 0, photo.size.width > 0, photo.size.height > 0 else { return nil }
                            let scale = min(1, 1800 / longest)
                            let size = CGSize(width: max(1, (photo.size.width * scale).rounded()),
                                              height: max(1, (photo.size.height * scale).rounded()))
                            if photo.imageOrientation == .up, let cg = photo.cgImage,
                               let ctx = CGContext(
                                   data: nil,
                                   width: Int(size.width),
                                   height: Int(size.height),
                                   bitsPerComponent: 8,
                                   bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                               ) {
                                ctx.interpolationQuality = .medium
                                ctx.draw(cg, in: CGRect(origin: .zero, size: size))
                                if let scaled = ctx.makeImage() {
                                    return UIImage(cgImage: scaled).jpegData(compressionQuality: 0.88)
                                }
                            }
                            let format = UIGraphicsImageRendererFormat()
                            format.scale = 1
                            format.opaque = true
                            format.preferredRange = .standard
                            return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.88) { _ in
                                photo.draw(in: CGRect(origin: .zero, size: size))
                            }
                        }
                    }.value
                    if let bytes {
                        if !(await scene.asset("camera", data: bytes, owner: owner)), scene.generation == owner { importError = "照片未能添加" }
                    } else if scene.generation == owner {
                        importError = "照片未能添加"
                    }
                    if scene.generation == owner { reading = false }
                }
            }.ignoresSafeArea()
        }
        .fileImporter(isPresented: $importer, allowedContentTypes: scene.meta?.desktop == true ? [.data] : [.image, .plainText, .commaSeparatedText, .json], allowsMultipleSelection: true) { result in
            guard scene.generation == owner else { return }
            guard case .success(let urls) = result else {
                if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
                    importError = "无法打开文件，请确认已下载到本机再试"
                }
                return
            }
            guard !urls.isEmpty, scene.generation == owner else { return }
            reading = true
            Task {
                defer { if scene.generation == owner { reading = false } }
                if urls.count > 4 { importError = "一次最多添加 4 份文件" }
                for url in urls.prefix(4) {
                    let bytes = await Task.detached { () -> Data? in
                        let maxBytes = 15 * 1024 * 1024
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        var coordError: NSError?
                        var loaded: Data?
                        let coordinator = NSFileCoordinator()
                        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
                            guard let vals = try? readURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                                  vals.isRegularFile == true else { return }
                            if let size = vals.fileSize, size > maxBytes { return }
                            // Read strictly bounded bytes so inaccurate fileSize or iCloud placeholders cannot OOM.
                            guard let handle = try? FileHandle(forReadingFrom: readURL) else { return }
                            defer { try? handle.close() }
                            if let chunk = try? handle.read(upToCount: maxBytes + 1), chunk.count <= maxBytes {
                                if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                                    // Decode only a preview-sized bitmap, before the WebKit/base64 boundary.
                                    loaded = RippleScene.displayImage(chunk, maxPixel: 1800)?.jpegData(compressionQuality: 0.88)
                                } else {
                                    loaded = chunk
                                }
                            }
                        }
                        return coordError == nil ? loaded : nil
                    }.value
                    guard scene.generation == owner else { return }
                    let kind = UTType(filenameExtension: url.pathExtension)
                    let isImage = kind?.conforms(to: .image) == true
                    let key = (isImage ? "image:" : "file:") + url.lastPathComponent
                    guard let bytes, await scene.asset(key, data: bytes, owner: owner) else {
                        guard scene.generation == owner else { return }
                        importError = scene.meta?.desktop == true ? "未能添加文件，请确认文件可读且不超过 15 MB" : "支持图片和 100 KB 内的纯文本。PDF 和 Office 文档请在电脑模式发送。"
                        break
                    }
                }
            }
        }
    }
}

// Apple Photos-style native UIScrollView viewer: focal-point double-tap zoom,
// inertial panning, rubber-band bounce, and velocity-aware pull-down dismissal.
private struct ZoomablePhotoView: UIViewControllerRepresentable {
    let image: UIImage
    let title: String
    let reduceMotion: Bool
    let onDismiss: () -> Void
    let onDismissProgress: (CGFloat) -> Void

    final class Controller: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        private let scrollView = UIScrollView()
        private let imageView = UIImageView()
        private var dismissPan: UIPanGestureRecognizer!
        private var currentImage: UIImage
        private var photoTitle: String
        var reduceMotion: Bool
        var onDismiss: () -> Void
        var onDismissProgress: (CGFloat) -> Void
        private var lastViewportSize: CGSize = .zero

        init(image: UIImage, title: String, reduceMotion: Bool,
             onDismiss: @escaping () -> Void, onDismissProgress: @escaping (CGFloat) -> Void) {
            self.currentImage = image
            self.photoTitle = title
            self.reduceMotion = reduceMotion
            self.onDismiss = onDismiss
            self.onDismissProgress = onDismissProgress
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear

            scrollView.delegate = self
            scrollView.minimumZoomScale = 1
            scrollView.maximumZoomScale = 4
            scrollView.bouncesZoom = true
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.contentInsetAdjustmentBehavior = .never
            scrollView.backgroundColor = .clear
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(scrollView)
            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: view.topAnchor),
                scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])

            imageView.image = currentImage
            imageView.contentMode = .scaleAspectFit
            imageView.isUserInteractionEnabled = true
            imageView.isAccessibilityElement = true
            imageView.accessibilityLabel = photoTitle
            scrollView.addSubview(imageView)

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            scrollView.addGestureRecognizer(doubleTap)

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
            singleTap.numberOfTapsRequired = 1
            singleTap.require(toFail: doubleTap)
            scrollView.addGestureRecognizer(singleTap)

            dismissPan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
            dismissPan.delegate = self
            view.addGestureRecognizer(dismissPan)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let size = scrollView.bounds.size
            guard size.width > 1, size.height > 1 else { return }
            if size != lastViewportSize {
                lastViewportSize = size
                layoutBaseImage(resetZoom: scrollView.zoomScale <= 1.01)
            } else {
                centerImage()
            }
        }

        func update(image: UIImage, title: String, reduceMotion: Bool) {
            self.reduceMotion = reduceMotion
            if photoTitle != title {
                photoTitle = title
                imageView.accessibilityLabel = title
            }
            if image !== currentImage {
                let aspectChanged = abs((image.size.width / max(1, image.size.height)) -
                                        (currentImage.size.width / max(1, currentImage.size.height))) > 0.02
                currentImage = image
                imageView.image = image
                if aspectChanged && scrollView.zoomScale <= 1.01 {
                    layoutBaseImage(resetZoom: true)
                }
            }
        }

        private func layoutBaseImage(resetZoom: Bool) {
            let bounds = scrollView.bounds.size
            guard bounds.width > 1, bounds.height > 1,
                  currentImage.size.width > 0, currentImage.size.height > 0 else { return }
            if resetZoom { scrollView.zoomScale = 1 }
            let scale = min(bounds.width / currentImage.size.width, bounds.height / currentImage.size.height)
            let fitted = CGSize(width: max(1, currentImage.size.width * scale),
                                height: max(1, currentImage.size.height * scale))
            let savedScale = scrollView.zoomScale
            scrollView.zoomScale = 1
            imageView.frame = CGRect(origin: .zero, size: fitted)
            scrollView.contentSize = fitted
            scrollView.zoomScale = savedScale
            centerImage()
        }

        private func centerImage() {
            let bounds = scrollView.bounds.size
            let content = scrollView.contentSize
            let insetX = max(0, (bounds.width - content.width) / 2)
            let insetY = max(0, (bounds.height - content.height) / 2)
            scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerImage()
        }

        @objc private func handleSingleTap() {
            if scrollView.zoomScale <= 1.01 { onDismiss() }
        }

        @objc private func handleDoubleTap(_ sender: UITapGestureRecognizer) {
            if scrollView.zoomScale > 1.01 {
                scrollView.setZoomScale(1, animated: !reduceMotion)
            } else {
                let targetScale: CGFloat = 2.5
                let point = sender.location(in: imageView)
                let width = scrollView.bounds.width / targetScale
                let height = scrollView.bounds.height / targetScale
                let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
                scrollView.zoom(to: rect, animated: !reduceMotion)
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === dismissPan else { return true }
            guard scrollView.zoomScale <= 1.01 else { return false }
            let v = dismissPan.velocity(in: view)
            return v.y > 0 && abs(v.y) > abs(v.x)
        }

        @objc private func handleDismissPan(_ sender: UIPanGestureRecognizer) {
            let dy = max(0, sender.translation(in: view).y)
            let vy = sender.velocity(in: view).y
            switch sender.state {
            case .began, .changed:
                scrollView.transform = CGAffineTransform(translationX: 0, y: dy)
                onDismissProgress(min(1, dy / 360))
            case .ended, .cancelled, .failed:
                if dy > 110 || vy > 700 {
                    onDismiss()
                } else if reduceMotion {
                    scrollView.transform = .identity
                    onDismissProgress(0)
                } else {
                    let initial = dy > 1 ? max(-4, min(4, -vy / dy)) : 0
                    let timing = UISpringTimingParameters(dampingRatio: 0.86, initialVelocity: CGVector(dx: 0, dy: initial))
                    let animator = UIViewPropertyAnimator(duration: 0.30, timingParameters: timing)
                    animator.addAnimations {
                        self.scrollView.transform = .identity
                    }
                    animator.startAnimation()
                    onDismissProgress(0)
                }
            default: break
            }
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller(image: image, title: title, reduceMotion: reduceMotion,
                   onDismiss: onDismiss, onDismissProgress: onDismissProgress)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onDismiss = onDismiss
        controller.onDismissProgress = onDismissProgress
        controller.update(image: image, title: title, reduceMotion: reduceMotion)
    }
}

struct RipplePhotoPreview: View {
    @ObservedObject var scene: RippleScene
    let item: RippleOption
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dismissProgress: CGFloat = 0

    private var activeImage: UIImage? {
        scene.attachmentPreview.flatMap({ $0.id == item.id ? $0.image : nil }) ??
            scene.messageImages[item.id] ?? scene.attachmentImages[item.id]
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(max(0.25, 1 - Double(dismissProgress)))
                .ignoresSafeArea()
            if let image = activeImage {
                ZoomablePhotoView(
                    image: image,
                    title: item.title,
                    reduceMotion: reduceMotion,
                    onDismiss: { dismiss() },
                    onDismissProgress: { dismissProgress = $0 }
                )
                .ignoresSafeArea()
            } else if scene.missingImages.contains(item.id) {
                Text("正在请求原图，若无法显示请检查电脑连接").foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
            } else {
                RippleSkeleton(rows: 3).padding(36).environment(\.colorScheme, .dark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            RippleGlassGroup(spacing: 10) {
                HStack {
                    if let image = activeImage {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview(item.title, image: Image(uiImage: image))) {
                            RippleIcon(.share).target.environment(\.colorScheme, .dark)
                                .rippleGlassCircle(interactive: true, clear: true, dim: true)
                        }
                        .accessibilityLabel("分享或保存图片")
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        RippleIcon(.close).target.environment(\.colorScheme, .dark)
                            .rippleGlassCircle(interactive: true, clear: true, dim: true)
                    }.accessibilityLabel("关闭预览")
                }.padding(14)
            }
        }
        .buttonStyle(RipplePress())
        .onAppear { scene.enlarge(item) }
    }
}

// Keep the hold target stable while speech and audio levels change.
private struct RippleRecording: View {
    let meta: RippleMeta
    @ObservedObject var meter: RippleMeter
    var handsFree = false
    var finishingOverride = false
    var onCancel: (() -> Void)? = nil
    var onFinish: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var waveSamples: [Float] = Array(repeating: 0.08, count: 36)

    private var isFinishing: Bool { finishingOverride || meta.finishing == true }

    private var caption: String {
        if meta.cancel { return "松手取消" }
        if isFinishing { return "已松手，正在转写…" }
        if handsFree {
            if meta.voiceReady == false { return "正在连接麦克风…" }
            return meta.voiceSend == true ? "正在聆听，点完成发送" : "正在聆听，点完成填入草稿"
        }
        if meta.voiceReady == false { return "请保持按住" }
        return meta.voiceSend == true ? "松手发送，上滑取消" : "松手转为草稿，上滑取消"
    }

    var body: some View {
        GeometryReader { geo in
            let h = min(geo.size.height, 404, max(handsFree ? 268 : 230, geo.size.height * 0.44))
            let blue = RippleInk.voiceBlue
            let red = RippleInk.voiceRed
            let tone = meta.cancel ? red : blue
            ZStack(alignment: .bottom) {
                if handsFree {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { onCancel?() }
                        .accessibilityLabel("轻点空白取消语音输入")
                }
                ZStack(alignment: .bottom) {
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                          .init(color: tone.opacity(0.36), location: 0.32),
                                          .init(color: tone, location: 0.78)],
                                   startPoint: .top, endPoint: .bottom)
                    RadialGradient(colors: [tone, tone.opacity(0.8), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.78), startRadius: 0, endRadius: h * 0.7)
                    VStack(spacing: 12) {
                        if h > 210 && !meta.cancel && !meter.transcript.isEmpty {
                            Text(verbatim: String(meter.transcript.suffix(78)))
                                .font(.title3.weight(.medium)).multilineTextAlignment(.center)
                                .lineLimit(h < 300 ? 2 : 3).truncationMode(.head)
                                .padding(.horizontal, 24).privacySensitive()
                        }
                        if isFinishing && !meta.cancel {
                            ProgressView()
                                .tint(.white)
                                .frame(height: h < 280 ? 24 : 48)
                        } else {
                            wave.frame(width: min(360, geo.size.width * 0.72), height: h < 280 ? 24 : 48)
                        }
                        Text(caption).font(.subheadline.weight(.medium)).lineLimit(2).minimumScaleFactor(0.75)
                        if handsFree {
                            HStack(spacing: 48) {
                                Button {
                                    RippleHaptic.soft()
                                    onCancel?()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 52, height: 52)
                                        .background(.white.opacity(0.18), in: Circle())
                                }
                                .accessibilityLabel("取消录音")
                                Button {
                                    RippleHaptic.light()
                                    onFinish?()
                                } label: {
                                    Image(systemName: meta.voiceSend == true ? "arrow.up" : "checkmark")
                                        .font(.system(size: 19, weight: .bold))
                                        .foregroundStyle(tone)
                                        .frame(width: 52, height: 52)
                                        .background(Color.white, in: Circle())
                                }
                                .disabled(meta.finishing == true)
                                .opacity(meta.finishing == true ? 0.5 : 1)
                                .accessibilityLabel(meta.voiceSend == true ? "发送语音" : "完成并填入草稿")
                            }
                            .buttonStyle(RipplePress())
                            .padding(.top, 4)
                        }
                    }.foregroundStyle(.white).shadow(color: .black.opacity(0.22), radius: 5)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .padding(.bottom, handsFree ? min(h * 0.16, max(36, geo.safeAreaInsets.bottom + 20)) : h * 0.18)
                }
                .frame(height: h)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: meta.cancel)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    private var wave: some View {
        let color: UIColor = meta.cancel ? UIColor(RippleInk.voiceCancelWave) : .white
        let config = Waveform.Configuration(
            style: .striped(.init(color: color, width: 3, spacing: 3, lineCap: .round)),
            damping: .init(percentage: 0.16, sides: .both)
        )
        return WaveformLiveCanvas(samples: waveSamples, configuration: config)
            .onValueChange(of: meter.level) { next in
                guard !isFinishing, !reduceMotion else { return }
                let amp = Float(min(1.0, max(0.08, sqrt(next))))
                if waveSamples.count >= 36 { waveSamples.removeFirst() }
                waveSamples.append(amp)
            }
            .accessibilityHidden(true)
    }
}

struct RippleTray: View {
    @ObservedObject var scene: RippleScene
    @Environment(\.colorScheme) private var scheme
    let pick: (String) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            tools.fixedSize(horizontal: false, vertical: true)
            ScrollView { tools }
        }
        .frame(maxWidth: 760).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var tools: some View {
        VStack(spacing: 12) {
            if !scene.recent.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 9) {
                        ForEach(Array(scene.recent.enumerated()), id: \.element.id) { idx, row in
                            Button { scene.send("recent", row.id) } label: {
                                Group {
                                    if let image = scene.recentImages[row.id] {
                                        Image(uiImage: image).resizable().scaledToFill()
                                    } else {
                                        RippleSkeleton().padding(20)
                                    }
                                }
                                .frame(width: 96, height: 86)
                                .background(RippleInk.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .strokeBorder(row.selected == true ? RippleInk.accent : .clear, lineWidth: 2)
                                )
                                .overlay(alignment: .topTrailing) {
                                    RippleIcon(row.selected == true ? .checked : .circle, 22)
                                        .foregroundStyle(row.selected == true ? (scheme == .dark ? Color.black : Color.white) : Color.white)
                                        .background(row.selected == true ? RippleInk.accent : .black.opacity(0.45), in: Circle())
                                        .padding(6)
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            }
                            .buttonStyle(RipplePress())
                            .accessibilityLabel((row.selected == true ? "移除第 " : "添加第 ") + "\(idx + 1) 张照片")
                            .accessibilityAddTraits(row.selected == true ? [.isSelected] : [])
                        }
                        Button { pick("action-photo") } label: {
                            VStack(spacing: 6) {
                                Image(systemName: "photo.on.rectangle.angled").font(.title3)
                                Text("更多").font(.caption.weight(.medium))
                            }
                            .foregroundStyle(RippleInk.subdued)
                            .frame(width: 78, height: 86)
                            .background(RippleInk.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        .buttonStyle(RipplePress())
                        .accessibilityLabel("打开全部相册")
                    }
                    .padding(.horizontal, 18)
                }
            } else if !scene.local {
                Button {
                    if scene.meta?.recentAccess == "granted" { pick("action-photo") }
                    else { scene.send("recentAccess") }
                } label: {
                    RippleLabel(scene.meta?.recentAccess == "granted" ? "从相册选择照片" : "允许查看最近照片", .photo)
                        .font(.subheadline).frame(maxWidth: .infinity, minHeight: 58)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }.padding(.horizontal, 18)
            }
            HStack(spacing: 9) {
                tile("拍照", .camera, "camera")
                    .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    .opacity(UIImagePickerController.isSourceTypeAvailable(.camera) ? 1 : 0.45)
                tile("相册", .photo, "action-photo")
                tile("文件", .clip, "file")
            }.padding(.horizontal, 18)
        }.padding(.top, 9).padding(.bottom, 12)
    }

    private func tile(_ name: String, _ icon: RippleGlyph, _ key: String) -> some View {
        Button { pick(key) } label: {
            VStack(spacing: 8) {
                RippleIcon(icon, 25)
                Text(name).font(.body.weight(.medium))
            }.frame(maxWidth: .infinity, minHeight: 76)
                .foregroundStyle(RippleInk.text)
                .background(RippleInk.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(RipplePress())
    }
}

private struct RippleCamera: UIViewControllerRepresentable {
    let completion: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: (UIImage?) -> Void
        init(completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController,
                                  didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            completion(info[.originalImage] as? UIImage)
        }
    }
}

private struct RippleShareText: Identifiable {
    let id = UUID()
    let text: String
}

private struct RippleTextShareSheet: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// Native UIKit UIScreenEdgePanGestureRecognizer + velocity-matched spring drawer.
// Vertical chat gestures never pass through SwiftUI DragGesture arbitration, and
// 120Hz interactive drags transform CALayers directly without re-evaluating views.
private struct NativeDrawerBridge<Main: View, Sidebar: View>: UIViewControllerRepresentable {
    let side: CGFloat
    let drawer: Bool
    let enabled: Bool
    let reduceMotion: Bool
    let onToggle: (Bool) -> Void
    let main: Main
    let sidebar: Sidebar

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        let mainHost: UIHostingController<Main>
        let sidebarHost: UIHostingController<Sidebar>
        private let scrimView = UIView()
        private let sidebarDivider = UIView()
        private var sidebarWidthConstraint: NSLayoutConstraint!
        private var edgePan: UIScreenEdgePanGestureRecognizer!
        private var closePan: UIPanGestureRecognizer!
        private var animator: UIViewPropertyAnimator?

        private var sideWidth: CGFloat
        private var isOpen: Bool
        private var drawerEnabled: Bool
        private var reduceMotion: Bool
        private var latestSidebar: Sidebar
        var onToggle: (Bool) -> Void

        private var isDragging = false
        private var dragStartReveal: CGFloat = 0
        private var currentReveal: CGFloat = 0

        init(side: CGFloat, drawer: Bool, enabled: Bool, reduceMotion: Bool,
             onToggle: @escaping (Bool) -> Void, main: Main, sidebar: Sidebar) {
            self.sideWidth = max(1, side)
            self.isOpen = drawer
            self.drawerEnabled = enabled
            self.reduceMotion = reduceMotion
            self.latestSidebar = sidebar
            self.onToggle = onToggle
            self.mainHost = UIHostingController(rootView: main)
            self.sidebarHost = UIHostingController(rootView: sidebar)
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear

            embed(mainHost, background: .clear)
            NSLayoutConstraint.activate([
                mainHost.view.topAnchor.constraint(equalTo: view.topAnchor),
                mainHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                mainHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                mainHost.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
            ])

            scrimView.backgroundColor = UIColor.black.withAlphaComponent(0.45)
            scrimView.alpha = 0
            scrimView.isHidden = true
            scrimView.translatesAutoresizingMaskIntoConstraints = false
            let scrimTap = UITapGestureRecognizer(target: self, action: #selector(handleScrimTap))
            scrimView.addGestureRecognizer(scrimTap)
            view.addSubview(scrimView)
            NSLayoutConstraint.activate([
                scrimView.topAnchor.constraint(equalTo: view.topAnchor),
                scrimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scrimView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])

            // Apple HIG / iOS 26 vibrant frosted sidebar spanning full top-to-bottom height;
            // keep the UIHostingController transparent so SwiftUI's native Material refracts
            // the user's wallpaper behind the drawer cleanly.
            embed(sidebarHost, background: .clear)
            sidebarHost.view.layer.shadowColor = UIColor.black.cgColor
            sidebarHost.view.layer.shadowOpacity = 0.28
            sidebarHost.view.layer.shadowRadius = 22
            sidebarHost.view.layer.shadowOffset = CGSize(width: 6, height: 0)

            sidebarDivider.backgroundColor = .separator
            sidebarDivider.translatesAutoresizingMaskIntoConstraints = false
            sidebarHost.view.addSubview(sidebarDivider)
            sidebarWidthConstraint = sidebarHost.view.widthAnchor.constraint(equalToConstant: sideWidth)
            NSLayoutConstraint.activate([
                sidebarHost.view.topAnchor.constraint(equalTo: view.topAnchor),
                sidebarHost.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                sidebarHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                sidebarWidthConstraint,
                sidebarDivider.topAnchor.constraint(equalTo: sidebarHost.view.topAnchor),
                sidebarDivider.bottomAnchor.constraint(equalTo: sidebarHost.view.bottomAnchor),
                sidebarDivider.trailingAnchor.constraint(equalTo: sidebarHost.view.trailingAnchor),
                sidebarDivider.widthAnchor.constraint(equalToConstant: 0.5)
            ])

            edgePan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            edgePan.edges = .left
            edgePan.delegate = self
            view.addGestureRecognizer(edgePan)

            closePan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            closePan.delegate = self
            view.addGestureRecognizer(closePan)

            applyReveal(isOpen ? sideWidth : 0)
            syncInteractivity()
        }

        private func embed<V: View>(_ child: UIHostingController<V>, background: UIColor) {
            addChild(child)
            if #available(iOS 16.4, *) { child.safeAreaRegions = .container }
            child.view.backgroundColor = background
            child.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child.view)
            child.didMove(toParent: self)
        }

        func update(side: CGFloat, drawer: Bool, enabled: Bool, reduceMotion: Bool,
                    onToggle: @escaping (Bool) -> Void, main: Main, sidebar: Sidebar) {
            self.onToggle = onToggle
            self.drawerEnabled = enabled
            self.reduceMotion = reduceMotion
            self.latestSidebar = sidebar
            mainHost.rootView = main
            let clampedSide = max(1, side)
            if abs(clampedSide - sideWidth) > 0.5 {
                sideWidth = clampedSide
                sidebarWidthConstraint?.constant = clampedSide
                if !isDragging {
                    applyReveal(isOpen ? sideWidth : 0)
                }
            }
            let sidebarVisible = drawer || isDragging || currentReveal > 0.5
            if sidebarVisible {
                sidebarHost.rootView = sidebar
            }
            if drawer != isOpen && !isDragging {
                isOpen = drawer
                if drawer { sidebarHost.rootView = sidebar }
                animate(toOpen: drawer, velocityX: 0)
            } else if !enabled && isOpen && !isDragging {
                isOpen = false
                animate(toOpen: false, velocityX: 0)
            }
        }

        private func applyReveal(_ value: CGFloat) {
            let clamped = max(0, min(sideWidth, value))
            currentReveal = clamped
            let progress = clamped / max(1, sideWidth)
            let visible = clamped > 0.5 || isDragging || isOpen
            sidebarHost.view.isHidden = !visible
            scrimView.isHidden = !visible
            mainHost.view.transform = CGAffineTransform(translationX: clamped, y: 0)
            sidebarHost.view.transform = CGAffineTransform(translationX: clamped - sideWidth, y: 0)
            scrimView.alpha = progress
        }

        private func syncInteractivity() {
            mainHost.view.isUserInteractionEnabled = !isOpen
            mainHost.view.accessibilityElementsHidden = isOpen
        }

        private func animate(toOpen targetOpen: Bool, velocityX: CGFloat) {
            animator?.stopAnimation(true)
            animator = nil
            let targetReveal = targetOpen ? sideWidth : 0
            let remaining = targetReveal - currentReveal
            if reduceMotion || abs(remaining) < 0.5 {
                applyReveal(targetReveal)
                syncInteractivity()
                return
            }
            sidebarHost.view.isHidden = false
            scrimView.isHidden = false
            let normalized = max(-6, min(6, velocityX / remaining))
            let timing = UISpringTimingParameters(dampingRatio: 0.90, initialVelocity: CGVector(dx: normalized, dy: 0))
            let spring = UIViewPropertyAnimator(duration: 0.34, timingParameters: timing)
            spring.addAnimations {
                self.currentReveal = targetReveal
                self.mainHost.view.transform = CGAffineTransform(translationX: targetReveal, y: 0)
                self.sidebarHost.view.transform = CGAffineTransform(translationX: targetReveal - self.sideWidth, y: 0)
                self.scrimView.alpha = targetOpen ? 1 : 0
            }
            spring.addCompletion { [weak self] _ in
                guard let self else { return }
                self.animator = nil
                self.applyReveal(self.isOpen ? self.sideWidth : 0)
                self.syncInteractivity()
            }
            animator = spring
            spring.startAnimation()
            syncInteractivity()
        }

        @objc private func handleScrimTap() {
            guard isOpen else { return }
            isOpen = false
            animate(toOpen: false, velocityX: 0)
            onToggle(false)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === edgePan {
                return drawerEnabled && !isOpen
            }
            if gestureRecognizer === closePan {
                guard isOpen else { return false }
                let v = closePan.velocity(in: view)
                return abs(v.x) > abs(v.y) && v.x < 0
            }
            return true
        }

        @objc private func handlePan(_ sender: UIPanGestureRecognizer) {
            let dx = sender.translation(in: view).x
            let vx = sender.velocity(in: view).x
            switch sender.state {
            case .began:
                animator?.stopAnimation(true)
                animator = nil
                isDragging = true
                dragStartReveal = currentReveal
                if !isOpen {
                    view.endEditing(true)
                    sidebarHost.rootView = latestSidebar
                    sidebarHost.view.isHidden = false
                    scrimView.isHidden = false
                }
            case .changed:
                applyReveal(dragStartReveal + dx)
            case .ended, .cancelled, .failed:
                isDragging = false
                let projected = currentReveal + vx * 0.16
                let targetOpen: Bool
                if !isOpen && vx > 450 { targetOpen = true }
                else if isOpen && vx < -450 { targetOpen = false }
                else { targetOpen = projected > sideWidth * 0.35 }
                let changed = targetOpen != isOpen
                isOpen = targetOpen
                animate(toOpen: targetOpen, velocityX: vx)
                if changed { onToggle(targetOpen) }
            default: break
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller(side: side, drawer: drawer, enabled: enabled, reduceMotion: reduceMotion,
                   onToggle: onToggle, main: main, sidebar: sidebar)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(side: side, drawer: drawer, enabled: enabled, reduceMotion: reduceMotion,
                          onToggle: onToggle, main: main, sidebar: sidebar)
    }
}

private struct RippleDrawerScaffold<Main: View, Sidebar: View>: View {
    let side: CGFloat
    let drawer: Bool
    let enabled: Bool
    let reduceMotion: Bool
    let onToggle: (Bool) -> Void
    let main: Main
    let sidebar: Sidebar
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NativeDrawerBridge(
            side: side,
            drawer: drawer,
            enabled: enabled,
            reduceMotion: reduceMotion,
            onToggle: onToggle,
            main: main
                .environment(\.colorScheme, colorScheme)
                .environment(\.dynamicTypeSize, dynamicTypeSize),
            sidebar: sidebar
                .environment(\.colorScheme, colorScheme)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .accessibilityAction(.escape) { onToggle(false) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// Apple HIG-compliant sheet container for presets, models, workspaces & tasks:
// keeps detent selection stable during async hydration so UISheetPresentationController
// never jumps to the top edge, and lets list scrolling take priority over sheet drag.
private struct RipplePanelSheet: View {
    @ObservedObject var scene: RippleScene
    @State private var detent: PresentationDetent
    private let detents: Set<PresentationDetent>

    init(scene: RippleScene, initialPicker: String) {
        self.scene = scene
        if initialPicker == "preset" {
            let preferred = PresentationDetent.fraction(0.76)
            _detent = State(initialValue: preferred)
            detents = [preferred, .large]
        } else {
            _detent = State(initialValue: .medium)
            detents = [.medium, .large]
        }
    }

    var body: some View {
        if #available(iOS 16.4, *) {
            RipplePanel(scene: scene)
                .presentationDetents(detents, selection: $detent)
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
                .presentationCornerRadius(24)
        } else {
            RipplePanel(scene: scene)
                .presentationDetents(detents, selection: $detent)
                .presentationDragIndicator(.visible)
        }
    }
}
