import Defaults
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - dsh-Go (ui/tavern) + Character.ai iOS + SillyTavern Native View

private enum TavernHomeSection: String {
    case shelf, chats
}

private enum TavernCardTab: String {
    case greetings, profile, lore
}

private enum TavernStageTab: String {
    case session, memory, persona
}

private enum TavernInkPalette: String, CaseIterable, Identifiable {
    case ember, ocean, rose, plain
    var id: String { rawValue }

    var label: String {
        switch self {
        case .ember: return "暖焰"
        case .ocean: return "碧海"
        case .rose: return "绯玫"
        case .plain: return "素墨"
        }
    }

    func dialogueColor(dark: Bool) -> Color? {
        switch self {
        case .plain: return nil
        case .ember: return dark ? Self.rgb(0xF0B868) : Self.rgb(0x9A5508)
        case .ocean: return dark ? Self.rgb(0x8CC2F5) : Self.rgb(0x1C5FA8)
        case .rose: return dark ? Self.rgb(0xF29BC0) : Self.rgb(0xAA2E66)
        }
    }

    func actionColor(dark: Bool) -> Color? {
        switch self {
        case .plain: return nil
        case .ember: return dark ? Self.rgb(0xA5ABBD) : Self.rgb(0x5F6577)
        case .ocean: return dark ? Self.rgb(0x9FB2B8) : Self.rgb(0x56676C)
        case .rose: return dark ? Self.rgb(0xB9A8EE) : Self.rgb(0x6A55A3)
        }
    }

    private static func rgb(_ hex: Int) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }
}

private struct TavernEditTarget: Identifiable {
    let id: String
    var text: String
}

@MainActor struct RippleTavernView: View {
    @ObservedObject var scene: RippleScene
    @ObservedObject var model: RipplePhoneStore

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize

    @AppStorage("ripple.tavern.ink") private var inkRaw = TavernInkPalette.ember.rawValue
    @AppStorage("ripple.tavern.backdrop") private var showBackdrop = true
    @AppStorage("ripple.tavern.indent") private var indentParagraphs = false
    @AppStorage(RippleMaterialPack.tavernStorageKey) private var packRaw = RippleMaterialPack.oakTavern.rawValue
    @AppStorage(RippleMaterialPack.tavernTexIntensityKey) private var texIntensity = 0.44
    @AppStorage(RippleMaterialPack.tavernSceneOpacityKey) private var sceneOpacity = 0.34
    @AppStorage(RippleMaterialPack.tavernHintsKey) private var showReplyHints = true
    @State private var useSerif = true
    @State private var showMaterials = false
    @State private var showAIConfig = false
    @Default(.tavernAIConfig) private var aiConfig
    @State private var customBackdrop: Data? = nil

    @State private var homeSection: TavernHomeSection = .shelf
    @State private var cardTab: TavernCardTab = .greetings
    @State private var stageTab: TavernStageTab = .session
    @State private var stageOpen = false
    @State private var importCard = false
    @State private var searchText = ""
    @State private var activeTag: String? = nil
    @State private var greetingIndex = 0
    @State private var memoryDraft = ""
    @State private var personaName = "旅人"
    @State private var personaBio = ""
    @State private var editTarget: TavernEditTarget?
    @State private var followsEnd = true
    @FocusState private var composing: Bool

    private var d: PhonePage { model.data }
    private var isHome: Bool { d.page == "home" }
    private var isCard: Bool { d.page == "card" }
    private var isChat: Bool { d.page == "chat" }
    private var origin: String? { scene.meta?.serverOrigin }
    private var palette: TavernInkPalette { TavernInkPalette(rawValue: inkRaw) ?? .ember }
    private var activePack: RippleMaterialPack {
        (RippleMaterialPack(rawValue: packRaw) ?? .oakTavern).resolved(forSceneHint: d.title, isTavern: true)
    }

    private var roseTint: Color {
        activePack.accentColor
    }

    private var characters: [PhoneItem] { d.items.filter { $0.group != "story" } }
    private var recentStories: [PhoneItem] { d.items.filter { $0.group == "story" } }

