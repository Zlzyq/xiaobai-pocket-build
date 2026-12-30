import SwiftUI
import UIKit

struct RipplePhoneRoute: Identifiable {
    let id = UUID()
    let kind: String
    let target: String
}

// MARK: - Backward-Compatible Wire Models

struct PhoneItem: Decodable, Equatable, Identifiable {
    var id: String?
    var title, detail, art, url, group: String?
    var badge, meta, snippet: String?
    var toolName, args, description, result, elapsed: String?
    var command, reason: String?
    var busy: Bool?
    var tags: [String]?

    var stableId: String {
        if let id, !id.isEmpty { return id }
        return "\(group ?? ""):\(title ?? ""):\(url ?? ""):\(detail ?? "")"
    }
    var name: String { title ?? "" }

    var link: URL? {
        guard let url, let u = URL(string: url),
              ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
              u.host != nil, u.user == nil, u.password == nil else { return nil }
        return u
    }

    var displayHost: String {
        if let detail, !detail.isEmpty { return detail }
        guard let host = link?.host else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

struct PhoneRollData: Decodable, Equatable {
    var stat, label, tier: String?
    var raw, modifier, total, dc: Int?
}

struct PhoneRPGState: Decodable, Equatable {
    var name, realm, root, location, timeLabel: String?
    var hp, maxHp, mp, maxMp, exp, maxExp, san, maxSan, gold: Int?
    var lifespan, maxLifespan: Int?
    var mpLabel, expLabel, sanLabel, currencyLabel: String?
}

struct PhonePersona: Decodable, Equatable {
    var name, bio: String?
}

struct PhoneCardMeta: Decodable, Equatable {
    var creator: String?
    var tags: [String]?
    var description, personality, scenario: String?
    var loreCount: Int?
    var lore: [PhoneItem]?
}

struct PhoneDirectory: Decodable, Equatable {
    var path: String?
    var crumbs: [PhoneItem]?
    var entries: [PhoneItem]?
}

struct PhoneLine: Decodable, Identifiable, Equatable {
    let id, role, text: String
    var title, detail, reasoning, stage, mode: String?
    var notes, queries, learnings, deltas: [String]?
    var sources, tools, files: [PhoneItem]?
    var roll: PhoneRollData?
    var busy: Bool?
    var version, versions: Int?
}

struct PhonePage: Decodable {
    var page, title, id, subtitle, detail, notice, draft, memory, art, error: String?
    var host, cwd, selectedModelID: String?
    var ready, busy, canStop, hasMore: Bool?
    var die: Int?
    var stats, choices: [String]?
    var lines: [PhoneLine]?
    var rows, approvals, skills, models: [PhoneItem]?
    var rpg: PhoneRPGState?
    var armedRoll: PhoneRollData?
    var persona: PhonePersona?
    var cardMeta: PhoneCardMeta?
    var dir: PhoneDirectory?
    var previewFile: PhoneItem?

    var items: [PhoneItem] { rows ?? [] }
    var messages: [PhoneLine] { lines ?? [] }
    var running: Bool { busy == true }
    var scope: String { (page ?? "") + "/" + (id ?? "") }
}

// MARK: - Reactive Bridge Store

@MainActor final class RipplePhoneStore: ObservableObject {
    @Published var data = PhonePage()
    @Published var draft = ""
    @Published var failure = ""
    @Published var waiting = false
    @Published var jump = 0
    @Published var rollCount = 0

    let route: RipplePhoneRoute
    private let scene: RippleScene
    private var drafts = [String: String]()
    private var limit = 40
    private var serial = 0
    private var ended = false
    private var foreground = true

    init(_ scene: RippleScene, _ route: RipplePhoneRoute) {
        self.scene = scene
        self.route = route
    }

    func appendSuggestion(_ text: String) {
        if !draft.isEmpty, draft.last?.isWhitespace != true { draft.append("\n") }
        draft.append(contentsOf: text)
    }

    func action(_ op: String, key: String = "", option: String = "", text: String = "") {
        guard !ended, !waiting else { return }
        waiting = true
        Task { await run(op, key: key, option: option, text: text) }
    }

    func performImmediate(_ op: String, key: String = "", option: String = "", text: String = "") {
        guard !ended else { return }
        waiting = true
        Task { await run(op, key: key, option: option, text: text) }
    }

    func observe() async {
        waiting = true
        await run("begin", key: route.target)
        while !Task.isCancelled && !ended {
            let live = data.running || data.ready == false
            do { try await Task.sleep(nanoseconds: live ? 160_000_000 : 800_000_000) } catch { return }
            guard foreground, !waiting, data.page != nil else { continue }
            if live || (route.kind == "remote" && data.page == "chat") {
                await run("poll")
            }
        }
    }

    func setActive(_ value: Bool) {
        foreground = value
        if value && data.page == "chat" { action("resume") }
    }

    func close() {
        guard !ended else { return }
        ended = true
        serial += 1
        let payload: [String: Any] = ["op": "close", "owner": route.id.uuidString, "kind": route.kind]
        Task { [scene] in _ = try? await scene.requestPhone(payload) }
    }

    private func run(_ op: String, key: String = "", option: String = "", text: String = "") async {
        serial += 1
        let ticket = serial
        let quiet = op == "poll"
        if !quiet { failure = "" }
        defer { if !quiet && ticket == serial { waiting = false } }

        let nextLimit = op == "more"
            ? limit + 40
            : (["home", "open", "create", "story"].contains(op) ? 40 : limit)

        let request: [String: Any] = [
            "kind": route.kind,
            "owner": route.id.uuidString,
            "op": op,
            "id": data.id ?? "",
            "key": key,
            "option": option,
            "text": text,
            "ticket": UUID().uuidString,
            "limit": nextLimit
        ]

        do {
            let result = try await scene.requestPhone(request)
            guard !result.isEmpty, !ended, serial == ticket else { return }
            let next = try await Task.detached(priority: .userInitiated) {
                try JSONDecoder().decode(PhonePage.self, from: Data(result.utf8))
            }.value
            guard !ended, serial == ticket else { return }
            if let message = next.error {
                failure = message
                RippleHaptic.error()
                return
            }
            guard next.page != nil else { throw URLError(.cannotParseResponse) }

            if (op == "send" || (op == "create" && route.kind == "research")) && draft == text {
                draft = ""
            }
            let changed = next.scope != data.scope
            if changed {
                drafts[data.scope] = draft
                draft = drafts[next.scope] ?? next.draft ?? ""
            } else if data.running && !next.running && draft.isEmpty && next.notice != nil {
                draft = next.draft ?? ""
            }
            limit = nextLimit
            data = next
            if (changed || op == "send") && next.page == "chat" { jump += 1 }
            if op == "roll" {
                rollCount += 1
                let raw = next.armedRoll?.raw ?? next.die ?? 10
                if raw == 20 { RippleHaptic.heavy(); RippleHaptic.success() }
                else if raw == 1 { RippleHaptic.rigid(); RippleHaptic.error() }
                else { RippleHaptic.medium() }
            }
            if ["save", "restore", "import", "persona", "selectModel", "rename", "addWorkspace", "editMsg"].contains(op) {
                RippleHaptic.success()
            }
        } catch is CancellationError {
            // Cancelled intentionally on close or supersede.
        } catch {
            if ticket == serial && !ended && !quiet {
                failure = "连接中断，请刷新并核对记录。操作不会自动重发。"
            }
        }
    }
}

// MARK: - Cached Artwork Loader (ImageIO Downsampled)

private enum PhoneArtCache {
    static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 28 * 1024 * 1024
        return cache
    }()
}

struct RipplePhoneArtwork: View {
    let path: String?
    let origin: String?
    let name: String
    var maxPixel: Int = 720
    @State private var image: UIImage?

