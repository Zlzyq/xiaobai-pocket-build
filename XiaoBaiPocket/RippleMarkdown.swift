import MarkdownView
@preconcurrency import Highlightr
import SwiftUI
import UIKit

/// Thin glue wrapper around `LiYanan2004/MarkdownView` (3.1.0, MIT), built directly on
/// Apple's official `swift-markdown`, `Highlightr`, `SwiftMath`, and `RichText`.
/// - Completed messages render synchronously via `MarkdownView(source)` so `ChatLayout`
///   gets exact heights on the first layout pass with zero blank frames.
/// - Live streaming messages feed `StreamingMarkdownSource` + `StreamingMarkdownReader`
///   so document parsing runs incrementally in the background at a calm cadence instead
///   of re-parsing the entire message on every token on the main thread.
struct RippleMarkdown: View, Equatable {
    let source: String
    let streaming: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Base sizes at the standard Dynamic Type setting. Keep the system body font.
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 24
    @ScaledMetric(relativeTo: .title3) private var sectionSize: CGFloat = 21
    @ScaledMetric(relativeTo: .headline) private var subheadingSize: CGFloat = 18
    @ScaledMetric(relativeTo: .subheadline) private var tableSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var codeSize: CGFloat = 14
    @State private var streamSource = StreamingMarkdownSource()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.streaming == rhs.streaming && lhs.source == rhs.source
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if streaming {
                StreamingMarkdownReader(streamSource) { parseResult in
                    styled(MarkdownView(parseResult))
                }
                .markdownStreamingRenderThrottle(.milliseconds(80))
                .onAppear {
                    streamSource.text = source
                }
                .onValueChange(of: source) { next in
                    streamSource.text = next
                }
                .onDisappear {
                    streamSource.text = source
                    streamSource.finishStreaming()
                }
            } else {
                styled(MarkdownView(source))
            }

            if streaming && !UIAccessibility.isVoiceOverRunning {
                StreamingCaretView(reduceMotion: reduceMotion)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func styled<V: View>(_ content: V) -> some View {
        content
            .markdownMathRenderingEnabled(true)
            .font(UIFont.systemFont(ofSize: titleSize, weight: .bold), for: .h1)
            .font(UIFont.systemFont(ofSize: sectionSize, weight: .bold), for: .h2)
            .font(UIFont.systemFont(ofSize: subheadingSize, weight: .semibold), for: .h3)
            .font(UIFont.preferredFont(forTextStyle: .headline), for: .h4)
            .font(UIFont.systemFont(ofSize: tableSize, weight: .semibold), for: .h5)
            .font(UIFont.systemFont(ofSize: tableSize, weight: .medium), for: .h6)
            .padding(.top, 8, for: .h1, .h2)
            .padding(.top, 4, for: .h3, .h4, .h5, .h6)
            .markdownComponentSpacing(10)
            .font(UIFont.systemFont(ofSize: tableSize, weight: .semibold), for: .tableHeader)
            .font(UIFont.systemFont(ofSize: tableSize), for: .tableBody)
            .markdownTableStyle(ScrollableMarkdownTable())
            .markdownBlockQuoteStyle(.github)
            .markdownCodeBlockStyle(RippleCodeBlockStyle(size: codeSize))
            .tint(RippleInk.accent, for: .link)
            .tint(RippleInk.text, for: .inlineCodeBlock)
            .tint(Color.secondary, for: .blockQuote)
            .foregroundStyle(RippleInk.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MarkdownView's default toolbar hardcodes a second copy symbol. Reuse
// Ripple's code card and the same copy control as the message action row.
private struct RippleCodeBlockStyle: MarkdownCodeBlockStyle {
    let size: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        RippleCodeBlockView(block: configuration, size: size)
    }
}

private struct RippleCodeBlockView: View {
    let block: MarkdownCodeBlockStyleConfiguration
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme
    @State private var highlighted: AttributedString?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(verbatim: block.language.flatMap { $0.isEmpty ? nil : $0 } ?? "代码")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                RippleCopyButton(text: block.code, compact: true)
                    .accessibilityIdentifier("ripple.code.copy")
            }
            .padding(.leading, 14).padding(.trailing, 4)
            Divider().opacity(0.6)
            ScrollView(.horizontal) {
                Group {
                    if let highlighted { Text(highlighted) }
                    else { Text(verbatim: block.code) }
                }
                .font(.system(size: size, design: .monospaced))
                .lineSpacing(4)
                .fixedSize(horizontal: true, vertical: true)
                .padding(14)
                .textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
            .rippleScrollBounceBasedOnSize()
        }
        .background(RippleInk.summaryFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .task(id: HighlightRequest(block: block, scheme: scheme)) {
            highlighted = nil
            // Show plain text immediately while the stream is changing.
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            let value = await Self.highlight(block, dark: scheme == .dark)
            if !Task.isCancelled { highlighted = value }
        }
    }

    private struct HighlightRequest: Equatable {
        let block: MarkdownCodeBlockStyleConfiguration
        let scheme: ColorScheme
    }

    // MarkdownView's Highlightr supplies all syntax rules and colours. Leave
    // font metrics to SwiftUI so highlighting never changes the row height.
    nonisolated private static func highlight(_ block: MarkdownCodeBlockStyleConfiguration, dark: Bool) async -> AttributedString? {
        guard !block.code.isEmpty, let engine = Highlightr(),
              engine.setTheme(to: dark ? "atom-one-dark" : "xcode"),
              !Task.isCancelled,
              let result = engine.highlight(block.code, as: block.language?.lowercased()),
              result.string == block.code else { return nil }
        let styled = NSMutableAttributedString(attributedString: result)
        styled.removeAttribute(.font, range: NSRange(location: 0, length: styled.length))
        return AttributedString(styled)
    }
}

// Keep MarkdownView's native grid, alignment and separators. Only the table
// can pan sideways, so a wide column never expands the surrounding chat row.
private struct ScrollableMarkdownTable: MarkdownTableStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView(.horizontal) {
            DefaultMarkdownTableStyle.default.makeBody(configuration: configuration)
                .fixedSize(horizontal: true, vertical: true)
                .background(RippleInk.summaryFill, in: RoundedRectangle(cornerRadius: 20))
        }
        .fixedSize(horizontal: false, vertical: true)
        .rippleScrollBounceBasedOnSize()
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
