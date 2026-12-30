import Defaults
import SwiftUI
import UIKit

// MARK: - Friends & Fables / AI Dungeon / D&D Beyond Mobile Native TRPG View

private enum RPGSheet: String, Identifiable {
    case character, roll, world
    var id: String { rawValue }
}

private struct RPGInspectTarget: Identifiable {
    let item: PhoneItem
    var id: String { item.stableId }
}

private enum RPGCharacterTab: String, CaseIterable {
    case stats, bag, people, saves
}

@MainActor struct RippleRPGView: View {
    @ObservedObject var scene: RippleScene
    @ObservedObject var model: RipplePhoneStore

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize

    @AppStorage(RippleMaterialPack.rpgStorageKey) private var packRaw = RippleMaterialPack.auto.rawValue
    @AppStorage(RippleMaterialPack.rpgTexIntensityKey) private var texIntensity = 0.44
    @AppStorage(RippleMaterialPack.rpgSceneOpacityKey) private var sceneOpacity = 0.34
    @AppStorage(RippleMaterialPack.rpgSerifKey) private var useSerif = true

    @State private var sheet: RPGSheet?
    @State private var showMaterials = false
    @State private var showAIConfig = false
    @Default(.rpgAIConfig) private var aiConfig
    @State private var inspectedItem: RPGInspectTarget?
    @State private var customBackdrop: Data? = nil
    @State private var charTab: RPGCharacterTab = .stats
    @State private var style = "do"
    @State private var checkStat = "insight"
    @State private var checkDc = 12
    @State private var rollAdv = "normal"
    @State private var localSpinToken = 0
    @State private var idea = ""
    @State private var heroName = ""
    @State private var followsEnd = true
    @FocusState private var composing: Bool

    private var d: PhonePage { model.data }
    private var isHome: Bool { d.page == "home" }
    private var isChat: Bool { d.page == "chat" }
    private var origin: String? { scene.meta?.serverOrigin }
    private var sceneHint: String { [d.title, d.art, d.subtitle].compactMap { $0 }.joined(separator: " ") }
    private var activePack: RippleMaterialPack {
        (RippleMaterialPack(rawValue: packRaw) ?? .auto).resolved(forSceneHint: sceneHint, isTavern: false)
    }

    private var amberGold: Color {
        activePack.accentColor
    }

    var body: some View {
        Group {
            if d.page == nil && model.failure.isEmpty {
                ProgressView("正在进入跑团世界")
            } else if isChat {
                playStage
            } else {
                adventureLobby
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RippleMaterialStageBackdrop(
                pack: activePack,
                sceneHint: sceneHint,
                remoteArtPath: isChat ? d.art : nil,
                origin: origin,
                isTavern: false,
                texIntensity: texIntensity,
                sceneOpacity: isChat ? sceneOpacity : min(0.28, sceneOpacity),
                customBackdropData: customBackdrop
            )
        }
        .rippleSafeAreaBar(edge: .top) { topChrome }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomDock }
        .sheet(item: $sheet) { active in
            sheetContent(active)
        }
        .sheet(isPresented: $showAIConfig) {
            RippleModuleAIConfigSheet(kind: .rpg, serverOrigin: scene.meta?.serverOrigin ?? "") { updated in
                model.syncAIConfig(updated.jsonString())
            }
        }
        .sheet(isPresented: $showMaterials) {
            RippleMaterialStudioSheet(
                isTavern: false,
                sceneHint: sceneHint,
                packRaw: $packRaw,
                texIntensity: $texIntensity,
                sceneOpacity: $sceneOpacity,
                useSerif: $useSerif,
                customBackdrop: $customBackdrop
            )
        }
        .sheet(item: $inspectedItem) { target in
            RippleItemInspectSheet(
                item: target.item,
                pack: activePack,
                canUse: isChat && !d.running
            ) { cleanName in
                sheet = nil
                model.action("send", option: "do", text: "我取出并使用【\(cleanName)】应对眼前局势")
            }
        }
        .onValueChange(of: d.scope) { _ in
            composing = false
            followsEnd = true
            model.syncAIConfig(aiConfig.jsonString())
        }
        .onValueChange(of: model.rollCount) { _ in
            localSpinToken += 1
        }
    }

    // MARK: - Floating Chrome + Compact D&D Beyond HUD Ribbon

    private func dismissKeyboard() {
        composing = false
        PhoneKeyboard.dismiss()
    }