    private var seedPalette: [Color] {
        var hash: UInt64 = 14695981039346656037
        for byte in name.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        let palettes: [[Color]] = [
            [Color(red: 0.24, green: 0.34, blue: 0.56), Color(red: 0.14, green: 0.19, blue: 0.32)],
            [Color(red: 0.42, green: 0.28, blue: 0.48), Color(red: 0.20, green: 0.14, blue: 0.26)],
            [Color(red: 0.18, green: 0.42, blue: 0.40), Color(red: 0.10, green: 0.22, blue: 0.24)],
            [Color(red: 0.48, green: 0.34, blue: 0.20), Color(red: 0.24, green: 0.17, blue: 0.11)],
            [Color(red: 0.44, green: 0.24, blue: 0.32), Color(red: 0.22, green: 0.12, blue: 0.18)]
        ]
        return palettes[Int(hash % UInt64(palettes.count))]
    }

    var body: some View {
        // Anchor to Color.clear inside .overlay so scaledToFill artwork can never
        // propose an oversized width/height and stretch parent ZStacks or cards.
        Color.clear
            .overlay {
                ZStack {
                    LinearGradient(colors: seedPalette, startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.82))
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity.animation(.easeOut(duration: 0.2)))
                    } else if let path,
                              (path.hasPrefix("/materials/") || path.hasPrefix("/tavern/")),
                              let origin,
                              let url = URL(string: origin + path),
                              url.scheme == "https" {
                        AsyncImage(url: url) { phase in
                            if let loaded = phase.image {
                                loaded.resizable().scaledToFill()
                            }
                        }
                    }
                }
            }
            .clipped()
            .task(id: path) {
            guard let path, path.hasPrefix("data:image/"), let comma = path.firstIndex(of: ",") else {
                image = nil
                return
            }
            let key = "\(maxPixel):\(path.hashValue):\(path.count)" as NSString
            if let cached = PhoneArtCache.images.object(forKey: key) {
                image = cached
                return
            }
            let pixelLimit = maxPixel
            let rawPayload = String(path[path.index(after: comma)...])
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard let bytes = Data(base64Encoded: rawPayload) else { return nil }
                return RippleScene.displayImage(bytes, maxPixel: pixelLimit) ?? UIImage(data: bytes, scale: 2)
            }.value
            if !Task.isCancelled, let decoded {
                let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
                PhoneArtCache.images.setObject(decoded, forKey: key, cost: cost)
                image = decoded
            }
        }
    }
}

