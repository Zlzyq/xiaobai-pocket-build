import SwiftUI

/// Block structure stays separate from inline styling. A heading does not
/// require an empty line after it, and wrapped list text keeps a hanging indent.
enum RippleBlock: Equatable {
    case heading(Int, String), paragraph(String), rule
    case item(String, Int, String), quote(String), code(String, String), table([[String]])

    static func parse(_ text: String) -> [Self] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [Self] = []
        var paragraph: [String] = []
        func flush() {
            if paragraph.isEmpty { return }
            result.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll(keepingCapacity: true)
        }
        func cells(_ line: String) -> [String] {
            var values = [String]()
            var cell = ""
            for character in line {
                if character == "|", cell.last == "\\" {
                    cell.removeLast()
                    cell.append(character)
                } else if character == "|" {
                    values.append(cell.trimmingCharacters(in: .whitespaces))
                    cell = ""
                } else { cell.append(character) }
            }
            values.append(cell.trimmingCharacters(in: .whitespaces))
            if values.first == "" { values.removeFirst() }
            if values.last == "" { values.removeLast() }
            return values
        }
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            i += 1
            guard let first = line.first else { flush(); continue }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                let delimiter = String(line.prefix(while: { $0 == first }))
                let language = String(line.dropFirst(delimiter.count)).trimmingCharacters(in: .whitespaces)
                let start = i
                while i < lines.count {
                    let closing = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
                    if closing.hasPrefix(delimiter) && closing.allSatisfy({ $0 == first }) { break }
                    i += 1
                }
                result.append(.code(language, lines[start..<i].joined(separator: "\n")))
                if i < lines.count { i += 1 }
                continue
            }
            if first == "#" {
                let n = line.prefix(while: { $0 == "#" }).count
                if n <= 6 && line.dropFirst(n).first?.isWhitespace == true {
                    flush()
                    result.append(.heading(n, String(line.dropFirst(n + 1))))
                    continue
                }
            }
            if "-*_".contains(first) && line.allSatisfy({ $0 == first || $0 == " " }) &&
                line.filter({ $0 == first }).count >= 3 {
                flush()
                result.append(.rule)
                continue
            }
            if first == ">" {
                flush()
                var quoted = [String(line.dropFirst()).trimmingCharacters(in: .whitespaces)]
                while i < lines.count {
                    let next = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard next.hasPrefix(">") else { break }
                    quoted.append(String(next.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                result.append(.quote(quoted.joined(separator: "\n")))
                continue
            }
            if line.contains("|"), i < lines.count, lines[i].contains("|") {
                let header = cells(line)
                let separators = cells(lines[i])
                if separators.count >= 2 && separators.count == header.count && separators.allSatisfy({
                    let dashes = $0.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
                    return dashes.count >= 3 && dashes.allSatisfy { $0 == "-" }
                }) {
                    flush()
                    let width = header.count
                    let start = i - 1
                    var rows = [header]
                    var budget = 48_000 - line.utf8.count
                    var overflow = width > 32 || budget < 0 || header.contains { $0.utf8.count > 4096 }
                    i += 1
                    while i < lines.count {
                        let candidate = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !candidate.isEmpty, candidate.contains("|") else { break }
                        // Bound the grid before allocating any padded cells.
                        budget -= candidate.utf8.count
                        if overflow || budget < 0 || (rows.count + 1) * width > 600 {
                            overflow = true
                        } else {
                            let row = Array(cells(candidate).prefix(width))
                            if row.contains(where: { $0.utf8.count > 4096 }) { overflow = true }
                            else { rows.append(row) }
                        }
                        i += 1
                    }
                    if overflow {
                        var preview = ""
                        for row in lines[start..<i] {
                            preview += String(row.prefix(8000)) + "\n"
                            if preview.utf8.count > 8000 { break }
                        }
                        let clipped = preview.utf8.count > 8000
                        result.append(.code(clipped ? "表格预览 · 复制消息可取全文" : "表格原文",
                                            String(preview.dropLast().prefix(8000)) + (clipped ? "…" : "")))
                    }
                    else { result.append(.table(rows)) }
                    continue
                }
            }
            let indent = min(3, raw.prefix(while: { $0.isWhitespace }).count / 2)
            if "-*+".contains(first) && line.dropFirst().first?.isWhitespace == true {
                flush()
                let body = String(line.dropFirst(2))
                let completed = body.lowercased().hasPrefix("[x] ")
                if completed || body.hasPrefix("[ ] ") {
                    result.append(.item(completed ? "☑" : "☐", indent, String(body.dropFirst(4))))
                } else {
                    result.append(.item("•", indent, body))
                }
                continue
            }
            if first.isNumber {
                let digits = line.prefix(while: { $0.isNumber })
                let rest = line.dropFirst(digits.count)
                if digits.count <= 9 && (rest.hasPrefix(". ") || rest.hasPrefix(") ")) {
                    flush()
                    result.append(.item(String(digits) + ".", indent, String(rest.dropFirst(2))))
                    continue
                }
            }
            paragraph.append(line)
        }
        flush()
        return result
    }
}

