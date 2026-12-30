@preconcurrency import Highlightr
import MarkdownUI
import SwiftUI
import UIKit

/// Thread-safe `NSCache` over `raspu/Highlightr` (1,870★, MIT, highlight.js 50+ languages).
/// Code highlighting runs off the main thread after a short settle delay so live streaming
/// stays silky smooth and completed cells hit memory cache in O(1).
final class RippleHighlightStore {
    static let shared = RippleHighlightStore()

    private final class Box: NSObject {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 140
        return c
    }()

    private static let plainLabels: Set<String> = [
        "", "text", "txt", "plain", "plaintext", "log", "output", "代码"
    ]

    static func cacheKey(code: String, language: String?, isDark: Bool) -> String {
        let lang = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(isDark ? "d" : "l")|\(lang)|\(code)"
    }

    func cached(code: String, language: String?, isDark: Bool) -> AttributedString? {
        cache.object(forKey: Self.cacheKey(code: code, language: language, isDark: isDark) as NSString)?.value
    }

    func highlight(code: String, language: String?, isDark: Bool) async -> AttributedString? {
        guard !code.isEmpty, code.utf8.count <= 32_000 else { return nil }
        let normalized = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = normalized.split(whereSeparator: { $0.isWhitespace || $0 == ":" }).first.map { String($0).lowercased() } ?? ""
        if Self.plainLabels.contains(lower) { return nil }

        let key = Self.cacheKey(code: code, language: language, isDark: isDark) as NSString
        if let hit = cache.object(forKey: key) { return hit.value }

        let value: AttributedString? = await Task.detached(priority: .userInitiated) {
            guard let engine = Highlightr(),
                  engine.setTheme(to: isDark ? "atom-one-dark" : "xcode"),
                  let result = engine.highlight(code, as: lower.isEmpty ? nil : lower),
                  result.string == code else { return nil }
            let styled = NSMutableAttributedString(attributedString: result)
            styled.removeAttribute(.font, range: NSRange(location: 0, length: styled.length))
            return AttributedString(styled)
        }.value

        if let value { cache.setObject(Box(value), forKey: key) }
        return value
    }
}

/// Native `CADisplayLink` progressive stream pacer (60/120Hz ProMotion):
/// buffers incoming bursts from the server and reveals characters steadily at ~30Hz
/// commits with subtle punctuation pauses. Even when the server finishes early,
/// any remaining backlog drains smoothly over ~1.4 seconds instead of popping in all at once.
@MainActor
final class RippleStreamPacer: ObservableObject {
    @Published private(set) var displayed: String = ""
    @Published private(set) var isRevealing: Bool = false

    private var target: String = ""
    private var targetCount: Int = 0
    private var shownCount: Int = 0
    private var displayedIndex: String.Index = "".startIndex
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var lastEmit: CFTimeInterval = 0
    private var budget: Double = 0
    private var pauseRemaining: CFTimeInterval = 0
    private var streamEnded: Bool = true
    private var configured: Bool = false

    // Calm reading pace (~58 chars/sec). Catches up smoothly within ~1.4s when backlog grows.
    private static let baseCPS: Double = 58
    private static let emitInterval: CFTimeInterval = 1.0 / 30.0

    deinit {
        displayLink?.invalidate()
    }

