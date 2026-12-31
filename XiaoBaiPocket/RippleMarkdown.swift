import Combine
import SwiftStreamingMarkdown
import SwiftUI
import UIKit

private struct MarkdownFrame: Equatable {
    let text: String
    let live: Bool
}

/// Only the most recent *complete* frame matters when parsing is slower than
/// playback. A new appearance or a Dynamic Type change replays that frame.
private final class RippleStreamingSource: ObservableObject {
    let snapshots = CurrentValueSubject<MarkdownFrame?, Never>(nil)

    var frames: AsyncStream<MarkdownFrame> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let subscription = snapshots.compactMap { $0 }.removeDuplicates().sink { snapshot in
                continuation.yield(snapshot)
            }
            continuation.onTermination = { _ in subscription.cancel() }
        }
    }
}

/// Upstream StreamingText owns timing, catch-up and Unicode segmentation.
/// Feed it just the new bytes. History, corrections and completion bypass playback.
@available(iOS 17.0, *)
private struct RipplePlayback: View {
    let text: String
    let source: RippleStreamingSource
    @State private var player: StreamingTextModel?

    var body: some View {
        Color.clear
            .onAppear {
                // The first packet and an offscreen row returning to view are already readable.
                if text.count <= 2400 {
                    player = StreamingTextModel(text: text, pacing: .init(charactersPerSecond: 42, catchUpDuration: 0.31))
                }
                source.snapshots.send(MarkdownFrame(text: text, live: true))
            }
            .onChange(of: text) { _, next in
                // Long replies bypass per-character Unicode stepping and rely on adaptive chunk cadence.
                if next.count > 2400 {
                    if player != nil {
                        player?.reset()
                        player = nil
                    }
                    source.snapshots.send(MarkdownFrame(text: next, live: true))
                    return
                }
                guard let player else {
                    let fresh = StreamingTextModel(text: next, pacing: .init(charactersPerSecond: 42, catchUpDuration: 0.31))
                    player = fresh
                    source.snapshots.send(MarkdownFrame(text: next, live: true))
                    return
                }
                let prior = player.fullText.utf8
                if next.utf8.starts(with: prior) {
                    player.append(String(decoding: next.utf8.dropFirst(prior.count), as: UTF8.self))
                } else {
                    player.reset()
                    player.append(next)
                    player.revealAll()
                }
            }
            .onChange(of: player?.displayedText) { _, visible in
                if let visible { source.snapshots.send(MarkdownFrame(text: visible, live: true)) }
            }
            .onDisappear {
                player?.reset()
                player = nil
            }
    }
}

/// UIKit may ask for a recycled row's height before its SwiftUI task starts.
/// Keep Microsoft's finished documents in a bounded, memory-only system cache.
private final class FinishedMarkdown {
    let config: MarkdownRenderConfig
    let document: RenderableDocument

    init(_ document: RenderableDocument, config: MarkdownRenderConfig) {
        self.document = document
        self.config = config
    }
}

private struct RippleLiveDocument: View {
    private static let history: NSCache<NSString, FinishedMarkdown> = {
        let cache = NSCache<NSString, FinishedMarkdown>()
        cache.countLimit = 128
        return cache
    }()

    let frame: MarkdownFrame
    let bodySize: CGFloat
    let config: MarkdownRenderConfig
    let listener: RippleMarkdownListener
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var source = RippleStreamingSource()
    @State private var rendered: RenderableDocument?

    private func finished(_ snapshot: MarkdownFrame) -> RenderableDocument? {
        guard !snapshot.live, let item = Self.history.object(forKey: snapshot.text as NSString),
              item.config == config else { return nil }
        return item.document
    }

    // Parse and build RenderableDocument off the MainActor so long answers never stall 120Hz scrolling.
    nonisolated private static func buildDocument(
        text: String,
        live: Bool,
        config: MarkdownRenderConfig
    ) async -> RenderableDocument {
        let parser = MarkdownParserImpl()
        let result = await parser.parse(text: text, option: .init(speculativeRewrite: live))
        return await RenderableDocument(document: result.document, config: config)
    }

