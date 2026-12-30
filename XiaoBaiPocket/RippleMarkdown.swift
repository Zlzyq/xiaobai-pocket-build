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
    @Environment(\.colorScheme) private var colorScheme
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
            .markdownTableStyle(.github)
            .markdownBlockQuoteStyle(.github)
            .markdownCodeBlockStyle(.default(lightTheme: "xcode", darkTheme: "dark"))
            .tint(RippleInk.accent, for: .link)
            .tint(RippleInk.accent, for: .inlineCodeBlock)
            .tint(Color.secondary, for: .blockQuote)
            .foregroundStyle(RippleInk.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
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