// MARK: - dsh-Go & Apple HIG Shared Visual Primitives

enum PhoneStatusTone {
    case online, running, attention, error, neutral

    var color: Color {
        switch self {
        case .online: return RippleInk.done
        case .running: return RippleInk.accent
        case .attention: return RippleInk.running
        case .error: return Color(uiColor: .systemRed)
        case .neutral: return RippleInk.thought
        }
    }
}

struct PhoneStatusDot: View {
    let tone: PhoneStatusTone
    var pulsing: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            if pulsing && !reduceMotion {
                Circle()
                    .fill(tone.color.opacity(pulse ? 0.08 : 0.36))
                    .frame(width: pulse ? 14 : 8, height: pulse ? 14 : 8)
                    .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: pulse)
            }
            Circle()
                .fill(tone.color)
                .frame(width: 7, height: 7)
        }
        .frame(width: 14, height: 14)
        .onAppear { pulse = pulsing && !reduceMotion }
        .onValueChange(of: pulsing) { pulse = $0 && !reduceMotion }
    }
}

/// 1:1 native SwiftUI port of dsh-Go's `ChatCard` family (20pt continuous radius,
/// tonal hairline on attention/ask cards, 16pt inset header, zero redundant rules).
enum PhoneChatCardTone {
    case neutral, attention, ask

    var accentColor: Color {
        switch self {
        case .neutral: return Color.secondary
        case .attention: return RippleInk.warning
        case .ask: return RippleInk.accent
        }
    }
}

struct PhoneChatCard<Content: View, Trailing: View>: View {
    let icon: String
    let title: String
    var tone: PhoneChatCardTone = .neutral
    var titleMaxLines: Int = 1
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    init(
        icon: String,
        title: String,
        tone: PhoneChatCardTone = .neutral,
        titleMaxLines: Int = 1,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.icon = icon
        self.title = title
        self.tone = tone
        self.titleMaxLines = titleMaxLines
        self.trailing = trailing
        self.content = content
    }

    private var borderStroke: Color {
        switch tone {
        case .neutral: return Color.primary.opacity(scheme == .dark ? 0.11 : 0.08)
        case .attention: return RippleInk.warning.opacity(0.48)
        case .ask: return RippleInk.accent.opacity(0.45)
        }
    }

    private var fillColor: Color {
        switch tone {
        case .neutral:
            return scheme == .dark ? Color(white: 0.115) : Color(white: 0.965)
        case .attention:
            return scheme == .dark
                ? Color(red: 0.15, green: 0.125, blue: 0.095)
                : Color(red: 0.995, green: 0.972, blue: 0.935)
        case .ask:
            return scheme == .dark
                ? Color(red: 0.10, green: 0.125, blue: 0.165)
                : Color(red: 0.945, green: 0.968, blue: 1.0)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: titleMaxLines > 1 ? .top : .center, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tone.accentColor)
                    .frame(width: 20, height: 20)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(titleMaxLines)
                Spacer(minLength: 4)
                trailing()
            }
            .padding(.horizontal, 16)
            .padding(.top, 15)
            .padding(.bottom, 8)

            content()
        }
        .background(fillColor, in: shape)
        .overlay(shape.strokeBorder(borderStroke, lineWidth: tone == .neutral ? 0.7 : 1.0).allowsHitTesting(false))
    }
}

struct PhoneChatCardFooter: View {
    let label: String
    var meta: String? = nil
    var icon: String = "chevron.right"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer(minLength: 4)
                if let meta, !meta.isEmpty {
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(RipplePress())
    }
}

