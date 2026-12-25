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

    private static func pipeColumns(_ line: String) -> Int? {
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

/// Splits long actively-streaming Markdown documents at safe blank-line boundaries
/// outside fenced code blocks so completed blocks stay frozen (and get full Highlight.js
/// syntax colors immediately) while only the tiny live tail re-parses per token.
final class RippleMarkdownSplitter {
    struct Segment: Equatable {
        let text: String
        let isTail: Bool
    }

    private var frozenRaw = ""
    private var frozenSegments: [String] = []

    func split(_ source: String, streaming: Bool) -> [Segment] {
        guard !source.isEmpty else {
            frozenRaw = ""
            frozenSegments = []
            return []
        }
        guard streaming, source.utf8.count >= 512, !source.contains("\r"),
              let split = source.range(of: "\n\n", options: .backwards) else {
            frozenRaw = ""
            frozenSegments = []
            let prepared = RippleMarkdownPreprocessor.prepare(source, streaming: streaming)
            return prepared.isEmpty ? [] : [Segment(text: prepared, isTail: streaming)]
        }

        let finished = source[..<split.upperBound]
        if !frozenRaw.isEmpty && !finished.utf8.starts(with: frozenRaw.utf8) {
            frozenRaw = ""
            frozenSegments = []
        }

        let start = source.utf8.index(source.startIndex, offsetBy: frozenRaw.utf8.count)
        let extra = source[start..<split.upperBound]

        if !extra.isEmpty {
            if isFenceBalanced(extra) {
                frozenRaw += extra
                let preparedExtra = RippleMarkdownPreprocessor.prepare(String(extra), streaming: false)
                if !preparedExtra.isEmpty {
                    frozenSegments.append(preparedExtra)
                }
            } else {
                let tailAll = RippleMarkdownPreprocessor.prepare(String(source[start...]), streaming: true)
                var result = frozenSegments.map { Segment(text: $0, isTail: false) }
                if !tailAll.isEmpty { result.append(Segment(text: tailAll, isTail: true)) }
                return result
            }
        }

        var result = frozenSegments.map { Segment(text: $0, isTail: false) }
        let tail = RippleMarkdownPreprocessor.prepare(String(source[split.upperBound...]), streaming: true)
        if !tail.isEmpty {
            result.append(Segment(text: tail, isTail: true))
        }
        return result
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
