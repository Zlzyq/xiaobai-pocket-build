import HighlightSwift
import LaTeXSwiftUI
import MarkdownUI
import SwiftUI
import UIKit

/// Thread-safe cache wrapping `HighlightSwift` (`highlight.js`, 50+ languages)
/// so cell reconfigurations and scrolling hit highlighted `AttributedString`s in O(1)
/// with zero main-thread flashes.
final class RippleHighlightStore {
    static let shared = RippleHighlightStore()

    private final class Box: NSObject {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private let highlighter = Highlight()
    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 140
        return c
    }()

    private static let plainLabels: Set<String> = [
        "", "text", "txt", "plain", "plaintext", "log", "output", "表格原文", "表格预览 · 复制消息可取全文"
    ]

    static func cacheKey(code: String, language: String?, isDark: Bool) -> String {
        let lang = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(isDark ? "d" : "l")|\(lang)|\(code)"
    }

    func cached(code: String, language: String?, isDark: Bool) -> AttributedString? {
        let key = Self.cacheKey(code: code, language: language, isDark: isDark) as NSString
        return cache.object(forKey: key)?.value
    }

    func highlight(code: String, language: String?, isDark: Bool) async -> AttributedString? {
        guard !code.isEmpty, code.utf8.count <= 32_000 else { return nil }
        let normalized = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let firstToken = normalized.split(whereSeparator: { $0.isWhitespace || $0 == ":" }).first.map(String.init) ?? ""
        let lower = firstToken.lowercased()
        if Self.plainLabels.contains(lower) { return nil }

        let key = Self.cacheKey(code: code, language: language, isDark: isDark) as NSString
        if let hit = cache.object(forKey: key) {
            return hit.value
        }

        let colors: HighlightColors = isDark ? .dark(.xcode) : .light(.xcode)
        let result: AttributedString?
        if !lower.isEmpty, let styled = try? await highlighter.attributedText(code, language: lower, colors: colors) {
            result = styled
        } else if !lower.isEmpty, let styled = try? await highlighter.attributedText(code, colors: colors) {
            result = styled
        } else {
            result = nil
        }

        if let result {
            cache.setObject(Box(result), forKey: key)
        }
        return result
    }
}

/// Industry-benchmark Markdown + LaTeX renderer powered by:
/// - `MarkdownUI` (Apple `cmark-gfm` + GFM extensions)
/// - `HighlightSwift` (`highlight.js` 50+ languages, Xcode Dark/Light palette)
/// - `LaTeXSwiftUI` (MathJax 3 + SVG + SwiftDraw for full inline & block TeX equations)
struct RippleMarkdown: View, Equatable {
    let source: String
    let streaming: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var splitter = RippleMarkdownSplitter()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.streaming == rhs.streaming && lhs.source == rhs.source
    }

    var body: some View {
        let segments = splitter.split(source, streaming: streaming)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(segments.indices, id: \.self) { index in
                let seg = segments[index]
                Group {
                    if seg.hasMath {
                        RippleMathSegmentView(
                            text: seg.text,
                            kind: seg.kind,
                            streaming: seg.isTail,
                            isDark: colorScheme == .dark
                        ).equatable()
                    } else {
                        MarkdownSegmentView(
                            text: seg.text,
                            streaming: seg.isTail,
                            isDark: colorScheme == .dark
                        ).equatable()
                    }
                }
                .padding(.top, topBreathing(for: seg.kind, index: index))
                .padding(.vertical, seg.kind == .rule ? 4 : 0)
            }
            if streaming && !UIAccessibility.isVoiceOverRunning {
                StreamingCaretView(reduceMotion: reduceMotion)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(RippleInk.accent)
    }

    private func topBreathing(for kind: RippleMarkdownSplitter.Kind, index: Int) -> CGFloat {
        guard index > 0 else { return 0 }
        return kind == .heading ? 6 : 0
    }
}