/// Sleek tactile segmented pill matching dsh-Go's `SegmentedPill` & Apple HIG.
struct PhoneSegmentedBar<Selection: Hashable>: View {
    struct Segment: Identifiable {
        let value: Selection
        let title: String
        let icon: String?
        var id: Selection { value }

        init(_ value: Selection, _ title: String, icon: String? = nil) {
            self.value = value
            self.title = title
            self.icon = icon
        }
    }

    let segments: [Segment]
    @Binding var selection: Selection
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pillNS

    var body: some View {
        HStack(spacing: 3) {
            ForEach(segments) { seg in
                let active = selection == seg.value
                Button {
                    guard selection != seg.value else { return }
                    RippleHaptic.selection()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86)) {
                        selection = seg.value
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let icon = seg.icon {
                            Image(systemName: icon)
                                .font(.system(size: 13, weight: active ? .semibold : .regular))
                        }
                        Text(seg.title)
                            .font(.subheadline.weight(active ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .padding(.horizontal, 10)
                    .background {
                        if active {
                            Capsule()
                                .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white)
                                .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.08), radius: 3, y: 1)
                                .matchedGeometryEffect(id: "phone.seg", in: pillNS)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06), in: Capsule())
    }
}

struct PhoneSearchCapsule: View {
    let prompt: String
    @Binding var text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 40)
        .background(Color.primary.opacity(scheme == .dark ? 0.085 : 0.055), in: Capsule())
    }
}

struct PhoneNoticeStrip: View {
    let message: String
    let isError: Bool
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.subheadline)
                .foregroundStyle(isError ? RippleInk.warning : RippleInk.accent)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(3)
            Button("刷新", action: onRefresh)
                .font(.footnote.weight(.semibold))
                .frame(minWidth: 44, minHeight: 36)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .rippleSurface(18)
    }
}

enum PhoneKeyboard {
    /// Reliable global UIKit resignation fallback when SwiftUI @FocusState
    /// or fullScreenCover toolbars keep the software keyboard alive.
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

struct PhoneDismissKeyboardPill: View {
    let action: () -> Void

    var body: some View {
        Button {
            RippleHaptic.light()
            action()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "keyboard.chevron.compact.down")
                    .font(.system(size: 13, weight: .semibold))
                Text("收起")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .frame(minWidth: 44, minHeight: 34)
            .rippleHeaderGlassCapsule(interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(RipplePress())
        .accessibilityLabel("收起键盘")
    }
}

extension View {
    /// Dismisses the keyboard on a deliberate downward swipe over the composer bar,
    /// mirroring iOS Messages and proven SwiftUI chat libraries (e.g. exyte/Chat).
    func phoneComposerDragDismiss(active: Bool, onDismiss: @escaping () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 14, coordinateSpace: .local)
                .onEnded { value in
                    guard active,
                          value.translation.height > 36,
                          abs(value.translation.height) > abs(value.translation.width) else { return }
                    onDismiss()
                }
        )
    }
}

struct PhoneFloatingHeader<Leading: View, Center: View, Trailing: View>: View {
    let onTapBackground: (() -> Void)?
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let center: () -> Center
    @ViewBuilder let trailing: () -> Trailing

    init(
        onTapBackground: (() -> Void)? = nil,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder center: @escaping () -> Center,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.onTapBackground = onTapBackground
        self.leading = leading
        self.center = center
        self.trailing = trailing
    }

    var body: some View {
        RippleGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                leading().layoutPriority(1)
                center().layoutPriority(0)
                Spacer(minLength: 0)
                trailing().layoutPriority(1)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 6)
            .background {
                if let onTapBackground {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onTapBackground)
                }
            }
        }
    }
}

struct PhoneGlassIconButton: View {
    let systemImage: String
    let label: String
    var prominent: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            RippleHaptic.light()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(prominent ? Color.accentColor : Color.primary)
                .frame(width: 44, height: 44)
                .rippleHeaderGlassCircle(interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(RipplePress())
        .accessibilityLabel(label)
    }
}

enum PhoneTimeFormat {
    static func relative(_ rawMs: String?) -> String {
        guard let rawMs, let ms = Double(rawMs), ms > 1_000_000_000 else { return "" }
        let seconds = ms > 10_000_000_000 ? ms / 1000.0 : ms
        let date = Date(timeIntervalSince1970: seconds)
        let diff = Date().timeIntervalSince(date)
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(Int(diff / 60)) 分钟前" }
        if diff < 86400 { return "\(Int(diff / 3600)) 小时前" }
        let cal = Calendar.current
        if cal.isDateInYesterday(date) { return "昨天" }
        let comps = cal.dateComponents([.month, .day], from: date)
        return "\(comps.month ?? 1)/\(comps.day ?? 1)"
    }
}
