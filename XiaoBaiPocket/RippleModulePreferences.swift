import Defaults
import SwiftUI
import WebKit

enum RippleAIModuleKind: String, CaseIterable, Identifiable {
    case rpg
    case tavern
    case research

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rpg: return "跑团 AI 预设与思考"
        case .tavern: return "酒馆 AI 预设与思考"
        case .research: return "深度研究 AI 预设与思考"
        }
    }

    var shortTitle: String {
        switch self {
        case .rpg: return "跑团 GM"
        case .tavern: return "酒馆角色"
        case .research: return "深度研究"
        }
    }

    var icon: String {
        switch self {
        case .rpg: return "dice"
        case .tavern: return "books.vertical"
        case .research: return "magnifyingglass"
        }
    }

    var defaultConfig: RippleModuleAIConfig {
        switch self {
        case .rpg: return .rpgDefault
        case .tavern: return .tavernDefault
        case .research: return .researchDefault
        }
    }

    var defaultsKey: Defaults.Key<RippleModuleAIConfig> {
        switch self {
        case .rpg: return .rpgAIConfig
        case .tavern: return .tavernAIConfig
        case .research: return .researchAIConfig
        }
    }

    var presets: [RippleModuleAIPreset] {
        switch self {
        case .rpg:
            return [
                .init(id: "balanced", title: "均衡叙事", detail: "节奏紧凑、判定严谨、文笔自然", reasoningEffort: "low", temperature: 0.88, topP: 0.95, maxTokens: 2200),
                .init(id: "creative", title: "创意狂想", detail: "更大戏剧张力与出人意料的展开", reasoningEffort: "medium", temperature: 1.08, topP: 0.98, maxTokens: 2800),
                .init(id: "strict", title: "硬核规则", detail: "严守数值逻辑与骰子代价，偏深度思考", reasoningEffort: "high", temperature: 0.65, topP: 0.90, maxTokens: 2600),
                .init(id: "fast", title: "极速省流", detail: "快速出词，减少等待与思考开销", reasoningEffort: "none", temperature: 0.80, topP: 0.92, maxTokens: 1400)
            ]
        case .tavern:
            return [
                .init(id: "story", title: "沉浸剧情", detail: "均衡细腻，适合长篇角色互动", reasoningEffort: "low", temperature: 0.92, topP: 0.95, maxTokens: 2600),
                .init(id: "literary", title: "细腻文笔", detail: "克制精准，人物口吻更稳定", reasoningEffort: "medium", temperature: 0.78, topP: 0.92, maxTokens: 2800),
                .init(id: "vivid", title: "脑洞发散", detail: "更有张力与临场惊喜感", reasoningEffort: "none", temperature: 1.08, topP: 0.98, maxTokens: 2600),
                .init(id: "brisk", title: "简洁快节奏", detail: "回复凝练，适合轻快闲聊", reasoningEffort: "none", temperature: 0.85, topP: 0.92, maxTokens: 1000)
            ]
        case .research:
            return [
                .init(id: "deep", title: "深度严谨", detail: "交叉核验与长文结构化分析", reasoningEffort: "high", temperature: 0.25, topP: 0.90, maxTokens: 4096),
                .init(id: "balanced", title: "均衡检索", detail: "速度与深度兼顾，日常决策首选", reasoningEffort: "medium", temperature: 0.35, topP: 0.92, maxTokens: 4096),
                .init(id: "fast", title: "快速总结", detail: "直奔结论，减少思考等待", reasoningEffort: "low", temperature: 0.30, topP: 0.90, maxTokens: 2400)
            ]
        }
    }
}

struct RippleModuleAIPreset: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let reasoningEffort: String
    let temperature: Double
    let topP: Double
    let maxTokens: Int
}

struct RippleModuleAIConfig: Codable, Equatable, Defaults.Serializable {
    var presetKey: String
    var model: String
    var reasoningEffort: String
    var temperature: Double
    var topP: Double
    var maxTokens: Int
    var systemPromptExtra: String

    static let rpgDefault = RippleModuleAIConfig(
        presetKey: "balanced",
        model: "",
        reasoningEffort: "low",
        temperature: 0.88,
        topP: 0.95,
        maxTokens: 2200,
        systemPromptExtra: ""
    )