/// Real MathJax 3 equation renderer powered by `LaTeXSwiftUI` (`colinc86/LaTeXSwiftUI`).
/// Handles standalone display blocks (`$$...$$`, `\[...\]`, `\begin{align|cases|pmatrix|...}`),
/// inline CJK + LaTeX paragraphs (`$...$`, `\(...\)`), headings with math, blockquotes, and lists.
private struct RippleMathSegmentView: View, Equatable {
    let text: String
    let kind: RippleMarkdownSplitter.Kind
    let streaming: Bool
    let isDark: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.kind == rhs.kind && lhs.streaming == rhs.streaming && lhs.isDark == rhs.isDark
    }

    var body: some View {
        switch kind {
        case .heading:
            let (level, bodyText) = parseHeading(text)
            latexView(bodyText)
                .font(headingFont(level))
                .accessibilityAddTraits(.isHeader)
        case .quote:
            let stripped = text
                .components(separatedBy: "\n")
                .map { line -> String in
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("> ") { return String(t.dropFirst(2)) }
                    if t.hasPrefix(">") { return String(t.dropFirst(1)) }
                    return line
                }
                .joined(separator: "\n")
            HStack(spacing: 0) {
                Capsule()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 3)
                latexView(stripped)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list:
            let items = parseListItems(text)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items.indices, id: \.self) { idx in
                    let item = items[idx]
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 16, alignment: .trailing)
                        latexView(item.body)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(item.indent) * 14)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .mathBlock:
            latexView(text)
                .font(.body)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .center)
        default:
            latexView(text)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func latexView(_ input: String) -> some View {
        LaTeX(input)
            .parsingMode(.onlyEquations)
            .blockMode(.blockViews)
            .renderingStyle(streaming ? .original : .wait)
            .errorMode(.original)
            .script(.cjk)
            .processEscapes()
            .unencoded()
            .imageAccessibility(.input)
            .lineSpacing(5)
            .foregroundStyle(RippleInk.text)
            .textSelection(.enabled)
    }

    private func parseHeading(_ raw: String) -> (Int, String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let level = min(6, max(1, trimmed.prefix(while: { $0 == "#" }).count))
        let content = trimmed.dropFirst(level).trimmingCharacters(in: .whitespaces)
        return (level, content)
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title2.bold()
        case 2: return .title3.bold()
        case 3: return .headline
        default: return .subheadline.bold()
        }
    }

    private struct MathListItem {
        let indent: Int
        let marker: String
        let body: String
    }

    private func parseListItems(_ raw: String) -> [MathListItem] {
        var items: [MathListItem] = []
        for line in raw.components(separatedBy: "\n") {
            let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                items.append(MathListItem(indent: leadingSpaces / 2, marker: "•", body: String(trimmed.dropFirst(2))))
            } else {
                let digits = trimmed.prefix(while: { $0.isNumber })
                if !digits.isEmpty, trimmed.dropFirst(digits.count).hasPrefix(". ") || trimmed.dropFirst(digits.count).hasPrefix(") ") {
                    let body = String(trimmed.dropFirst(digits.count + 2))
                    items.append(MathListItem(indent: leadingSpaces / 2, marker: "\(digits).", body: body))
                } else if !items.isEmpty {
                    let prev = items.removeLast()
                    items.append(MathListItem(indent: prev.indent, marker: prev.marker, body: prev.body + "\n" + trimmed))
                } else {
                    items.append(MathListItem(indent: 0, marker: "•", body: trimmed))
                }
            }
        }
        return items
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

private struct MarkdownSegmentView: View, Equatable {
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

    private var rippleTheme: Theme {
        Theme()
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
                        FontSize(.em(1.48))
                    }
                    .accessibilityAddTraits(.isHeader)
            }
            .heading2 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.16))
                    .markdownTextStyle {
                        FontWeight(.bold)
                        FontSize(.em(1.26))
                    }
                    .accessibilityAddTraits(.isHeader)
            }
            .heading3 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.18))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.12))
                    }
                    .accessibilityAddTraits(.isHeader)
            }
            .heading4 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.18))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.02))
                    }
                    .accessibilityAddTraits(.isHeader)
            }
            .heading5 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.18))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(0.94))
                    }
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
                    .accessibilityAddTraits(.isHeader)
            }
            .paragraph { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.28))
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
            }
            .codeBlock { configuration in
                RippleCodeBlockView(
                    language: configuration.language,
                    content: configuration.content,
                    streaming: streaming
                )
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
                        .fixedSize(horizontal: false, vertical: true)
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
                RippleCopyButton(text: code)
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .frame(minHeight: 40)

            Divider().opacity(0.6)

            // `.fixedSize(horizontal: false, vertical: true)` on ScrollView guarantees
            // accurate intrinsic height inside ChatLayout's UIHostingController.sizeThatFits
            // while allowing smooth horizontal panning for long code lines.
            ScrollView(.horizontal, showsIndicators: true) {
                codeText(code: code, styled: cached)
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

    private func codeText(code: String, styled: AttributedString?) -> Text {
        if let styled {
            return Text(styled)
        }
        return Text(verbatim: code)
    }
}