    func sync(source: String, streaming: Bool, reduceMotion: Bool) {
        if !configured {
            configured = true
            if streaming && !reduceMotion && !source.isEmpty {
                // Start fresh live messages smoothly from empty rather than slamming frame 0.
                target = source
                targetCount = source.count
                shownCount = 0
                displayed = ""
                displayedIndex = target.startIndex
                streamEnded = false
                isRevealing = true
                startLink()
            } else {
                showImmediately(source, streaming: streaming)
            }
            return
        }

        if reduceMotion {
            showImmediately(source, streaming: streaming)
            return
        }

        if streaming {
            streamEnded = false
            if source == target { return }
            if source.hasPrefix(target) {
                let newCount = source.count
                target = source
                targetCount = newCount
                displayedIndex = target.index(target.startIndex, offsetBy: min(shownCount, targetCount), limitedBy: target.endIndex) ?? target.endIndex
            } else {
                // Server rewrote prefix (e.g. content_reset or reconnect).
                target = source
                targetCount = source.count
                let common = min(shownCount, targetCount)
                let idx = target.index(target.startIndex, offsetBy: common, limitedBy: target.endIndex) ?? target.endIndex
                shownCount = common
                displayed = String(target[..<idx])
                displayedIndex = idx
            }
            if shownCount < targetCount {
                isRevealing = true
                startLink()
            }
            return
        }

        // Non-streaming transition: if we were actively revealing, keep draining smoothly.
        if isRevealing || !streamEnded {
            streamEnded = true
            if source.hasPrefix(target) {
                let newCount = source.count
                if newCount > targetCount {
                    target = source
                    targetCount = newCount
                    displayedIndex = target.index(target.startIndex, offsetBy: min(shownCount, targetCount), limitedBy: target.endIndex) ?? target.endIndex
                }
            } else {
                showImmediately(source, streaming: false)
                return
            }
            if shownCount < targetCount {
                startLink()
            } else {
                finish()
            }
        } else if source != displayed {
            showImmediately(source, streaming: false)
        }
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func showImmediately(_ text: String, streaming: Bool) {
        stop()
        target = text
        targetCount = text.count
        shownCount = targetCount
        displayedIndex = target.endIndex
        displayed = text
        streamEnded = !streaming
        isRevealing = false
        budget = 0
        pauseRemaining = 0
    }

    private func finish() {
        stop()
        if displayed != target {
            displayed = target
        }
        shownCount = targetCount
        displayedIndex = target.endIndex
        isRevealing = false
        budget = 0
        pauseRemaining = 0
    }

    private func startLink() {
        guard displayLink == nil else { return }
        let now = CACurrentMediaTime()
        lastTick = now
        lastEmit = now - Self.emitInterval
        let proxy = DisplayLinkProxy { [weak self] link in
            self?.step(link)
        }
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        if #available(iOS 15.0, *) {
            let maxFPS = Float(UIScreen.main.maximumFramesPerSecond)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: maxFPS, preferred: max(60, min(maxFPS, 120)))
        }
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = min(0.05, max(0, now - lastTick))
        lastTick = now

        let backlog = targetCount - shownCount
        guard backlog > 0 else {
            finish()
            return
        }

        if pauseRemaining > 0 {
            pauseRemaining -= dt
            return
        }

        // Smoothly accelerate when backlog grows so even a huge finished response drains in ~1.4s.
        let targetDuration = streamEnded ? 1.4 : 2.2
        let rate = max(Self.baseCPS, Double(backlog) / targetDuration)
        budget += dt * rate

        guard now - lastEmit >= Self.emitInterval || backlog <= 2 else { return }
        let advance = min(backlog, Int(floor(budget)))
        guard advance > 0 else { return }
        budget -= Double(advance)

        let nextIndex = target.index(displayedIndex, offsetBy: advance)
        let chunk = target[displayedIndex..<nextIndex]
        displayedIndex = nextIndex
        shownCount += advance
        displayed = String(target[..<nextIndex])
        lastEmit = now

        // Subtle reading pause at sentence or clause punctuation when not far behind.
        if backlog < 140, let last = chunk.last {
            switch last {
            case "。", "！", "？", "!", "?", "；", ";", "\n":
                pauseRemaining = 0.08
            case "，", ",", "、":
                pauseRemaining = 0.03
            default:
                break
            }
        }

        if shownCount >= targetCount {
            finish()
        }
    }

    private final class DisplayLinkProxy: NSObject {
        private let handler: (CADisplayLink) -> Void
        init(_ handler: @escaping (CADisplayLink) -> Void) { self.handler = handler }
        @objc func tick(_ link: CADisplayLink) { handler(link) }
    }
}

