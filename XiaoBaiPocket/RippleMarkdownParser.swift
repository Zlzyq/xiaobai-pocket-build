import Foundation

/// Pure-Foundation GFM preprocessor and incremental streaming chunker feeding `MarkdownUI`.
/// - Protects `cmark-gfm` against huge (>32-column) malformed tables by wrapping them in fenced previews.
/// - Disambiguates standalone `---` lines directly under paragraphs into thematic breaks rather than Setext H2.
/// - Balances open fenced code blocks and trailing inline markers during live streaming so code cards render
///   immediately instead of flashing raw backticks.
/// - Splits long streaming messages into frozen completed chunks + 1 mutable tail chunk for O(1) incremental updates.
enum RippleMarkdownPreprocessor {
    static func prepare(_ raw: String, streaming: Bool) -> String {
        guard !raw.isEmpty else { return "" }
        let unix = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = unix.components(separatedBy: "\n")
        var out: [String] = []
        out.reserveCapacity(lines.count + 4)

        var inFence: Character?
        var fenceLen = 0
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Track fenced code blocks (backticks or tildes, >= 3 chars).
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
                    out.append(line)
                    i += 1
                    continue
                }
            }

            if inFence == nil {
                // Guard against monster >32-column pipe tables before cmark-gfm builds an oversized table AST.
                if i + 1 < lines.count,
                   let cols = pipeColumns(trimmed),
                   cols > 32,
                   isTableSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces), expectedColumns: cols) {
                    let start = i
                    i += 2
                    while i < lines.count {
                        let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                        guard !candidate.isEmpty, candidate.contains("|") else { break }
                        i += 1
                    }
                    var preview = ""
                    for row in lines[start..<i] {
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

                // LLMs frequently emit `paragraph\n---\n## Heading` intending a horizontal rule, not Setext H2.
                if !out.isEmpty,
                   !out[out.count - 1].trimmingCharacters(in: .whitespaces).isEmpty,
                   trimmed.count >= 3,
                   trimmed.allSatisfy({ $0 == "-" || $0 == " " }),
                   trimmed.filter({ $0 == "-" }).count >= 3 {
                    out.append("")
                }

                out.append(line)
            } else {
                out.append(line)
            }
            i += 1
        }

        // Balance an unclosed code fence during live streaming so the code block
        // renders inside its styled code card immediately while tokens arrive.
        if streaming, let active = inFence {
            out.append(String(repeating: String(active), count: max(3, fenceLen)))
            return out.joined(separator: "\n")
        }

        var joined = out.joined(separator: "\n")
        if streaming && inFence == nil {
            joined = balanceStreamingInlineTail(joined)
        }
        return joined
    }

    static func pipeColumns(_ line: String) -> Int? {
        guard line.contains("|") else { return nil }
        var values: [String] = []
        var cell = ""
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
        return values.count >= 2 ? values.count : nil
    }

    static func isTableSeparator(_ line: String, expectedColumns: Int) -> Bool {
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

    /// Detects genuine LaTeX math outside inline code spans following GitHub / Pandoc math rules:
    /// - Display math: `$$...$$`, `\[...\]`, `\begin{env}...\end{env}`
    /// - Inline math: `\(...\)` or `$...$` (opening `$` not followed by space, closing `$` not preceded by space or followed by a digit, so `$100 ... $200` prices never false-trigger).
    static func containsMath(_ text: String) -> Bool {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") || text.contains("\\begin{") else {
            return false
        }
        let chars = Array(text)
        let n = chars.count
        var i = 0
        var inCode = false
        while i < n {
            let ch = chars[i]
            if ch == "`" {
                inCode.toggle()
                i += 1
                continue
            }
            if inCode {
                i += 1
                continue
            }
            if ch == "\\" && i + 1 < n {
                let next = chars[i + 1]
                if next == "(" && text.contains("\\)") { return true }
                if next == "[" && text.contains("\\]") { return true }
                if next == "b",
                   sliceEquals(chars, at: i, target: "\\begin{"),
                   text.contains("\\end{") {
                    return true
                }
                i += 2
                continue
            }
            if ch == "$" {
                // Display `$$...$$`
                if i + 1 < n && chars[i + 1] == "$" {
                    var j = i + 2
                    while j + 1 < n {
                        if chars[j] == "\\" { j += 2; continue }
                        if chars[j] == "$" && chars[j + 1] == "$" {
                            if j > i + 2 { return true }
                            break
                        }
                        j += 1
                    }
                    i += 2
                    continue
                }
                // Inline `$...$` (Pandoc / GitHub math delimiter rules)
                if i + 1 < n && !chars[i + 1].isWhitespace && chars[i + 1] != "$" {
                    var j = i + 1
                    while j < n {
                        if chars[j] == "\\" { j += 2; continue }
                        if chars[j] == "`" || chars[j] == "\n" { break }
                        if chars[j] == "$" {
                            let prevSpace = chars[j - 1].isWhitespace
                            let nextDigit = (j + 1 < n) && chars[j + 1].isASCII && chars[j + 1].isNumber
                            if !prevSpace && !nextDigit && j > i + 1 {
                                return true
                            }
                            break
                        }
                        j += 1
                    }
                }
            }
            i += 1
        }
        return false
    }

    private static func sliceEquals(_ chars: [Character], at start: Int, target: String) -> Bool {
        let t = Array(target)
        guard start + t.count <= chars.count else { return false }
        for k in 0..<t.count where chars[start + k] != t[k] { return false }
        return true
    }

    private static func balanceStreamingInlineTail(_ text: String) -> String {
        let splitIdx = text.range(of: "\n\n", options: .backwards)?.upperBound ?? text.startIndex
        let tail = String(text[splitIdx...])
        guard tail.utf8.count <= 1536, tail.contains(where: { $0 == "`" || $0 == "*" }) else {
            return text
        }
        var value = tail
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
        return String(text[..<splitIdx]) + value
    }
}

