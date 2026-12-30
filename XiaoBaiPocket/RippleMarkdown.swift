import MarkdownView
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
            .font(UIFont.monospacedSystemFont(ofSize: codeSize, weight: .regular), for: .codeBlock)
            .markdownCodeBlockStyle(.default(lightTheme: "xcode", darkTheme: "atom-one-dark"))
            .tint(RippleInk.accent, for: .link)
            .tint(RippleInk.text, for: .inlineCodeBlock)
            .tint(Color.secondary, for: .blockQuote)
            .foregroundStyle(RippleInk.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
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
