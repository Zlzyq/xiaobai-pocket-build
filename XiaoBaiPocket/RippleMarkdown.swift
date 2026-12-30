import SwiftStreamingMarkdown
import SwiftUI
import UIKit

/// Feeds growing Markdown snapshots to Microsoft's `StreamedMarkdownView` on a calm
/// ~95ms wave cadence that matches `ParagraphUIView`'s built-in `CADisplayLink`
/// 120Hz fade-in stagger (`delayBetweenWordsRatio = 0.1s`).
/// - First non-empty chunk yields immediately (0ms delay).
/// - Bursts or early server completion are split into smooth waves so words fade in
///   fluidly like ink instead of interrupting active animations or dumping all at once.
@MainActor
private final class RippleStreamingSource: ObservableObject, StreamedMarkdownSource {
    nonisolated let text: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation

    private var target = ""
    private var emitted = ""
    private var streamEnded = false
    private var pumpTask: Task<Void, Never>?

    private static let waveIntervalNs: UInt64 = 95_000_000

    init(initial: String = "") {
        var cont: AsyncStream<String>.Continuation!
        self.text = AsyncStream<String>(bufferingPolicy: .bufferingNewest(1)) { c in
            cont = c
        }
        self.continuation = cont
        if !initial.isEmpty {
            self.target = initial
        }
    }

    deinit {
        pumpTask?.cancel()
        continuation.finish()
    }

    func sync(source: String, streaming: Bool, reduceMotion: Bool) {
        if reduceMotion {
            pumpTask?.cancel()
            pumpTask = nil
            target = source
            emitted = source
            streamEnded = !streaming
            continuation.yield(source)
            return
        }

        if streaming {
            streamEnded = false
            if source == target { return }
            if !source.hasPrefix(emitted) {
                // Server rewrote prefix (e.g. content_reset / reconnect): emit immediately.
                target = source
                emitted = source
                continuation.yield(source)
                return
            }
            target = source
            if emitted.isEmpty && !target.isEmpty {
                emitNextWave(immediate: true)
            }
            ensurePump()
            return
        }

        // Stream finished: drain any remaining backlog smoothly in waves.
        streamEnded = true
        if !source.hasPrefix(emitted) {
            pumpTask?.cancel()
            pumpTask = nil
            target = source
            emitted = source
            continuation.yield(source)
            return
        }
        target = source
        if emitted.count < target.count {
            ensurePump()
        }
    }

    func pause() {
        pumpTask?.cancel()
        pumpTask = nil
    }

    private func ensurePump() {
        guard pumpTask == nil else { return }
        pumpTask = Task { @MainActor [weak self] in
            defer { self?.pumpTask = nil }
            while let self, !Task.isCancelled {
                if self.emitted.count >= self.target.count {
                    break
                }
                self.emitNextWave(immediate: false)
                if self.emitted.count >= self.target.count {
                    break
                }
                try? await Task.sleep(nanoseconds: Self.waveIntervalNs)
            }
        }
    }

    private func emitNextWave(immediate: Bool) {
        let backlog = target.count - emitted.count
        guard backlog > 0 else { return }

        // Keep each wave small and lively (~6–12 chars normally), accelerating smoothly
        // if a big burst arrives so even a completed essay drains cleanly within ~1.2s.
        let step: Int
        if immediate {
            step = min(backlog, 10)
        } else if streamEnded {
            step = min(backlog, max(10, Int(ceil(Double(backlog) / 9.0))))
        } else if backlog <= 14 {
            step = backlog
        } else {
            step = max(8, Int(ceil(Double(backlog) / 8.0)))
        }

        let nextCount = emitted.count + step
        let idx = target.index(target.startIndex, offsetBy: nextCount, limitedBy: target.endIndex) ?? target.endIndex
        let snapshot = String(target[..<idx])
        emitted = snapshot
        continuation.yield(snapshot)
    }
}

private final class RippleMarkdownListener: MarkdownListener {
    func onRender(markdown: RenderableDocument) async {}

    func onTableCopyTap(content: String) async {
        await MainActor.run {
            UIPasteboard.general.string = content
            RippleHaptic.light()
        }
    }

    func onTableDownloadTap(content: String) async {
        await MainActor.run {
            UIPasteboard.general.string = content
            RippleHaptic.light()
        }
    }

    func onContextMenuAppear(id: String, selectedContent: String) async {}
    func onContextMenuTap(id: String, selectedContent: String) async {}
    func onImageTap(image: MarkdownImage) async {}
}

/// Official Microsoft streaming Markdown renderer (`microsoft/SwiftStreamingMarkdown` v0.7.0, MIT):
/// - UIKit `UITextView` paragraphs with native `CADisplayLink` 120Hz word fade-in (`alpha 0→1`).
/// - Apple ICU localized word segmentation (proper CJK Chinese word pacing).
/// - Partial table rewriter, `HighlightSwift` syntax highlighting, and `iosMath` LaTeX equations.
struct RippleMarkdown: View, Equatable {
    let source: String
    let streaming: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 23
    @ScaledMetric(relativeTo: .title3) private var sectionSize: CGFloat = 20
    @ScaledMetric(relativeTo: .headline) private var subheadingSize: CGFloat = 17.5
    @ScaledMetric(relativeTo: .subheadline) private var tableSize: CGFloat = 14.5
    @ScaledMetric(relativeTo: .footnote) private var codeSize: CGFloat = 14

    @State private var streamSource = RippleStreamingSource()
    @State private var usedLiveStream = false
    private let listener = RippleMarkdownListener()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.streaming == rhs.streaming && lhs.source == rhs.source
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let config = makeConfig(isDark: isDark, animate: (streaming || usedLiveStream) && !reduceMotion)