    private var topChrome: some View {
        VStack(spacing: 4) {
            PhoneFloatingHeader(onTapBackground: dismissKeyboard) {
                RippleBackGuardButton(
                    systemImage: isHome || d.page == nil ? "xmark" : "chevron.backward",
                    label: isHome || d.page == nil ? "关闭" : "返回跑团大厅",
                    confirmTitle: isHome || d.page == nil ? "关闭互动跑团？" : "返回跑团大厅？",
                    confirmActionTitle: isHome || d.page == nil ? "关闭" : "返回",
                    armedHint: isHome || d.page == nil ? "再点关闭" : "再点返回"
                ) {
                    dismissKeyboard()
                    if isHome || d.page == nil { scene.phone = nil }
                    else { model.action("home") }
                }
            } center: {
                Button {
                    if isChat {
                        RippleHaptic.selection()
                        charTab = .stats
                        sheet = .character
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.title ?? "互动跑团")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let sub = d.subtitle, !sub.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "mappin.and.ellipse")
                                    .font(.system(size: 10))
                                    .foregroundStyle(amberGold)
                                Text(sub)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } else if isHome {
                            Text("规则引擎驱动 · d20 检定 · 自由世界")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 13)
                    .frame(minHeight: 44)
                    .rippleHeaderGlassCapsule(interactive: isChat, titleContainer: true)
                }
                .buttonStyle(RipplePress())
            } trailing: {
                if isHome {
                    HStack(spacing: 6) {
                        PhoneGlassIconButton(systemImage: "slider.horizontal.3", label: "跑团 AI 预设与思考") {
                            showAIConfig = true
                        }
                        PhoneGlassIconButton(systemImage: "paintpalette", label: "材质与氛围工坊") {
                            showMaterials = true
                        }
                        PhoneGlassIconButton(systemImage: "plus", label: "自建世界", prominent: true) {
                            sheet = .world
                        }
                    }
                } else if isChat {
                    HStack(spacing: 6) {
                        PhoneGlassIconButton(systemImage: "slider.horizontal.3", label: "跑团 AI 预设与思考") {
                            showAIConfig = true
                        }
                        PhoneGlassIconButton(systemImage: "backpack", label: "角色卡与背包") {
                            charTab = .bag
                            sheet = .character
                        }
                        Menu {
                            Button {
                                showMaterials = true
                            } label: { Label("材质与骰子工坊", systemImage: "paintpalette") }
                            Button {
                                charTab = .stats
                                sheet = .character
                            } label: { Label("角色属性面板", systemImage: "person.text.rectangle") }
                            Button {
                                charTab = .saves
                                sheet = .character
                            } label: { Label("存档与读档", systemImage: "bookmark") }
                            Button {
                                model.action("save")
                            } label: { Label("快速保存检查点", systemImage: "square.and.arrow.down") }
                            .disabled(d.running)
                            Button {
                                model.action("oracle")
                            } label: { Label("触发命运奇遇变数", systemImage: "sparkles") }
                            .disabled(d.running)
                            Button {
                                model.action("undo")
                            } label: { Label("撤回上一回合", systemImage: "arrow.uturn.backward") }
                            .disabled(d.running || d.messages.count <= 1)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .rippleHeaderGlassCircle(interactive: true)
                        }
                        .accessibilityLabel("更多跑团选项")
                    }
                }
            }

