import PhotosUI
import SwiftUI
import UIKit

// MARK: - Curated Material Packs (Shared by RPG & Tavern)
// Texture tiles & painted loot art live in Assets.xcassets so every view renders
// instantly offline with zero network stalls. Secondary vector & colorized D&D icons
// are adapted from game-icons.net / Gwillewyn/dnd-item-icons-by-gwill (CC BY 3.0).

enum RippleMaterialPack: String, CaseIterable, Identifiable {
    case auto
    case oakTavern
    case washiParchment
    case agedLeather
    case obsidianSlate
    case velvetFelt
    case riceSilk

    static let rpgStorageKey = "ripple.rpg.materialPack"
    static let tavernStorageKey = "ripple.tavern.materialPack"
    static let rpgTexIntensityKey = "ripple.rpg.texIntensity"
    static let tavernTexIntensityKey = "ripple.tavern.texIntensity"
    static let rpgSceneOpacityKey = "ripple.rpg.sceneOpacity"
    static let tavernSceneOpacityKey = "ripple.tavern.sceneOpacity"
    static let rpgSerifKey = "ripple.rpg.serif"
    static let tavernHintsKey = "ripple.tavern.replyHints"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "随剧本"
        case .oakTavern: return "橡木酒馆"
        case .washiParchment: return "古卷宣纸"
        case .agedLeather: return "皮革手账"
        case .obsidianSlate: return "曜石地牢"
        case .velvetFelt: return "翠绒桌呢"
        case .riceSilk: return "云锦暗绸"
        }
    }

    var subtitle: String {
        switch self {
        case .auto: return "按世界题材自动匹配"
        case .oakTavern: return "老橡木纹 · 暖烛黄铜"
        case .washiParchment: return "宣纸纤维 · 古墨鎏金"
        case .agedLeather: return "暗咖牛皮 · 铜扣暖光"
        case .obsidianSlate: return "板岩矿脉 · 银青冷月"
        case .velvetFelt: return "绿绒桌呢 · 典藏骰盘"
        case .riceSilk: return "云纹织锦 · 仙侠清韵"
        }
    }

    var textureAsset: String? {
        switch self {
        case .auto: return nil
        case .oakTavern: return "TexOakWood"
        case .washiParchment: return "TexWashiParchment"
        case .agedLeather: return "TexAgedLeather"
        case .obsidianSlate: return "TexObsidianSlate"
        case .velvetFelt: return "TexVelvetFelt"
        case .riceSilk: return "TexRiceSilk"
        }
    }

    var accentColor: Color {
        switch self {
        case .auto, .oakTavern: return Color(red: 0.94, green: 0.69, blue: 0.31)
        case .washiParchment: return Color(red: 0.88, green: 0.62, blue: 0.18)
        case .agedLeather: return Color(red: 0.92, green: 0.64, blue: 0.34)
        case .obsidianSlate: return Color(red: 0.48, green: 0.80, blue: 0.92)
        case .velvetFelt: return Color(red: 0.93, green: 0.78, blue: 0.36)
        case .riceSilk: return Color(red: 0.84, green: 0.75, blue: 0.48)
        }
    }

    var rimTint: Color {
        accentColor.opacity(0.32)
    }

    var glowColors: [Color] {
        switch self {
        case .auto, .oakTavern:
            return [Color(red: 0.96, green: 0.56, blue: 0.18).opacity(0.24), Color(red: 0.44, green: 0.24, blue: 0.10).opacity(0.14)]
        case .washiParchment:
            return [Color(red: 0.92, green: 0.76, blue: 0.44).opacity(0.22), Color(red: 0.54, green: 0.36, blue: 0.14).opacity(0.12)]
        case .agedLeather:
            return [Color(red: 0.86, green: 0.48, blue: 0.20).opacity(0.22), Color(red: 0.36, green: 0.16, blue: 0.12).opacity(0.16)]
        case .obsidianSlate:
            return [Color(red: 0.36, green: 0.68, blue: 0.88).opacity(0.22), Color(red: 0.20, green: 0.32, blue: 0.46).opacity(0.16)]
        case .velvetFelt:
            return [Color(red: 0.20, green: 0.66, blue: 0.44).opacity(0.24), Color(red: 0.90, green: 0.74, blue: 0.30).opacity(0.14)]
        case .riceSilk:
            return [Color(red: 0.46, green: 0.70, blue: 0.64).opacity(0.20), Color(red: 0.86, green: 0.74, blue: 0.42).opacity(0.14)]
        }
    }

    /// Resolve `.auto` into a concrete tactile pack based on the RPG scene title/art or Tavern default.
    func resolved(forSceneHint hint: String?, isTavern: Bool) -> RippleMaterialPack {
        guard self == .auto else { return self }
        if isTavern { return .oakTavern }
        let s = (hint ?? "").lowercased()
        if s.contains("xiuxian") || s.contains("修仙") || s.contains("青云") || s.contains("仙") {
            return .riceSilk
        }
        if s.contains("dnd") || s.contains("地下城") || s.contains("灰烬") || s.contains("羊皮") {
            return .washiParchment
        }
        if s.contains("infinite") || s.contains("无限") || s.contains("列车") || s.contains("cyber") || s.contains("赛博") {
            return .obsidianSlate
        }
        if s.contains("mystery") || s.contains("山庄") || s.contains("悬疑") || s.contains("迷局") {
            return .agedLeather
        }
        return .velvetFelt
    }

    static func sceneAssetName(forHint hint: String?, isTavern: Bool) -> String {
        let s = (hint ?? "").lowercased()
        if s.contains("xiuxian") || s.contains("修仙") || s.contains("青云") || s.contains("仙") {
            return "SceneXiuxian"
        }
        if s.contains("infinite") || s.contains("无限") || s.contains("列车") || s.contains("规则") {
            return "SceneInfinite"
        }
        if s.contains("cyber") || s.contains("赛博") || s.contains("2099") || s.contains("星际") {
            return "SceneCyberpunk"
        }
        if s.contains("mystery") || s.contains("山庄") || s.contains("悬疑") || s.contains("侦探") {
            return "SceneMystery"
        }
        if s.contains("dnd") || s.contains("地下城") || s.contains("灰烬") {
            return "SceneDnd"
        }
        return isTavern ? "SceneTavern" : "SceneDnd"
    }
}

