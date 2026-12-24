import Foundation
import Markdown

/// Block structure powered by Apple's official `swift-markdown` (`cmark-gfm`) AST.
/// Kept in its own SwiftUI-free file to avoid symbol collisions between
/// `Markdown.Text`/`Link`/`Table`/`Image` and `SwiftUI`.
enum RippleBlock: Equatable {
    case heading(Int, String), paragraph(String), rule
    case item(String, Int, String), quote(String), code(String, String), table([[String]])

    static func parse(_ text: String) -> [Self] {
        guard !text.isEmpty else { return [] }
        let (normalized, lines) = normalizeForGFM(text)
        let document = Document(parsing: normalized, options: [.disableSmartOpts])
        var collector = BlockCollector(sourceLines: lines)
        collector.visit(document)
        return collector.blocks
    }

    // Check if a pipe-table header + separator row exceeds our safe column cap (>32)
    // before cmark-gfm attempts to build a massive table AST.
    private static func pipeColumns(_ line: String) -> Int? {
        guard line.contains("|") else { return nil }
        var count = 0
        var cell = ""
        var values: [String] = []
        for ch in line {
            if ch == "|", cell.last == "\\" {
                cell.removeLast()
                cell.append(ch)
            } else if ch == "|" {
                values.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(ch)
            }
        }
        values.append(cell.trimmingCharacters(in: .whitespaces))
        if values.first == "" { values.removeFirst() }
        if values.last == "" { values.removeLast() }
        count = values.count
        return count >= 2 ? count : nil
    }

    private static func isTableSeparator(_ line: String, expectedColumns: Int) -> Bool {
        guard line.contains("|") else { return false }
        var values = line.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        if values.first == "" { values.removeFirst() }
        if values.last == "" { values.removeLast() }
        guard values.count == expectedColumns else { return false }
        return values.allSatisfy {
            let dashes = $0.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return dashes.count >= 3 && dashes.allSatisfy { $0 == "-" }
        }
    }

    // In CommonMark, a line of `---` directly under a paragraph becomes a Setext H2.
    // LLMs routinely emit `paragraph\n---\n## Next` intending a horizontal rule, so
    // insert a blank line before standalone dash rules outside fenced code blocks.
    // Also wrap >32-column raw tables in a fenced fallback before cmark-gfm parses them.
    private static func normalizeForGFM(_ raw: String) -> (String, [String]) {
        let unix = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let original = unix.components(separatedBy: "\n")
        var out: [String] = []
        out.reserveCapacity(original.count + 4)
        var inFence: Character?
        var fenceLen = 0
        var i = 0
        while i < original.count {
            let line = original[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let ch = trimmed.first, ch == "`" || ch == "~" {
                let run = trimmed.prefix(while: { $0 == ch }).count
                if run >= 3 {
                    if let active = inFence {
                        if ch == active && run >= fenceLen && trimmed.dropFirst(run).allSatisfy({ $0.isWhitespace }) {
                            inFence = nil
                            fenceLen = 0
                        }
                    } else {
                        inFence = ch
                        fenceLen = run
                    }
                }
                out.append(line)
                i += 1
                continue
            }
            if inFence == nil,
               i + 1 < original.count,
               let cols = pipeColumns(trimmed),
               cols > 32,
               isTableSeparator(original[i + 1].trimmingCharacters(in: .whitespaces), expectedColumns: cols) {
                let start = i
                i += 2
                while i < original.count {
                    let candidate = original[i].trimmingCharacters(in: .whitespaces)
                    guard !candidate.isEmpty, candidate.contains("|") else { break }
                    i += 1
                }
                var preview = ""
                for row in original[start..<i] {
                    preview += String(row.prefix(8000)) + "\n"
                    if preview.utf8.count > 8000 { break }
                }
                let clipped = preview.utf8.count > 8000
                let body = String(preview.dropLast().prefix(8000)) + (clipped ? "…" : "")
                let label = clipped ? "表格预览 · 复制消息可取全文" : "表格原文"
                let fence = body.contains("~~~") ? "````" : "~~~"
                if !out.isEmpty && !out[out.count - 1].isEmpty { out.append("") }
                out.append("\(fence)\(label)")
                out.append(contentsOf: body.components(separatedBy: "\n"))
                out.append(fence)
                out.append("")
                continue
            }
            if inFence == nil,
               !out.isEmpty,
               !out[out.count - 1].trimmingCharacters(in: .whitespaces).isEmpty,
               trimmed.count >= 3,
               trimmed.allSatisfy({ $0 == "-" || $0 == " " }),
               trimmed.filter({ $0 == "-" }).count >= 3 {
                out.append("")
            }
            out.append(line)
            i += 1
        }
        return (out.joined(separator: "\n"), out)
    }
}

private struct BlockCollector {
    let sourceLines: [String]
    var blocks: [RippleBlock] = []

    mutating func visit(_ document: Document) {
        for child in document.children {
            appendBlock(child, listDepth: 0)
        }
    }