/// Splits Markdown into independent single-block segments so:
/// 1. Each `Markdown(segment)` view has 1 top-level block, eliminating `MarkdownUI`'s
///    async `BlockSequence` `PreferenceKey` Pass-1 vs Pass-2 height drift inside `ChatLayout`.
/// 2. Long actively-streaming messages keep completed top-level blocks frozen and cached
///    across both streaming deltas and final completion for O(1) incremental updates.
final class RippleMarkdownSplitter {
    enum Kind: Equatable {
        case heading
        case rule
        case code
        case table
        case mathBlock
        case list
        case quote
        case block
    }

    struct Segment: Equatable {
        let text: String
        let kind: Kind
        let hasMath: Bool
        let isTail: Bool
    }

    private var frozenRaw = ""
    private var frozenSegments: [Segment] = []
    private var lastSource = ""
    private var lastStreaming = false
    private var lastResult: [Segment] = []

    func split(_ source: String, streaming: Bool) -> [Segment] {
        guard !source.isEmpty else {
            resetCache()
            return []
        }
        if source == lastSource && streaming == lastStreaming {
            return lastResult
        }

        let result: [Segment]
        if streaming, !source.contains("\r"),
           let splitIdx = source.range(of: "\n\n", options: .backwards)?.upperBound {
            let finished = source[..<splitIdx]
            if !frozenRaw.isEmpty && !finished.utf8.starts(with: frozenRaw.utf8) {
                frozenRaw = ""
                frozenSegments = []
            }
            let start = source.utf8.index(source.startIndex, offsetBy: frozenRaw.utf8.count)
            let extra = source[start..<splitIdx]
            if !extra.isEmpty {
                if isFenceAndMathBalanced(extra) && !startsWithIndentedContinuation(source[splitIdx...]) {
                    frozenRaw += extra
                    let preparedExtra = RippleMarkdownPreprocessor.prepare(String(extra), streaming: false)
                    frozenSegments.append(contentsOf: Self.splitBlocks(preparedExtra, markTail: false))
                } else {
                    let tailPrepared = RippleMarkdownPreprocessor.prepare(String(source[start...]), streaming: true)
                    var combined = frozenSegments
                    combined.append(contentsOf: Self.splitBlocks(tailPrepared, markTail: true))
                    result = combined
                    cache(source: source, streaming: streaming, result: result)
                    return result
                }
            }
            var combined = frozenSegments
            let tailPrepared = RippleMarkdownPreprocessor.prepare(String(source[splitIdx...]), streaming: true)
            combined.append(contentsOf: Self.splitBlocks(tailPrepared, markTail: true))
            result = combined
        } else if !streaming, !frozenRaw.isEmpty, !source.contains("\r"), source.utf8.starts(with: frozenRaw.utf8) {
            // Preserve identical frozen block boundaries across live -> settled completion
            // so the reader's scroll position never shifts when streaming ends.
            let start = source.utf8.index(source.startIndex, offsetBy: frozenRaw.utf8.count)
            var combined = frozenSegments
            let tailPrepared = RippleMarkdownPreprocessor.prepare(String(source[start...]), streaming: false)
            combined.append(contentsOf: Self.splitBlocks(tailPrepared, markTail: false))
            result = combined
        } else {
            frozenRaw = ""
            frozenSegments = []
            let prepared = RippleMarkdownPreprocessor.prepare(source, streaming: streaming)
            result = Self.splitBlocks(prepared, markTail: streaming)
        }

        cache(source: source, streaming: streaming, result: result)
        return result
    }

    private func resetCache() {
        frozenRaw = ""
        frozenSegments = []
        lastSource = ""
        lastStreaming = false
        lastResult = []
    }