            if isChat {
                compactHudRibbon
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
        }
    }

    @ViewBuilder private var compactHudRibbon: some View {
        if let rpg = d.rpg {
            Button {
                RippleHaptic.selection()
                charTab = .stats
                sheet = .character
            } label: {
                HStack(spacing: 10) {
                    hudBar(
                        icon: "heart.fill",
                        label: "HP",
                        current: rpg.hp ?? 100,
                        maxVal: rpg.maxHp ?? 100,
                        tint: hpColor(rpg.hp ?? 100, rpg.maxHp ?? 100)
                    )
                    hudBar(
                        icon: "drop.fill",
                        label: rpg.mpLabel ?? "MP",
                        current: rpg.mp ?? 80,
                        maxVal: rpg.maxMp ?? 100,
                        tint: Color(red: 0.25, green: 0.62, blue: 0.96)
                    )
                    hudBar(
                        icon: "brain.head.profile",
                        label: rpg.sanLabel ?? "SAN",
                        current: rpg.san ?? 80,
                        maxVal: rpg.maxSan ?? 100,
                        tint: Color(red: 0.66, green: 0.46, blue: 0.94)
                    )
                    HStack(spacing: 3) {
                        Image(systemName: "bitcoinsign.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(amberGold)
                        Text("\(rpg.gold ?? 0)")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(amberGold.opacity(0.14), in: Capsule())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .rippleHeaderGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: true)
            }
            .buttonStyle(RipplePress())
            .accessibilityLabel("查看角色状态")
        } else if let stats = d.stats, !stats.isEmpty {
            // Backward-compatible HUD for older fixtures without structured `rpg` object
            Button {
                RippleHaptic.selection()
                charTab = .stats
                sheet = .character
            } label: {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(stats, id: \.self) { stat in
                            Text(stat)
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(scheme == .dark ? 0.09 : 0.06), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .rippleHeaderGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: true)
            }
            .buttonStyle(RipplePress())
            .accessibilityLabel("角色状态，" + stats.joined(separator: "，"))
        }
    }

    private func hpColor(_ current: Int, _ maxVal: Int) -> Color {
        let ratio = Double(current) / Double(max(1, maxVal))
        if ratio <= 0.28 { return Color(uiColor: .systemRed) }
        if ratio <= 0.55 { return Color.orange }
        return Color(red: 0.24, green: 0.78, blue: 0.52)
    }

    private func hudBar(icon: String, label: String, current: Int, maxVal: Int, tint: Color) -> some View {
        let ratio = max(0, min(1, Double(current) / Double(max(1, maxVal))))
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(tint)
                Text("\(current)/\(maxVal)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 4)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Friends & Fables Adventure Lobby

    private var adventureLobby: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                let saves = d.items.filter { $0.group != "world" }
                if let heroSave = saves.first {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("继续冒险")
                            .font(.title3.bold())
                            .padding(.horizontal, 2)

                        // Featured Hero Save Banner
                        Button {
                            RippleHaptic.light()
                            model.action("open", key: heroSave.id ?? "")
                        } label: {
                            let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
                            ZStack(alignment: .bottomLeading) {
                                RipplePhoneArtwork(path: heroSave.art, origin: origin, name: heroSave.name)
                                    .frame(height: 176)
                                    .frame(maxWidth: .infinity)
                                LinearGradient(
                                    colors: [.clear, .black.opacity(0.35), .black.opacity(0.86)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                HStack(alignment: .bottom) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            if let badge = heroSave.badge, !badge.isEmpty {
                                                Text(badge)
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(.white.opacity(0.18), in: Capsule())
                                            }
                                            if let hp = heroSave.meta, !hp.isEmpty {
                                                Text(hp)
                                                    .font(.caption2.weight(.bold).monospacedDigit())
                                                    .foregroundStyle(Color(red: 0.56, green: 0.94, blue: 0.72))
                                            }
                                        }
                                        Text(heroSave.name)
                                            .font(.title3.bold())
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        if let loc = heroSave.detail, !loc.isEmpty {
                                            Text(loc)
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.82))
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    HStack(spacing: 5) {
                                        Image(systemName: "play.fill").font(.caption)
                                        Text("继续").font(.subheadline.weight(.bold))
                                    }
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 14)
                                    .frame(height: 36)
                                    .background(.white, in: Capsule())
                                }
                                .padding(16)
                            }
                            .clipShape(shape)
                            .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.8))
                        }
                        .buttonStyle(RipplePress())
                        .contextMenu {
                            Button(role: .destructive) {
                                model.action("delete", key: heroSave.id ?? "")
                            } label: { Label("删除存档", systemImage: "trash") }
                        }

                        if saves.count > 1 {
                            ForEach(saves.dropFirst(), id: \.stableId) { save in
                                Button {
                                    RippleHaptic.selection()
                                    model.action("open", key: save.id ?? "")
                                } label: {
                                    HStack(spacing: 12) {
                                        RipplePhoneArtwork(path: save.art, origin: origin, name: save.name, maxPixel: 260)
                                            .frame(width: 64, height: 48)
                                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(save.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text([save.detail, save.badge].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "play.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(amberGold)
                                    }
                                    .padding(10)
                                    .background(
                                        scheme == .dark ? Color(white: 0.11) : Color(white: 0.965),
                                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    )
                                }
                                .buttonStyle(RipplePress())
                                .contextMenu {
                                    Button(role: .destructive) {
                                        model.action("delete", key: save.id ?? "")
                                    } label: { Label("删除存档", systemImage: "trash") }
                                }
                            }
                        }
                    }
                }

                // Illustrated World Presets Grid
                VStack(alignment: .leading, spacing: 12) {
                    Text("选择冒险世界")
                        .font(.title3.bold())
                        .padding(.horizontal, 2)

                    let worlds = d.items.filter { $0.group == "world" }
                    let columns = [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 250 : 158), spacing: 12)]
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(worlds, id: \.stableId) { w in
                            Button {
                                RippleHaptic.light()
                                model.action("create", key: w.id ?? "")
                            } label: {
                                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                                ZStack(alignment: .bottomLeading) {
                                    Color.clear.aspectRatio(0.84, contentMode: .fit)
                                        .overlay {
                                            RipplePhoneArtwork(path: w.art, origin: origin, name: w.name, maxPixel: 520)
                                        }
                                    LinearGradient(
                                        colors: [.black.opacity(0.18), .clear, .black.opacity(0.88)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    VStack(alignment: .leading, spacing: 5) {
                                        if let genre = w.badge, !genre.isEmpty {
                                            Text(genre)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(.black.opacity(0.42), in: Capsule())
                                        }
                                        Spacer()
                                        Text(w.name)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(.white)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        if let tag = w.detail, !tag.isEmpty {
                                            Text(tag)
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
                        }
                    }

                    Button {
                        RippleHaptic.selection()
                        sheet = .world
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(amberGold.opacity(0.16))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(amberGold)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("自建任意题材世界")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("三国谋士、末日生存、克苏鲁、星际走私… 一句话生成剧本")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .background(
                            scheme == .dark ? Color(white: 0.11) : Color(white: 0.965),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                    }
                    .buttonStyle(RipplePress())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 26)
        }
        .rippleScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture(perform: dismissKeyboard)
        .refreshable { model.action("home") }
    }

    // MARK: - Narrative Play Stage

    private var playStage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if d.hasMore == true {
                        Button("读取更早的冒险章节") {
                            followsEnd = false
                            model.action("more")
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                    }

                    ForEach(d.messages) { turn in
                        turnRow(turn)
                    }

                    // Interactive Disco Elysium-style Tactical Choice Cards with Skill Tag & Success %
                    let resolvedChoices: [PhoneChoice] = {
                        if let structured = d.choiceItems, !structured.isEmpty { return structured }
                        return (d.choices ?? []).enumerated().map { idx, txt in
                            PhoneChoice(text: txt, stat: ["talk", "body", "insight"][idx % 3], dc: 12, style: ["交涉", "行动", "探查"][idx % 3])
                        }
                    }()
                    if !d.running, !resolvedChoices.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(amberGold)
                                Text("行动抉择")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    RippleHaptic.medium()
                                    model.action("oracle")
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "wand.and.stars")
                                            .font(.caption2.weight(.semibold))
                                        Text("命运变数")
                                            .font(.caption2.weight(.semibold))
                                    }
                                    .foregroundStyle(amberGold)
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(amberGold.opacity(0.14), in: Capsule())
                                }
                                .buttonStyle(RipplePress())
                                .disabled(model.waiting)
                            }
                            .padding(.top, 4)

                            ForEach(Array(resolvedChoices.enumerated()), id: \.offset) { idx, item in
                                let statId = item.stat ?? "insight"
                                let dcVal = item.dc ?? 12
                                let prob = checkProbability(statId: statId, dc: dcVal)
                                let tagTitle = item.style?.isEmpty == false ? (item.style ?? "行动") : ["交涉", "行动", "探查"][idx % 3]
                                let probColor: Color = prob >= 70 ? RippleInk.done : (prob >= 45 ? amberGold : Color.orange)

                                HStack(alignment: .center, spacing: 8) {
                                    Button {
                                        RippleHaptic.selection()
                                        model.appendSuggestion(item.text)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 5) {
                                            HStack(spacing: 6) {
                                                Text(tagTitle)
                                                    .font(.caption2.bold())
                                                    .foregroundStyle(amberGold)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(amberGold.opacity(0.16), in: Capsule())
                                                Text("\(statShortLabel(statId)) · \(prob)%")
                                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle(probColor)
                                                Spacer(minLength: 0)
                                            }
                                            Text(item.text)
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(RipplePress())

                                    VStack(spacing: 6) {
                                        Button {
                                            RippleHaptic.selection()
                                            checkStat = statId
                                            checkDc = [10, 12, 15, 18].min(by: { abs($0 - dcVal) < abs($1 - dcVal) }) ?? 12
                                            model.appendSuggestion(item.text)
                                            sheet = .roll
                                        } label: {
                                            Image(systemName: "dice.fill")
                                                .font(.system(size: 13))
                                                .foregroundStyle(amberGold)
                                                .frame(width: 34, height: 32)
                                                .background(amberGold.opacity(0.14), in: Circle())
                                        }
                                        .buttonStyle(RipplePress())
                                        .accessibilityLabel("按此选项掷骰检定")

                                        Button {
                                            RippleHaptic.light()
                                            dismissKeyboard()
                                            model.action("send", option: statId == "talk" ? "say" : "do", text: item.text)
                                        } label: {
                                            Image(systemName: "arrow.up")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(.black)
                                                .frame(width: 34, height: 32)
                                                .background(amberGold, in: Circle())
                                        }
                                        .buttonStyle(RipplePress())
                                        .disabled(model.waiting)
                                        .accessibilityLabel("直接执行此选项")
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .rippleTactileRounded(pack: activePack, radius: 16, texOpacity: texIntensity * 0.55)
                            }
                        }
                    }

                    Color.clear.frame(height: 1).id("rpg-bottom")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .rippleScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture(perform: dismissKeyboard)
            .simultaneousGesture(DragGesture(minimumDistance: 18).onChanged { v in
                if v.translation.height > 18 && abs(v.translation.height) > abs(v.translation.width) {
                    followsEnd = false
                }
            })
            .overlay(alignment: .bottomTrailing) {
                if !followsEnd {
                    Button {
                        RippleHaptic.light()
                        followsEnd = true
                        proxy.scrollTo("rpg-bottom", anchor: .bottom)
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
            .onAppear { DispatchQueue.main.async { proxy.scrollTo("rpg-bottom", anchor: .bottom) } }
            .onValueChange(of: model.jump) { _ in
                followsEnd = true
                proxy.scrollTo("rpg-bottom", anchor: .bottom)
            }
            .onValueChange(of: d.messages.last?.text.count) { _ in
                if followsEnd { proxy.scrollTo("rpg-bottom", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private func turnRow(_ turn: PhoneLine) -> some View {
        if turn.role == "user" {
            let isSay = turn.mode == "say"
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(isSay ? Color.cyan : amberGold)
                        .frame(width: 3)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: isSay ? "bubble.left.fill" : "bolt.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(isSay ? Color.cyan : amberGold)
                            Text(isSay ? "说话" : "行动")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(isSay ? Color.cyan : amberGold)
                        }
                        Text(turn.text)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)

                if let oracle = turn.oracle, !oracle.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.caption2.bold())
                            .foregroundStyle(Color.purple)
                        Text("命运变数 · \(oracle)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.purple)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.purple.opacity(0.14), in: Capsule())
                }

                if let roll = turn.roll {
                    diceResultPill(roll)
                } else if let detail = turn.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(amberGold)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(amberGold.opacity(0.12), in: Capsule())
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if turn.busy == true && turn.text.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(amberGold)
                        Text("主持人正在推演剧情与世界状态…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    Text(styledNarration(turn.text))
                        .font(.system(.body, design: useSerif ? .serif : .default))
                        .lineSpacing(7.5)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .rippleTactileRounded(pack: activePack, radius: 18, texOpacity: texIntensity * 0.42)
                }

                // MVU Deterministic Delta Pills
                let deltas = turn.deltas ?? []
                if !deltas.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(deltas, id: \.self) { delta in
                                let positive = delta.contains("+") || delta.contains("获得") || delta.contains("突破")
                                let negative = delta.contains("-") || delta.contains("失去")
                                let color: Color = positive ? RippleInk.done : (negative ? Color(uiColor: .systemRed) : amberGold)
                                Text(delta)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(color)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(color.opacity(0.13), in: Capsule())
                            }
                        }
                    }
                } else if let detail = turn.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(amberGold)
                }
            }
            .contextMenu {
                Button { UIPasteboard.general.string = turn.text } label: { Label("复制剧情", systemImage: "doc.on.doc") }
            }
        }
    }

    private func diceResultPill(_ roll: PhoneRollData) -> some View {
        let tier = roll.tier ?? ""
        let tint: Color = tier.contains("大成功") || tier.contains("大胜") ? amberGold
            : tier.contains("大失败") || tier.contains("失败") ? Color(uiColor: .systemRed)
            : RippleInk.done
        let mod = roll.modifier ?? 0
        let modStr = mod == 0 ? "" : (mod > 0 ? " + \(mod)" : " − \(abs(mod))")
        let dcPart = (roll.dc ?? 0) > 0 ? " · DC \(roll.dc ?? 0)" : ""
        let advTag: String = {
            if roll.adv == "adv", let drop = roll.dropped { return " [优·舍\(drop)]" }
            if roll.adv == "dis", let drop = roll.dropped { return " [劣·舍\(drop)]" }
            return ""
        }()
        return HStack(spacing: 8) {
            Image(systemName: "hexagon.fill")
                .font(.caption)
                .foregroundStyle(tint)
            Text("\(roll.label ?? "D20")  \(roll.raw ?? 0)\(advTag)\(modStr) = \(roll.total ?? 0)\(dcPart)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
            if !tier.isEmpty {
                Text(tier)
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(tint, in: Capsule())
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(tint.opacity(0.14), in: Capsule())
    }

    private func statModifierValue(_ statId: String) -> Int {
        guard let sk = d.skills?.first(where: { $0.id == statId }),
              let raw = sk.badge?.replacingOccurrences(of: "+", with: ""),
              let num = Int(raw) else { return 0 }
        return num
    }

    private func statShortLabel(_ statId: String) -> String {
        switch statId {
        case "body": return "体魄"
        case "talk": return "游说"
        case "insight": return "洞察"
        case "stealth": return "潜行"
        case "arcane": return "秘术"
        default: return "命运"
        }
    }

    private func checkProbability(statId: String, dc: Int, adv: String = "normal") -> Int {
        let mod = statModifierValue(statId)
        let needed = max(1, min(20, dc - mod))
        let single = Double(21 - needed) / 20.0
        let finalP: Double = {
            if adv == "adv" { return 1.0 - pow(1.0 - single, 2) }
            if adv == "dis" { return pow(single, 2) }
            return single
        }()
        return max(5, min(95, Int((finalP * 100.0).rounded())))
    }

    private func styledNarration(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        if let regex = try? NSRegularExpression(pattern: "“[^”\\n]+”|「[^」\\n]+」") {
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if let range = Range(match.range, in: text),
                   let attrRange = Range(range, in: result) {
                    result[attrRange].foregroundColor = amberGold
                }
            }
        }
        return result
    }

    // MARK: - Bottom Composer & Armed 3D Dice Banner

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

            if isChat {
                if let oracle = d.oracleEvent, !oracle.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "wand.and.stars")
                            .font(.caption.bold())
                            .foregroundStyle(Color.purple)
                        Text("下回合命运变数：\(oracle)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button {
                            RippleHaptic.light()
                            model.performImmediate("clearOracle")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("取消命运变数")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .rippleTactileRounded(pack: activePack, radius: 16, texOpacity: texIntensity * 0.45, border: Color.purple.opacity(0.45))
                }

                if let rollText = d.detail, !rollText.isEmpty {
                    HStack(spacing: 10) {
                        RippleCheckDie(
                            value: d.armedRoll?.raw ?? d.die ?? 1,
                            tier: d.armedRoll?.tier,
                            rollToken: localSpinToken
                        )
                        .frame(width: 56, height: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已装填检定 · 下次行动生效")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(amberGold)
                            Text(rollText)
                                .font(.footnote.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        Button {
                            RippleHaptic.light()
                            model.performImmediate("clearRoll")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 36, height: 36)
                        }
                        .accessibilityLabel("取消检定")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .rippleTactileRounded(pack: activePack, radius: 20, texOpacity: texIntensity * 0.45)
                }

                if composing {
                    HStack {
                        Spacer()
                        PhoneDismissKeyboardPill(action: dismissKeyboard)
                    }
                    .padding(.horizontal, 4)
                }

                rpgComposerBar
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .phoneComposerDragDismiss(active: composing, onDismiss: dismissKeyboard)
    }

    private var rpgComposerBar: some View {
        let canSend = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.waiting
        return HStack(alignment: .bottom, spacing: 5) {
            // Saylo-style quick Do / Say toggle pill
            Button {
                RippleHaptic.selection()
                style = style == "do" ? "say" : "do"
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: style == "do" ? "bolt.fill" : "bubble.left.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(style == "do" ? "做" : "说")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(style == "do" ? amberGold : Color.cyan)
                .padding(.horizontal, 9)
                .frame(height: 34)
                .background((style == "do" ? amberGold : Color.cyan).opacity(0.14), in: Capsule())
            }
            .buttonStyle(RipplePress())
            .padding(.leading, 4)
            .padding(.bottom, 5)
            .accessibilityLabel("切换行动或说话模式")

            Button {
                RippleHaptic.selection()
                composing = false
                sheet = .roll
            } label: {
                Image(systemName: "dice")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(d.die != nil ? amberGold : Color.secondary)
                    .frame(width: 38, height: 42)
            }
            .buttonStyle(RipplePress())
            .disabled(d.running)
            .accessibilityLabel("打开 3D 掷骰检定盘")

            TextField(style == "do" ? "描写你的行动…" : "说出你的台词…", text: $model.draft, axis: .vertical)
                .font(.body)
                .lineLimit(1...5)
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
                .accessibilityLabel("停止推演")
            } else {
                Button {
                    let trimmed = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    dismissKeyboard()
                    RippleHaptic.light()
                    model.action("send", option: style, text: model.draft)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(canSend ? amberGold : Color.secondary.opacity(0.4))
                        .frame(width: 44, height: 44)
                }
                .disabled(!canSend)
                .accessibilityLabel("提交回合")
                .accessibilityIdentifier("ripple.phone.send")
            }
        }
        .padding(4)
        .rippleSurface(27)
    }

    // MARK: - Sheets (4-Tab D&D Beyond Character Sheet, Tactile Dice Tray, World Builder)

    @ViewBuilder private func sheetContent(_ active: RPGSheet) -> some View {
        NavigationStack {
            switch active {
            case .character:
                characterSheetBody
                    .navigationTitle(d.rpg?.name ?? "角色面板")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完成") { sheet = nil } }
                    }
            case .roll:
                diceRollerSheetBody
                    .navigationTitle("d20 命运检定")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完成") { sheet = nil } }
                    }
            case .world:
                worldBuilderSheetBody
                    .navigationTitle("自建跑团世界")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { sheet = nil } }
                    }
            }
        }
        .presentationDetents(active == .roll ? [.medium, .large] : [.large])
        .presentationDragIndicator(.visible)
    }

    private var characterSheetBody: some View {
        VStack(spacing: 0) {
            PhoneSegmentedBar(
                segments: [
                    .init(.stats, "属性"),
                    .init(.bag, "背包"),
                    .init(.people, "人物"),
                    .init(.saves, "存档")
                ],
                selection: $charTab
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            List {
                switch charTab {
                case .stats:
                    if let rpg = d.rpg {
                        Section("基础档案") {
                            LabeledContent("角色", value: rpg.name ?? "冒险者")
                            if let realm = rpg.realm, !realm.isEmpty { LabeledContent("境界 / 职业", value: realm) }
                            if let root = rpg.root, !root.isEmpty { LabeledContent("特质 / 灵根", value: root) }
                            if let loc = rpg.location, !loc.isEmpty { LabeledContent("当前位置", value: loc) }
                            if let time = rpg.timeLabel, !time.isEmpty { LabeledContent("时间", value: time) }
                        }
                        Section("核心数值") {
                            statMeterRow("生命 HP", rpg.hp ?? 0, rpg.maxHp ?? 100, hpColor(rpg.hp ?? 0, rpg.maxHp ?? 100))
                            statMeterRow(rpg.mpLabel ?? "MP", rpg.mp ?? 0, rpg.maxMp ?? 100, Color(red: 0.25, green: 0.62, blue: 0.96))
                            statMeterRow(rpg.sanLabel ?? "SAN", rpg.san ?? 0, rpg.maxSan ?? 100, Color(red: 0.66, green: 0.46, blue: 0.94))
                            statMeterRow(rpg.expLabel ?? "经验", rpg.exp ?? 0, rpg.maxExp ?? 100, amberGold)
                            LabeledContent(rpg.currencyLabel ?? "金币", value: "\(rpg.gold ?? 0)")
                            if (rpg.maxLifespan ?? 0) > 0 {
                                LabeledContent("寿元", value: "\(rpg.lifespan ?? 0) / \(rpg.maxLifespan ?? 0) 岁")
                            }
                        }
                    } else {
                        let roleRows = d.items.filter { $0.group == "角色" }
                        Section("角色信息") {
                            ForEach(roleRows, id: \.stableId) { r in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(r.name).font(.headline)
                                    if let dt = r.detail { Text(dt).font(.subheadline).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                    let skills = d.items.filter { $0.group == "技能" }
                    if !skills.isEmpty {
                        Section("习得技能与功法") {
                            ForEach(skills, id: \.stableId) { sk in
                                Label(sk.name, systemImage: "sparkle")
                            }
                        }
                    }

                case .bag:
                    let bag = d.items.filter { $0.group == "背包" }
                    if bag.isEmpty {
                        RippleEmptyState("行囊空空如也", systemImage: "backpack", description: "探索世界、完成任务或击败强敌可获得武器、丹药与法器。")
                    } else {
                        Section("随身行囊 · 轻点查看材质与使用（\(bag.count)）") {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                                ForEach(bag, id: \.stableId) { item in
                                    let cleanName = item.name.components(separatedBy: " × ").first ?? item.name
                                    let spec = RippleItemArtSpec.resolve(name: cleanName, detail: item.detail ?? "", rarity: item.meta)
                                    let rTint = rarityColor(item.meta)
                                    Button {
                                        RippleHaptic.selection()
                                        inspectedItem = RPGInspectTarget(item: item)
                                    } label: {
                                        VStack(spacing: 8) {
                                            RippleItemThumbnail(spec: spec, size: 70, rarity: item.meta)
                                            VStack(spacing: 3) {
                                                Text(item.name)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                HStack(spacing: 4) {
                                                    Text(spec.materialTag)
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                    if let badge = item.badge, !badge.isEmpty {
                                                        Text("· \(badge)")
                                                            .font(.caption2.bold())
                                                            .foregroundStyle(rTint)
                                                    }
                                                }
                                                .lineLimit(1)
                                            }
                                        }
                                        .padding(10)
                                        .frame(maxWidth: .infinity)
                                        .rippleTactileRounded(pack: activePack, radius: 16, texOpacity: 0.36, border: rTint.opacity(0.45))
                                    }
                                    .buttonStyle(RipplePress())
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
                            .listRowBackground(Color.clear)
                        }
                    }

                case .people:
                    let quests = d.items.filter { $0.group == "任务" }
                    if !quests.isEmpty {
                        Section("当前任务") {
                            ForEach(quests, id: \.stableId) { q in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(q.name).font(.subheadline.weight(.semibold))
                                        Spacer()
                                        if let st = q.badge, !st.isEmpty {
                                            Text(st)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(amberGold)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(amberGold.opacity(0.14), in: Capsule())
                                        }
                                    }
                                    if let desc = q.detail, !desc.isEmpty {
                                        Text(desc).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    let people = d.items.filter { $0.group == "人物" }
                    if !people.isEmpty {
                        Section("羁绊与人物") {
                            ForEach(people, id: \.stableId) { npc in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(npc.name).font(.subheadline.weight(.semibold))
                                        Spacer()
                                        if let affStr = npc.badge, let aff = Int(affStr) {
                                            Text("好感 \(aff)")
                                                .font(.caption2.bold().monospacedDigit())
                                                .foregroundStyle(Color.pink)
                                        }
                                    }
                                    if let desc = npc.detail, !desc.isEmpty {
                                        Text(desc).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    if quests.isEmpty && people.isEmpty {
                        RippleEmptyState("尚无任务与羁绊记录", systemImage: "person.2")
                    }

                case .saves:
                    Section {
                        Button {
                            sheet = nil
                            model.action("save")
                        } label: {
                            Label("保存当前章节快照", systemImage: "square.and.arrow.down.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        .disabled(d.running)
                    }
                    let saves = d.items.filter { $0.group == "存档" }
                    if !saves.isEmpty {
                        Section("从快照另开分支（保留原进度）") {
                            ForEach(saves, id: \.stableId) { slot in
                                Button {
                                    sheet = nil
                                    model.action("restore", key: slot.id ?? "")
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(slot.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text([slot.detail, slot.meta].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("读档").font(.caption.weight(.semibold)).foregroundStyle(amberGold)
                                    }
                                }
                                .disabled(d.running)
                            }
                        }
                    }
                    let chronicle = d.items.filter { $0.group == "纪事" }
                    if !chronicle.isEmpty {
                        Section("大事记（防遗忘记忆）") {
                            ForEach(chronicle, id: \.stableId) { item in
                                Text(item.name).font(.footnote)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func statMeterRow(_ title: String, _ cur: Int, _ maxVal: Int, _ tint: Color) -> some View {
        let ratio = max(0, min(1, Double(cur) / Double(max(1, maxVal))))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                Text("\(cur) / \(maxVal)").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule().fill(tint).frame(width: max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 2)
    }

    private func rarityColor(_ rarity: String?) -> Color {
        switch rarity {
        case "legendary": return Color(red: 0.96, green: 0.72, blue: 0.22)
        case "epic": return Color(red: 0.72, green: 0.44, blue: 0.96)
        case "rare": return Color(red: 0.30, green: 0.62, blue: 0.98)
        default: return Color.secondary
        }
    }

    private var diceRollerSheetBody: some View {
        let hasRoll = d.armedRoll != nil
        let prob = checkProbability(statId: checkStat, dc: checkDc, adv: rollAdv)
        return ScrollView {
            VStack(spacing: 16) {
                // Live 3D Dice Tray lined with Velvet Felt / active pack texture
                VStack(spacing: 10) {
                    RippleCheckDie(
                        value: d.armedRoll?.raw ?? 1,
                        tier: d.armedRoll?.tier,
                        isIdle: !hasRoll,
                        rollToken: localSpinToken
                    )
                    .frame(width: 104, height: 104)

                    if let roll = d.armedRoll {
                        diceResultPill(roll)
                    } else if checkStat == "free" {
                        Text("纯命运 d20 检定 · 点击下方真随机投掷")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.84))
                    } else {
                        Text("当前预估成功率 \(prob)% · 点击掷出真随机 d20")
                            .font(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.88))
                    }

                    if let history = d.rollHistory, !history.isEmpty {
                        HStack(spacing: 6) {
                            Text("近期骰运")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                            ForEach(Array(history.prefix(7).enumerated()), id: \.offset) { _, h in
                                let raw = h.raw ?? 0
                                let c: Color = raw == 20 ? amberGold : (raw == 1 ? .red : .white.opacity(0.88))
                                Text("\(raw)")
                                    .font(.caption2.bold().monospacedDigit())
                                    .foregroundStyle(c)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.black.opacity(0.32), in: Capsule())
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .background {
                    ZStack {
                        Image("TexVelvetFelt").resizable(resizingMode: .tile)
                        RadialGradient(
                            colors: [.clear, .black.opacity(0.48)],
                            center: .center,
                            startRadius: 30,
                            endRadius: 210
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(amberGold.opacity(0.45), lineWidth: 1.4)
                    )
                }

                // BG3 / D&D 5e Advantage / Normal / Disadvantage toggle
                VStack(alignment: .leading, spacing: 8) {
                    Text("投掷模式（D&D 5e / 博德之门规则）")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    PhoneSegmentedBar(
                        segments: [
                            .init("dis", "劣势 (取低)"),
                            .init("normal", "普通 1d20"),
                            .init("adv", "优势 (取高)")
                        ],
                        selection: $rollAdv
                    )
                }

                // DC Difficulty Selector
                VStack(alignment: .leading, spacing: 8) {
                    Text("检定难度（DC）")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    PhoneSegmentedBar(
                        segments: [
                            .init(10, "简单 10"),
                            .init(12, "普通 12"),
                            .init(15, "困难 15"),
                            .init(18, "极难 18")
                        ],
                        selection: $checkDc
                    )
                    .disabled(checkStat == "free")
                    .opacity(checkStat == "free" ? 0.45 : 1)
                }

                // 2x3 Skill Check Cards with pre-calculated modifiers & probability %
                VStack(alignment: .leading, spacing: 8) {
                    Text("检定属性与当前加值")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(d.skills ?? [], id: \.stableId) { sk in
                            let sid = sk.id ?? "free"
                            let selected = sid == checkStat
                            let pct = checkProbability(statId: sid, dc: checkDc, adv: rollAdv)
                            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
                            Button {
                                RippleHaptic.selection()
                                checkStat = sid
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(sk.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if let mod = sk.badge, !mod.isEmpty {
                                            Text(sid == "free" ? "随机" : "\(mod) · \(pct)%")
                                                .font(.caption2.bold().monospacedDigit())
                                                .foregroundStyle(selected ? .black : amberGold)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(selected ? amberGold : amberGold.opacity(0.15), in: Capsule())
                                        }
                                    }
                                    if let desc = sk.detail, !desc.isEmpty {
                                        Text(desc)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    selected ? amberGold.opacity(scheme == .dark ? 0.16 : 0.12) : Color.primary.opacity(scheme == .dark ? 0.07 : 0.045),
                                    in: shape
                                )
                                .overlay(shape.strokeBorder(selected ? amberGold : Color.clear, lineWidth: 1.2))
                            }
                            .buttonStyle(RipplePress())
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        localSpinToken += 1
                        model.action("roll", key: checkStat, option: "\(checkDc):\(rollAdv)")
                    } label: {
                        Label(hasRoll ? "再掷一次 d20" : "掷出 d20 检定", systemImage: "dice.fill")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(amberGold, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(RipplePress())
                    .disabled(d.running || model.waiting)

                    Button {
                        RippleHaptic.medium()
                        model.action("oracle")
                    } label: {
                        Image(systemName: "wand.and.stars")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.purple)
                            .frame(width: 54, height: 50)
                            .background(Color.purple.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(RipplePress())
                    .disabled(d.running || model.waiting)
                    .accessibilityLabel("掷命运奇遇变数")
                }
            }
            .padding(18)
        }
    }

    private var worldBuilderSheetBody: some View {
        Form {
            Section("世界设定") {
                TextField("描述你想玩的世界观、时代背景与核心冲突…", text: $idea, axis: .vertical)
                    .lineLimit(3...7)
                TextField("主角名字（选填）", text: $heroName)
            }
            if let inspirations = d.choices, !inspirations.isEmpty {
                Section("一键套用题材灵感") {
                    ForEach(inspirations, id: \.self) { sample in
                        Button {
                            RippleHaptic.selection()
                            idea = sample
                        } label: {
                            HStack {
                                Text(sample).font(.subheadline).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "plus.circle").foregroundStyle(amberGold)
                            }
                        }
                    }
                }
            }
            Section {
                Button {
                    let trimmed = idea.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    sheet = nil
                    model.action("create", key: "custom", option: heroName, text: trimmed)
                } label: {
                    Text("生成并进入世界")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .disabled(idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.waiting)
            }
        }
    }
}