    static let tavernDefault = RippleModuleAIConfig(
        presetKey: "story",
        model: "",
        reasoningEffort: "low",
        temperature: 0.92,
        topP: 0.95,
        maxTokens: 2600,
        systemPromptExtra: ""
    )

    static let researchDefault = RippleModuleAIConfig(
        presetKey: "balanced",
        model: "",
        reasoningEffort: "medium",
        temperature: 0.35,
        topP: 0.92,
        maxTokens: 4096,
        systemPromptExtra: ""
    )

    func jsonString() -> String {
        let dict: [String: Any] = [
            "presetKey": presetKey,
            "model": model,
            "reasoningEffort": reasoningEffort,
            "temperature": temperature,
            "topP": topP,
            "maxTokens": maxTokens,
            "systemPromptExtra": systemPromptExtra
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    var effortLabel: String {
        switch reasoningEffort {
        case "none": return "关闭思考"
        case "minimal": return "极简"
        case "low": return "低"
        case "medium": return "中"
        case "high": return "高"
        case "max": return "最大"
        default: return "模型默认"
        }
    }
}

extension Defaults.Keys {
    static let rpgAIConfig = Key<RippleModuleAIConfig>("ripple.ai.rpg", default: .rpgDefault)
    static let tavernAIConfig = Key<RippleModuleAIConfig>("ripple.ai.tavern", default: .tavernDefault)
    static let researchAIConfig = Key<RippleModuleAIConfig>("ripple.ai.research", default: .researchDefault)
    /// Master switch for voice input and voice call UI; off by default per user request
    /// so microphone gestures and call buttons stay out of the way until opted in.
    static let voiceEnabled = Key<Bool>("ripple.voice.enabled", default: false)
    /// Hold-to-talk always stops recording on release by default so short presses
    /// never leave the microphone running unexpectedly.
    static let voiceTapToHandsFree = Key<Bool>("ripple.voice.tapToHandsFree", default: false)
    static let preferredDSHWorkspaceID = Key<String>("ripple.dsh.preferredWorkspaceID", default: "")
    static let preferredDSHWorkspacePath = Key<String>("ripple.dsh.preferredWorkspacePath", default: "")
}

struct RippleLiveModelOption: Identifiable, Equatable, Decodable {
    let id: String
    let name: String
    let provider: String?
    let efforts: [String]?
    let defaultEffort: String?
}

private struct RippleConfigResponse: Decodable {
    let models: [RippleLiveModelOption]?
}

enum RippleModelCatalogClient {
    private static var cachedModels: [RippleLiveModelOption] = []
    private static var cachedOrigin = ""
    private static var cachedAt: Date = .distantPast

    static func fetch(serverOrigin: String, force: Bool = false) async -> [RippleLiveModelOption] {
        guard !serverOrigin.isEmpty,
              let origin = URL(string: serverOrigin),
              let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = origin.host, !host.isEmpty else {
            return cachedModels
        }
        if !force && cachedOrigin == serverOrigin && !cachedModels.isEmpty && Date().timeIntervalSince(cachedAt) < 45 {
            return cachedModels
        }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = origin.port
        comps.path = "/api/config"
        guard let url = comps.url else { return cachedModels }

        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
                    continuation.resume(returning: list)
                }
            }
        }
        let allowed = cookies.filter {
            ["pa_session", "pa_device"].contains($0.name) && $0.path == "/" &&
            $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == host.lowercased() &&
            (!$0.isSecure || scheme == "https")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        for (k, v) in HTTPCookie.requestHeaderFields(with: allowed) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let client = URLSession(configuration: config, delegate: DirectDownload(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        do {
            let (data, response) = try await client.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(RippleConfigResponse.self, from: data),
                  let models = decoded.models else {
                return cachedModels
            }
            cachedModels = models
            cachedOrigin = serverOrigin
            cachedAt = Date()
            return models
        } catch {
            return cachedModels
        }
    }
}

struct RippleModuleAIConfigSheet: View {
    let kind: RippleAIModuleKind
    let serverOrigin: String
    var onApply: ((RippleModuleAIConfig) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var draft: RippleModuleAIConfig
    @State private var models: [RippleLiveModelOption] = []
    @State private var loadingModels = false

    private static let allEffortChoices: [(String, String)] = [
        ("", "模型默认"),
        ("none", "关闭思考"),
        ("minimal", "极简"),
        ("low", "低"),
        ("medium", "中"),
        ("high", "高"),
        ("max", "最大")
    ]

    init(kind: RippleAIModuleKind, serverOrigin: String, onApply: ((RippleModuleAIConfig) -> Void)? = nil) {
        self.kind = kind
        self.serverOrigin = serverOrigin
        self.onApply = onApply
        _draft = State(initialValue: Defaults[kind.defaultsKey])
    }

    private var activeModel: RippleLiveModelOption? {
        models.first(where: { $0.id == draft.model })
    }

    private var effortOptions: [(String, String)] {
        guard let supported = activeModel?.efforts, !supported.isEmpty else {
            return Self.allEffortChoices
        }
        var items: [(String, String)] = [("", "模型默认"), ("none", "关闭思考")]
        for key in supported {
            let label = Self.allEffortChoices.first(where: { $0.0 == key })?.1 ?? key
            if !items.contains(where: { $0.0 == key }) {
                items.append((key, label))
            }
        }
        return items
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(kind.presets) { preset in
                        Button {
                            RippleHaptic.selection()
                            draft.presetKey = preset.id
                            draft.reasoningEffort = preset.reasoningEffort
                            draft.temperature = preset.temperature
                            draft.topP = preset.topP
                            draft.maxTokens = preset.maxTokens
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.title)
                                        .font(.body.weight(draft.presetKey == preset.id ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Text("\(preset.detail) · 温度 \(String(format: "%.2f", preset.temperature)) · \(preset.maxTokens) tok")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                if draft.presetKey == preset.id {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("一键预设")
                }

                Section {
                    if loadingModels && models.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在读取电脑可用模型…").font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("模型", selection: $draft.model) {
                            Text("跟随服务端默认").tag("")
                            ForEach(models) { model in
                                Text(model.name).tag(model.id)
                            }
                        }
                        .pickerStyle(.navigationLink)
                    }

                    Picker("思考强度", selection: $draft.reasoningEffort) {
                        ForEach(effortOptions, id: \.0) { pair in
                            Text(pair.1).tag(pair.0)
                        }
                    }
                } header: {
                    Text("模型与思考参数")
                } footer: {
                    Text("部分模型不支持指定思考强度，服务端会自动安全回退，不会报错中断。")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("温度 Temperature")
                            Spacer()
                            Text(String(format: "%.2f", draft.temperature))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $draft.temperature, in: 0.0...1.4, step: 0.02) { _ in
                            draft.presetKey = "custom"
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("核采样 Top P")
                            Spacer()
                            Text(String(format: "%.2f", draft.topP))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $draft.topP, in: 0.10...1.00, step: 0.02) { _ in
                            draft.presetKey = "custom"
                        }
                    }
                    Stepper(value: $draft.maxTokens, in: 256...8192, step: 256) {
                        HStack {
                            Text("最大回复长度")
                            Spacer()
                            Text("\(draft.maxTokens) tokens")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("采样参数")
                }

                Section {
                    TextEditor(text: $draft.systemPromptExtra)
                        .font(.subheadline)
                        .frame(minHeight: 110)
                        .onValueChange(of: draft.systemPromptExtra) { text in
                            if text.count > 2000 {
                                draft.systemPromptExtra = String(text.prefix(2000))
                            }
                        }
                } header: {
                    Text("自定义预设 / 附加系统提示词")
                } footer: {
                    Text("可写入额外文风、GM 判定严格度、角色扮演视角或研究输出要求（最多 2000 字），下次生成立即生效。")
                }

                Section {
                    Button("恢复默认参数", role: .destructive) {
                        RippleHaptic.warning()
                        draft = kind.defaultConfig
                    }
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Defaults[kind.defaultsKey] = draft
                        onApply?(draft)
                        RippleHaptic.success()
                        dismiss()
                    }
                }
            }
            .task {
                loadingModels = true
                models = await RippleModelCatalogClient.fetch(serverOrigin: serverOrigin)
                loadingModels = false
            }
            .refreshable {
                models = await RippleModelCatalogClient.fetch(serverOrigin: serverOrigin, force: true)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}