        VStack(alignment: .leading, spacing: 4) {
            if streaming || usedLiveStream {
                StreamedMarkdownView(source: streamSource, config: config, listener: listener)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                MarkdownView(text: source, config: config, listener: listener)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(RippleInk.accent)
        .onAppear {
            if streaming {
                usedLiveStream = true
                streamSource.sync(source: source, streaming: true, reduceMotion: reduceMotion)
            }
        }
        .onValueChange(of: source) { next in
            if streaming || usedLiveStream {
                usedLiveStream = true
                streamSource.sync(source: next, streaming: streaming, reduceMotion: reduceMotion)
            }
        }
        .onValueChange(of: streaming) { next in
            if next {
                usedLiveStream = true
                streamSource.sync(source: source, streaming: true, reduceMotion: reduceMotion)
            } else if usedLiveStream {
                streamSource.sync(source: source, streaming: false, reduceMotion: reduceMotion)
            }
        }
        .onDisappear {
            streamSource.pause()
        }
    }

    private func makeFonts(size: CGFloat, weight: UIFont.Weight = .regular, lineHeight: CGFloat? = nil) -> TextFonts {
        let normal = UIFont.systemFont(ofSize: size, weight: weight)
        let bold = UIFont.systemFont(ofSize: size, weight: weight == .regular ? .semibold : .bold)
        let italic = UIFont.italicSystemFont(ofSize: size)
        return TextFonts(
            normal: normal,
            italic: italic,
            bold: bold,
            boldItalic: bold,
            preferredLetterSpacing: nil,
            preferredLineHeight: lineHeight
        )
    }

    private func makeConfig(isDark: Bool, animate: Bool) -> MarkdownRenderConfig {
        let bodyFonts = makeFonts(size: bodySize, weight: .regular, lineHeight: bodySize * 1.48)
        let listFonts = makeFonts(size: bodySize, weight: .regular, lineHeight: bodySize * 1.44)
        let tableFonts = makeFonts(size: tableSize, weight: .regular, lineHeight: tableSize * 1.38)
        let codeFont = UIFont.monospacedSystemFont(ofSize: max(12, bodySize * 0.86), weight: .regular)
        let linkFont = UIFont.systemFont(ofSize: bodySize, weight: .regular)

        let surfaceFill = Color.primary.opacity(isDark ? 0.12 : 0.07)
        let border = Color.primary.opacity(isDark ? 0.16 : 0.12)
        let codeCardFill = Color.primary.opacity(isDark ? 0.09 : 0.055)

        let headingStyle = MarkdownRenderConfig.MarkdownHeadingTextStyle(
            h1Font: makeFonts(size: titleSize, weight: .bold, lineHeight: titleSize * 1.24),
            h2Font: makeFonts(size: sectionSize, weight: .bold, lineHeight: sectionSize * 1.26),
            h3Font: makeFonts(size: subheadingSize, weight: .semibold, lineHeight: subheadingSize * 1.30),
            h4Font: makeFonts(size: bodySize, weight: .semibold, lineHeight: bodySize * 1.32),
            h5Font: makeFonts(size: tableSize, weight: .semibold, lineHeight: tableSize * 1.34),
            h6Font: makeFonts(size: tableSize, weight: .medium, lineHeight: tableSize * 1.34),
            textColor: RippleInk.text
        )

        let tableStyle = MarkdownRenderConfig.MarkdownTableTextStyle(
            textFonts: tableFonts,
            headerTextColor: RippleInk.text,
            regularTextColor: RippleInk.text,
            headerBackgroundColor: surfaceFill,
            borderColor: border,
            actionButtonColor: RippleInk.accent
        )

        let inlineStyle = MarkdownRenderConfig.MarkdownInlineTextStyle(
            boldTextColor: RippleInk.text,
            linkTextFont: linkFont,
            linkTextColor: RippleInk.accent,
            linkUnderlineStyle: [],
            codeTextFont: codeFont,
            codeTextColor: RippleInk.text,
            codeBackgroundColor: surfaceFill,
            codeUnderlineColor: Color.clear
        )

        let codeFonts = TextFonts(
            normal: UIFont.monospacedSystemFont(ofSize: codeSize, weight: .regular),
            italic: nil,
            bold: UIFont.monospacedSystemFont(ofSize: codeSize, weight: .semibold),
            boldItalic: nil,
            preferredLetterSpacing: nil,
            preferredLineHeight: codeSize * 1.45
        )

        let codeConfig = CodeBlockConfig(
            theme: isDark ? .atomOne : .xcode,
            backgroundColor: codeCardFill,
            foregroundColor: RippleInk.text,
            codeTextFonts: codeFonts,
            chromeTextFonts: nil
        )

        return MarkdownRenderConfig.default
            .withShouldAnimateText(value: animate)
            .withBlockSpacing(value: 10)
            .withParagraphStyle(value: MarkdownRenderConfig.MarkdownTextStyle(textFonts: bodyFonts, textColor: RippleInk.text))
            .withOrderedListStyle(value: MarkdownRenderConfig.MarkdownTextStyle(textFonts: listFonts, textColor: RippleInk.text))
            .withBlockQuoteStyle(value: MarkdownRenderConfig.MarkdownTextStyle(textFonts: bodyFonts, textColor: RippleInk.subdued))
            .withHeadingStyle(value: headingStyle)
            .withTableStyle(value: tableStyle)
            .withInlineStyle(value: inlineStyle)
            .withCodeBlockConfig(value: codeConfig)
            .withThematicBreakColor(value: border)
    }
}