    private var allTags: [String] {
        var counts = [String: Int]()
        for c in characters {
            for tag in c.tags ?? [] where !tag.isEmpty {
                counts[tag, default: 0] += 1
            }
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(8)
            .map(\.key)
    }

    private var filteredCharacters: [PhoneItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return characters.filter { item in
            let matchTag = activeTag == nil || (item.tags?.contains(activeTag ?? "") == true)
            let matchQ = q.isEmpty
                || item.name.localizedCaseInsensitiveContains(q)
                || (item.detail?.localizedCaseInsensitiveContains(q) ?? false)
                || (item.tags?.contains { $0.localizedCaseInsensitiveContains(q) } == true)
            return matchTag && matchQ
        }
    }

    var body: some View {
        Group {
            if d.page == nil && model.failure.isEmpty {
                ProgressView("正在打开角色酒馆")
            } else if isChat {
                chatCanvas
            } else if isCard {
                characterDetailPage
            } else {
                shelfHomePage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RippleMaterialStageBackdrop(
                pack: activePack,
                sceneHint: d.title,
                remoteArtPath: (isChat && showBackdrop) ? d.art : nil,
                origin: origin,
                isTavern: true,
                texIntensity: texIntensity,
                sceneOpacity: showBackdrop ? sceneOpacity : 0,
                customBackdropData: customBackdrop
            )
        }
        .rippleSafeAreaBar(edge: .top) { headerBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomDock }
        .sheet(isPresented: $showAIConfig) {
            RippleModuleAIConfigSheet(kind: .tavern, serverOrigin: scene.meta?.serverOrigin ?? "") { updated in
                model.syncAIConfig(updated.jsonString())
            }
        }
        .sheet(isPresented: $stageOpen) { stageSheet }
        .sheet(isPresented: $showMaterials) {
            RippleMaterialStudioSheet(
                isTavern: true,
                sceneHint: d.title,
                packRaw: $packRaw,
                texIntensity: $texIntensity,
                sceneOpacity: $sceneOpacity,
                useSerif: $useSerif,
                customBackdrop: $customBackdrop,
                showTavernHints: $showReplyHints
            )
        }
        .sheet(item: $editTarget) { target in
            editMessageSheet(target)
        }
        .fileImporter(isPresented: $importCard, allowedContentTypes: [.png, .json]) { result in
            guard case let .success(url) = result else { return }
            Task {
                do {
                    let encoded = try await Task.detached { () throws -> String in
                        let scope = url.startAccessingSecurityScopedResource()
                        defer { if scope { url.stopAccessingSecurityScopedResource() } }
                        let input = try FileHandle(forReadingFrom: url)
                        defer { try? input.close() }
                        guard let bytes = try input.read(upToCount: 16_777_217), bytes.count <= 16_777_216
                        else { throw URLError(.dataLengthExceedsMaximum) }
                        return bytes.base64EncodedString()
                    }.value
                    model.action("import", option: url.pathExtension.lowercased(), text: encoded)
                } catch {
                    model.failure = "请选用不超过 16 MB 的 PNG 或 JSON 人物卡"
                }
            }
        }
        .onValueChange(of: d.scope) { _ in
            composing = false
            followsEnd = true
            greetingIndex = 0
            searchText = ""
            model.syncAIConfig(aiConfig.jsonString())
            if let p = d.persona {
                personaName = p.name?.isEmpty == false ? (p.name ?? "旅人") : "旅人"
                personaBio = p.bio ?? ""
            }
        }
        .onValueChange(of: d.persona) { p in
            if let p {
                personaName = p.name?.isEmpty == false ? (p.name ?? "旅人") : "旅人"
                personaBio = p.bio ?? ""
            }
        }
    }

    // MARK: - Floating Chrome Header

    private func dismissKeyboard() {
        composing = false
        PhoneKeyboard.dismiss()
    }

    private var headerBar: some View {
        PhoneFloatingHeader(onTapBackground: dismissKeyboard) {
            RippleBackGuardButton(
                systemImage: isHome || d.page == nil ? "xmark" : "chevron.backward",
                label: isHome || d.page == nil ? "关闭" : (isChat ? "返回人物卡" : "返回酒馆书架"),
                confirmTitle: isHome || d.page == nil ? "关闭角色酒馆？" : (isChat ? "返回人物卡？" : "返回酒馆书架？"),
                confirmActionTitle: isHome || d.page == nil ? "关闭" : "返回",
                armedHint: isHome || d.page == nil ? "再点关闭" : "再点返回"
            ) {
                dismissKeyboard()
                if isHome || d.page == nil { scene.phone = nil }
                else if isChat { model.action("card") }
                else { model.action("home") }
            }
        } center: {
            if isChat {
                Button {
                    RippleHaptic.selection()
                    memoryDraft = d.memory ?? ""
                    stageTab = .session
                    stageOpen = true
                } label: {
                    HStack(spacing: 9) {
                        RipplePhoneArtwork(path: d.art, origin: origin, name: d.title ?? "", maxPixel: 160)
                            .frame(width: 30, height: 30)
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.title ?? "酒馆")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(d.running ? "正在续写…" : (d.subtitle ?? "沉浸剧情"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.leading, 7)
                    .padding(.trailing, 13)
                    .frame(minHeight: 44)
                    .rippleHeaderGlassCapsule(interactive: true, titleContainer: true)
                }
                .buttonStyle(RipplePress())
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(roseTint)
                    Text(isCard ? (d.title ?? "人物卡") : "酒馆")
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .rippleHeaderGlassCapsule(titleContainer: true)
            }
        } trailing: {
            if isHome {
                HStack(spacing: 6) {
                    PhoneGlassIconButton(systemImage: "slider.horizontal.3", label: "酒馆 AI 预设与思考") {
                        showAIConfig = true
                    }
                    PhoneGlassIconButton(systemImage: "paintpalette", label: "酒馆材质工坊") {
                        showMaterials = true
                    }
                    PhoneGlassIconButton(systemImage: "plus", label: "导入 SillyTavern 人物卡", prominent: true) {
                        importCard = true
                    }
                }
            } else if isChat {
                HStack(spacing: 6) {
                    PhoneGlassIconButton(systemImage: "sparkles", label: "酒馆 AI 预设与思考") {
                        showAIConfig = true
                    }
                    PhoneGlassIconButton(systemImage: "slider.horizontal.3", label: "舞台与备忘") {
                        memoryDraft = d.memory ?? ""
                        stageTab = .session
                        stageOpen = true
                    }
                }
            }
        }
    }

    // MARK: - dsh-Go Tavern Shelf Home

    private var shelfHomePage: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                PhoneSegmentedBar(
                    segments: [
                        .init(.shelf, "书架", icon: "square.grid.2x2"),
                        .init(.chats, "最近对话", icon: "bubble.left.and.bubble.right")
                    ],
                    selection: $homeSection
                )

                if homeSection == .shelf {
                    if characters.count >= 3 || !searchText.isEmpty {
                        PhoneSearchCapsule(prompt: "搜索人物卡或标签", text: $searchText)
                    }

                    if !allTags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                tagPill("全部", active: activeTag == nil) { activeTag = nil }
                                ForEach(allTags, id: \.self) { tag in
                                    tagPill(tag, active: activeTag == tag) {
                                        activeTag = activeTag == tag ? nil : tag
                                    }
                                }
                            }
                        }
                    }

                    // Continue Stories Horizontal Carousel
                    if !recentStories.isEmpty && searchText.isEmpty && activeTag == nil {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("继续故事")
                                .font(.headline)
                                .padding(.horizontal, 2)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(recentStories.prefix(10), id: \.stableId) { st in
                                        Button {
                                            RippleHaptic.selection()
                                            model.action("open", key: st.id ?? "")
                                        } label: {
                                            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            HStack(spacing: 11) {
                                                RipplePhoneArtwork(path: st.art, origin: origin, name: st.name, maxPixel: 220)
                                                    .frame(width: 54, height: 72)
                                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                                VStack(alignment: .leading, spacing: 4) {
                                                    HStack {
                                                        Text(st.name)
                                                            .font(.subheadline.weight(.semibold))
                                                            .foregroundStyle(.primary)
                                                            .lineLimit(1)
                                                        Spacer(minLength: 4)
                                                        if st.busy == true {
                                                            ProgressView().controlSize(.mini)
                                                        } else if let b = st.badge, !b.isEmpty {
                                                            Text(b)
                                                                .font(.caption2.monospacedDigit())
                                                                .foregroundStyle(.tertiary)
                                                        }
                                                    }
                                                    Text(st.detail?.isEmpty == false ? (st.detail ?? "") : "继续未完的故事")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(2)
                                                        .multilineTextAlignment(.leading)
                                                    Spacer(minLength: 0)
                                                }
                                            }
                                            .padding(10)
                                            .frame(width: 242, height: 92, alignment: .leading)
                                            .background(scheme == .dark ? Color(white: 0.115) : Color(white: 0.965), in: shape)
                                            .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.6))
                                        }
                                        .buttonStyle(RipplePress())
                                    }
                                }
                            }
                        }
                    }

                    // 2:3 Portrait Character Card Shelf Grid (Exact dsh-Go TavernPortrait proportions)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("角色馆藏")
                                .font(.headline)
                            Spacer()
                            Text("\(filteredCharacters.count) 张人物卡")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 2)

                        if filteredCharacters.isEmpty {
                            RippleEmptyState("没有找到匹配的角色", systemImage: "person.crop.rectangle.stack", description: "尝试清空搜索词，或点右上角 + 导入 PNG / JSON 人物卡。")
                        } else {
                            let columns = [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 220 : 154), spacing: 12)]
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(filteredCharacters, id: \.stableId) { card in
                                    portraitCardTile(card)
                                }
                                // Quick Import Card Tile
                                Button {
                                    RippleHaptic.light()
                                    importCard = true
                                } label: {
                                    let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    Color.clear.aspectRatio(0.68, contentMode: .fit)
                                        .overlay {
                                            VStack(spacing: 10) {
                                                Image(systemName: "square.and.arrow.down")
                                                    .font(.title2.weight(.medium))
                                                    .foregroundStyle(roseTint)
                                                Text("导入人物卡")
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                Text("支持 SillyTavern\nPNG / JSON V2")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .multilineTextAlignment(.center)
                                            }
                                            .padding(12)
                                        }
                                        .background(scheme == .dark ? Color(white: 0.105) : Color(white: 0.96), in: shape)
                                        .overlay(shape.strokeBorder(Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                                }
                                .buttonStyle(RipplePress())
                            }
                        }
                    }
                } else {
                    // Recent Chats Tab
                    if recentStories.isEmpty {
                        RippleEmptyState("还没有开始过故事", systemImage: "bubble.left.and.text.bubble.right", description: "在书架里选一张人物卡，挑一个喜欢的开场白开始互动吧。")
                            .padding(.top, 48)
                    } else {
                        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                        VStack(spacing: 0) {
                            ForEach(Array(recentStories.enumerated()), id: \.element.stableId) { idx, st in
                                Button {
                                    RippleHaptic.selection()
                                    model.action("open", key: st.id ?? "")
                                } label: {
                                    HStack(spacing: 12) {
                                        RipplePhoneArtwork(path: st.art, origin: origin, name: st.name, maxPixel: 180)
                                            .frame(width: 48, height: 48)
                                            .clipShape(Circle())
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack {
                                                Text(st.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Spacer()
                                                let rel = PhoneTimeFormat.relative(st.meta)
                                                if !rel.isEmpty {
                                                    Text(rel).font(.caption2).foregroundStyle(.tertiary)
                                                }
                                            }
                                            Text(st.detail ?? "")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(RipplePress())
                                if idx < recentStories.count - 1 {
                                    Divider().padding(.leading, 74).opacity(0.5)
                                }
                            }
                        }
                        .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.965), in: shape)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .rippleScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture(perform: dismissKeyboard)
        .refreshable { model.action("home") }
    }

    private func tagPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            RippleHaptic.selection()
            action()
        } label: {
            Text(title)
                .font(.caption.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? .white : .secondary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(active ? roseTint : Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), in: Capsule())
        }
        .buttonStyle(RipplePress())
    }

    private func portraitCardTile(_ card: PhoneItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return Button {
            RippleHaptic.selection()
            model.action("open", key: card.id ?? "")
        } label: {
            ZStack(alignment: .bottomLeading) {
                Color.clear.aspectRatio(0.68, contentMode: .fit)
                    .overlay {
                        RipplePhoneArtwork(path: card.art, origin: origin, name: card.name, maxPixel: 560)
                    }
                LinearGradient(
                    colors: [.clear, .clear, .black.opacity(0.45), .black.opacity(0.90)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                VStack(alignment: .leading, spacing: 4) {
                    if let badge = card.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(.black.opacity(0.42), in: Capsule())
                    }
                    Spacer()
                    Text(card.name)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let detail = card.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.80))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(12)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.7))
        }
        .buttonStyle(RipplePress())
        .contextMenu {
            Button { model.action("open", key: card.id ?? "") } label: { Label("查看人物卡", systemImage: "person.text.rectangle") }
            if card.id != "demo-baili" {
                Button(role: .destructive) {
                    model.action("deleteCard", key: card.id ?? "")
                } label: { Label("删除人物卡及全部故事", systemImage: "trash") }
            }
        }
    }

    // MARK: - dsh-Go Character Detail Page (Hero Portrait + Swipeable Greetings + 3 Tabs)

    private var characterDetailPage: some View {
        let greetings = (d.choices?.isEmpty == false) ? (d.choices ?? []) : ["（从空白场景开始对话）"]
        let stories = d.items
        return ScrollView {
            VStack(spacing: 18) {
                // Hero 2:3 Portrait + Name + Continue Last CTA
                VStack(spacing: 12) {
                    RipplePhoneArtwork(path: d.art, origin: origin, name: d.title ?? "", maxPixel: 680)
                        .frame(width: 156, height: 228)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.16), radius: 14, y: 6)

                    Text(d.title ?? "")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)

                    if let meta = d.cardMeta {
                        let subtitleBits = [meta.creator].compactMap { $0 }.filter { !$0.isEmpty } + (meta.tags ?? []).prefix(4)
                        if !subtitleBits.isEmpty {
                            Text(subtitleBits.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }

                    if let latest = stories.first {
                        Button {
                            RippleHaptic.light()
                            model.action("story", key: latest.id ?? "")
                        } label: {
                            Label("继续上次故事", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 24)
                                .frame(height: 44)
                                .background(roseTint, in: Capsule())
                        }
                        .buttonStyle(RipplePress())
                        .padding(.top, 2)

                        Text(latest.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 24)
                    }
                }
                .padding(.top, 8)

                PhoneSegmentedBar(
                    segments: [
                        .init(.greetings, "开场与故事"),
                        .init(.profile, "人物设定"),
                        .init(.lore, "世界书")
                    ],
                    selection: $cardTab
                )
                .padding(.horizontal, 16)

                switch cardTab {
                case .greetings:
                    VStack(spacing: 12) {
                        // Swipeable Greetings Pager (exact dsh-Go PageView pattern)
                        TabView(selection: $greetingIndex) {
                            ForEach(Array(greetings.enumerated()), id: \.offset) { idx, text in
                                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                                ScrollView {
                                    Text(formatTavernText(text))
                                        .font(.subheadline)
                                        .lineSpacing(6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(16)
                                }
                                .background(scheme == .dark ? Color(white: 0.115) : Color(white: 0.965), in: shape)
                                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                                .padding(.horizontal, 16)
                                .tag(idx)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .frame(height: 174)

                        Text(greetings.count > 1 ? "左右滑动切换开场白 · \(greetingIndex + 1) / \(greetings.count)" : "默认开场白")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)

                        if !stories.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("历史故事线（\(stories.count)）")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 2)
                                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                                VStack(spacing: 0) {
                                    ForEach(Array(stories.enumerated()), id: \.element.stableId) { idx, st in
                                        Button {
                                            RippleHaptic.selection()
                                            model.action("story", key: st.id ?? "")
                                        } label: {
                                            HStack(spacing: 10) {
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(st.name)
                                                        .font(.subheadline.weight(.medium))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(2)
                                                        .multilineTextAlignment(.leading)
                                                    Text([st.detail, st.badge].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.caption)
                                                    .foregroundStyle(.tertiary)
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 12)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(RipplePress())
                                        .contextMenu {
                                            Button(role: .destructive) {
                                                model.action("deleteStory", key: st.id ?? "")
                                            } label: { Label("删除这段故事", systemImage: "trash") }
                                        }
                                        if idx < stories.count - 1 {
                                            Divider().padding(.leading, 14).opacity(0.5)
                                        }
                                    }
                                }
                                .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.965), in: shape)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                        }
                    }

                case .profile:
                    VStack(alignment: .leading, spacing: 14) {
                        if let meta = d.cardMeta {
                            if let desc = meta.description, !desc.isEmpty {
                                infoBlock("人物介绍", desc)
                            }
                            if let pers = meta.personality, !pers.isEmpty {
                                infoBlock("性格特征", pers)
                            }
                            if let scen = meta.scenario, !scen.isEmpty {
                                infoBlock("故事舞台与场景", scen)
                            }
                        } else if let detail = d.detail, !detail.isEmpty {
                            infoBlock("人物设定", detail)
                        }
                    }
                    .padding(.horizontal, 16)

                case .lore:
                    VStack(alignment: .leading, spacing: 14) {
                        // Inline Persona Card
                        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                        VStack(alignment: .leading, spacing: 10) {
                            Text("我的扮演人设")
                                .font(.subheadline.weight(.semibold))
                            TextField("你的名字（如 旅人）", text: $personaName)
                                .textFieldStyle(.roundedBorder)
                            TextField("人设简介（外貌、身份、性格，选填）", text: $personaBio, axis: .vertical)
                                .lineLimit(2...5)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                model.action("persona", key: personaName, text: personaBio)
                            } label: {
                                Text("保存我的人设")
                                    .font(.footnote.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 38)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(roseTint)
                        }
                        .padding(14)
                        .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.965), in: shape)

                        let lore = d.cardMeta?.lore ?? []
                        if lore.isEmpty {
                            Text("这张人物卡未附带独立世界书词条。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 12)
                        } else {
                            Text("世界书词条（\(d.cardMeta?.loreCount ?? lore.count) 条）")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(lore, id: \.stableId) { entry in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(entry.name)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        if let g = entry.group {
                                            Text(g)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(roseTint)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(roseTint.opacity(0.14), in: Capsule())
                                        }
                                    }
                                    Text(entry.detail ?? "")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(4)
                                }
                                .padding(13)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.965), in: shape)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 26)
        }
        .rippleScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture(perform: dismissKeyboard)
    }

    private func infoBlock(_ title: String, _ text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline)
                .lineSpacing(6)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.965), in: shape)
    }

    // MARK: - Immersive Tavern Chat Canvas (TavernInk + Swipes + Branching)

    private var chatCanvas: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if d.hasMore == true {
                        Button("读取更早的剧情记录") {
                            followsEnd = false
                            model.action("more")
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                    }

                    ForEach(d.messages) { line in
                        tavernMessageRow(line, isLast: line.id == d.messages.last?.id)
                    }

                    Color.clear.frame(height: 1).id("tavern-bottom")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .rippleScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture(perform: dismissKeyboard)
            .simultaneousGesture(DragGesture(minimumDistance: 18).onChanged { val in
                if val.translation.height > 18 && abs(val.translation.height) > abs(val.translation.width) {
                    followsEnd = false
                }
            })
            .overlay(alignment: .bottomTrailing) {
                if !followsEnd {
                    Button {
                        RippleHaptic.light()
                        followsEnd = true
                        proxy.scrollTo("tavern-bottom", anchor: .bottom)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .rippleGlassCircle(interactive: true)
                    }
                    .buttonStyle(RipplePress())
                    .padding(14)
                }
            }
            .onAppear { DispatchQueue.main.async { proxy.scrollTo("tavern-bottom", anchor: .bottom) } }
            .onValueChange(of: model.jump) { _ in
                followsEnd = true
                proxy.scrollTo("tavern-bottom", anchor: .bottom)
            }
            .onValueChange(of: d.messages.last?.text.count) { _ in
                if followsEnd { proxy.scrollTo("tavern-bottom", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private func tavernMessageRow(_ line: PhoneLine, isLast: Bool) -> some View {
        if line.role == "user" {
            HStack {
                Spacer(minLength: 44)
                Text(formatTavernText(line.text))
                    .font(.body)
                    .lineSpacing(5)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(RippleInk.summaryFill, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
                    .contextMenu {
                        Button { UIPasteboard.general.string = line.text } label: { Label("复制", systemImage: "doc.on.doc") }
                        if !d.running {
                            Button { editTarget = TavernEditTarget(id: line.id, text: line.text) } label: {
                                Label("编辑这条消息", systemImage: "pencil")
                            }
                            Button(role: .destructive) { model.action("deleteMsg", key: line.id) } label: {
                                Label("删除此条及之后的消息", systemImage: "trash")
                            }
                        }
                    }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    RipplePhoneArtwork(path: d.art, origin: origin, name: d.title ?? "", maxPixel: 120)
                        .frame(width: 24, height: 24)
                        .clipShape(Circle())
                    Text(d.title ?? "")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(roseTint)
                }

                if line.busy == true && line.text.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("\(d.title ?? "角色")正在回应…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    Text(formatTavernText(line.text))
                        .font(.system(.body, design: useSerif ? .serif : .default))
                        .lineSpacing(7)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .rippleTactileRounded(pack: activePack, radius: 18, texOpacity: texIntensity * 0.42)
                }

                // Character.ai / SillyTavern Swipe & Action Bar on last message
                if isLast && !d.running && line.id != "live" {
                    HStack(spacing: 4) {
                        HStack(spacing: 0) {
                            Button { swipe("left") } label: {
                                Image(systemName: "chevron.left")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 34, height: 34)
                            }
                            .disabled((line.version ?? 1) <= 1)
                            .accessibilityLabel("上一条回复")

                            Text("\(line.version ?? 1) / \(line.versions ?? 1)")
                                .font(.caption.weight(.medium).monospacedDigit())
                                .padding(.horizontal, 2)

                            Button { swipe("right") } label: {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 34, height: 34)
                            }
                            .accessibilityLabel("下一条回复或重新生成")
                        }
                        .foregroundStyle(.secondary)
                        .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), in: Capsule())

                        Button {
                            RippleHaptic.light()
                            model.action("continue")
                        } label: {
                            Label("续写", systemImage: "text.append")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 11)
                                .frame(height: 34)
                                .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), in: Capsule())
                        }
                        .buttonStyle(RipplePress())

                        Spacer(minLength: 4)

                        RippleCopyButton(text: line.text, compact: true)
                    }
                    .padding(.top, 2)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 36).onEnded { v in
                guard isLast, !d.running, abs(v.translation.width) > 2 * abs(v.translation.height) else { return }
                swipe(v.translation.width < 0 ? "right" : "left")
            })
            .contextMenu {
                Button { UIPasteboard.general.string = line.text } label: { Label("复制", systemImage: "doc.on.doc") }
                if !d.running && line.id != "live" {
                    Button { editTarget = TavernEditTarget(id: line.id, text: line.text) } label: {
                        Label("编辑回复", systemImage: "pencil")
                    }
                    Button { model.action("branch", key: line.id) } label: {
                        Label("从这里另开分支", systemImage: "arrow.triangle.branch")
                    }
                    if line.id != "0" {
                        Button(role: .destructive) { model.action("deleteMsg", key: line.id) } label: {
                            Label("删除此条及之后的消息", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func swipe(_ direction: String) {
        guard !model.waiting else { return }
        RippleHaptic.selection()
        model.action("swipe", option: direction)
    }

    /// 1:1 port of dsh-Go's `tavern_ink.dart`:
    /// - `*action*` in italic + muted action ink (strips raw `*` delimiters cleanly)
    /// - `「…」` / `『…』` / `“…”` / `"…"` in readable dialogue ink (even inside actions!)
    /// - Optional Chinese fiction 2-ideographic-space paragraph indentation
    private func formatTavernText(_ raw: String) -> AttributedString {
        let prepared: String = {
            guard indentParagraphs else { return raw }
            return raw.split(separator: "\n", omittingEmptySubsequences: false).map { seg -> String in
                let s = String(seg)
                let trimmed = s.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || s.hasPrefix("\u{3000}") || trimmed.hasPrefix("#") || trimmed.hasPrefix(">") || trimmed.hasPrefix("-") {
                    return s
                }
                return "\u{3000}\u{3000}" + trimmed
            }.joined(separator: "\n")
        }()

        let dark = scheme == .dark
        let dialogueInk = palette.dialogueColor(dark: dark)
        let actionInk = palette.actionColor(dark: dark)

        // Build clean attributed segments for *action* vs prose, then color dialogue quotes across all runs.
        var output = AttributedString()
        let actionRegex = try? NSRegularExpression(pattern: "(?<![*\\w])\\*(?![\\s*])([^*\\n]+?)(?<!\\s)\\*(?![*\\w])")
        let quoteRegex = try? NSRegularExpression(pattern: "「[^」\\n]*」?|『[^』\\n]*』?|“[^”\\n]*”?|\"[^\"\\n]+\"")

        func appendSegment(_ text: String, italic: Bool) {
            var part = AttributedString(text)
            if italic {
                part.inlinePresentationIntent = .emphasized
                if let actionInk { part.foregroundColor = actionInk }
            }
            if let dialogueInk, let quoteRegex {
                let ns = text as NSString
                for match in quoteRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    if let r = Range(match.range, in: text), let ar = Range(r, in: part) {
                        part[ar].foregroundColor = dialogueInk
                    }
                }
            }
            output.append(part)
        }

        if let actionRegex {
            let ns = prepared as NSString
            let matches = actionRegex.matches(in: prepared, range: NSRange(location: 0, length: ns.length))
            var cursor = 0
            for m in matches {
                if m.range.location > cursor {
                    appendSegment(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), italic: false)
                }
                let innerRange = m.range(at: 1)
                if innerRange.location != NSNotFound {
                    appendSegment(ns.substring(with: innerRange), italic: true)
                }
                cursor = m.range.location + m.range.length
            }
            if cursor < ns.length {
                appendSegment(ns.substring(from: cursor), italic: false)
            }
        } else {
            appendSegment(prepared, italic: false)
        }
        return output
    }

    // MARK: - Bottom Dock

    @ViewBuilder private var bottomDock: some View {
        VStack(spacing: 8) {
            if !model.failure.isEmpty || !(d.notice ?? "").isEmpty {
                PhoneNoticeStrip(
                    message: model.failure.isEmpty ? (d.notice ?? "") : model.failure,
                    isError: !model.failure.isEmpty
                ) {
                    model.action(d.page == nil ? "begin" : (isChat ? "resume" : "home"))
                }
            }

            if isCard {
                Button {
                    RippleHaptic.light()
                    model.action("create", option: String(greetingIndex))
                } label: {
                    Label("使用此开场开始新故事", systemImage: "bubble.left.and.bubble.right.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(roseTint, in: Capsule())
                }
                .buttonStyle(RipplePress())
                .disabled(model.waiting)
            } else if isChat {
                if composing {
                    HStack {
                        Spacer()
                        PhoneDismissKeyboardPill(action: dismissKeyboard)
                    }
                    .padding(.horizontal, 4)
                } else if showReplyHints && !d.running {
                    let hints = tavernReplyHints()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                                Button {
                                    RippleHaptic.selection()
                                    model.appendSuggestion(hint.text)
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(hint.badge)
                                            .font(.caption2.bold())
                                            .foregroundStyle(roseTint)
                                        Text(hint.label)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 11)
                                    .frame(height: 32)
                                    .rippleTactileCard(pack: activePack, in: Capsule(), texOpacity: texIntensity * 0.45)
                                }
                                .buttonStyle(RipplePress())
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                }

                tavernComposer
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .phoneComposerDragDismiss(active: composing, onDismiss: dismissKeyboard)
    }

    private func tavernReplyHints() -> [(badge: String, label: String, text: String)] {
        let last = d.messages.last(where: { $0.role == "assistant" })?.text ?? ""
        let charName = d.title ?? "她"
        let hasQuestion = last.contains("？") || last.contains("?")
        let hasAction = last.contains("*")
        let first: (String, String, String) = hasQuestion
            ? ("接话", "正面回应刚才的话", "我迎上\(charName)的目光，轻声把心里的想法说了出来。")
            : ("追问", "顺着线索多问一句", "“刚才你提到的那件事，方便再多说一点吗？”")
        let second: (String, String, String) = hasAction
            ? ("动作", "靠近并细察神情", "*我轻轻走近半步，留意着\(charName)细微的神情变化。*")
            : ("动作", "用小动作拉近距离", "*我放轻声音坐到对面，安静听着她把话说完。*")
        let third: (String, String, String) = ("转折", "主动推动新场景", "*就在这时，我忽然想起方才忽略的一处细节，抬眼看向\(charName)。*")
        return [first, second, third]
    }

    private var tavernComposer: some View {
        let canSend = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.waiting
        return HStack(alignment: .bottom, spacing: 6) {
            Button {
                RippleHaptic.selection()
                model.draft += "**"
                composing = true
            } label: {
                Text("*动作*")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .frame(height: 34)
                    .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), in: Capsule())
            }
            .buttonStyle(RipplePress())
            .padding(.leading, 4)
            .padding(.bottom, 5)
            .accessibilityLabel("插入动作星号")

            TextField("对 \(d.title ?? "角色") 说点什么，或用 *描写动作*…", text: $model.draft, axis: .vertical)
                .font(.body)
                .lineLimit(1...6)
                .focused($composing)
                .padding(.vertical, 10)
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
                .accessibilityLabel("停止生成")
            } else {
                Button {
                    let trimmed = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    dismissKeyboard()
                    RippleHaptic.light()
                    model.action("send", text: model.draft)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(canSend ? roseTint : Color.secondary.opacity(0.4))
                        .frame(width: 44, height: 44)
                }
                .disabled(!canSend)
                .accessibilityLabel("发送")
                .accessibilityIdentifier("ripple.phone.send")
            }
        }
        .padding(4)
        .rippleSurface(27)
    }

    // MARK: - dsh-Go 3-Tab Stage Panel Sheet

    private var stageSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PhoneSegmentedBar(
                    segments: [
                        .init(.session, "本局设定"),
                        .init(.memory, "剧情备忘"),
                        .init(.persona, "我的人设")
                    ],
                    selection: $stageTab
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Form {
                    switch stageTab {
                    case .session:
                        Section("文风与节奏") {
                            ForEach(d.items, id: \.stableId) { st in
                                Button {
                                    stageOpen = false
                                    model.action("style", key: st.id ?? "")
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(st.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if let desc = st.detail, !desc.isEmpty {
                                                Text(desc).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        if st.name == d.subtitle || st.id == d.detail {
                                            Image(systemName: "checkmark").foregroundStyle(roseTint)
                                        }
                                    }
                                }
                                .disabled(d.running)
                            }
                        }
                        Section("阅读墨色（对齐 dsh-Go 酒馆）") {
                            Picker("对白与动作着色", selection: $inkRaw) {
                                ForEach(TavernInkPalette.allCases) { p in
                                    Text(p.label).tag(p.rawValue)
                                }
                            }
                            .pickerStyle(.segmented)
                            Toggle("立绘氛围底图", isOn: $showBackdrop)
                            Toggle("中文小说首行缩进", isOn: $indentParagraphs)
                            Button {
                                stageOpen = false
                                showMaterials = true
                            } label: {
                                Label("材质与氛围工坊", systemImage: "paintpalette")
                            }
                            Button {
                                stageOpen = false
                                showAIConfig = true
                            } label: {
                                Label("AI 模型、预设与思考参数", systemImage: "sparkles")
                            }
                        }

                    case .memory:
                        Section {
                            TextField("记录当前剧情关键事实、关系进展或长期伏笔（注入本局系统提示词）…", text: $memoryDraft, axis: .vertical)
                                .lineLimit(5...12)
                            HStack {
                                Text("\(memoryDraft.count) / 4000 字")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(memoryDraft.count > 4000 ? .red : .secondary)
                                Spacer()
                                Button("保存备忘") {
                                    stageOpen = false
                                    model.action("memory", text: memoryDraft)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(roseTint)
                                .disabled(d.running || memoryDraft.count > 4000)
                            }
                        } header: {
                            Text("本局剧情备忘（Author's Note）")
                        }

                    case .persona:
                        Section("你的扮演身份") {
                            TextField("你的称呼（默认 旅人）", text: $personaName)
                            TextField("外貌、性格与背景设定（选填）", text: $personaBio, axis: .vertical)
                                .lineLimit(3...8)
                            Button {
                                stageOpen = false
                                model.action("persona", key: personaName, text: personaBio)
                            } label: {
                                Text("保存我的人设")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }
                            .disabled(d.running || model.waiting)
                        }
                    }
                }
            }
            .navigationTitle("舞台面板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { stageOpen = false } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func editMessageSheet(_ initial: TavernEditTarget) -> some View {
        TavernMessageEditorSheet(initialText: initial.text, accent: roseTint) { saved in
            editTarget = nil
            model.action("editMsg", key: initial.id, text: saved)
        } onCancel: {
            editTarget = nil
        }
    }
}

private struct TavernMessageEditorSheet: View {
    @State var text: String
    let accent: Color
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(initialText: String, accent: Color, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _text = State(initialValue: initialText)
        self.accent = accent
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.body)
                .padding(14)
                .navigationTitle("编辑剧情消息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消", action: onCancel) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { onSave(trimmed) }
                        }
                        .tint(accent)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