// Only a blank line outside a fenced block is a safe split. Keep the
// unfinished tail mutable, and discard the prefix on edits or completion.
final class RippleMarkdownPrefix {
    private var prefix = ""
    private var blocks: [RippleBlock] = []

    func parse(_ text: String, live: Bool) -> [RippleBlock] {
        guard live, text.utf8.count >= 512, !text.contains("\r"),
              let split = text.range(of: "\n\n", options: .backwards) else {
            prefix = ""
            blocks = []
            return RippleBlock.parse(text)
        }
        let finished = text[..<split.upperBound]
        // Reuse safe blank-line boundaries. Compare UTF-8 to detect edits and resets.
        let extendsPrefix = !prefix.isEmpty && finished.utf8.starts(with: prefix.utf8)
        if !extendsPrefix { prefix = ""; blocks = [] }
        let start = text.utf8.index(text.startIndex, offsetBy: prefix.utf8.count)
        let extra = text[start..<split.upperBound]
        if extra.isEmpty { return blocks + RippleBlock.parse(String(text[split.upperBound...])) }
        // Only split outside fenced code blocks (even count of opening/closing fence lines).
        var inFence: Character?
        var fenceLen = 0
        for rawLine in extra.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = rawLine.drop(while: { $0 == " " || $0 == "\t" })
            guard let ch = trimmed.first, ch == "`" || ch == "~" else { continue }
            let run = trimmed.prefix(while: { $0 == ch })
            guard run.count >= 3 else { continue }
            if let active = inFence {
                if ch == active && run.count >= fenceLen && trimmed.dropFirst(run.count).allSatisfy({ $0.isWhitespace }) {
                    inFence = nil
                    fenceLen = 0
                }
            } else {
                inFence = ch
                fenceLen = run.count
            }
        }
        guard inFence == nil else {
            return blocks + RippleBlock.parse(String(text[start...]))
        }
        prefix += extra
        blocks += RippleBlock.parse(String(extra))
        return blocks + RippleBlock.parse(String(text[split.upperBound...]))
    }
}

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
        }.frame(maxWidth: .infinity, alignment: .leading)
            .tint(RippleInk.accent)
    }
}