/// Industry-standard Markdown renderer built exclusively on ≥1,000★ MIT packages:
/// - `gonzalezreal/swift-markdown-ui` 2.4.1 (3,950★, Apple `cmark-gfm` + GFM extensions)
/// - `raspu/Highlightr` 2.3.0 (1,870★, highlight.js 50+ languages)
/// Paired with Apple's native `CADisplayLink` `RippleStreamPacer` for silky progressive output
/// and block-level freezing so already-finished paragraphs never re-parse during streaming.
struct RippleMarkdown: View, Equatable {
    let source: String
    let streaming: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var pacer = RippleStreamPacer()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.streaming == rhs.streaming && lhs.source == rhs.source
    }

    var body: some View {
        let isLive = streaming || pacer.isRevealing
        let shown = (streaming || pacer.isRevealing) ? pacer.displayed : source
        let isDark = colorScheme == .dark

        VStack(alignment: .leading, spacing: 10) {
            if isLive {
                let blocks = Self.splitLiveBlocks(shown)
                ForEach(blocks.indices, id: \.self) { index in
                    let block = blocks[index]
                    MarkdownBlockView(
                        text: block.text,
                        streaming: block.isTail,
                        isDark: isDark
                    )
                    .equatable()
                }
            } else if !shown.isEmpty {
                MarkdownBlockView(text: shown, streaming: false, isDark: isDark)
                    .equatable()
            }

            if isLive && !UIAccessibility.isVoiceOverRunning {
                StreamingCaretView(reduceMotion: reduceMotion)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(RippleInk.accent)
        .onAppear {
            pacer.sync(source: source, streaming: streaming, reduceMotion: reduceMotion)
        }
        .onValueChange(of: source) { next in
            pacer.sync(source: next, streaming: streaming, reduceMotion: reduceMotion)
        }
        .onValueChange(of: streaming) { next in
            pacer.sync(source: source, streaming: next, reduceMotion: reduceMotion)
        }
        .onDisappear {
            pacer.stop()
        }
    }

    private struct LiveBlock {
        let text: String
        let isTail: Bool
    }

    /// Freezes completed top-level blocks outside fenced code blocks so only the active
    /// tail re-parses as `RippleStreamPacer` advances.
    private static func splitLiveBlocks(_ text: String) -> [LiveBlock] {
        guard !text.isEmpty else { return [] }
        let lines = text.components(separatedBy: "\n")
        var blocks: [LiveBlock] = []
        var current: [String] = []
        var fenceMarker: String? = nil

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fenceMarker {
                current.append(line)
                if trimmed.hasPrefix(open) { fenceMarker = nil }
                continue
            }
            if trimmed.hasPrefix("```") {
                fenceMarker = "```"
                current.append(line)
                continue
            }
            if trimmed.hasPrefix("~~~") {
                fenceMarker = "~~~"
                current.append(line)
                continue
            }
            if trimmed.isEmpty && !current.isEmpty {
                blocks.append(LiveBlock(text: current.joined(separator: "\n"), isTail: false))
                current.removeAll(keepingCapacity: true)
                continue
            }
            current.append(line)
        }

        if !current.isEmpty {
            var tail = current.joined(separator: "\n")
            if let open = fenceMarker {
                tail += "\n\(open)"
            }
            blocks.append(LiveBlock(text: tail, isTail: true))
        }
        return blocks
    }
}