    private mutating func appendBlock(_ node: Markup, listDepth: Int) {
        switch node {
        case let heading as Heading:
            let content = InlineSerializer.serializeChildren(of: heading).trimmingCharacters(in: .whitespacesAndNewlines)
            blocks.append(.heading(min(6, max(1, heading.level)), content))

        case let paragraph as Paragraph:
            let content = InlineSerializer.serializeChildren(of: paragraph).trimmingCharacters(in: .newlines)
            if !content.isEmpty {
                blocks.append(.paragraph(content))
            }

        case is ThematicBreak:
            blocks.append(.rule)

        case let codeBlock as CodeBlock:
            let lang = (codeBlock.language ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var code = codeBlock.code
            if code.hasSuffix("\n") { code.removeLast() }
            blocks.append(.code(lang, code))

        case let htmlBlock as HTMLBlock:
            let text = htmlBlock.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                blocks.append(.paragraph(text))
            }

        case let quote as BlockQuote:
            var parts: [String] = []
            for child in quote.children {
                collectQuoteText(child, into: &parts)
            }
            let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.quote(joined))
            }

        case let unordered as UnorderedList:
            for item in unordered.listItems {
                appendListItem(item, marker: "•", depth: min(3, listDepth))
            }

        case let ordered as OrderedList:
            var index = ordered.startIndex
            for item in ordered.listItems {
                appendListItem(item, marker: "\(index).", depth: min(3, listDepth))
                index &+= 1
            }

        case let table as Table:
            appendTable(table)

        default:
            for child in node.children {
                appendBlock(child, listDepth: listDepth)
            }
        }
    }

    private mutating func appendListItem(_ item: ListItem, marker defaultMarker: String, depth: Int) {
        let marker: String
        if let checkbox = item.checkbox {
            marker = checkbox == .checked ? "☑" : "☐"
        } else {
            marker = defaultMarker
        }
        var emittedPrimary = false
        for child in item.children {
            if let paragraph = child as? Paragraph, !emittedPrimary {
                let text = InlineSerializer.serializeChildren(of: paragraph).trimmingCharacters(in: .whitespacesAndNewlines)
                blocks.append(.item(marker, depth, text))
                emittedPrimary = true
            } else if child is UnorderedList || child is OrderedList {
                if !emittedPrimary {
                    blocks.append(.item(marker, depth, ""))
                    emittedPrimary = true
                }
                appendBlock(child, listDepth: depth + 1)
            } else {
                appendBlock(child, listDepth: depth + 1)
            }
        }
        if !emittedPrimary {
            blocks.append(.item(marker, depth, ""))
        }
    }

    private func collectQuoteText(_ node: Markup, into parts: inout [String]) {
        switch node {
        case let paragraph as Paragraph:
            let text = InlineSerializer.serializeChildren(of: paragraph).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.append(text) }
        case let heading as Heading:
            let text = InlineSerializer.serializeChildren(of: heading).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.append(text) }
        case let nested as BlockQuote:
            for child in nested.children { collectQuoteText(child, into: &parts) }
        case let code as CodeBlock:
            var raw = code.code
            if raw.hasSuffix("\n") { raw.removeLast() }
            if !raw.isEmpty { parts.append(raw) }
        default:
            for child in node.children { collectQuoteText(child, into: &parts) }
        }
    }

    private mutating func appendTable(_ table: Table) {
        let width = table.maxColumnCount
        let bodyRows = Array(table.body.rows)
        let rowCount = 1 + bodyRows.count
        var budget = 48_000
        var overflow = width == 0 || width > 32 || rowCount * width > 600
        var rows: [[String]] = []
        rows.reserveCapacity(min(rowCount, 64))

        func extractRow(_ cells: LazyMapSequence<MarkupChildren, Table.Cell>) -> [String] {
            var values: [String] = []
            values.reserveCapacity(width)
            for cell in cells {
                let text = InlineSerializer.serializeChildren(of: cell).trimmingCharacters(in: .whitespacesAndNewlines)
                budget -= text.utf8.count
                if text.utf8.count > 4096 || budget < 0 { overflow = true }
                values.append(text)
            }
            while values.count < width { values.append("") }
            return values
        }

        if !overflow {
            rows.append(extractRow(table.head.cells))
            for row in bodyRows {
                if overflow { break }
                rows.append(extractRow(row.cells))
            }
        }

        if overflow {
            let rawSlice: String
            if let range = table.range {
                let start = max(0, range.lowerBound.line - 1)
                let end = min(sourceLines.count, range.upperBound.line)
                if start < end {
                    rawSlice = sourceLines[start..<end].joined(separator: "\n")
                } else {
                    rawSlice = sourceLines.joined(separator: "\n")
                }
            } else {
                rawSlice = sourceLines.joined(separator: "\n")
            }
            let clipped = rawSlice.utf8.count > 8000
            let preview = clipped ? String(rawSlice.prefix(8000)) + "…" : rawSlice
            blocks.append(.code(clipped ? "表格预览 · 复制消息可取全文" : "表格原文", preview))
        } else {
            blocks.append(.table(rows))
        }
    }
}

