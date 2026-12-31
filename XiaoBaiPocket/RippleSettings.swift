import Defaults
import PhotosUI
import CoreTransferable
import UniformTypeIdentifiers
import ImageIO
import SwiftUI
import UserNotifications
import WebKit

struct RippleSettings: View {
    @ObservedObject var scene: RippleScene
    var openTavern: (() -> Void)? = nil
    var openRpg: (() -> Void)? = nil
    var openResearch: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var locking = false
    @State private var about = false
    @Default(.voiceTapToHandsFree) private var tapToHandsFree
    @State private var activeAIModule: RippleAIModuleKind?
    @State private var notificationsDenied = false
    @Environment(\.scenePhase) private var phase
    @AppStorage("ripple.voice.release") private var releaseSends = true
    @AppStorage(RippleSpeechMode.storageKey) private var speechModeRaw = RippleSpeechMode.cloud.rawValue
    @AppStorage(RippleMeta.voiceEnabledKey) private var voiceEnabled = false
    @AppStorage(RippleMeta.voiceCallEnabledKey) private var voiceCallEnabled = true
    @Default(.preferredDSHWorkspacePath) private var preferredDSHWorkspacePath
    @AppStorage(RippleTaskNotice.titlePreference) private var showNotificationTitle = true
    @AppStorage("ripple.progress.expand") private var expandProgress = false
    @AppStorage(RippleTopBarStyle.storageKey) private var topBarStyleRaw = RippleTopBarStyle.immersive.rawValue
    @AppStorage(RippleBackGuardMode.storageKey) private var backGuardRaw = RippleBackGuardMode.confirm.rawValue
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var badgeSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var badgeGlyph: CGFloat = 16
    private var version: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String ?? "") + " (" +
            (info?["CFBundleVersion"] as? String ?? "") + ")"
    }

    private func choice(_ key: String) -> Binding<String> {
        Binding(get: { scene.prefs[key] ?? "" }, set: { value in
            if key == "rotation" { scene.send("rotation", value) }
            else { scene.send("pick", key, value) }
        })
    }

    private func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { scene.prefs[key] == "on" }, set: { value in
            scene.send("check", key, value ? "on" : "off")
        })
    }

    var body: some View {
        NavigationStack {
            List {
                if let meta = scene.meta {
                    if scene.local {
                        Section {
                            Label(meta.subtitle.isEmpty ? "已连接，返回聊天后可修改服务" : "连接后可修改服务",
                                  systemImage: "iphone")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Button("更改连接地址") { dismiss(); scene.send("address") }
                        }
                    }
                    if meta.enabledModes != nil || meta.phoneViews == true || (!scene.local && meta.mode == "life") {
                        connectionSection(meta)
                    }
                    if !scene.local && meta.mode != "muse" {
                        Section(meta.desktop ? "当前对话" : "生活助手") {
                            conversations(meta)
                        }
                    }
                    Section("外观与个性") {
                        appearance
                    }
                    .disabled(scene.local)
                    Section {
                        replies(meta)
                    } header: {
                        Text("输入与交互")
                    } footer: {
                        Text(voiceEnabled
                             ? "关闭语音功能将隐藏麦克风、长按说话与语音通话入口；随时可重新开启。"
                             : "已关闭语音输入与通话入口，不占用麦克风；需要时可随时打开。")
                    }
                    if meta.modes.contains("life") || meta.modes.contains("dsh") {
                        notificationsSection
                            .disabled(scene.local)
                    }
                    if !scene.local {
                        Section("隐私与数据") {
                            privacy(meta)
                        }
                        Section("探索") {
                            tavernEntry
                            rpgEntry
                            researchEntry
                        }
                        Section("跑团与探索 AI 预设") {
                            ForEach(RippleAIModuleKind.allCases) { kind in
                                Button {
                                    RippleHaptic.selection()
                                    activeAIModule = kind
                                } label: {
                                    rowLabel(kind.shortTitle + " AI 参数", kind.icon, Defaults[kind.defaultsKey].effortLabel)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Section {
                        diagnosticsAndAbout
                    } header: {
                        Text("诊断与关于")
                    } footer: {
                        Text("Ripple " + version)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 12)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .rippleScrollEdge()
            .overlay(alignment: .top) {
                if let meta = scene.meta, !meta.toast.isEmpty {
                    RippleToast(scene: scene, meta: meta)
                        .padding(.top, 8)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(Color(uiColor: .label))
                    }
                    .accessibilityLabel("关闭设置")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { about = true } label: { Label("关于 Ripple", systemImage: "info.circle") }
                        if scene.prefs["logout"] == "on" {
                            Button(role: .destructive) { locking = true } label: {
                                Label("锁定并退出登录", systemImage: "lock")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(Color(uiColor: .label))
                    }
                    .accessibilityLabel("更多设置")
                }
            }
            .sheet(item: $activeAIModule) { kind in
                RippleModuleAIConfigSheet(kind: kind, serverOrigin: scene.meta?.serverOrigin ?? "")
            }
            .alert("Ripple", isPresented: $about) {
                Button("完成", role: .cancel) {}
            } message: { Text("iOS 版 " + version) }
            .confirmationDialog("锁定并退出登录？", isPresented: $locking, titleVisibility: .visible) {
                Button("锁定并退出", role: .destructive) { scene.send("tap", "logout-btn") }
            }
        }
        .task(id: phase) {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationsDenied = settings.authorizationStatus == .denied
        }
    }

    private func iconColor(_ symbol: String) -> Color {
        switch symbol {
        case "circle.lefthalf.filled", "info.circle.fill", "speedometer": return .gray
        case "desktopcomputer", "person.crop.square", "sparkles", "wand.and.stars": return .purple
        case "iphone", "photo", "location", "books.vertical": return .cyan
        case "hand.raised", "rectangle.topthird.inset.filled": return .indigo
        case "folder.fill": return .blue
        case "chart.line.uptrend.xyaxis", "bell.fill": return .orange
        case "link", "terminal", "phone": return .green
        case "mic.fill": return .blue
        default: return .blue
        }
    }

    // Use explicit label colors so first-level Settings rows follow Apple Settings HIG
    // (neutral primary titles, secondary values) and are never tinted blue.
    private func rowLabel(_ name: String, _ symbol: String, _ value: String = "", menuChevron: Bool = false, pushChevron: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: badgeGlyph, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: badgeSize, height: badgeSize)
                .background(iconColor(symbol).gradient, in: RoundedRectangle(cornerRadius: badgeSize * 0.26, style: .continuous))
                .accessibilityHidden(true)
            Text(name)
                .font(.body)
                .foregroundStyle(Color(uiColor: .label))
                .layoutPriority(1)
            Spacer(minLength: 4)
            if !value.isEmpty {
                Text(value)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.subheadline)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
            }
            if menuChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .accessibilityHidden(true)
            } else if pushChevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 36)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func conversations(_ meta: RippleMeta) -> some View {
        if meta.desktop {
            NavigationLink {
                RipplePreferenceList(scene: scene, presets: true)
            } label: {
                rowLabel("默认预设", "person.crop.square", meta.following == true ? "跟随电脑" : meta.future ?? "")
            }
        }
        NavigationLink {
            RipplePreferenceList(scene: scene, presets: false)
        } label: {
            rowLabel("模型与思考", "slider.horizontal.3", modelLabel(meta))
        }
        if !meta.desktop {
            Menu {
                Picker("热榜", selection: choice("trends")) {
                    Text("精选 8 榜").tag("curated")
                    Text("全部 21 榜").tag("all")
                }
            } label: {
                rowLabel("热榜", "chart.line.uptrend.xyaxis", scene.prefs["trends"] == "all" ? "全部 21 榜" : "精选 8 榜", menuChevron: true)
            }
            .buttonStyle(.plain)
        }
    }

    private func modelLabel(_ meta: RippleMeta) -> String {
        if !meta.desktop { return scene.prefs["model"] ?? "" }
        return [meta.model, meta.level].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private var appearance: some View {
        NavigationLink {
            Form {
                Section("显示模式") {
                    Picker("外观", selection: choice("mode")) {
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                        Text("跟随系统").tag("auto")
                    }.pickerStyle(.segmented)
                }
                Section("主题色") {
                    ForEach(["deepseek","mist","daiqing","dusk","turquoise","amber"], id: \.self) { key in
                        Button { scene.send("pick", "accent", key) } label: {
                            HStack {
                                Circle().fill(swatch(key)).frame(width: 17, height: 17)
                                Text(accentName(key)).foregroundStyle(Color(uiColor: .label))
                                Spacer()
                                if scene.prefs["accent"] == key {
                                    Image(systemName: "checkmark").foregroundStyle(swatch(key))
                                }
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(scene.prefs["accent"] == key ? [.isSelected] : [])
                    }
                }
            }.navigationTitle("显示与主题")
        } label: {
            rowLabel("显示与主题", "circle.lefthalf.filled", appearanceName)
        }
        NavigationLink {
            RippleAlbum(scene: scene, rotation: choice("rotation"))
        } label: {
            rowLabel("壁纸相册", "photo", scene.prefs["wallpaper"] ?? "")
        }
        NavigationLink {
            RippleLaunchSettings(scene: scene, style: choice("launch"), skin: choice("skin"))
        } label: {
            rowLabel("开屏动画", "wand.and.stars", launchStyleName)
        }
        NavigationLink {
            RippleTopBarSettings()
        } label: {
            rowLabel("顶栏与返回", "rectangle.topthird.inset.filled", topBarSummary)
        }
    }

    private var topBarSummary: String {
        let style = RippleTopBarStyle(rawValue: topBarStyleRaw) ?? .immersive
        let guardMode = RippleBackGuardMode(rawValue: backGuardRaw) ?? .confirm
        return "\(style.shortTitle) · \(guardMode.shortTitle)"
    }

    private var launchStyleName: String {
        ["pistons":"潮汐", "voxels":"立体粒子", "matrix":"磁力点阵", "ribbon":"极光", "none":"关闭"][scene.prefs["launch"] ?? ""] ?? ""
    }

    @ViewBuilder private func replies(_ meta: RippleMeta) -> some View {
        Toggle(isOn: $voiceEnabled) {
            rowLabel("语音功能", "mic.fill")
        }
        .tint(Color(uiColor: .systemGreen))
        .accessibilityIdentifier("ripple.settings.voiceEnabled")
        .onValueChange(of: voiceEnabled) { enabled in
            scene.setVoiceEnabled(enabled)
            if !enabled {
                scene.stopVoiceNow?(true)
                scene.send("voice", "cancel")
            }
        }
        if voiceEnabled {
            Toggle(isOn: $voiceCallEnabled) {
                rowLabel("语音通话", "phone")
            }
            .tint(Color(uiColor: .systemGreen))
            .accessibilityIdentifier("ripple.settings.voiceCall")
            speechRecognitionSettings
            Toggle(isOn: $tapToHandsFree) {
                rowLabel("轻点保持录音", "hand.tap")
            }
            .tint(Color(uiColor: .systemGreen))
            Toggle(isOn: $releaseSends) {
                rowLabel("语音松手发送", "waveform")
            }
            .tint(Color(uiColor: .systemGreen))
            .onValueChange(of: releaseSends) { scene.send("voiceMode", $0 ? "send" : "draft") }
        }
        if !scene.local && meta.mode != "muse" {
            progressSettings
        }
    }

    private var selectedSpeechMode: RippleSpeechMode {
        RippleSpeechMode(rawValue: speechModeRaw) ?? .cloud
    }

    private var speechRecognitionSettings: some View {
        NavigationLink {
            Form {
                Section {
                    ForEach(RippleSpeechMode.allCases) { mode in
                        Button {
                            RippleHaptic.selection()
                            speechModeRaw = mode.rawValue
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(mode.title)
                                        .font(.body)
                                        .foregroundStyle(Color(uiColor: .label))
                                    Text(mode.detail)
                                        .font(.footnote)
                                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                if selectedSpeechMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.top, 2)
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedSpeechMode == mode ? [.isSelected] : [])
                    }
                } header: {
                    Text("识别引擎")
                } footer: {
                    Text("默认使用云端高精度转写并同步提供实时预览，临时录音转写后立即清理；云端未配置或网络波动时自动回退 Apple 联网识别。")
                }
            }
            .navigationTitle("语音识别")
        } label: {
            rowLabel("语音识别", "mic.fill", selectedSpeechMode.shortTitle)
        }
        .accessibilityIdentifier("ripple.settings.speechMode")
    }

    private var progressSettings: some View {
        NavigationLink {
            Form {
                Section {
                    Toggle("生成时展开步骤", isOn: $expandProgress)
                        .onValueChange(of: expandProgress) { scene.send("thinkingExpand", $0 ? "on" : "off") }
                } footer: {
                    Text("默认保持收起以减少排版与滚动开销；需要时轻点即可展开阅读或全屏查看。")
                }
            }.navigationTitle("思考与工具")
        } label: {
            rowLabel("思考与工具", "text.alignleft", expandProgress ? "自动展开" : "手动展开")
        }
    }

    private var notificationsSection: some View {
        Section {
            Menu {
                Picker("任务通知", selection: choice("notify")) {
                    Text("仅后台").tag("background")
                    Text("后台和跨对话").tag("all")
                    Text("关闭").tag("off")
                }
            } label: {
                rowLabel("提醒时机", "bell.fill", ["all":"后台和跨对话","off":"关闭"][scene.prefs["notify"] ?? ""] ?? "仅后台", menuChevron: true)
            }
            .buttonStyle(.plain)
            if scene.prefs["notify"] != "off" {
                if notificationsDenied {
                    Button("通知权限已关闭，前往系统设置") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }.font(.footnote)
                } else {
                    Toggle(isOn: $showNotificationTitle) {
                        rowLabel("显示会话标题", "text.bubble")
                    }
                    .tint(Color(uiColor: .systemGreen))
                }
            }
        } header: {
            Text("通知")
        } footer: {
            if scene.prefs["notify"] != "off" && !notificationsDenied {
                Text("轻点完成通知可打开对应对话。网络或系统调度可能导致延迟。")
            }
        }
    }

    private var appearanceName: String {
        let theme = ["light":"浅色","dark":"深色","auto":"跟随系统"][scene.prefs["mode"] ?? ""] ?? ""
        return [theme, accentName(scene.prefs["accent"] ?? "")].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func accentName(_ key: String) -> String {
        ["deepseek":"墨白","mist":"雾蓝","daiqing":"黛青","dusk":"暮紫","turquoise":"松石","amber":"琥珀"][key] ?? ""
    }

    private func swatch(_ key: String) -> Color {
        key == "deepseek" ? Color(uiColor: .label) : Color(uiColor: RippleMeta.sendPalette(for: key).fill)
    }

    @ViewBuilder private func privacy(_ meta: RippleMeta) -> some View {
        NavigationLink {
            Form {
                Section {
                    Toggle("保留文字草稿", isOn: flag("remember-drafts"))
                    Toggle("缓存聊天记录和缩略图", isOn: flag("remember-recent"))
                    Button("清除聊天缓存") { scene.send("clearHistoryCache") }
                } footer: {
                    Text("本机最多缓存 300 MB 文字和 100 MB 缩略图。原图和文件点开时读取。清除缓存不会删除电脑记录或草稿。")
                }
                if meta.mode == "life" {
                    Section {
                        Toggle("新提问加入历史记忆", isOn: flag("remember-history"))
                    }
                }
            }.navigationTitle("数据控制")
        } label: { rowLabel("数据控制", "hand.raised") }
        NavigationLink {
            RippleDSHWorkspacePicker(
                serverOrigin: meta.serverOrigin ?? "",
                currentWorkspaceTitle: meta.context.isEmpty ? meta.title : meta.context
            ) { wsID, wsPath, inNew in
                if inNew {
                    scene.send("selectWorkspace", wsID, "new")
                } else {
                    scene.send("selectWorkspace", wsID, wsPath)
                }
            }
        } label: {
            let folder = preferredDSHWorkspacePath.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? ""
            rowLabel("DSH 工作目录", "folder.badge.gearshape", folder)
        }
        NavigationLink {
            RippleVaultPicker(serverOrigin: meta.serverOrigin ?? "")
        } label: {
            rowLabel("聊天记录存放目录", "folder.fill")
        }
        if meta.mode == "life" {
            NavigationLink { RippleMemory(scene: scene) } label: { rowLabel("记忆与档案", "books.vertical") }
            NavigationLink {
                List {
                    Text(scene.prefs["location"] ?? "未启用")
                    Button("刷新定位") { scene.send("tap", "refresh-location-btn") }
                    Button("清除位置", role: .destructive) { scene.send("tap", "clear-gps") }
                }.navigationTitle("位置")
            } label: { rowLabel("位置", "location", scene.prefs["location"] ?? "") }
        }
    }

    @ViewBuilder private func connectionSection(_ meta: RippleMeta) -> some View {
        Section {
            if meta.enabledModes != nil {
                modeToggle("dsh", "连接电脑", "terminal", meta,
                           meta.desktop ? (meta.ready ? "已连接" : "等待连接") : "")
                modeToggle("life", "生活助手", "iphone", meta)
                modeToggle("muse", "Muse", "desktopcomputer", meta)
            }
            if meta.phoneViews == true {
                Toggle(isOn: Binding(get: { scene.remoteEnabled }, set: { scene.setRemoteEnabled($0) })) {
                    rowLabel("原生 DSH", "network",
                             scene.remoteEnabled && !meta.modes.contains("dsh") ? "需连接电脑" : "")
                }
                .tint(Color(uiColor: .systemGreen))
                .accessibilityIdentifier("ripple.settings.mode.remote")
                .accessibilityHint("仅在本机启用或关闭原生 DSH，保留电脑会话。")
            }
            if !scene.local && meta.mode == "life" {
                serviceStatus
            }
        } header: {
            Text("模式与连接")
        } footer: {
            if meta.phoneViews == true {
                Text("原生 DSH 仅在本机生效，使用时需开启「连接电脑」。其余三项同步到所有设备，至少保留一项。关闭模式会保留聊天记录。")
            } else if meta.enabledModes != nil {
                Text("关闭后将隐藏入口并停用电脑上的对应服务，所有设备同步生效。聊天记录保留，至少开启一种模式。")
            }
        }
        .disabled(scene.local)
    }

    @ViewBuilder private var diagnosticsAndAbout: some View {
        if !scene.local {
            NavigationLink {
                List {
                    if !scene.launchTiming.isEmpty {
                        Section("本次连接") {
                            Text(scene.launchTiming).monospacedDigit().lineSpacing(4)
                            if scene.meta?.modes.contains("dsh") == true, let desktop = scene.prefs["desktopConnection"], !desktop.isEmpty {
                                Text(desktop).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section("首字耗时") {
                        if let measurement = scene.replyTiming {
                            Text(measurement).monospacedDigit().lineSpacing(4)
                            Text("最近一次前台发送，计时到手机收到第一段正文。包含网络和模型等待。")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text(scene.prefs["latency"] ?? "发送后查看")
                        }
                        if scene.replyTiming == nil, let distribution = scene.prefs["distribution"], !distribution.isEmpty {
                            Text(distribution).font(.footnote)
                        }
                    }
                    if let timing = scene.prefs["speech"], !timing.isEmpty {
                        Section("上次语音") { Text(timing) }
                    }
                    Section("流畅度") {
                        if !scene.input.field.keyboardTiming.isEmpty {
                            Text(scene.input.field.keyboardTiming).font(.footnote).monospacedDigit()
                        }
                        Text(scene.prefs["measurement"] ?? "")
                        Text(scene.prefs["frames"] ?? "").font(.footnote).foregroundStyle(.secondary)
                        Button("返回聊天并测量 12 秒") {
                            dismiss()
                            scene.send("tap", "measure-frames")
                        }
                    }
                }.navigationTitle("响应与流畅度")
            } label: { rowLabel("响应与流畅度", "speedometer") }
        }
        Button { about = true } label: {
            rowLabel("关于 Ripple", "info.circle.fill", version)
        }
        .buttonStyle(.plain)
    }

    private func modeToggle(_ key: String, _ title: String, _ icon: String, _ meta: RippleMeta,
                            _ status: String = "") -> some View {
        Toggle(isOn: Binding(get: { meta.modes.contains(key) }, set: { enabled in
            scene.send("modeEnabled", key, enabled ? "on" : "off")
        })) {
            rowLabel(title, icon, status)
        }
        .tint(Color(uiColor: .systemGreen))
        .disabled(meta.modes.count == 1 && meta.modes.contains(key))
        .accessibilityIdentifier("ripple.settings.mode." + key)
    }

    private var serviceStatus: some View {
        NavigationLink {
            List {
                ForEach(scene.services) { service in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(service.title)
                            Spacer()
                            Text(service.note ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(service.detail ?? "").font(.footnote).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
                Button("重新检测") { scene.send("tap", "reconnect-mcp-btn") }
            }.navigationTitle("服务状态")
        } label: { rowLabel("服务状态", "link", scene.prefs["services"] ?? "") }
    }

    private var tavernEntry: some View {
        Button {
            if let openTavern { openTavern() }
            dismiss()
        } label: {
            rowLabel("酒馆 · 人物卡", "books.vertical", "角色空间", pushChevron: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ripple.settings.tavern")
    }

    private var rpgEntry: some View {
        Button {
            if let openRpg { openRpg() }
            dismiss()
        } label: {
            rowLabel("互动跑团", "dice", "任意题材文字冒险", pushChevron: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ripple.settings.rpg")
    }

    private var researchEntry: some View {
        Button {
            if let openResearch { openResearch() }
            dismiss()
        } label: {
            rowLabel("深度研究", "doc.text.magnifyingglass", "全网核验决策报告", pushChevron: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ripple.settings.research")
    }
}

private struct RipplePreferenceList: View {
    @ObservedObject var scene: RippleScene
    let presets: Bool
    var body: some View {
        RipplePicker(scene: scene, preset: presets, fromSettings: true)
            .navigationTitle(presets ? "Agent 预设" : "模型与思考")
            .overlay(alignment: .top) {
                if let meta = scene.meta, !meta.toast.isEmpty {
                    RippleToast(scene: scene, meta: meta)
                        .padding(.top, 8)
                }
            }
    }
}

private struct RippleLaunchPreview: UIViewRepresentable {
    let style: String
    let skin: String
    let custom: String
    var active: Bool = true
    func makeUIView(context: Context) -> LaunchAnimationView {
        let view = LaunchAnimationView(frame: .zero)
        if active { view.start() }
        return view
    }
    func updateUIView(_ view: LaunchAnimationView, context: Context) {
        view.styleId = style
        view.skinId = skin
        view.customHex = custom
        if active { view.start() } else { view.stop() }
    }
    static func dismantleUIView(_ view: LaunchAnimationView, coordinator: ()) { view.stop() }
}

private struct RippleLaunchSettings: View {
    @ObservedObject var scene: RippleScene
    @Binding var style: String
    @Binding var skin: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var customSendTask: Task<Void, Never>?

    private func preview(active: Bool) -> some View {
        RippleLaunchPreview(style: style, skin: skin, custom: scene.prefs["custom"] ?? "#4D6BFE", active: active)
            .onTapGesture { expanded.toggle() }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(expanded ? "全屏开屏动画预览" : "预览开屏动画")
            .accessibilityHint(expanded ? "轻点或使用返回手势关闭" : "轻点放大全屏预览")
    }
    var body: some View {
        Form {
            if style != "none" && !reduceMotion {
                preview(active: !expanded).frame(height: 210).listRowInsets(EdgeInsets())
                    .fullScreenCover(isPresented: $expanded) {
                        ZStack(alignment: .topTrailing) {
                            preview(active: true).ignoresSafeArea()
                            Button {
                                expanded = false
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background(.black.opacity(0.45), in: Circle())
                            }
                            .padding(.top, 12)
                            .padding(.trailing, 16)
                            .accessibilityLabel("关闭预览")
                        }
                        .accessibilityAction(.escape) { expanded = false }
                    }
            }
            Picker("效果", selection: $style) {
                Text("潮汐").tag("pistons")
                Text("立体粒子").tag("voxels")
                Text("磁力点阵").tag("matrix")
                Text("极光").tag("ribbon")
                Text("关闭").tag("none")
            }.pickerStyle(.inline)
            if style != "none" {
                Picker("配色", selection: $skin) {
                    Text("冰蓝").tag("ice")
                    Text("黑白").tag("mono")
                    Text("绯樱").tag("sakura")
                    Text("翠海").tag("emerald")
                    Text("黑金").tag("amber")
                    Text("紫霓").tag("violet")
                    if skin == "custom" { Text("自定义").tag("custom") }
                }
                ColorPicker("自定义", selection: Binding(get: {
                    let raw = (scene.prefs["custom"] ?? "#4D6BFE").trimmingCharacters(in: .whitespacesAndNewlines)
                    let hex = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
                    let rgb = hex.count == 6 ? (Int(hex, radix: 16) ?? 0x4D6BFE) : 0x4D6BFE
                    return Color(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
                }, set: { color in
                    let srgb = CGColorSpace(name: CGColorSpace.sRGB)
                    let converted = srgb.flatMap { UIColor(color).cgColor.converted(to: $0, intent: .defaultIntent, options: nil) }
                    let hex: String?
                    if let c = converted?.components, c.count >= 3 {
                        let r = Int((max(0, min(1, c[0])) * 255).rounded())
                        let g = Int((max(0, min(1, c[1])) * 255).rounded())
                        let b = Int((max(0, min(1, c[2])) * 255).rounded())
                        hex = String(format: "#%02X%02X%02X", r, g, b)
                    } else {
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
                        hex = UIColor(color).getRed(&r, green: &g, blue: &b, alpha: nil)
                            ? String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
                            : nil
                    }
                    guard let hex else { return }
                    customSendTask?.cancel()
                    customSendTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        guard !Task.isCancelled else { return }
                        scene.send("custom", hex)
                    }
                }), supportsOpacity: false)
            }
        }.navigationTitle("开屏动画")
            .onDisappear { customSendTask?.cancel(); customSendTask = nil }
    }
}

private struct RippleMemory: View {
    @ObservedObject var scene: RippleScene
    @State private var category = "用户偏好"
    @State private var note = ""
    @State private var pendingNote = ""
    @State private var savingProfile = false
    @State private var profileError = false
    @State private var draft = ""
    @State private var editing = false
    @State private var remove: RippleOption?

    var body: some View {
        List {
            Section("个人档案") {
                if let summary = scene.profile.last { Text(summary).font(.footnote) }
                Button("编辑核心档案") {
                    draft = scene.profile.first ?? ""
                    editing = true
                }.disabled(scene.profile.isEmpty)
            }
            Section("添加记忆") {
                TextField("分类", text: $category)
                TextField("想让 Ripple 记住的事", text: $note, axis: .vertical)
                Button("添加") {
                    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    pendingNote = trimmed
                    scene.send("note", category, trimmed)
                }
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ForEach(scene.memory) { item in
                Section {
                    Text(item.detail ?? "").textSelection(.enabled)
                    Button("删除这组记忆", role: .destructive) { remove = item }
                } header: { Text(item.title) }
            }
        }
        .onValueChange(of: scene.memory.map { ($0.id, $0.detail ?? "") }.map { $0.0 + ":" + $0.1 }) { _ in
            guard !pendingNote.isEmpty else { return }
            if scene.memory.contains(where: { ($0.detail ?? "").contains(pendingNote) }) {
                if note.trimmingCharacters(in: .whitespacesAndNewlines) == pendingNote { note = "" }
                pendingNote = ""
            }
        }
        .onValueChange(of: scene.meta?.toast) {
            if $0 == "已记住" && !pendingNote.isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines) == pendingNote {
                note = ""
                pendingNote = ""
            }
        }
        .navigationTitle("记忆与档案")
        .onAppear { scene.send("page", "memory") }
        .onDisappear { scene.send("page") }
        .alert("删除这组记忆？", isPresented: Binding(get: {remove != nil}, set: { if !$0 { remove = nil } }), presenting: remove) { item in
            Button("删除", role: .destructive) { if let key = item.remove { scene.send("deleteMemory", key) } }
            Button("取消", role: .cancel) {}
        } message: { Text($0.title) }
        .sheet(isPresented: $editing) {
            NavigationStack {
                TextEditor(text: $draft).padding().navigationTitle("核心档案")
                    .disabled(savingProfile)
                    .interactiveDismissDisabled(savingProfile)
                    .alert("保存未确认，原文已保留", isPresented: $profileError) {
                        Button("继续编辑", role: .cancel) {}
                    }
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = false }.disabled(savingProfile) }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(savingProfile ? "保存中…" : "保存") {
                                savingProfile = true
                                Task { @MainActor in
                                    let saved = await scene.confirmed("profile", value: draft)
                                    savingProfile = false
                                    if saved { editing = false } else { profileError = true }
                                }
                            }.disabled(savingProfile || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
        }
    }
}

private struct RippleTopBarSettings: View {
    @AppStorage(RippleTopBarStyle.storageKey) private var styleRaw = RippleTopBarStyle.immersive.rawValue
    @AppStorage(RippleBackGuardMode.storageKey) private var guardRaw = RippleBackGuardMode.confirm.rawValue
    @Environment(\.colorScheme) private var scheme

    private var selectedStyle: RippleTopBarStyle { RippleTopBarStyle(rawValue: styleRaw) ?? .immersive }
    private var selectedGuard: RippleBackGuardMode { RippleBackGuardMode(rawValue: guardRaw) ?? .confirm }

    var body: some View {
        Form {
            Section("预览") {
                topBarPreview
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            }

            Section {
                ForEach(RippleTopBarStyle.allCases) { option in
                    Button {
                        RippleHaptic.selection()
                        styleRaw = option.rawValue
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(option.title)
                                    .font(.body)
                                    .foregroundStyle(Color(uiColor: .label))
                                Text(option.summary)
                                    .font(.footnote)
                                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                            }
                            Spacer(minLength: 8)
                            if selectedStyle == option {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedStyle == option ? [.isSelected] : [])
                }
            } header: {
                Text("顶栏外观")
            }

            Section {
                ForEach(RippleBackGuardMode.allCases) { option in
                    Button {
                        RippleHaptic.selection()
                        guardRaw = option.rawValue
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(option.title)
                                    .font(.body)
                                    .foregroundStyle(Color(uiColor: .label))
                                Text(option.summary)
                                    .font(.footnote)
                                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                            }
                            Spacer(minLength: 8)
                            if selectedGuard == option {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedGuard == option ? [.isSelected] : [])
                }
            } header: {
                Text("左上角返回防误触")
            } footer: {
                Text("主聊天页左上角「≡」菜单按钮保持单击直接展开。开启系统「减弱透明度」时，顶栏会自动切换为高对比底色。")
            }
        }
        .navigationTitle("顶栏与返回")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var topBarPreview: some View {
        ZStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text("这是一段向上滚动到顶栏后面的正文示例，用来直观对比透明和虚化效果。")
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(2)
                Text("继续往下看，正文会自然铺满整个阅读区，不再被生硬色块截断。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Spacer()
                    Text("我的消息气泡")
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RippleInk.summaryFill, in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 14)

            HStack(spacing: 8) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .rippleHeaderGlassCircle()
                VStack(alignment: .leading, spacing: 1) {
                    Text("示例对话")
                        .font(.caption.weight(.semibold))
                    Text(selectedGuard.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .rippleHeaderGlassCapsule(titleContainer: true)
                Spacer()
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .rippleHeaderGlassCircle()
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background {
                RippleTopFadeBackdrop()
                    .allowsHitTesting(false)
            }
        }
        .background(scheme == .dark ? Color(white: 0.08) : Color(white: 0.96))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
    }
}

private struct RippleVaultInfo: Decodable {
    let ok: Bool?
    let vaultDir: String?
    let defaultVaultDir: String?
    let isCustom: Bool?
    let message: String?
}

private struct RippleDirEntry: Decodable, Identifiable {
    let name: String
    let path: String
    var id: String { path }
}

private struct RippleDirListing: Decodable {
    let path: String?
    let crumbs: [RippleDirEntry]?
    let entries: [RippleDirEntry]?
    let message: String?
}

/// Lets the user choose which permitted PC workspace directory stores exported
/// chat Markdown logs and uploaded photos/files (backed by `/api/vault`).
/// Note: Import WebKit only where cookie access is needed; read cookies via HTTPCookieStorage/WKWebsiteDataStore.
private struct RippleVaultPicker: View {
    let serverOrigin: String
    @State private var info: RippleVaultInfo?
    @State private var currentPath = ""
    @State private var crumbs: [RippleDirEntry] = []
    @State private var entries: [RippleDirEntry] = []
    @State private var loading = false
    @State private var saving = false
    @State private var status = ""
    @State private var error = ""

    var body: some View {
        List {
            Section {
                if let vaultDir = info?.vaultDir, !vaultDir.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(vaultDir)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                        Text(info?.isCustom == true ? "自定义存放目录（聊天记录与上传附件都会写入这里）" : "默认电脑资料库目录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(loading ? "正在读取电脑配置…" : "未读取到当前目录")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if info?.isCustom == true {
                    Button("恢复默认目录") {
                        Task { await saveVault(path: "") }
                    }
                    .disabled(saving)
                }
            } header: {
                Text("当前存放位置")
            }

            if !status.isEmpty {
                Section {
                    Label(status, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(RippleInk.done)
                }
            }
            if !error.isEmpty {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(RippleInk.warning)
                    Button("重试") {
                        Task { await loadAll(path: currentPath) }
                    }
                }
            }

            Section {
                if !currentPath.isEmpty {
                    Button {
                        Task { await saveVault(path: currentPath) }
                    } label: {
                        HStack {
                            Label(saving ? "正在保存…" : "存到当前文件夹", systemImage: "folder.badge.plus")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if saving { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(saving)
                }
                if !crumbs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Button("根目录") { Task { await loadDirectories(path: "") } }
                                .font(.caption.weight(.medium))
                            ForEach(crumbs) { crumb in
                                Text("/").font(.caption).foregroundStyle(.tertiary)
                                Button(crumb.name) { Task { await loadDirectories(path: crumb.path) } }
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                if loading && entries.isEmpty {
                    ProgressView("正在读取电脑文件夹…")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                } else if entries.isEmpty {
                    Text(currentPath.isEmpty ? "没有可用工作区目录，请先在电脑 DSH 中打开一个工作区。" : "此文件夹下没有子文件夹。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entries) { entry in
                        Button {
                            Task { await loadDirectories(path: entry.path) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(.secondary)
                                Text(entry.name)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            } header: {
                Text("选择电脑工作区文件夹")
            } footer: {
                Text("仅允许选择电脑 DSH 已打开的工作区或其子目录。切换后，新产生的聊天记录和上传文件会写入新目录，旧文件不会自动搬移或删除。")
            }
        }
        .navigationTitle("聊天记录存放目录")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadAll(path: "") }
        .refreshable { await loadAll(path: currentPath) }
    }

    private func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL? {
        guard let origin = URL(string: serverOrigin),
              let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = origin.host, !host.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = origin.port
        comps.path = path
        if !query.isEmpty { comps.queryItems = query }
        return comps.url
    }

    private func makeSessionRequest(url: URL, method: String = "GET", body: [String: Any]? = nil) async -> URLRequest? {
        guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased() else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = method
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
                    continuation.resume(returning: list)
                }
            }
        }
        let allowed = cookies.filter {
            ["pa_session", "pa_device"].contains($0.name) && $0.path == "/" &&
            $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == host &&
            (!$0.isSecure || scheme == "https")
        }
        for (k, v) in HTTPCookie.requestHeaderFields(with: allowed) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private func performRequest(_ req: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let client = URLSession(configuration: config, delegate: DirectDownload(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        return try await client.data(for: req)
    }

    private func loadAll(path: String) async {
        await loadVault()
        await loadDirectories(path: path)
    }

    private func loadVault() async {
        guard let url = endpoint("/api/vault"),
              let req = await makeSessionRequest(url: url) else {
            error = "当前未连接到电脑服务"
            return
        }
        do {
            let (data, _) = try await performRequest(req)
            let decoded = try JSONDecoder().decode(RippleVaultInfo.self, from: data)
            info = decoded
        } catch {
            self.error = "未能读取当前存放目录，请确认电脑服务已更新"
        }
    }

    private func loadDirectories(path: String) async {
        loading = true
        defer { loading = false }
        var items = [URLQueryItem(name: "all", value: "1")]
        if !path.isEmpty { items.append(URLQueryItem(name: "path", value: path)) }
        guard let url = endpoint("/api/dsh/directories", query: items),
              let req = await makeSessionRequest(url: url) else {
            error = "当前未连接到电脑服务"
            return
        }
        do {
            let (data, response) = try await performRequest(req)
            let decoded = try JSONDecoder().decode(RippleDirListing.self, from: data)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                error = decoded.message ?? "无权访问该目录"
                return
            }
            error = ""
            currentPath = decoded.path ?? path
            crumbs = decoded.crumbs ?? []
            entries = decoded.entries ?? []
        } catch {
            self.error = "读取电脑文件夹失败，请检查连接后重试"
        }
    }

    private func saveVault(path: String) async {
        saving = true
        status = ""
        error = ""
        defer { saving = false }
        guard let url = endpoint("/api/vault"),
              let req = await makeSessionRequest(url: url, method: "PUT", body: ["path": path]) else {
            error = "当前未连接到电脑服务"
            return
        }
        do {
            let (data, response) = try await performRequest(req)
            let decoded = try JSONDecoder().decode(RippleVaultInfo.self, from: data)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                error = decoded.message ?? "保存失败，请确认该目录在工作区范围内"
                return
            }
            info = decoded
            status = path.isEmpty ? "已恢复为默认资料库目录" : "已更新存放目录"
            RippleHaptic.success()
        } catch {
            self.error = "保存目录失败，请检查连接后重试"
        }
    }
}

private struct RippleCropItem: Identifiable {
    let owner: Int
    let id = UUID()
    let image: UIImage
}

// Use the provider file while it is valid. Never materialize a full-resolution
// camera original in Data just to render the crop preview.
private struct WallpaperImport: Transferable {
    let image: UIImage
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            let sizing: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let source = CGImageSourceCreateWithURL(file.file as CFURL, options),
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, sizing as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return WallpaperImport(image: UIImage(cgImage: bitmap))
        }
    }
}

struct RippleAlbum: View {
    @ObservedObject var scene: RippleScene
    @Binding var rotation: String
    @ScaledMetric(relativeTo: .body) private var checkBadgeSize: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var activeBadgeSize: CGFloat = 19
    @State private var selection: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var importProgress = ""
    @State private var failed = false
    @State private var selecting = false
    @State private var chosen = Set<String>()
    @State private var confirmingBatch = false
    @State private var singleRemove: RippleOption?
    @State private var cropItem: RippleCropItem?
    @State private var importTask: Task<Void, Never>?
    @State private var cropLoadTimeoutTask: Task<Void, Never>?
    @State private var opacity: Double = 35

    private let columns = [
        GridItem(.adaptive(minimum: 100, maximum: 144), spacing: 8)
    ]

    private var current: RippleOption? { scene.album.first(where: { $0.selected == true }) }
    private var validChosen: Set<String> { chosen.intersection(Set(scene.album.map(\.id))) }

    private func deleteSelected() {
        let ids = Array(validChosen)
        guard !ids.isEmpty else { return }
        chosen.removeAll()
        selecting = false
        if scene.meta?.albumBatch == true,
           let encoded = try? JSONEncoder().encode(ids) {
            scene.send("removePhotos", "", String(decoding: encoded, as: UTF8.self))
            return
        }
        // Fallback for older live servers without atomic removePhotos support.
        Task { @MainActor in
            for id in ids {
                scene.send("album", id)
                scene.send("removePhoto", id)
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
    }

    private func requestCrop(_ photo: RippleOption) {
        guard !importing else { return }
        importing = true
        importProgress = "正在读取原图…"
        cropLoadTimeoutTask?.cancel()
        cropLoadTimeoutTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            if importing && importProgress == "正在读取原图…" {
                scene.cropRequest = nil
                failed = true
                importing = false
                importProgress = ""
            }
        }
        let request = UUID().uuidString
        scene.cropRequest = request
        scene.send("fullPhoto", photo.id, requestID: request)
    }

    private func currentWallpaper(_ photo: RippleOption) -> some View {
        Section("当前壁纸 · 不透明度 \(Int(opacity))%") {
            Slider(value: $opacity, in: 8...85, step: 1) { editing in
                if !editing { scene.send("opacity", String(Int(opacity))) }
            }
            .accessibilityLabel("壁纸不透明度")
            .accessibilityValue("\(Int(opacity))%")
            if scene.meta?.albumCrop == true {
                Button("重新框选位置") {
                    requestCrop(photo)
                }
            }
            Button("使用纯色背景") { scene.send("tap", "wallpaper-clear-btn") }
            Button("移除当前壁纸", role: .destructive) { singleRemove = photo }
        }
    }

    var body: some View {
        List {
            Section {
                if !scene.album.isEmpty {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(scene.album) { photo in
                            tile(photo)
                        }
                    }
                    .padding(.vertical, 6)
                } else {
                    RippleEmptyState(
                        "还没有壁纸",
                        systemImage: "photo.on.rectangle.angled",
                        description: "添加 1 张可自由框选位置，多选可批量导入。"
                    )
                    .listRowSeparator(.hidden)
                }
                PhotosPicker(selection: $selection, maxSelectionCount: 20, matching: .images) {
                    Label(importing ? (importProgress.isEmpty ? "正在处理…" : importProgress) : "添加壁纸", systemImage: "photo.badge.plus")
                }
                .disabled(importing || selecting)
            } footer: {
                Text(selecting
                     ? "轻点勾选要移除的壁纸，可一次批量删除。"
                     : "选 1 张时可拖动、缩放框选壁纸位置；多选将批量导入。壁纸仅保存在此设备。")
            }
            if !selecting && scene.album.count > 1 {
                Section("轮换") {
                    Picker("切换间隔", selection: $rotation) {
                        Text("随机 5 至 30 分钟").tag("random")
                        Text("5 分钟").tag("5")
                        Text("15 分钟").tag("15")
                        Text("每小时").tag("60")
                        Text("手动").tag("manual")
                    }
                    Button("切换到下一张") { scene.send("tap", "wallpaper-next") }
                }
            }
            if !selecting, let photo = current {
                currentWallpaper(photo)
            }
        }
        .rippleScrollEdge()
        .navigationTitle(selecting ? (validChosen.isEmpty ? "选择壁纸" : "已选 \(validChosen.count) 张") : "壁纸相册")
        .toolbar {
            if !scene.album.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(selecting ? "完成" : "选择") {
                        selecting.toggle()
                        if !selecting { chosen.removeAll() }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting {
                RippleGlassGroup(spacing: 12) {
                    HStack {
                        let allSelected = validChosen.count == scene.album.count && !scene.album.isEmpty
                        Button(allSelected ? "取消全选" : "全选") {
                            chosen = allSelected ? [] : Set(scene.album.map(\.id))
                        }
                        .frame(minHeight: 44)
                        Spacer()
                        Button(role: .destructive) {
                            confirmingBatch = true
                        } label: {
                            Label(validChosen.isEmpty ? "删除" : "删除 (\(validChosen.count))", systemImage: "trash")
                        }
                        .disabled(validChosen.isEmpty)
                        .frame(minHeight: 44)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                    .rippleGlassCapsule(interactive: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
            }
        }
        .onAppear { opacity = Double(scene.prefs["opacity"] ?? "35") ?? 35 }
        .onValueChange(of: scene.cropPhoto?.id) { _ in
            guard let ready = scene.cropPhoto else { return }
            cropLoadTimeoutTask?.cancel(); cropLoadTimeoutTask = nil
            importing = false
            importProgress = ""
            cropItem = RippleCropItem(owner: scene.generation, image: ready.image)
            scene.clearCropPhoto()
        }
        .onValueChange(of: scene.album.map(\.id)) { ids in
            chosen.formIntersection(Set(ids))
            if ids.isEmpty { selecting = false }
        }
        .alert("移除这张壁纸？", isPresented: Binding(get: { singleRemove != nil }, set: { if !$0 { singleRemove = nil } }), presenting: singleRemove) { photo in
            Button("移除", role: .destructive) { scene.send("removePhoto", photo.id) }
            Button("取消", role: .cancel) {}
        }
        .alert("批量移除这 \(validChosen.count) 张壁纸？", isPresented: $confirmingBatch) {
            Button("删除", role: .destructive, action: deleteSelected)
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅从此设备的壁纸相册移除，不会删除系统相册中的原图。")
        }
        .alert("部分图片未能添加", isPresented: $failed) { Button("知道了") {} }
        .fullScreenCover(item: $cropItem) { item in
            RippleWallpaperCropper(image: item.image, previewOpacity: opacity) { cropped in
                cropItem = nil
                guard let cropped else { return }
                let owner = item.owner
                guard owner == scene.generation else { failed = true; return }
                importing = true
                importProgress = "正在保存壁纸…"
                Task {
                    if !(await scene.asset("wallpaper", data: cropped, owner: owner)) {
                        failed = true
                    }
                    importing = false
                    importProgress = ""
                }
            }
        }
        .onValueChange(of: selection) { items in
            guard !items.isEmpty else { return }
            scene.cropRequest = nil
            importing = true
            let owner = scene.generation
            importTask?.cancel()
            importTask = Task { await importWallpapers(items, owner: owner) }
        }
        .onDisappear {
            importTask?.cancel()
            importTask = nil
            cropLoadTimeoutTask?.cancel()
            cropLoadTimeoutTask = nil
            scene.cropRequest = nil
            if importProgress == "正在读取原图…" {
                importing = false
                importProgress = ""
            }
        }
    }

    // Type-check image loading separately from the SwiftUI view builder.
    @MainActor private func importWallpapers(_ items: [PhotosPickerItem], owner: Int) async {
        defer {
            selection = []
            importing = false
            importProgress = ""
            importTask = nil
        }
        if items.count == 1, let single = items.first {
            importProgress = "正在打开裁剪…"
            guard !Task.isCancelled else { return }
            let loaded = try? await single.loadTransferable(type: WallpaperImport.self)
            guard !Task.isCancelled else { return }
            guard let decoded = loaded?.image else { failed = true; return }
            guard owner == scene.generation else { return }
            cropItem = RippleCropItem(owner: owner, image: decoded)
            return
        }

        for (index, item) in items.enumerated() {
            guard !Task.isCancelled else { break }
            importProgress = "正在添加 \(index + 1) / \(items.count)…"
            let loaded = try? await item.loadTransferable(type: WallpaperImport.self)
            guard !Task.isCancelled, owner == scene.generation else { break }
            guard let image = loaded?.image else { failed = true; continue }
            let jpeg = await Task.detached(priority: .userInitiated) {
                image.jpegData(compressionQuality: 0.88)
            }.value
            guard !Task.isCancelled else { break }
            guard let jpeg else {
                failed = true
                continue
            }
            let saved: Bool = await scene.asset("wallpaper", data: jpeg, owner: owner)
            if !saved {
                failed = true
                continue
            }
        }
    }

    private func tile(_ photo: RippleOption) -> some View {
        let isPicked = validChosen.contains(photo.id)
        let isActive = photo.selected == true
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            if selecting {
                RippleHaptic.selection()
                if !chosen.insert(photo.id).inserted { chosen.remove(photo.id) }
            } else {
                RippleHaptic.selection()
                scene.send("album", photo.id)
            }
        } label: {
            Color.clear
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay {
                    if let image = scene.thumbs[photo.id] {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        ProgressView().onAppear { scene.send("thumbnail", photo.id) }
                    }
                }
                .clipShape(shape)
                .overlay {
                    if selecting && isPicked {
                        shape.fill(Color.accentColor.opacity(0.20))
                    }
                }
                .overlay {
                    if (selecting && isPicked) || (!selecting && isActive) {
                        shape.strokeBorder(Color.accentColor, lineWidth: 2.5)
                    } else {
                        shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if selecting {
                        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: checkBadgeSize, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(isPicked ? Color.white : Color.white.opacity(0.9),
                                             isPicked ? Color.accentColor : Color.black.opacity(0.32))
                            .rippleSymbolBounce(value: isPicked)
                            .padding(6)
                    } else if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: activeBadgeSize, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white, Color.accentColor)
                            .rippleSymbolBounce(value: isActive)
                            .padding(6)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(RipplePress())
        .accessibilityLabel(photo.title + (selecting ? (isPicked ? "，已选中" : "，未选中") : (isActive ? "，当前壁纸" : "")))
        .contextMenu {
            if !selecting {
                Button { scene.send("album", photo.id) } label: {
                    Label("设为当前壁纸", systemImage: "checkmark.circle")
                }
                if scene.meta?.albumCrop == true {
                    Button {
                        requestCrop(photo)
                    } label: {
                        Label("重新框选位置", systemImage: "crop")
                    }
                }
                Button(role: .destructive) { singleRemove = photo } label: {
                    Label("移除这张壁纸", systemImage: "trash")
                }
            }
        }
    }
}

// Native UIScrollView wallpaper cropper modeled after iOS Photos / Lock Screen framing.
// The scroll view contentInset, dark mask cutout, border and export conversion all share
// the exact same cropRect in full-screen coordinates so displayed pixels match export 1:1.
@MainActor final class WallpaperCropController: ObservableObject {
    weak var canvas: WallpaperCropCanvasView?

    func normalizedCropRect() -> CGRect {
        canvas?.normalizedCropRect() ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    func reset(animated: Bool) {
        canvas?.resetZoom(animated: animated)
    }
}

final class WallpaperCropCanvasView: UIView, UIScrollViewDelegate {
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let maskLayer = CAShapeLayer()
    private let scrimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let gridLayer = CAShapeLayer()
    private var configuredSize: CGSize = .zero
    private var configuredCropRect: CGRect = .zero
    private var baseImageSize: CGSize = .zero
    private var cropRect: CGRect = .zero
    private var scrimAlpha: CGFloat = 0.42
    private var showsScrim = true
    private let sourceImage: UIImage

    init(image: UIImage) {
        self.sourceImage = image
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true

        scrollView.delegate = self
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceHorizontal = true
        scrollView.alwaysBounceVertical = true
        scrollView.decelerationRate = .fast
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        addSubview(scrollView)

        imageView.image = image
        imageView.contentMode = .scaleToFill
        imageView.isUserInteractionEnabled = false
        scrollView.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        maskLayer.fillRule = .evenOdd
        maskLayer.fillColor = UIColor.black.withAlphaComponent(0.64).cgColor
        layer.addSublayer(maskLayer)

        scrimLayer.fillColor = UIColor.black.withAlphaComponent(scrimAlpha).cgColor
        layer.addSublayer(scrimLayer)

        gridLayer.strokeColor = UIColor.white.withAlphaComponent(0.28).cgColor
        gridLayer.lineWidth = 0.75
        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.opacity = 0
        layer.addSublayer(gridLayer)

        borderLayer.strokeColor = UIColor.white.withAlphaComponent(0.84).cgColor
        borderLayer.lineWidth = 1.25
        borderLayer.fillColor = UIColor.clear.cgColor
        layer.addSublayer(borderLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(showScrim: Bool, scrimAlpha: CGFloat) {
        self.showsScrim = showScrim
        self.scrimAlpha = scrimAlpha
        scrimLayer.fillColor = (showScrim ? UIColor.black.withAlphaComponent(scrimAlpha) : UIColor.clear).cgColor
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40, bounds.height > 80 else { return }
        let safe = EdgeInsets(
            top: safeAreaInsets.top,
            leading: safeAreaInsets.left,
            bottom: safeAreaInsets.bottom,
            trailing: safeAreaInsets.right
        )
        cropRect = RippleWallpaperCropper.cropFrame(fullSize: bounds.size, safeInsets: safe)
        guard cropRect.width > 20, cropRect.height > 20 else { return }
        scrollView.frame = bounds
        updateOverlayPaths()

        let geometryChanged = abs(configuredSize.width - bounds.width) > 0.5 ||
                              abs(configuredSize.height - bounds.height) > 0.5 ||
                              abs(configuredCropRect.width - cropRect.width) > 0.5 ||
                              abs(configuredCropRect.height - cropRect.height) > 0.5 ||
                              abs(configuredCropRect.origin.x - cropRect.origin.x) > 0.5 ||
                              abs(configuredCropRect.origin.y - cropRect.origin.y) > 0.5
        guard geometryChanged else { return }

        let previousNorm = configuredCropRect.width > 0 ? normalizedCropRect() : nil
        configuredSize = bounds.size
        configuredCropRect = cropRect

        let base = RippleWallpaperCropper.aspectFillSize(imageSize: sourceImage.size, targetSize: cropRect.size)
        baseImageSize = base

        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.zoomScale = 1.0
        imageView.transform = .identity
        imageView.frame = CGRect(origin: .zero, size: base)
        scrollView.contentSize = base
        scrollView.contentInset = UIEdgeInsets(
            top: cropRect.minY,
            left: cropRect.minX,
            bottom: max(0, bounds.height - cropRect.maxY),
            right: max(0, bounds.width - cropRect.maxX)
        )

        if let norm = previousNorm, norm.width > 0.01, norm.height > 0.01 {
            let scale = min(4.0, max(1.0, cropRect.width / (norm.width * base.width)))
            scrollView.zoomScale = scale
            let offsetX = norm.minX * base.width * scale - cropRect.minX
            let offsetY = norm.minY * base.height * scale - cropRect.minY
            scrollView.contentOffset = clampedOffset(CGPoint(x: offsetX, y: offsetY))
        } else {
            resetZoom(animated: false)
        }
    }

    private func clampedOffset(_ raw: CGPoint) -> CGPoint {
        let inset = scrollView.contentInset
        let minX = -inset.left
        let minY = -inset.top
        let maxX = max(minX, scrollView.contentSize.width - scrollView.bounds.width + inset.right)
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        return CGPoint(
            x: min(maxX, max(minX, raw.x)),
            y: min(maxY, max(minY, raw.y))
        )
    }

    func resetZoom(animated: Bool) {
        guard baseImageSize.width > 0, baseImageSize.height > 0, cropRect.width > 0 else { return }
        let apply = {
            self.scrollView.zoomScale = 1.0
            let centerX = (self.baseImageSize.width - self.cropRect.width) / 2 - self.cropRect.minX
            let centerY = (self.baseImageSize.height - self.cropRect.height) / 2 - self.cropRect.minY
            self.scrollView.contentOffset = self.clampedOffset(CGPoint(x: centerX, y: centerY))
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.2, options: [.beginFromCurrentState]) {
                apply()
            }
        } else {
            apply()
        }
    }

    // Convert cropRect directly from this container's bounds into imageView's unscaled bounds.
    // This accounts automatically for zoomScale, contentOffset, and contentInset with zero drift.
    func normalizedCropRect() -> CGRect {
        guard baseImageSize.width > 0, baseImageSize.height > 0, cropRect.width > 0, cropRect.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let rectInImage = convert(cropRect, to: imageView)
        let x = max(0, min(1, rectInImage.minX / baseImageSize.width))
        let y = max(0, min(1, rectInImage.minY / baseImageSize.height))
        let w = max(0.01, min(1 - x, rectInImage.width / baseImageSize.width))
        let h = max(0.01, min(1 - y, rectInImage.height / baseImageSize.height))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func updateOverlayPaths() {
        let radius: CGFloat = 28
        let framePath = UIBezierPath(roundedRect: cropRect, cornerRadius: radius)

        let outer = UIBezierPath(rect: bounds.insetBy(dx: -400, dy: -400))
        outer.append(framePath)
        outer.usesEvenOddFillRule = true
        maskLayer.frame = bounds
        maskLayer.path = outer.cgPath

        scrimLayer.frame = bounds
        scrimLayer.path = framePath.cgPath

        borderLayer.frame = bounds
        borderLayer.path = framePath.cgPath

        let grid = UIBezierPath()
        for i in 1...2 {
            let frac = CGFloat(i) / 3.0
            let gx = cropRect.minX + cropRect.width * frac
            let gy = cropRect.minY + cropRect.height * frac
            grid.move(to: CGPoint(x: gx, y: cropRect.minY))
            grid.addLine(to: CGPoint(x: gx, y: cropRect.maxY))
            grid.move(to: CGPoint(x: cropRect.minX, y: gy))
            grid.addLine(to: CGPoint(x: cropRect.maxX, y: gy))
        }
        gridLayer.frame = bounds
        gridLayer.path = grid.cgPath
    }

    private func setGridVisible(_ visible: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(UIAccessibility.isReduceMotionEnabled ? 0 : 0.18)
        gridLayer.opacity = visible ? 1 : 0
        CATransaction.commit()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        let animated = !UIAccessibility.isReduceMotionEnabled
        if scrollView.zoomScale > 1.05 {
            resetZoom(animated: animated)
        } else {
            let tapInImage = gesture.location(in: imageView)
            let targetScale: CGFloat = 2.0
            let zoomW = cropRect.width / targetScale
            let zoomH = cropRect.height / targetScale
            let targetRect = CGRect(
                x: tapInImage.x - zoomW / 2,
                y: tapInImage.y - zoomH / 2,
                width: zoomW,
                height: zoomH
            )
            scrollView.zoom(to: targetRect, animated: animated)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { setGridVisible(true) }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { setGridVisible(false) }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { setGridVisible(false) }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { setGridVisible(true) }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        setGridVisible(false)
    }
}

private struct WallpaperCropCanvas: UIViewRepresentable {
    let image: UIImage
    let showScrim: Bool
    let scrimAlpha: CGFloat
    let controller: WallpaperCropController

    func makeUIView(context: Context) -> WallpaperCropCanvasView {
        let view = WallpaperCropCanvasView(image: image)
        controller.canvas = view
        view.update(showScrim: showScrim, scrimAlpha: scrimAlpha)
        return view
    }

    func updateUIView(_ uiView: WallpaperCropCanvasView, context: Context) {
        controller.canvas = uiView
        uiView.update(showScrim: showScrim, scrimAlpha: scrimAlpha)
    }
}

struct RippleWallpaperCropper: View {
    let image: UIImage
    let previewOpacity: Double
    let onFinish: (Data?) -> Void
    @StateObject private var controller = WallpaperCropController()
    @State private var showScrim = true
    @State private var exporting = false
    @State private var exportTask: Task<Void, Never>?

    static func aspectFillSize(imageSize: CGSize, targetSize: CGSize) -> CGSize {
        let iw = max(1, imageSize.width)
        let ih = max(1, imageSize.height)
        let scale = max(targetSize.width / iw, targetSize.height / ih)
        return CGSize(width: iw * scale, height: ih * scale)
    }

    // Match the exact full-screen aspect ratio so CSS `background-size: cover` displays
    // the cropped wallpaper 1:1 without unexpected horizontal or vertical clipping.
    static func cropFrame(fullSize: CGSize, safeInsets: EdgeInsets) -> CGRect {
        let topBar: CGFloat = safeInsets.top + 60
        let bottomBar: CGFloat = safeInsets.bottom + 112
        let availW = max(120, fullSize.width - 40)
        let availH = max(180, fullSize.height - topBar - bottomBar)
        let targetAspect = max(0.35, min(1.8, fullSize.width / max(1, fullSize.height)))
        let width = min(availW, availH * targetAspect).rounded(.toNearestOrAwayFromZero)
        let height = (width / targetAspect).rounded(.toNearestOrAwayFromZero)
        let originX = ((fullSize.width - width) / 2).rounded(.toNearestOrAwayFromZero)
        let originY = (topBar + (availH - height) / 2).rounded(.toNearestOrAwayFromZero)
        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    // Orientation-safe pixel-exact renderer verified against the UIScrollView coordinate space.
    nonisolated static func renderCroppedJPEG(
        image: UIImage,
        normalizedCrop: CGRect,
        maxLongEdge: CGFloat = 1440
    ) -> Data? {
        let nx = max(0, min(0.99, normalizedCrop.minX))
        let ny = max(0, min(0.99, normalizedCrop.minY))
        let nw = max(0.01, min(1 - nx, normalizedCrop.width))
        let nh = max(0.01, min(1 - ny, normalizedCrop.height))
        let pixelW = max(1, image.size.width * image.scale)
        let pixelH = max(1, image.size.height * image.scale)
        let cropPxW = pixelW * nw
        let cropPxH = pixelH * nh
        let longest = max(cropPxW, cropPxH)
        let down = min(1.0, maxLongEdge / max(1, longest))
        let outSize = CGSize(
            width: max(1, (cropPxW * down).rounded()),
            height: max(1, (cropPxH * down).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let drawRect = CGRect(
            x: -(nx / nw) * outSize.width,
            y: -(ny / nh) * outSize.height,
            width: outSize.width / nw,
            height: outSize.height / nh
        )
        return UIGraphicsImageRenderer(size: outSize, format: format).jpegData(withCompressionQuality: 0.90) { _ in
            image.draw(in: drawRect)
        }
    }

    private func export() {
        guard !exporting else { return }
        exporting = true
        let norm = controller.normalizedCropRect()
        let source = image
        exportTask?.cancel()
        exportTask = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                return autoreleasepool {
                    Self.renderCroppedJPEG(image: source, normalizedCrop: norm)
                }
            }.value
            guard !Task.isCancelled else {
                exporting = false
                exportTask = nil
                return
            }
            exporting = false
            exportTask = nil
            onFinish(result)
        }
    }

    var body: some View {
        let scrimAlpha = max(0.08, 1 - previewOpacity / 100) * 0.65
        ZStack {
            // Fill the full physical screen via UIKit bounds + safeAreaInsets directly
            // so the crop cutout, scrollView contentInset and export share exact 1:1 coordinates.
            WallpaperCropCanvas(
                image: image,
                showScrim: showScrim,
                scrimAlpha: scrimAlpha,
                controller: controller
            )
            .ignoresSafeArea()

            VStack {
                HStack {
                    Button("取消") {
                        exportTask?.cancel()
                        exportTask = nil
                        onFinish(nil)
                    }
                    .disabled(exporting)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    Spacer()
                    Text("框选壁纸位置")
                        .font(.headline)
                    Spacer()
                    Button {
                        export()
                    } label: {
                        if exporting {
                            ProgressView().tint(.white)
                        } else {
                            Text("设为壁纸").fontWeight(.semibold)
                        }
                    }
                    .disabled(exporting)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                Spacer()
                VStack(spacing: 10) {
                    Text("拖动移动位置 · 双指缩放大小 · 双击还原")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.84))
                    HStack(spacing: 16) {
                        Button {
                            showScrim.toggle()
                            RippleHaptic.selection()
                        } label: {
                            Label(showScrim ? "隐藏压暗预览" : "预览压暗效果", systemImage: showScrim ? "eye.slash" : "eye")
                                .font(.subheadline)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(.white.opacity(0.16), in: Capsule())
                        }
                        Button {
                            RippleHaptic.light()
                            controller.reset(animated: true)
                        } label: {
                            Label("重置", systemImage: "arrow.counterclockwise")
                                .font(.subheadline)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(.white.opacity(0.16), in: Capsule())
                        }
                    }
                    .foregroundStyle(.white)
                }
                .padding(.bottom, 18)
            }
        }
        .environment(\.colorScheme, .dark)
        .buttonStyle(RipplePress())
        .onDisappear {
            exportTask?.cancel()
            exportTask = nil
        }
    }
}