private struct MarkdownBlockView: View, Equatable {
    let text: String
    let streaming: Bool
    let isDark: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.streaming == rhs.streaming && lhs.isDark == rhs.isDark
    }

    var body: some View {
        Markdown(text)
            .markdownTheme(rippleTheme)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rippleTheme: MarkdownUI.Theme {
        MarkdownUI.Theme()
            .text {
                ForegroundColor(RippleInk.text)
            }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.86))
                ForegroundColor(RippleInk.text)
                BackgroundColor(Color.primary.opacity(isDark ? 0.14 : 0.08))
            }
            .link {
                ForegroundColor(RippleInk.accent)
            }
            .strong {
                FontWeight(.semibold)
            }
            .strikethrough {
                StrikethroughStyle(.single)
            }
            .heading1 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.16))
                    .markdownTextStyle {
                        FontWeight(.bold)
                        FontSize(.em(1.42))
                    }
                    .markdownMargin(top: 10, bottom: 6)
                    .accessibilityAddTraits(.isHeader)
            }
            .heading2 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.16))
                    .markdownTextStyle {
                        FontWeight(.bold)
                        FontSize(.em(1.24))
                    }
                    .markdownMargin(top: 10, bottom: 6)
                    .accessibilityAddTraits(.isHeader)
            }
            .heading3 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.18))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.08))
                    }
                    .markdownMargin(top: 6, bottom: 4)
                    .accessibilityAddTraits(.isHeader)
            }
            .heading4 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.18))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.0))
                    }
                    .markdownMargin(top: 4, bottom: 2)
                    .accessibilityAddTraits(.isHeader)
            }
            .heading5 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.18))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(0.94))
                    }
                    .markdownMargin(top: 4, bottom: 2)
                    .accessibilityAddTraits(.isHeader)
            }
            .heading6 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.18))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(0.88))
                        ForegroundColor(.secondary)
                    }
                    .markdownMargin(top: 4, bottom: 2)
                    .accessibilityAddTraits(.isHeader)
            }
            .paragraph { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.28))
                    .markdownMargin(top: 0, bottom: 8)
            }
            .blockquote { configuration in
                HStack(spacing: 0) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 3)
                    configuration.label
                        .markdownTextStyle {
                            ForegroundColor(.secondary)
                        }
                        .padding(.leading, 12)
                }
                .fixedSize(horizontal: false, vertical: true)
                .markdownMargin(top: 4, bottom: 8)
            }
            .codeBlock { configuration in
                RippleCodeBlockView(
                    language: configuration.language,
                    content: configuration.content,
                    streaming: streaming
                )
                .markdownMargin(top: 4, bottom: 8)
            }
            .listItem { configuration in
                configuration.label
                    .padding(.vertical, 2)
            }
            .taskListMarker { configuration in
                Image(systemName: configuration.isCompleted ? "checkmark.square.fill" : "square")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(configuration.isCompleted ? RippleInk.accent : .secondary)
                    .imageScale(.small)
                    .relativeFrame(minWidth: .em(1.5), alignment: .trailing)
            }
            .table { configuration in
                ScrollView(.horizontal, showsIndicators: false) {
                    configuration.label
                        .fixedSize(horizontal: true, vertical: true)
                        .markdownTableBorderStyle(.init(color: Color.primary.opacity(0.12)))
                        .markdownTableBackgroundStyle(
                            .alternatingRows(
                                Color.primary.opacity(isDark ? 0.03 : 0.015),
                                Color.primary.opacity(isDark ? 0.075 : 0.045)
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.7)
                                .allowsHitTesting(false)
                        )
                }
                .fixedSize(horizontal: false, vertical: true)
                .rippleScrollBounceBasedOnSize()
                .markdownMargin(top: 4, bottom: 8)
            }
            .tableCell { configuration in
                configuration.label
                    .markdownTextStyle {
                        if configuration.row == 0 {
                            FontWeight(.semibold)
                        }
                        FontSize(.em(0.92))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .relativeLineSpacing(.em(0.22))
            }
            .thematicBreak {
                Rectangle()
                    .fill(Color.primary.opacity(0.18))
                    .frame(height: 1)
                    .markdownMargin(top: 6, bottom: 8)
            }
    }
}

private struct RippleCodeBlockView: View {
    let language: String?
    let content: String
    let streaming: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var highlighted: AttributedString?

    private var cleanCode: String {
        content.hasSuffix("\n") ? String(content.dropLast()) : content
    }

    private var displayLanguage: String {
        let trimmed = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "代码" : trimmed
    }

    private var taskID: String {
        RippleHighlightStore.cacheKey(code: cleanCode, language: language, isDark: colorScheme == .dark)
            + (streaming ? "|live" : "|done")
    }

    var body: some View {
        let code = cleanCode
        let cached = highlighted ?? RippleHighlightStore.shared.cached(
            code: code,
            language: language,
            isDark: colorScheme == .dark
        )

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(displayLanguage)
                    .lineLimit(1)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                RippleCopyButton(text: code, compact: true)
                    .accessibilityIdentifier("ripple.code.copy")
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .frame(minHeight: 40)

            Divider().opacity(0.6)

            ScrollView(.horizontal, showsIndicators: true) {
                Group {
                    if let cached { Text(cached) }
                    else { Text(verbatim: code) }
                }
                .font(.system(.callout, design: .monospaced))
                .lineSpacing(5)
                .fixedSize(horizontal: true, vertical: true)
                .padding(14)
                .textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
            .rippleScrollBounceBasedOnSize()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.7)
                .allowsHitTesting(false)
        )
        .task(id: taskID) {
            guard !streaming else { return }
            if let hit = RippleHighlightStore.shared.cached(code: code, language: language, isDark: colorScheme == .dark) {
                if highlighted != hit { highlighted = hit }
                return
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let styled = await RippleHighlightStore.shared.highlight(
                code: code,
                language: language,
                isDark: colorScheme == .dark
            )
            if !Task.isCancelled, let styled {
                highlighted = styled
            }
        }
    }
}

private struct StreamingCaretView: View {
    let reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            Text(verbatim: "▏")
                .font(.body)
                .foregroundColor(.secondary)
        } else {
            TimelineView(.periodic(from: .now, by: 0.55)) { tick in
                let visible = Int(tick.date.timeIntervalSinceReferenceDate / 0.55).isMultiple(of: 2)
                Text(verbatim: "▏")
                    .font(.body)
                    .foregroundColor(visible ? .secondary : .clear)
            }
        }
    }
}