// Reconstruct compact inline GFM so downstream rich inline rendering handles
// nested bold, italic, code, links and strikethrough uniformly across blocks and tables.
private enum InlineSerializer {
    static func serializeChildren(of node: Markup) -> String {
        var result = ""
        for child in node.children {
            append(child, to: &result)
        }
        return result
    }

    private static func append(_ node: Markup, to out: inout String) {
        switch node {
        case let text as Text:
            out += text.string
        case let code as InlineCode:
            let inner = code.code
            let delim = inner.contains("`") ? "``" : "`"
            let pad = (inner.hasPrefix("`") || inner.hasSuffix("`")) ? " " : ""
            out += "\(delim)\(pad)\(inner)\(pad)\(delim)"
        case let strong as Strong:
            out += "**\(serializeChildren(of: strong))**"
        case let emphasis as Emphasis:
            out += "*\(serializeChildren(of: emphasis))*"
        case let strike as Strikethrough:
            out += "~~\(serializeChildren(of: strike))~~"
        case let link as Link:
            let label = serializeChildren(of: link)
            if let dest = link.destination, !dest.isEmpty {
                out += "[\(label)](\(dest))"
            } else {
                out += label
            }
        case let image as Image:
            let alt = serializeChildren(of: image)
            out += alt.isEmpty ? (image.title ?? "") : alt
        case is SoftBreak, is LineBreak:
            out += "\n"
        case let html as InlineHTML:
            let lower = html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower == "<br>" || lower == "<br/>" || lower == "<br />" {
                out += "\n"
            } else {
                out += html.rawHTML
            }
        default:
            out += serializeChildren(of: node)
        }
    }
}

/// Converts inline GFM into a rich `AttributedString` directly via Apple's
/// `swift-markdown` AST, avoiding `AttributedString(markdown:)` edge-case drops.
enum RippleInlineMarkdown {
    static func attributed(_ source: String, partial: Bool) -> AttributedString? {
        if partial && source.utf8.count > 1024 { return nil }
        if !source.contains(where: { "*_`[~\\<".contains($0) }) { return nil }
        let input = partial ? balanceStreamingInline(source) : source
        let doc = Document(parsing: input, options: [.disableSmartOpts, .disableSourcePosOpts])
        var builder = AttributedBuilder()
        var firstParagraph = true
        for child in doc.children {
            if !firstParagraph { builder.appendPlain("\n") }
            firstParagraph = false
            builder.visit(child)
        }
        return builder.result.characters.isEmpty ? nil : builder.result
    }

    // Balance incomplete inline code and bold tokens on the actively streaming
    // tail so formatting does not flicker mid-token. Never mutates copied text.
    private static func balanceStreamingInline(_ text: String) -> String {
        var value = text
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
        return value
    }

    private struct AttributedBuilder {
        var result = AttributedString()
        private var intent: InlinePresentationIntent = []
        private var linkURL: URL?

        mutating func appendPlain(_ string: String) {
            guard !string.isEmpty else { return }
            var run = AttributedString(string)
            if !intent.isEmpty {
                run.inlinePresentationIntent = intent
            }
            if let linkURL {
                run.link = linkURL
            }
            result.append(run)
        }

        mutating func visit(_ node: Markup) {
            switch node {
            case let text as Text:
                appendPlain(text.string)
            case let code as InlineCode:
                var run = AttributedString(code.code)
                run.inlinePresentationIntent = intent.union(.code)
                if let linkURL { run.link = linkURL }
                result.append(run)
            case let strong as Strong:
                let prev = intent
                intent.insert(.stronglyEmphasized)
                for child in strong.children { visit(child) }
                intent = prev
            case let emphasis as Emphasis:
                let prev = intent
                intent.insert(.emphasized)
                for child in emphasis.children { visit(child) }
                intent = prev
            case let strike as Strikethrough:
                let prev = intent
                intent.insert(.strikethrough)
                for child in strike.children { visit(child) }
                intent = prev
            case let link as Link:
                let prevURL = linkURL
                if let dest = link.destination, !dest.isEmpty {
                    linkURL = URL(string: dest)
                        ?? dest.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:))
                }
                for child in link.children { visit(child) }
                linkURL = prevURL
            case let image as Image:
                let alt = InlineSerializer.serializeChildren(of: image)
                appendPlain(alt.isEmpty ? (image.title ?? "") : alt)
            case is SoftBreak, is LineBreak:
                appendPlain("\n")
            case let html as InlineHTML:
                let lower = html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                appendPlain((lower == "<br>" || lower == "<br/>" || lower == "<br />") ? "\n" : html.rawHTML)
            default:
                for child in node.children { visit(child) }
            }
        }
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
