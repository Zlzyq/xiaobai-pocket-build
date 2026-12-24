import SwiftUI

struct RippleMarkdown: View, Equatable {
    let source: String
    let streaming: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cache = RippleMarkdownPrefix()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.streaming == rhs.streaming && lhs.source == rhs.source
    }

    var body: some View {
        let blocks = cache.parse(source, live: streaming)
        VStack(alignment: .leading, spacing: 15) {
            ForEach(blocks.indices, id: \.self) { index in
                // Previously completed blocks need no additional inline parsing
                // while the last paragraph is receiving partial tokens.
                MarkdownPart(block: blocks[index], first: index == 0,
                             partial: streaming && index == blocks.count - 1,
                             reduceMotion: reduceMotion).equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(RippleInk.accent)
    }
}

private struct MarkdownPart: View, Equatable {
    let block: RippleBlock
    let first: Bool
    let partial: Bool
    let reduceMotion: Bool

    private func rich(_ text: String, baseFont: Font = .body) -> Text {
        guard var attributed = RippleInlineMarkdown.attributed(text, partial: partial) else {
            return Text(verbatim: text)
        }
        for run in attributed.runs where run.inlinePresentationIntent?.contains(.code) == true {
            if #available(iOS 16.1, *) {
                attributed[run.range].font = baseFont.monospaced()
            } else {
                attributed[run.range].font = Font.system(.body, design: .monospaced)
            }
            attributed[run.range].foregroundColor = RippleInk.text
        }
        return Text(attributed)
    }

    var body: some View {
        content.font(.body).lineSpacing(8).fixedSize(horizontal: false, vertical: true)
    }

    // Zero-dependency native Swift tokenizer covering Swift, Python, JS/TS, Go,
    // Rust, C/C++, SQL, JSON and Shell with semantic adaptive colors.
    private static let codeKeywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "protocol", "extension", "return", "if", "else",
        "guard", "for", "in", "while", "switch", "case", "break", "continue", "import", "private", "public",
        "internal", "fileprivate", "open", "final", "static", "async", "await", "try", "catch", "throw",
        "throws", "defer", "init", "deinit", "nil", "true", "false", "self", "Self", "super", "actor",
        "const", "function", "export", "default", "from", "new", "typeof", "null", "undefined", "interface",
        "type", "implements", "extends", "readonly", "def", "None", "True", "False", "lambda", "with", "as",
        "yield", "pass", "raise", "elif", "package", "go", "chan", "select", "range", "fn", "mut", "pub",
        "impl", "trait", "match", "use", "mod", "where", "struct", "void", "int", "bool", "float", "double",
        "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE", "JOIN", "GROUP", "ORDER", "BY", "LIMIT"
    ]

    private static let tokenRegex = try? NSRegularExpression(
        pattern: #"(/\*[\s\S]*?\*/|//[^\n]*|#[^\n]*|--[^\n]*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|@[A-Za-z_][A-Za-z0-9_]*|\b\d+(?:\.\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)"#,
        options: []
    )

    private func highlightCode(_ code: String, language: String) -> Text {
        guard !partial, !code.isEmpty, code.utf8.count <= 24_000, let regex = Self.tokenRegex else {
            return Text(verbatim: code)
        }
        let lowerLang = language.lowercased()
        let hashComment = !["css", "scss", "html", "xml", "c", "cpp", "objc", "swift"].contains(lowerLang)
        let dashComment = ["sql", "lua", "haskell"].contains(lowerLang)
        var attr = AttributedString(code)
        let ns = code as NSString
        let matches = regex.matches(in: code, options: [], range: NSRange(location: 0, length: ns.length))
        for match in matches {
            guard let swiftRange = Range(match.range, in: code),
                  let start = AttributedString.Index(swiftRange.lowerBound, within: attr),
                  let end = AttributedString.Index(swiftRange.upperBound, within: attr) else { continue }
            let token = code[swiftRange]
            if token.hasPrefix("//") || token.hasPrefix("/*") || (token.hasPrefix("#") && hashComment) || (token.hasPrefix("--") && dashComment) {
                attr[start..<end].foregroundColor = .secondary
            } else if token.hasPrefix("\"") || token.hasPrefix("'") {
                attr[start..<end].foregroundColor = .teal
            } else if token.hasPrefix("@") {
                attr[start..<end].foregroundColor = .purple
            } else if let first = token.first, first.isNumber {
                attr[start..<end].foregroundColor = .orange
            } else if let first = token.first, first.isLetter || first == "_", token.count <= 18,
                      Self.codeKeywords.contains(String(token)) {
                attr[start..<end].foregroundColor = .indigo
            }
        }
        return Text(attr)
    }

    // A new chunk must not restart the blink. Tick only the unfinished text
    // and keep the caret's width even during the off half of its cycle.
    @ViewBuilder private func tail(_ text: Text, enabled: Bool = true) -> some View {
        let hideCaret = UIAccessibility.isVoiceOverRunning
        if partial && enabled && !hideCaret && reduceMotion {
            text + Text(verbatim: "▏").foregroundColor(.secondary)
        } else if partial && enabled && !hideCaret {
            TimelineView(.periodic(from: .now, by: 0.55)) { tick in
                let visible = Int(tick.date.timeIntervalSinceReferenceDate / 0.55).isMultiple(of: 2)
                let color: Color = visible ? .secondary : .clear
                text + Text(verbatim: "▏").foregroundColor(color)
            }
        } else { text }
    }

    @ViewBuilder private var content: some View {
        switch block {
        case let .heading(n, text):
            let headingFont: Font = n == 1 ? .title.bold() : n == 2 ? .title2.bold() : .title3.weight(.semibold)
            tail(rich(text, baseFont: headingFont)).font(headingFont)
                .padding(.top, first ? 0 : 11).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            tail(rich(text))
        case .rule:
            Rectangle().fill(.primary.opacity(0.2)).frame(height: 1).padding(.vertical, 5)
        case let .quote(text):
            tail(rich(text)).foregroundStyle(.secondary).padding(.leading, 14)
                .overlay(alignment: .leading) { Capsule().fill(.secondary.opacity(0.4)).frame(width: 3) }
                .textSelection(.enabled)
        case let .item(marker, depth, text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary).font(.body.weight(.medium))
                    .frame(minWidth: marker == "•" ? 8 : 19, alignment: .trailing)
                tail(rich(text))
            }.padding(.leading, CGFloat(depth) * 17)
        case let .code(language, code):
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(language.isEmpty ? "代码" : language).lineLimit(1)
                    Spacer()
                    RippleCopyButton(text: code)
                }.font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 14)
                Divider()
                ScrollView(.horizontal) {
                    highlightCode(code, language: language).font(.system(.callout, design: .monospaced))
                        .lineSpacing(5).fixedSize().padding(14)
                        .textSelection(.enabled)
                }
                .rippleScrollBounceBasedOnSize()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.7).allowsHitTesting(false))
        case let .table(rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(rows.indices, id: \.self) { r in
                        GridRow {
                            ForEach(rows[r].indices, id: \.self) { c in
                                let cellFont: Font = r == 0 ? .subheadline.bold() : .subheadline
                                rich(rows[r][c], baseFont: cellFont)
                                    .font(cellFont)
                                    .lineSpacing(4)
                                    .padding(11).frame(maxWidth: 220, alignment: .leading)
                            }
                        }.background(.primary.opacity(r == 0 ? 0.10 : 0.035))
                        if r + 1 < rows.count { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.7).allowsHitTesting(false))
            }
            .rippleScrollBounceBasedOnSize()
        }
    }
}
