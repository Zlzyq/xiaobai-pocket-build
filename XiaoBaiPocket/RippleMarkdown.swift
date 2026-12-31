import Combine
import SwiftStreamingMarkdown
import SwiftUI
import UIKit

/// The bridge already supplies complete snapshots. Replay the latest one when a
/// recycled row reappears, with a fresh sequence for each Microsoft consumer.
private final class RippleStreamingSource: ObservableObject, StreamedMarkdownSource {
    let snapshots = CurrentValueSubject<String?, Never>(nil)

    var text: AsyncStream<String> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let subscription = snapshots.compactMap { $0 }.removeDuplicates().sink { snapshot in
                continuation.yield(snapshot)
            }
            continuation.onTermination = { _ in subscription.cancel() }
        }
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

/// Microsoft owns parsing, typesetting and the reveal of newly appended words.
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

    @StateObject private var streamSource = RippleStreamingSource()
    @State private var usedLiveStream = false
    private let listener = RippleMarkdownListener()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.streaming == rhs.streaming && lhs.source == rhs.source
    }

    var body: some View {
        let config = makeConfig(isDark: colorScheme == .dark, animate: streaming && !reduceMotion)

        Group {
            if streaming || usedLiveStream {
                // Keep the same document through the final packet. Switching to a
                // fresh MarkdownView would briefly replace the answer with an empty row.
                StreamedMarkdownView(source: streamSource, config: config, listener: listener)
                    .onAppear {
                        usedLiveStream = true
                        streamSource.snapshots.send(source)
                    }
                    .onValueChange(of: source) { streamSource.snapshots.send($0) }
            } else {
                MarkdownView(text: source, config: config, listener: listener)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
