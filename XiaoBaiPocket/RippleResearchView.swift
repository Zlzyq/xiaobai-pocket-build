import Defaults
import SwiftUI
import UIKit

// MARK: - Perplexity iOS / ChatGPT Deep Research Benchmark View

@MainActor struct RippleResearchView: View {
    @ObservedObject var scene: RippleScene
    @ObservedObject var model: RipplePhoneStore

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var depth = "deep"
    @State private var showAIConfig = false
    @Default(.researchAIConfig) private var aiConfig
    @State private var activeSources: [PhoneItem]?
    @State private var expandedSteps = Set<String>()
    @State private var searchQuery = ""
    @State private var followsEnd = true
    @FocusState private var composing: Bool

    private var d: PhonePage { model.data }
    private var isHome: Bool { d.page == "home" }
    private var isChat: Bool { d.page == "chat" }

    private var researchTint: Color {
        scheme == .dark ? Color(red: 0.25, green: 0.78, blue: 0.78) : Color(red: 0.08, green: 0.54, blue: 0.56)
    }

    private var exportMarkdown: String {
        d.messages.map { sec in
            var blocks: [String] = []
            if let q = sec.title, !q.isEmpty { blocks.append("# " + q) }
            if !sec.text.isEmpty { blocks.append(sec.text) }
            if let srcs = sec.sources, !srcs.isEmpty {
                let refs = srcs.compactMap { s -> String? in
                    guard let url = s.url, !url.isEmpty else { return nil }
                    return "[\(s.id ?? "")] \(s.name) — \(url)"
                }
                if !refs.isEmpty { blocks.append("## 参考来源\n" + refs.joined(separator: "\n")) }
            }
            return blocks.joined(separator: "\n\n")
        }.joined(separator: "\n\n---\n\n")
    }