    private func cache(source: String, streaming: Bool, result: [Segment]) {
        lastSource = source
        lastStreaming = streaming
        lastResult = result
    }

    /// Splits a preprocessed Markdown string into top-level logical blocks
    /// (keeping fenced code blocks, tables, blockquotes, and lists intact).
    static func splitBlocks(_ prepared: String, markTail: Bool) -> [Segment] {
        guard !prepared.isEmpty else { return [] }
        let lines = prepared.components(separatedBy: "\n")
        var rawBlocks: [(String, Kind)] = []
        rawBlocks.reserveCapacity(max(1, lines.count / 2))

        var cur: [String] = []
        var curKind: Kind = .block
        var curIsList = false
        var curIsQuote = false
        var curIsTable = false
        var inFence: Character?
        var fenceLen = 0
        var mathCloseToken: String?

        func flush() {
            while let first = cur.first, first.trimmingCharacters(in: .whitespaces).isEmpty { cur.removeFirst() }
            while let last = cur.last, last.trimmingCharacters(in: .whitespaces).isEmpty { cur.removeLast() }
            guard !cur.isEmpty else {
                curIsList = false
                curIsQuote = false
                curIsTable = false
                curKind = .block
                return
            }
            let finalKind: Kind = curKind != .block ? curKind : (curIsTable ? .table : (curIsQuote ? .quote : (curIsList ? .list : .block)))
            rawBlocks.append((cur.joined(separator: "\n"), finalKind))
            cur.removeAll(keepingCapacity: true)
            curIsList = false
            curIsQuote = false
            curIsTable = false
            curKind = .block
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. Track fenced code blocks (keep entire fence as one `.code` block).
            if mathCloseToken == nil, let ch = trimmed.first, ch == "`" || ch == "~" {
                let run = trimmed.prefix(while: { $0 == ch }).count
                if run >= 3 {
                    if let active = inFence {
                        cur.append(line)
                        if ch == active && run >= fenceLen && trimmed.dropFirst(run).allSatisfy({ $0.isWhitespace }) {
                            inFence = nil
                            fenceLen = 0
                            flush()
                        }
                        i += 1
                        continue
                    } else {
                        let indentedInList = curIsList && (line.hasPrefix("  ") || line.hasPrefix("\t"))
                        if !indentedInList && !cur.isEmpty {
                            flush()
                        }
                        inFence = ch
                        fenceLen = run
                        if !indentedInList { curKind = .code }
                        cur.append(line)
                        i += 1
                        continue
                    }
                }
            }

            if inFence != nil {
                cur.append(line)
                i += 1
                continue
            }

            // 1b. Track multi-line display LaTeX blocks (`$$...$$`, `\[...\]`, `\begin{...}...\end{...}`).
            if let closer = mathCloseToken {
                cur.append(line)
                if trimmed.contains(closer) {
                    mathCloseToken = nil
                    flush()
                }
                i += 1
                continue
            }
            if !curIsQuote, let opener = detectDisplayMathOpener(trimmed) {
                if !cur.isEmpty { flush() }
                curKind = .mathBlock
                cur.append(line)
                if opener.closedOnSameLine {
                    flush()
                } else {
                    mathCloseToken = opener.closer
                }
                i += 1
                continue
            }

            // 2. Blank line separates top-level blocks unless followed by an indented list continuation.
            if trimmed.isEmpty {
                if curIsList, let nextNonBlank = nextNonBlankLine(in: lines, after: i),
                   nextNonBlank.hasPrefix("  ") || nextNonBlank.hasPrefix("\t") {
                    cur.append(line)
                } else {
                    flush()
                }
                i += 1
                continue
            }

            // 3. Single ATX heading (`#`..`######` + space) is always its own standalone block.
            if isATXHeading(trimmed) {
                if !cur.isEmpty { flush() }
                cur.append(line)
                curKind = .heading
                flush()
                i += 1
                continue
            }

            // 4. Thematic break (`---`, `***`, `___`) is always its own standalone block.
            if isThematicBreak(trimmed) && !curIsQuote {
                if !cur.isEmpty { flush() }
                cur.append(line)
                curKind = .rule
                flush()
                i += 1
                continue
            }

            // 5. GFM table start (`header` + `|---|` separator).
            if !curIsTable && !curIsQuote && !curIsList,
               i + 1 < lines.count,
               let cols = RippleMarkdownPreprocessor.pipeColumns(trimmed),
               RippleMarkdownPreprocessor.isTableSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces), expectedColumns: cols) {
                if !cur.isEmpty { flush() }
                curIsTable = true
                cur.append(line)
                i += 1
                continue
            }
            if curIsTable && !trimmed.contains("|") {
                flush()
            }

