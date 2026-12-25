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

                out.append(cleanMathDelimiters(line))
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

    // Lightly format common LaTeX inline/display wrappers outside code fences into readable Unicode math
    // so formulas don't render as raw ugly backslashes.
    private static func cleanMathDelimiters(_ line: String) -> String {
        guard line.contains("\\(") || line.contains("\\[") || line.contains("$$") else { return line }
        var result = line
        result = result.replacingOccurrences(of: "\\[", with: " ")
        result = result.replacingOccurrences(of: "\\]", with: " ")
        result = result.replacingOccurrences(of: "\\(", with: "`")
        result = result.replacingOccurrences(of: "\\)", with: "`")
        for (latex, sym) in [
            ("\\times", "×"), ("\\cdot", "·"), ("\\div", "÷"), ("\\pm", "±"),
            ("\\leq", "≤"), ("\\le", "≤"), ("\\geq", "≥"), ("\\ge", "≥"),
            ("\\neq", "≠"), ("\\approx", "≈"), ("\\infty", "∞"), ("\\sum", "∑"),
            ("\\prod", "∏"), ("\\sqrt", "√"), ("\\rightarrow", "→"), ("\\to", "→"),
            ("\\leftarrow", "←"), ("\\Rightarrow", "⇒"), ("\\alpha", "α"),
            ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"), ("\\theta", "θ"),
            ("\\lambda", "λ"), ("\\mu", "μ"), ("\\pi", "π"), ("\\sigma", "σ"),
            ("\\omega", "ω"), ("\\Delta", "Δ"), ("\\Sigma", "Σ"), ("\\Omega", "Ω")
        ] {
            if result.contains(latex) {
                result = result.replacingOccurrences(of: latex, with: sym)
            }
        }
        return result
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
        case block
    }

    struct Segment: Equatable {
        let text: String
        let kind: Kind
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
                if isFenceBalanced(extra) && !startsWithIndentedContinuation(source[splitIdx...]) {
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
            rawBlocks.append((cur.joined(separator: "\n"), curKind))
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

            // 1. Track fenced code blocks (keep entire fence as one block).
            if let ch = trimmed.first, ch == "`" || ch == "~" {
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
                        // Indented fence inside an active list stays attached to the list.
                        let indentedInList = curIsList && (line.hasPrefix("  ") || line.hasPrefix("\t"))
                        if !indentedInList && !cur.isEmpty {
                            flush()
                        }
                        inFence = ch
                        fenceLen = run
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
            Segment(text: item.0, kind: item.1, isTail: markTail && idx == rawBlocks.count - 1)
        }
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

    private func isFenceBalanced(_ slice: Substring) -> Bool {
        var inFence: Character?
        var fenceLen = 0
        for rawLine in slice.split(separator: "\n", omittingEmptySubsequences: false) {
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
        return inFence == nil
    }
}