// MARK: - Full-Bleed Layered Stage Backdrop

struct RippleMaterialStageBackdrop: View {
    let pack: RippleMaterialPack
    let sceneHint: String?
    let remoteArtPath: String?
    let origin: String?
    var isTavern: Bool = false
    var texIntensity: Double = 0.42
    var sceneOpacity: Double = 0.34
    var customBackdropData: Data? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let concrete = pack.resolved(forSceneHint: sceneHint, isTavern: isTavern)
        let localScene = RippleMaterialPack.sceneAssetName(forHint: sceneHint, isTavern: isTavern)

        ZStack {
            RippleInk.canvas

            if !reduceTransparency {
                // Layer 1: Illustrated scene backdrop (custom photo > bundled scene / character portrait)
                if sceneOpacity > 0.02 {
                    Group {
                        if let customBackdropData, let ui = UIImage(data: customBackdropData) {
                            Image(uiImage: ui)
                                .resizable()
                                .scaledToFill()
                        } else if let remoteArtPath,
                                  (remoteArtPath.hasPrefix("data:image/") || remoteArtPath.hasPrefix("/tavern/")) {
                            RipplePhoneArtwork(path: remoteArtPath, origin: origin, name: sceneHint ?? "", maxPixel: 520)
                        } else {
                            Image(localScene)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    .blur(radius: isTavern ? 18 : 10)
                    .opacity(scheme == .dark ? sceneOpacity : sceneOpacity * 0.42)
                    .scaleEffect(1.06)
                }

                // Layer 2: Tiled real physical surface texture (oak wood, leather, parchment, slate, felt, silk)
                if let texName = concrete.textureAsset, texIntensity > 0.01 {
                    Image(texName)
                        .resizable(resizingMode: .tile)
                        .opacity(scheme == .dark ? min(0.72, texIntensity * 0.78) : min(0.45, texIntensity * 0.48))
                        .blendMode(concrete == .washiParchment ? (scheme == .dark ? .multiply : .multiply) : .overlay)
                        .compositingGroup()
                }

                // Layer 3: Warm candlelit / moonlight atmospheric glows
                RadialGradient(
                    colors: [concrete.glowColors[0], .clear],
                    center: .topLeading,
                    startRadius: 12,
                    endRadius: 360
                )
                RadialGradient(
                    colors: [concrete.glowColors[1], .clear],
                    center: .bottomTrailing,
                    startRadius: 20,
                    endRadius: 380
                )

                // Layer 4: Readability veil so body text always stays razor-crisp
                LinearGradient(
                    stops: [
                        .init(color: RippleInk.canvas.opacity(scheme == .dark ? 0.50 : 0.76), location: 0),
                        .init(color: RippleInk.canvas.opacity(scheme == .dark ? 0.62 : 0.80), location: 0.45),
                        .init(color: RippleInk.canvas.opacity(scheme == .dark ? 0.82 : 0.90), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - Tactile Textured Card Surface

private struct RippleTactileCardModifier<S: InsettableShape>: ViewModifier {
    let pack: RippleMaterialPack
    let shape: S
    let texOpacity: Double
    let accentBorder: Color?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let baseFill = scheme == .dark ? Color(white: 0.105).opacity(0.84) : Color(white: 0.97).opacity(0.90)
        let border = accentBorder ?? pack.rimTint
        content
            .background {
                ZStack {
                    shape.fill(reduceTransparency ? RippleInk.summaryFill : baseFill)
                    if !reduceTransparency, let texName = pack.textureAsset, texOpacity > 0.01 {
                        Image(texName)
                            .resizable(resizingMode: .tile)
                            .opacity(scheme == .dark ? texOpacity : texOpacity * 0.45)
                            .blendMode(pack == .washiParchment ? .multiply : .softLight)
                            .clipShape(shape)
                    }
                    // Subtle metallic top-edge catchlight
                    shape.fill(
                        LinearGradient(
                            colors: [.white.opacity(scheme == .dark ? 0.065 : 0.35), .clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
                .compositingGroup()
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            border,
                            border.opacity(0.28),
                            Color.primary.opacity(scheme == .dark ? 0.10 : 0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
                .allowsHitTesting(false)
            )
    }
}

extension View {
    func rippleTactileCard<S: InsettableShape>(
        pack: RippleMaterialPack,
        in shape: S,
        texOpacity: Double = 0.28,
        border: Color? = nil
    ) -> some View {
        modifier(RippleTactileCardModifier(pack: pack, shape: shape, texOpacity: texOpacity, accentBorder: border))
    }

    func rippleTactileRounded(
        pack: RippleMaterialPack,
        radius: CGFloat = 18,
        texOpacity: Double = 0.28,
        border: Color? = nil
    ) -> some View {
        rippleTactileCard(
            pack: pack,
            in: RoundedRectangle(cornerRadius: radius, style: .continuous),
            texOpacity: texOpacity,
            border: border
        )
    }
}

// MARK: - RPG Item & Equipment Material Artwork System

struct RippleItemArtSpec {
    let assetName: String?       // Painted JPG or colorized Gwill PNG
    let svgTemplateName: String? // Monochrome CC-BY game-icons template SVG
    let fallbackSymbol: String
    let materialTag: String
    let isPaintedFullBleed: Bool
    let tint: Color

    static func resolve(name: String, detail: String = "", rarity: String? = nil) -> RippleItemArtSpec {
        let hay = (name + " " + detail).lowercased()
        let baseTint: Color = {
            switch rarity {
            case "legendary": return Color(red: 0.96, green: 0.72, blue: 0.22)
            case "epic": return Color(red: 0.74, green: 0.48, blue: 0.98)
            case "rare": return Color(red: 0.34, green: 0.68, blue: 0.98)
            default: return Color(red: 0.78, green: 0.74, blue: 0.66)
            }
        }()

        // 8 painted BG3-style full-bleed RPG loot icons
        if hay.matchesAny(["丹", "丸", "膏", "散", "培元", "筑基丹", "聚气丹", "pill", "elixir"]) {
            return .init(assetName: "ItemPill", svgTemplateName: nil, fallbackSymbol: "pills.fill", materialTag: "灵瓷丹丸", isPaintedFullBleed: true, tint: baseTint)
        }
        if hay.matchesAny(["药水", "药剂", "针剂", "酒", "茶", "液", "瓶", "potion", "vial", "flask"]) {
            return .init(assetName: "ItemPotion", svgTemplateName: nil, fallbackSymbol: "flask.fill", materialTag: "琉璃药瓶", isPaintedFullBleed: true, tint: baseTint)
        }
        if hay.matchesAny(["剑", "刀", "刃", "匕", "戟", "矛", "枪尖", "法器", "sword", "blade", "dagger"]) {
            return .init(assetName: "ItemSword", svgTemplateName: nil, fallbackSymbol: "scissors", materialTag: "百炼精钢", isPaintedFullBleed: true, tint: baseTint)
        }
        if hay.matchesAny(["玉牌", "玉佩", "令牌", "玉", "翡翠", "jade", "talisman", "token"]) {
            return .init(assetName: "ItemJade", svgTemplateName: nil, fallbackSymbol: "seal.fill", materialTag: "翠玉雕琢", isPaintedFullBleed: true, tint: baseTint)
        }
        if hay.matchesAny(["盾", "甲", "袍", "衣", "护腕", "护甲", "绷带", "shield", "armor"]) {
            return .init(assetName: "ItemShield", svgTemplateName: nil, fallbackSymbol: "shield.fill", materialTag: "锻铁覆革", isPaintedFullBleed: true, tint: baseTint)
        }
        if hay.matchesAny(["灵石", "晶", "珠", "宝石", "矿", "核", "crystal", "gem", "stone"]) {
            return .init(assetName: "ItemCrystal", svgTemplateName: nil, fallbackSymbol: "diamond.fill", materialTag: "灵韵晶石", isPaintedFullBleed: true, tint: baseTint)
        }
        if hay.matchesAny(["卷", "符", "须知", "纸角", "遗嘱", "地图", "契", "信", "令状", "scroll", "map", "paper"]) {
            return .init(assetName: "ItemScroll", svgTemplateName: nil, fallbackSymbol: "scroll.fill", materialTag: "古卷火漆", isPaintedFullBleed: true, tint: baseTint)
        }
        if hay.matchesAny(["书", "诀", "经", "典", "录", "秘籍", "笔记", "档案", "book", "grimoire", "tome"]) {
            return .init(assetName: "ItemBook", svgTemplateName: nil, fallbackSymbol: "book.closed.fill", materialTag: "皮面秘典", isPaintedFullBleed: true, tint: baseTint)
        }

        // 6 real colorized D&D PNG icons (adapted from Gwillewyn/dnd-item-icons-by-gwill, CC BY 3.0)
        if hay.matchesAny(["弓", "箭", "弩", "bow", "arrow"]) {
            return .init(assetName: "ItemBow", svgTemplateName: nil, fallbackSymbol: "arrow.up.right", materialTag: "紫杉精钢", isPaintedFullBleed: false, tint: baseTint)
        }
        if hay.matchesAny(["钥", "锁", "key"]) {
            return .init(assetName: "ItemKey", svgTemplateName: nil, fallbackSymbol: "key.fill", materialTag: "铸铜古钥", isPaintedFullBleed: false, tint: baseTint)
        }
        if hay.matchesAny(["灯", "烛", "火", "手电", "照", "lantern", "torch"]) {
            return .init(assetName: "ItemLantern", svgTemplateName: nil, fallbackSymbol: "flashlight.on.fill", materialTag: "旧铜提灯", isPaintedFullBleed: false, tint: baseTint)
        }
        if hay.matchesAny(["戒", "环", "印戒", "指环", "ring"]) {
            return .init(assetName: "ItemRing", svgTemplateName: nil, fallbackSymbol: "circle.circle.fill", materialTag: "鎏金镶宝", isPaintedFullBleed: false, tint: baseTint)
        }
        if hay.matchesAny(["镜", "线索", "照片", "证物", "放大", "clue", "photo"]) {
            return .init(assetName: "ItemClue", svgTemplateName: nil, fallbackSymbol: "magnifyingglass", materialTag: "黄铜透镜", isPaintedFullBleed: false, tint: baseTint)
        }
        if hay.matchesAny(["币", "金", "银", "钱", "筹码", "袋", "coin", "gold", "pouch"]) {
            return .init(assetName: "ItemCoins", svgTemplateName: nil, fallbackSymbol: "bitcoinsign.circle.fill", materialTag: "革囊金铢", isPaintedFullBleed: false, tint: baseTint)
        }

        // Secondary CC-BY game-icons vector emblems over textured metal tiles
        if hay.matchesAny(["芯", "解码", "黑客", "终端", "模块", "义体", "数据", "chip", "cyber"]) {
            return .init(assetName: nil, svgTemplateName: "RpgIconChip", fallbackSymbol: "cpu.fill", materialTag: "暗钛硅晶", isPaintedFullBleed: false, tint: Color(red: 0.30, green: 0.86, blue: 0.96))
        }
        if hay.matchesAny(["枪", "炮", "弹", "霰", "狙", "gun", "pistol"]) {
            return .init(assetName: nil, svgTemplateName: "RpgIconGun", fallbackSymbol: "scope", materialTag: "烤蓝合金", isPaintedFullBleed: false, tint: baseTint)
        }
        if hay.matchesAny(["冠", "玺", "王", "圣", "crown"]) {
            return .init(assetName: nil, svgTemplateName: "RpgIconCrown", fallbackSymbol: "crown.fill", materialTag: "赤金锻造", isPaintedFullBleed: false, tint: Color(red: 0.96, green: 0.76, blue: 0.24))
        }
        if hay.matchesAny(["罗盘", "指南", "钟", "表", "compass"]) {
            return .init(assetName: nil, svgTemplateName: "RpgIconCompass", fallbackSymbol: "safari.fill", materialTag: "黄铜星盘", isPaintedFullBleed: false, tint: baseTint)
        }
        return .init(assetName: nil, svgTemplateName: "RpgIconChest", fallbackSymbol: "shippingbox.fill", materialTag: "随身物什", isPaintedFullBleed: false, tint: baseTint)
    }
}

private extension String {
    func matchesAny(_ words: [String]) -> Bool {
        words.contains { self.contains($0) }
    }
}

struct RippleItemThumbnail: View {
    let spec: RippleItemArtSpec
    var size: CGFloat = 62
    var rarity: String? = nil

    private var frameColor: Color {
        switch rarity {
        case "legendary": return Color(red: 0.96, green: 0.72, blue: 0.22)
        case "epic": return Color(red: 0.74, green: 0.46, blue: 0.98)
        case "rare": return Color(red: 0.32, green: 0.66, blue: 0.98)
        default: return Color(red: 0.56, green: 0.54, blue: 0.50)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: max(10, size * 0.22), style: .continuous)
        ZStack {
            // Obsidian slate material backing so transparent PNG & vector items share cohesive depth.
            Image("TexObsidianSlate")
                .resizable(resizingMode: .tile)
                .opacity(0.65)
            RadialGradient(
                colors: [frameColor.opacity(0.28), .black.opacity(0.55)],
                center: .center,
                startRadius: 2,
                endRadius: size * 0.72
            )

            if let assetName = spec.assetName {
                if spec.isPaintedFullBleed {
                    Image(assetName)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(assetName)
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.10)
                }
            } else if let svgName = spec.svgTemplateName {
                Image(svgName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white, spec.tint],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .padding(size * 0.19)
                    .shadow(color: spec.tint.opacity(0.45), radius: 4, y: 1)
            } else {
                Image(systemName: spec.fallbackSymbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(spec.tint)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [frameColor.opacity(0.95), frameColor.opacity(0.32), .white.opacity(0.18)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: rarity == "legendary" ? 1.8 : 1.2
            )
        )
        .shadow(color: frameColor.opacity(rarity == "legendary" || rarity == "epic" ? 0.35 : 0.12), radius: 6, y: 2)
    }
}

struct RippleItemInspectSheet: View {
    let item: PhoneItem
    let pack: RippleMaterialPack
    let canUse: Bool
    let onUse: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var rarityColor: Color {
        switch item.meta {
        case "legendary": return Color(red: 0.96, green: 0.72, blue: 0.22)
        case "epic": return Color(red: 0.74, green: 0.46, blue: 0.98)
        case "rare": return Color(red: 0.32, green: 0.66, blue: 0.98)
        default: return Color(red: 0.68, green: 0.66, blue: 0.62)
        }
    }

    var body: some View {
        let cleanName = item.name.components(separatedBy: " × ").first ?? item.name
        let spec = RippleItemArtSpec.resolve(name: cleanName, detail: item.detail ?? "", rarity: item.meta)
        NavigationStack {
            VStack(spacing: 20) {
                RippleItemThumbnail(spec: spec, size: 152, rarity: item.meta)
                    .padding(.top, 12)

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        if let badge = item.badge, !badge.isEmpty {
                            Text(badge)
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(rarityColor, in: Capsule())
                        }
                        Text(spec.materialTag)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(pack.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(pack.accentColor.opacity(0.15), in: Capsule())
                    }
                    Text(item.name)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text(item.detail?.isEmpty == false ? (item.detail ?? "") : "一件随身携带的冒险物什，可在当前剧情情境中使用、出示或交易。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(5)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }

                Spacer()

                if canUse {
                    Button {
                        RippleHaptic.medium()
                        dismiss()
                        onUse(cleanName)
                    } label: {
                        Label("在当前场景中使用", systemImage: "sparkles")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(pack.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(RipplePress())
                    .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RippleMaterialStageBackdrop(
                    pack: pack,
                    sceneHint: cleanName,
                    remoteArtPath: nil,
                    origin: nil,
                    texIntensity: 0.44,
                    sceneOpacity: 0.14
                )
            }
            .navigationTitle("物品详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Material & Dice Studio Sheet (Live Preview + Texture Swatches + Custom Photo)

struct RippleMaterialStudioSheet: View {
    let isTavern: Bool
    let sceneHint: String?
    @Binding var packRaw: String
    @Binding var texIntensity: Double
    @Binding var sceneOpacity: Double
    @Binding var useSerif: Bool
    var customBackdrop: Binding<Data?>? = nil
    var showTavernHints: Binding<Bool>? = nil

    @AppStorage(RippleDiceSkin.storageKey) private var diceSkinRaw = RippleDiceSkin.astral.rawValue
    @State private var pickedPhoto: PhotosPickerItem?
    @Environment(\.dismiss) private var dismiss

    private var currentPack: RippleMaterialPack {
        (RippleMaterialPack(rawValue: packRaw) ?? .auto).resolved(forSceneHint: sceneHint, isTavern: isTavern)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("实时质感预览") {
                    ZStack {
                        RippleMaterialStageBackdrop(
                            pack: currentPack,
                            sceneHint: sceneHint,
                            remoteArtPath: nil,
                            origin: nil,
                            isTavern: isTavern,
                            texIntensity: texIntensity,
                            sceneOpacity: sceneOpacity,
                            customBackdropData: customBackdrop?.wrappedValue
                        )
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                RippleItemThumbnail(
                                    spec: .resolve(name: isTavern ? "玉牌" : "青锋铁剑", rarity: "epic"),
                                    size: 44,
                                    rarity: "epic"
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(currentPack.title)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.white)
                                    Text(currentPack.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                                Spacer()
                            }
                            Text(isTavern
                                 ? "“窗外灯火未熄，把茶温好等你回来。”"
                                 : "晨雾掠过药园石阶，怀中玉简微微发烫。")
                                .font(.system(.footnote, design: useSerif ? .serif : .default))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .rippleTactileRounded(pack: currentPack, radius: 12, texOpacity: texIntensity * 0.65)
                        }
                        .padding(14)
                    }
                    .frame(height: 152)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                }

                Section("物理材质包") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(RippleMaterialPack.allCases) { p in
                                let selected = packRaw == p.rawValue
                                Button {
                                    RippleHaptic.selection()
                                    packRaw = p.rawValue
                                } label: {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            if let tex = p.textureAsset {
                                                Image(tex)
                                                    .resizable()
                                                    .scaledToFill()
                                            } else {
                                                LinearGradient(
                                                    colors: [p.accentColor.opacity(0.7), Color(white: 0.14)],
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                )
                                                Image(systemName: "wand.and.stars")
                                                    .font(.title3)
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        .frame(width: 68, height: 68)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(selected ? p.accentColor : Color.primary.opacity(0.14), lineWidth: selected ? 2.4 : 0.8)
                                        )
                                        Text(p.title)
                                            .font(.caption.weight(selected ? .bold : .medium))
                                            .foregroundStyle(selected ? p.accentColor : .primary)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 72)
                                }
                                .buttonStyle(RipplePress())
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }

                Section("肌理与光影微调") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("材质纹理强度")
                            Spacer()
                            Text("\(Int((texIntensity * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $texIntensity, in: 0...0.85, step: 0.05)
                            .tint(currentPack.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("场景画作显隐")
                            Spacer()
                            Text("\(Int((sceneOpacity * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $sceneOpacity, in: 0...0.70, step: 0.05)
                            .tint(currentPack.accentColor)
                    }
                    Toggle("衬线书卷字体", isOn: $useSerif)
                    if let showTavernHints {
                        Toggle("显示接话灵感提示（3 条）", isOn: showTavernHints)
                    }
                }

                if !isTavern {
                    Section("3D 物理骰子材质皮肤") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(RippleDiceSkin.allCases) { skin in
                                    let selected = diceSkinRaw == skin.rawValue
                                    Button {
                                        RippleHaptic.selection()
                                        diceSkinRaw = skin.rawValue
                                    } label: {
                                        VStack(spacing: 5) {
                                            Circle()
                                                .fill(LinearGradient(colors: skin.swatchColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                                                .frame(width: 44, height: 44)
                                                .overlay(Circle().strokeBorder(selected ? currentPack.accentColor : .white.opacity(0.22), lineWidth: selected ? 2.5 : 0.8))
                                            Text(skin.title)
                                                .font(.caption2.weight(selected ? .bold : .regular))
                                                .foregroundStyle(selected ? currentPack.accentColor : .secondary)
                                        }
                                        .frame(width: 58)
                                    }
                                    .buttonStyle(RipplePress())
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                if let customBackdrop {
                    Section("自定义底图（相册导入）") {
                        PhotosPicker(selection: $pickedPhoto, matching: .images) {
                            Label("从相册选择专属背景图", systemImage: "photo.on.rectangle.angled")
                        }
                        if customBackdrop.wrappedValue != nil {
                            Button("恢复内置场景画作", role: .destructive) {
                                customBackdrop.wrappedValue = nil
                            }
                        }
                    }
                    .onValueChange(of: pickedPhoto) { item in
                        guard let item else { return }
                        Task {
                            guard let raw = try? await item.loadTransferable(type: Data.self) else { return }
                            let shrunk = await Task.detached(priority: .userInitiated) { () -> Data? in
                                RippleScene.displayImage(raw, maxPixel: 1080)?.jpegData(compressionQuality: 0.78)
                            }.value
                            if let shrunk { customBackdrop.wrappedValue = shrunk }
                        }
                    }
                }

                Section {
                    Text("部分道具图标改编自开源项目 game-icons.net 及 Gwillewyn/dnd-item-icons-by-gwill（CC BY 3.0）。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .navigationTitle("材质与氛围工坊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}