    private var filteredThreads: [PhoneItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return d.items }
        return d.items.filter {
            $0.name.localizedCaseInsensitiveContains(q) || ($0.detail?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        Group {
            if d.page == nil && model.failure.isEmpty {
                ProgressView("正在载入深度研究")
            } else if isChat {
                reportThread
            } else {
                discoverHome
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RippleInk.canvas.ignoresSafeArea()
        }
        .rippleSafeAreaBar(edge: .top) { headerBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { composerDock }
        .sheet(isPresented: $showAIConfig) {
            RippleModuleAIConfigSheet(kind: .research, serverOrigin: scene.meta?.serverOrigin ?? "") { updated in
                model.syncAIConfig(updated.jsonString())
            }
        }
        .sheet(isPresented: Binding(get: { activeSources != nil }, set: { if !$0 { activeSources = nil } })) {
            sourcesSheet(activeSources ?? [])
        }
        .onValueChange(of: d.scope) { _ in
            composing = false
            followsEnd = true
            searchQuery = ""
            model.syncAIConfig(aiConfig.jsonString())
        }
    }

    // MARK: - Floating Header

    private func dismissKeyboard() {
        composing = false
        PhoneKeyboard.dismiss()
    }

    private var headerBar: some View {
        PhoneFloatingHeader(onTapBackground: dismissKeyboard) {
            RippleBackGuardButton(
                systemImage: isHome || d.page == nil ? "xmark" : "chevron.backward",
                label: isHome || d.page == nil ? "关闭" : "返回研究列表",
                confirmTitle: isHome || d.page == nil ? "关闭深度研究？" : "返回研究列表？",
                confirmActionTitle: isHome || d.page == nil ? "关闭" : "返回",
                armedHint: isHome || d.page == nil ? "再点关闭" : "再点返回"
            ) {
                dismissKeyboard()
                if isHome || d.page == nil { scene.phone = nil }
                else { model.action("home") }
            }
        } center: {
            if isChat {
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.title ?? "深度研究")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        PhoneStatusDot(tone: d.running ? .running : .online, pulsing: d.running)
                        Text(d.running ? "正在检索核验…" : (d.subtitle ?? "深度研究"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 13)
                .frame(minHeight: 44)
                .rippleHeaderGlassCapsule(titleContainer: true)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(researchTint)
                    Text("深度研究")
                        .font(.system(size: 15, weight: .semibold))
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .rippleHeaderGlassCapsule(titleContainer: true)
            }
        } trailing: {
            if isChat {
                HStack(spacing: 6) {
                    PhoneGlassIconButton(systemImage: "slider.horizontal.3", label: "研究 AI 预设与思考") {
                        showAIConfig = true
                    }
                    if d.hasMore == true {
                        // ShareLink only sees the sections currently loaded on the phone.
                        Menu {
                            Button("加载更早的追问章节") {
                                followsEnd = false
                                model.action("more")
                            }
                            ShareLink(item: exportMarkdown) {
                                Text("仅分享已加载的 \(d.messages.count) 节")
                            }
                        } label: { reportShareIcon }
                        .accessibilityLabel("还有更早的追问未加载，选择分享范围")
                    } else {
                        ShareLink(item: exportMarkdown) { reportShareIcon }
                            .accessibilityLabel(d.running ? "分享当前研究进度" : "分享研究报告")
                    }

                    PhoneGlassIconButton(systemImage: "square.and.pencil", label: "新建研究") {
                        model.action("home")
                    }
                }
            } else {
                PhoneGlassIconButton(systemImage: "slider.horizontal.3", label: "研究 AI 预设与思考") {
                    showAIConfig = true
                }
            }
        }
    }

    private var reportShareIcon: some View {
        Image(systemName: "square.and.arrow.up")
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .rippleHeaderGlassCircle(interactive: true)
    }

    // MARK: - Perplexity iOS Home

    private var discoverHome: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(researchTint.opacity(scheme == .dark ? 0.18 : 0.12))
                            .frame(width: 56, height: 56)
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(researchTint)
                    }
                    Text("想深入研究什么？")
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                    Text("多路全网检索 · 自动识别软文差评 · 句句附带真实出处")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, d.items.isEmpty ? 42 : 14)

                VStack(spacing: 6) {
                    PhoneSegmentedBar(
                        segments: [
                            .init("deep", "深度研究", icon: "wand.and.stars"),
                            .init("fast", "快速检索", icon: "bolt.fill")
                        ],
                        selection: $depth
                    )
                    Text(depth == "deep"
                         ? "双轮交叉追问 + 正文精读，适合购机对比、攻略决策与避坑排查"
                         : "单轮多路直出核心结论，适合快速核查事实与价格")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }

                if let starters = d.choices, !starters.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("精选研究灵感")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 2)
                        VStack(spacing: 8) {
                            ForEach(starters, id: \.self) { topic in
                                Button {
                                    RippleHaptic.selection()
                                    if !model.draft.isEmpty {
                                        model.appendSuggestion(topic)
                                        composing = true
                                        return
                                    }
                                    model.draft = topic
                                    composing = false
                                    model.action("create", option: depth, text: topic)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "magnifyingglass")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(researchTint)
                                            .frame(width: 24)
                                        Text(topic)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "arrow.up.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .background(
                                        scheme == .dark ? Color(white: 0.115) : Color(white: 0.965),
                                        in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    )
                                }
                                .buttonStyle(RipplePress())
                                .disabled(model.waiting)
                            }
                        }
                    }
                }

                if !d.items.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近研究")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(d.items.count) 份")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 2)

                        if d.items.count >= 4 || !searchQuery.isEmpty {
                            PhoneSearchCapsule(prompt: "搜索历史研究报告", text: $searchQuery)
                        }

                        let groupShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                        VStack(spacing: 0) {
                            ForEach(Array(filteredThreads.enumerated()), id: \.element.stableId) { idx, row in
                                Button {
                                    RippleHaptic.selection()
                                    model.action("open", key: row.id ?? "")
                                } label: {
                                    HStack(spacing: 12) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(row.group == "fast"
                                                      ? Color.orange.opacity(0.14)
                                                      : researchTint.opacity(0.14))
                                                .frame(width: 36, height: 36)
                                            if row.busy == true {
                                                ProgressView().controlSize(.mini)
                                            } else {
                                                Image(systemName: row.group == "fast" ? "bolt.fill" : "doc.text.magnifyingglass")
                                                    .font(.system(size: 15, weight: .semibold))
                                                    .foregroundStyle(row.group == "fast" ? Color.orange : researchTint)
                                            }
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(row.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                            HStack(spacing: 6) {
                                                if let detail = row.detail, !detail.isEmpty {
                                                    Text(detail)
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                                let rel = PhoneTimeFormat.relative(row.meta)
                                                if !rel.isEmpty {
                                                    Text("· " + rel)
                                                        .font(.caption2)
                                                        .foregroundStyle(.tertiary)
                                                }
                                            }
                                        }
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.quaternary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(RipplePress())
                                .contextMenu {
                                    Button(role: .destructive) {
                                        model.action("delete", key: row.id ?? "")
                                    } label: { Label("删除这份研究", systemImage: "trash") }
                                }
                                if idx < filteredThreads.count - 1 {
                                    Divider().padding(.leading, 62).opacity(0.55)
                                }
                            }
                        }
                        .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.965), in: groupShape)
                        .overlay(groupShape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), lineWidth: 0.6))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .rippleScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture(perform: dismissKeyboard)
        .refreshable { model.action("home") }
    }

    // MARK: - Perplexity iOS Report Thread

    private var reportThread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if d.hasMore == true {
                        Button("加载更早的追问章节") {
                            followsEnd = false
                            model.action("more")
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                    }

                    ForEach(Array(d.messages.enumerated()), id: \.element.id) { idx, section in
                        reportSection(section, isLast: idx == d.messages.count - 1)
                            .id(section.id)
                        if idx < d.messages.count - 1 {
                            Divider().opacity(0.5)
                        }
                    }

                    if !d.running, let related = d.choices, !related.isEmpty {
                        relatedSection(related)
                    }

                    Color.clear.frame(height: 1).id("research-bottom")
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 22)
            }
            .rippleScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture(perform: dismissKeyboard)
            .onAppear {
                DispatchQueue.main.async {
                    if let tail = d.messages.last { proxy.scrollTo(tail.id, anchor: .top) }
                }
            }
            .onValueChange(of: model.jump) { _ in
                if let tail = d.messages.last {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                        proxy.scrollTo(tail.id, anchor: .top)
                    }
                }
            }
        }
    }

    @ViewBuilder private func reportSection(_ sec: PhoneLine, isLast: Bool) -> some View {
        let isRunning = sec.busy == true
        let sources = sec.sources ?? []
        let queries = sec.queries ?? []
        let learnings = sec.learnings ?? []
        let notes = sec.notes ?? []
        let isStepsOpen = expandedSteps.contains(sec.id) || isRunning

        VStack(alignment: .leading, spacing: 16) {
            // 1. Perplexity Editorial Question Title
            if let heading = sec.title, !heading.isEmpty {
                Text(heading)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }

            // 2. Live 4-Phase Research Stepper / Collapsible Process Pill
            researchProcessBlock(
                sec: sec,
                isRunning: isRunning,
                isOpen: isStepsOpen,
                queries: queries,
                learnings: learnings,
                notes: notes,
                sourceCount: sources.count
            )

            // 3. Perplexity Horizontal Sources Carousel
            if !sources.isEmpty {
                sourcesCarousel(sources)
            }

            // 4. Borderless Editorial Answer
            if isRunning && sec.text.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    RippleSkeleton(rows: 3)
                }
                .padding(.vertical, 6)
            } else if !sec.text.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "text.alignleft")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(researchTint)
                        Text("研究结论")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    RippleMarkdown(source: sec.text, streaming: isRunning)
                        .equatable()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }

            if !isRunning, let err = sec.detail, !err.isEmpty, sec.text.isEmpty {
                Text(err)
                    .font(.subheadline)
                    .foregroundStyle(RippleInk.warning)
            }

            // 5. Perplexity Action Row
            if !isRunning && !sec.text.isEmpty {
                HStack(spacing: 6) {
                    RippleCopyButton(text: sec.text)
                    ShareLink(item: (sec.title ?? "") + "\n\n" + sec.text) {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(minHeight: 44)
                            .padding(.horizontal, 8)
                    }
                    if isLast {
                        Button {
                            RippleHaptic.light()
                            model.action("retry")
                        } label: {
                            Label("重研", systemImage: "arrow.clockwise")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(minHeight: 44)
                                .padding(.horizontal, 8)
                        }
                        .buttonStyle(RipplePress())
                        .accessibilityLabel("重新调研")
                    }
                    Spacer(minLength: 4)
                    if !sources.isEmpty {
                        Button {
                            RippleHaptic.selection()
                            activeSources = sources
                        } label: {
                            Label("\(sources.count) 来源", systemImage: "link")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(researchTint)
                                .padding(.horizontal, 11)
                                .frame(height: 32)
                                .background(researchTint.opacity(0.13), in: Capsule())
                        }
                        .buttonStyle(RipplePress())
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func researchProcessBlock(
        sec: PhoneLine,
        isRunning: Bool,
        isOpen: Bool,
        queries: [String],
        learnings: [String],
        notes: [String],
        sourceCount: Int
    ) -> some View {
        let phases: [(id: String, title: String)] = [
            ("plan", "规划"), ("search1", "检索"), ("followup", "核验"), ("write", "撰写")
        ]
        let stage = sec.stage ?? (isRunning ? "search1" : "done")
        let stageIndex = stage == "done" ? 4 : (phases.firstIndex(where: { $0.id == stage }) ?? 1)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        let summaryText: String = {
            if isRunning {
                return (sec.detail?.isEmpty == false ? sec.detail : nil) ?? "正在全网检索并交叉核验…"
            }
            var parts = ["已完成核验"]
            if !queries.isEmpty { parts.append("\(queries.count) 路检索") }
            if sourceCount > 0 { parts.append("\(sourceCount) 个来源") }
            if let dur = sec.detail, dur.hasSuffix("s") { parts.append(dur) }
            return parts.joined(separator: " · ")
        }()

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                guard !isRunning else { return }
                RippleHaptic.selection()
                withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                    if expandedSteps.contains(sec.id) { expandedSteps.remove(sec.id) }
                    else { expandedSteps.insert(sec.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    if isRunning {
                        ProgressView().controlSize(.mini).tint(researchTint)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(researchTint)
                    }
                    Text(summaryText)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isRunning ? Color.primary : Color.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !isRunning && (!queries.isEmpty || !learnings.isEmpty || !notes.isEmpty) {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isRunning {
                HStack(spacing: 6) {
                    ForEach(Array(phases.enumerated()), id: \.element.id) { idx, phase in
                        let done = idx < stageIndex
                        let active = idx == stageIndex
                        HStack(spacing: 4) {
                            Image(systemName: done ? "checkmark.circle.fill" : (active ? "circle.inset.filled" : "circle"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(done || active ? researchTint : Color.secondary.opacity(0.45))
                            Text(phase.title)
                                .font(.caption2.weight(active ? .semibold : .medium))
                                .foregroundStyle(active ? Color.primary : (done ? Color.secondary : Color.secondary.opacity(0.6)))
                        }
                        if idx < phases.count - 1 {
                            Rectangle()
                                .fill(done ? researchTint.opacity(0.5) : Color.primary.opacity(0.1))
                                .frame(height: 1)
                        }
                    }
                }
            }

            if isOpen {
                let queryList = queries.isEmpty ? notes.prefix(6).map { $0 } : queries
                if !queryList.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(queryList, id: \.self) { q in
                                HStack(spacing: 4) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(researchTint)
                                    Text(q)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), in: Capsule())
                            }
                        }
                    }
                }
                if !learnings.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(learnings.prefix(6), id: \.self) { fact in
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(researchTint.opacity(0.75))
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 6)
                                Text(fact)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(scheme == .dark ? Color(white: 0.105) : Color(white: 0.965), in: shape)
        .overlay(shape.strokeBorder(isRunning ? researchTint.opacity(0.35) : Color.primary.opacity(0.07), lineWidth: 0.8))
    }

    private func sourcesCarousel(_ sources: [PhoneItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "books.vertical")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(researchTint)
                    Text("参考来源")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    RippleHaptic.selection()
                    activeSources = sources
                } label: {
                    Text("全部 \(sources.count) 个 ›")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(researchTint)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(sources.prefix(8), id: \.stableId) { src in
                        Button {
                            RippleHaptic.selection()
                            activeSources = sources
                        } label: {
                            let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(src.id ?? "•")
                                        .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(researchTint)
                                        .frame(width: 18, height: 18)
                                        .background(researchTint.opacity(0.16), in: Circle())
                                    Text(src.displayHost.isEmpty ? "网页来源" : src.displayHost)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                Text(src.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(11)
                            .frame(width: 168, height: 86, alignment: .topLeading)
                            .background(scheme == .dark ? Color(white: 0.115) : Color(white: 0.965), in: cardShape)
                            .overlay(cardShape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06), lineWidth: 0.6))
                        }
                        .buttonStyle(RipplePress())
                    }

                    if sources.count > 4 {
                        Button {
                            RippleHaptic.selection()
                            activeSources = sources
                        } label: {
                            let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                            VStack(spacing: 6) {
                                Image(systemName: "arrow.right.circle")
                                    .font(.title3)
                                    .foregroundStyle(researchTint)
                                Text("查看全部 \(sources.count) 个")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            .frame(width: 118, height: 86)
                            .background(scheme == .dark ? Color(white: 0.115) : Color(white: 0.965), in: cardShape)
                            .overlay(cardShape.strokeBorder(researchTint.opacity(0.25), lineWidth: 0.7))
                        }
                        .buttonStyle(RipplePress())
                    }
                }
            }
        }
    }

    private func relatedSection(_ related: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.indent")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(researchTint)
                Text("相关追问")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            VStack(spacing: 0) {
                ForEach(Array(related.enumerated()), id: \.offset) { idx, question in
                    Button {
                        RippleHaptic.light()
                        model.appendSuggestion(question)
                        composing = true
                    } label: {
                        HStack(spacing: 10) {
                            Text(question)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "plus")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(researchTint)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RipplePress())
                    .contextMenu {
                        Button {
                            model.appendSuggestion(question)
                            composing = true
                        } label: { Label("填入输入框编辑", systemImage: "pencil") }
                    }
                    if idx < related.count - 1 {
                        Divider().opacity(0.5)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Composer Dock

    private var composerDock: some View {
        let canSend = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.waiting
        return VStack(spacing: 8) {
            if !model.failure.isEmpty || !(d.notice ?? "").isEmpty {
                PhoneNoticeStrip(
                    message: model.failure.isEmpty ? (d.notice ?? "") : model.failure,
                    isError: !model.failure.isEmpty
                ) {
                    model.action(d.page == nil ? "begin" : (isChat ? "resume" : "home"))
                }
            }

            if composing {
                HStack {
                    Spacer()
                    PhoneDismissKeyboardPill(action: dismissKeyboard)
                }
                .padding(.horizontal, 4)
            }

            HStack(alignment: .bottom, spacing: 6) {
                if isHome {
                    Button {
                        RippleHaptic.selection()
                        depth = depth == "deep" ? "fast" : "deep"
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: depth == "deep" ? "wand.and.stars" : "bolt.fill")
                                .font(.caption.weight(.semibold))
                            Text(depth == "deep" ? "深度" : "快速")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(researchTint)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(researchTint.opacity(0.13), in: Capsule())
                    }
                    .buttonStyle(RipplePress())
                    .padding(.leading, 4)
                    .padding(.bottom, 5)
                }

                TextField(isHome ? "输入想深入调研的问题…" : "继续追问这份研究…", text: $model.draft, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...5)
                    .focused($composing)
                    .padding(.vertical, 10)
                    .padding(.leading, isHome ? 4 : 12)
                    .accessibilityIdentifier("ripple.phone.input")

                if d.running {
                    Button {
                        RippleHaptic.medium()
                        model.action("stop")
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(d.canStop != true || model.waiting)
                    .accessibilityLabel("停止研究")
                } else {
                    Button {
                        let q = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !q.isEmpty else { return }
                        dismissKeyboard()
                        RippleHaptic.light()
                        model.action(isHome ? "create" : "send", option: depth, text: model.draft)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(canSend ? researchTint : Color.secondary.opacity(0.4))
                            .frame(width: 44, height: 44)
                    }
                    .disabled(!canSend)
                    .accessibilityLabel("开始研究")
                    .accessibilityIdentifier("ripple.phone.send")
                }
            }
            .padding(5)
            .rippleSurface(27)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .phoneComposerDragDismiss(active: composing, onDismiss: dismissKeyboard)
    }

    // MARK: - Sources Bottom Sheet

    private func sourcesSheet(_ list: [PhoneItem]) -> some View {
        NavigationStack {
            List {
                ForEach(list, id: \.stableId) { src in
                    if let link = src.link {
                        Link(destination: link) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text(src.id ?? "•")
                                        .font(.caption2.bold().monospacedDigit())
                                        .foregroundStyle(researchTint)
                                        .frame(width: 22, height: 22)
                                        .background(researchTint.opacity(0.15), in: Circle())
                                    Text(src.displayHost)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    if let date = src.group, !date.isEmpty {
                                        Text("· " + date)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                Text(src.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if let snippet = src.snippet, !snippet.isEmpty {
                                    Text(snippet)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("参考来源（\(list.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { activeSources = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