    var body: some View {
        Group {
            if let document = finished(frame) ?? rendered {
                DocumentView(renderableDocument: document, config: config, listener: listener)
            } else if !frame.text.isEmpty {
                // Keep real text and real height on frame 1 so messages never flash blank or vanish.
                Text(verbatim: frame.text)
                    .font(.system(size: bodySize))
                    .lineSpacing(bodySize * 0.30)
                    .foregroundStyle(RippleInk.text)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                DocumentView(renderableDocument: .empty, config: config, listener: listener)
            }
        }
        .background {
            if #available(iOS 17.0, *), frame.live, !reduceMotion {
                RipplePlayback(text: frame.text, source: source)
            } else {
                Color.clear
                    .onAppear { source.snapshots.send(frame) }
                    .onValueChange(of: frame) { source.snapshots.send($0) }
            }
        }
        .task(id: config) {
            var lastLiveRender: ContinuousClock.Instant?
            var lastRenderedFrame: MarkdownFrame?
            let clock = ContinuousClock()
            for await next in source.frames {
                if Task.isCancelled { return }
                if let document = finished(next) {
                    rendered = document
                    lastRenderedFrame = next
                    lastLiveRender = nil
                    continue
                }
                // Adaptive pacing keeps burst reveal smooth while preventing O(N^2) CPU freeze on long answers.
                if next.live, let last = lastLiveRender {
                    let count = next.text.count
                    let minGap: Duration = count > 4500 ? .milliseconds(190)
                        : (count > 1500 ? .milliseconds(115) : .milliseconds(65))
                    let elapsed = last.duration(to: clock.now)
                    if elapsed < minGap {
                        try? await Task.sleep(for: minGap - elapsed)
                        if Task.isCancelled { return }
                    }
                }
                let latest = source.snapshots.value ?? next
                if latest == lastRenderedFrame { continue }
                if let document = finished(latest) {
                    rendered = document
                    lastRenderedFrame = latest
                    lastLiveRender = nil
                    continue
                }
                let document = await Self.buildDocument(text: latest.text, live: latest.live, config: config)
                if Task.isCancelled { return }
                if !latest.live {
                    Self.history.setObject(FinishedMarkdown(document, config: config), forKey: latest.text as NSString)
                    lastLiveRender = nil
                } else {
                    lastLiveRender = clock.now
                }
                lastRenderedFrame = latest
                rendered = document
            }
        }
    }
}

private final class RippleMarkdownListener: MarkdownListener {
    static let shared = RippleMarkdownListener()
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

/// Microsoft handles parsing and typesetting. Display each available chunk at full opacity.
struct RippleMarkdown: View, Equatable {
    let source: String
    let streaming: Bool

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 23
    @ScaledMetric(relativeTo: .title3) private var sectionSize: CGFloat = 20
    @ScaledMetric(relativeTo: .headline) private var subheadingSize: CGFloat = 17.5
    @ScaledMetric(relativeTo: .subheadline) private var tableSize: CGFloat = 14.5
    @ScaledMetric(relativeTo: .footnote) private var codeSize: CGFloat = 14

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.streaming == rhs.streaming && lhs.source == rhs.source
    }

    var body: some View {
        let config = makeConfig(isDark: colorScheme == .dark)

        // History and live replies share the same renderer across completion and reuse.
        RippleLiveDocument(
            frame: MarkdownFrame(text: source, live: streaming),
            bodySize: bodySize,
            config: config,
            listener: .shared
        )
            .frame(maxWidth: .infinity, minHeight: bodySize, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .tint(RippleInk.accent)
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

    private func makeConfig(isDark: Bool) -> MarkdownRenderConfig {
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
            .withShouldAnimateText(value: false)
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