            // 6. Blockquote transition.
            let lineIsQuote = trimmed.hasPrefix(">")
            if curIsQuote && !lineIsQuote {
                flush()
            } else if !curIsQuote && lineIsQuote {
                if !cur.isEmpty { flush() }
                curIsQuote = true
            }

            // 7. Tight list directly after a plain paragraph without a blank line.
            let lineIsList = isListMarker(trimmed)
            if !curIsList && !curIsQuote && !curIsTable && lineIsList {
                if !cur.isEmpty { flush() }
                curIsList = true
            } else if cur.isEmpty && lineIsList {
                curIsList = true
            }

            cur.append(line)
            i += 1
        }
        flush()

        guard !rawBlocks.isEmpty else { return [] }
        return rawBlocks.enumerated().map { idx, item in
            let hasMath: Bool
            switch item.1 {
            case .code, .table, .rule:
                hasMath = false
            case .mathBlock:
                hasMath = true
            case .heading, .list, .quote, .block:
                hasMath = RippleMarkdownPreprocessor.containsMath(item.0)
            }
            return Segment(text: item.0, kind: item.1, hasMath: hasMath, isTail: markTail && idx == rawBlocks.count - 1)
        }
    }

    private struct MathOpener {
        let closer: String
        let closedOnSameLine: Bool
    }

    private static let mathEnvironments: Set<String> = [
        "equation", "equation*", "align", "align*", "aligned", "gather", "gather*", "gathered",
        "cases", "dcases", "rcases", "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix",
        "smallmatrix", "array", "split", "multline", "multline*", "eqnarray", "eqnarray*", "flalign", "flalign*"
    ]

    private static func detectDisplayMathOpener(_ trimmed: String) -> MathOpener? {
        if trimmed.hasPrefix("$$") {
            let after = trimmed.dropFirst(2)
            let closed = after.contains("$$")
            return MathOpener(closer: "$$", closedOnSameLine: closed)
        }
        if trimmed.hasPrefix("\\[") {
            let closed = trimmed.dropFirst(2).contains("\\]")
            return MathOpener(closer: "\\]", closedOnSameLine: closed)
        }
        if trimmed.hasPrefix("\\begin{"), let closeBrace = trimmed.dropFirst(7).firstIndex(of: "}") {
            let env = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 7)..<closeBrace])
            if mathEnvironments.contains(env) {
                let closer = "\\end{\(env)}"
                return MathOpener(closer: closer, closedOnSameLine: trimmed.contains(closer))
            }
        }
        return nil
    }

    private static func nextNonBlankLine(in lines: [String], after index: Int) -> String? {
        var j = index + 1
        while j < lines.count {
            if !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                return lines[j]
            }
            j += 1
        }
        return nil
    }

    private func startsWithIndentedContinuation(_ slice: Substring) -> Bool {
        guard let firstLine = slice.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first else {
            return false
        }
        return firstLine.hasPrefix("  ") || firstLine.hasPrefix("\t")
    }

    private static func isATXHeading(_ trimmed: String) -> Bool {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard hashes >= 1 && hashes <= 6 else { return false }
        let rest = trimmed.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        guard let marker = trimmed.first, marker == "-" || marker == "*" || marker == "_" else { return false }
        var count = 0
        for ch in trimmed {
            if ch == marker { count += 1 }
            else if ch != " " && ch != "\t" { return false }
        }
        return count >= 3
    }

    private static func isListMarker(_ trimmed: String) -> Bool {
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return true
        }
        let digits = trimmed.prefix(while: { $0.isNumber })
        if !digits.isEmpty && digits.count <= 9 {
            let after = trimmed.dropFirst(digits.count)
            if after.hasPrefix(". ") || after.hasPrefix(") ") {
                return true
            }
        }
        return false
    }

    private func isFenceAndMathBalanced(_ slice: Substring) -> Bool {
        var inFence: Character?
        var fenceLen = 0
        var mathCloseToken: String?
        for rawLine in slice.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = String(rawLine.drop(while: { $0 == " " || $0 == "\t" }))
            if mathCloseToken == nil, let ch = trimmed.first, ch == "`" || ch == "~" {
                let run = trimmed.prefix(while: { $0 == ch })
                if run.count >= 3 {
                    if let active = inFence {
                        if ch == active && run.count >= fenceLen && trimmed.dropFirst(run.count).allSatisfy({ $0.isWhitespace }) {
                            inFence = nil
                            fenceLen = 0
                        }
                    } else {
                        inFence = ch
                        fenceLen = run.count
                    }
                    continue
                }
            }
            if inFence != nil { continue }
            if let closer = mathCloseToken {
                if trimmed.contains(closer) { mathCloseToken = nil }
            } else if let opener = Self.detectDisplayMathOpener(trimmed), !opener.closedOnSameLine {
                mathCloseToken = opener.closer
            }
        }
        return inFence == nil && mathCloseToken == nil
    }
}