private struct MarkdownPart: View, Equatable {
    let block: RippleBlock
    let first: Bool
    let partial: Bool
    let reduceMotion: Bool
    private func rich(_ text: String) -> Text {
        if partial && text.utf8.count > 1024 { return Text(verbatim: text) }
        if !text.contains(where: { "*_`[~\\<".contains($0) }) { return Text(verbatim: text) }
        var value = text
        if partial {
            // Only balance the preview outside inline code spans. Never edit the copied text.
            var ticks = 0
            var bold = 0
            var inCode = false
            var idx = value.startIndex
            while idx < value.endIndex {
                let ch = value[idx]
                if ch == "`" {
                    ticks += 1
                    inCode.toggle()
                    idx = value.index(after: idx)
                } else if !inCode && ch == "*" {
                    let next = value.index(after: idx)
                    if next < value.endIndex && value[next] == "*" {
                        let third = value.index(after: next)
                        if third < value.endIndex && value[third] == "*" {
                            idx = value.index(after: third)
                        } else {
                            bold += 1
                            idx = third
                        }
                    } else {
                        idx = next
                    }
                } else {
                    idx = value.index(after: idx)
                }
            }
            if ticks % 2 == 1 { value += "`" }
            if !inCode && bold % 2 == 1 {
                if value.hasSuffix("**") { value.removeLast(2) } else { value += "**" }
            }
        }
        var string = (try? AttributedString(markdown: value,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        for run in string.runs where run.inlinePresentationIntent?.contains(.code) == true {
            if #available(iOS 16.1, *) {
                string[run.range].font = Font.body.monospaced()
            } else {
                string[run.range].font = Font.system(.body, design: .monospaced)
            }
            string[run.range].foregroundColor = RippleInk.text
        }
        return Text(string)
    }

    var body: some View {
        content.font(.body).lineSpacing(8).fixedSize(horizontal: false, vertical: true)
    }

    // Lightweight zero-dependency syntax highlighting using adaptive semantic colors.
    private static let codeKeywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "protocol", "extension", "return", "if", "else",
        "guard", "for", "in", "while", "switch", "case", "break", "continue", "import", "private", "public",
        "final", "static", "async", "await", "try", "catch", "throw", "throws", "nil", "true", "false", "self",
        "const", "function", "export", "default", "from", "new", "typeof", "null", "undefined", "def", "None",
        "True", "False", "lambda", "with", "as", "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE"
    ]

    private static let tokenRegex = try? NSRegularExpression(
        pattern: #"(//[^\n]*|#[^\n]*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\b\d+(?:\.\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)"#,
        options: []
    )

    private func highlightCode(_ code: String, language: String) -> Text {
        guard !partial, !code.isEmpty, code.utf8.count <= 20_000, let regex = Self.tokenRegex else {
            return Text(verbatim: code)
        }
        var attr = AttributedString(code)
        let ns = code as NSString
        let matches = regex.matches(in: code, options: [], range: NSRange(location: 0, length: ns.length))
        for match in matches {
            guard let swiftRange = Range(match.range, in: code),
                  let start = AttributedString.Index(swiftRange.lowerBound, within: attr),
                  let end = AttributedString.Index(swiftRange.upperBound, within: attr) else { continue }
            let token = code[swiftRange]
            if token.hasPrefix("//") || (token.hasPrefix("#") && language.lowercased() != "css") {
                attr[start..<end].foregroundColor = .secondary
            } else if token.hasPrefix("\"") || token.hasPrefix("'") {
                attr[start..<end].foregroundColor = .teal
            } else if let first = token.first, first.isNumber {
                attr[start..<end].foregroundColor = .orange
            } else if let first = token.first, first.isLetter || first == "_", token.count <= 16,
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
                // Keep both branches as Color and the inline caret as Text on iOS 16.
                let color: Color = visible ? .secondary : .clear
                text + Text(verbatim: "▏").foregroundColor(color)
            }
        } else { text }
    }

    @ViewBuilder private var content: some View {
        switch block {
        case let .heading(n, text):
            tail(rich(text)).font(n == 1 ? .title.bold() : n == 2 ? .title2.bold() : .title3.weight(.semibold))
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
                                Text(verbatim: rows[r][c]).font(r == 0 ? .subheadline.bold() : .subheadline)
                                    .padding(11).frame(maxWidth: 212, alignment: .leading)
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
