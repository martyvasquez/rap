import SwiftUI

/// Claude's replies as the Monospace design draws them: 13/22 SF Mono,
/// bold in white, list bullets as blue en dashes, inline code in light blue
/// with no background. A small block parser; inline styles come from
/// Foundation's Markdown. Tables are padded into columns (it's monospace).
enum Markdown {
    enum Block: Equatable {
        case paragraph(String)
        case heading(Int, String)
        case item(marker: String, indent: Int, text: String)
        case quote(String)
        case code(language: String, text: String)
        case table([[String]])
        case rule
    }

    static func blocks(_ source: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var table: [[String]] = []
        var code: (lang: String, lines: [String])?

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !table.isEmpty { blocks.append(.table(table)); table = [] }
        }

        for raw in source.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if var c = code {
                if line.hasPrefix("```") {
                    blocks.append(.code(language: c.lang, text: c.lines.joined(separator: "\n")))
                    code = nil
                } else {
                    c.lines.append(raw)
                    code = c
                }
                continue
            }
            if line.hasPrefix("```") {
                flush()
                code = (String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces), [])
                continue
            }
            if line.hasPrefix("|") {
                if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                // The header's separator row (|---|:--:|) isn't content.
                if !cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } && !$0.isEmpty }) { table.append(cells) }
                continue
            }
            if line.isEmpty { flush(); continue }
            if ["---", "***", "___"].contains(line) { flush(); blocks.append(.rule); continue }
            if line.hasPrefix("#") {
                let level = line.prefix { $0 == "#" }.count
                if level <= 6, line.dropFirst(level).first == " " {
                    flush()
                    blocks.append(.heading(level, String(line.dropFirst(level + 1))))
                    continue
                }
            }
            if line.hasPrefix("> ") || line == ">" {
                flush()
                blocks.append(.quote(String(line.dropFirst(line == ">" ? 1 : 2))))
                continue
            }
            let indent = raw.prefix { $0 == " " }.count / 2
            if let first = line.first, "-*+".contains(first), line.dropFirst().first == " " {
                flush()
                blocks.append(.item(marker: "–", indent: indent, text: String(line.dropFirst(2))))
                continue
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
               line[line.index(after: dot)...].first == " " {
                flush()
                blocks.append(.item(marker: String(line[...dot]), indent: indent,
                                    text: String(line[line.index(dot, offsetBy: 2)...])))
                continue
            }
            if !table.isEmpty { blocks.append(.table(table)); table = [] }
            paragraph.append(line)
        }
        if let c = code { blocks.append(.code(language: c.lang, text: c.lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    /// Inline Markdown (bold, code, links, emphasis) in the design's colours.
    static func inline(_ text: String, base: Color = Theme.reply) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var s = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        s.foregroundColor = base
        for run in s.runs {
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                s[run.range].foregroundColor = Theme.code
            } else if intent.contains(.stronglyEmphasized) {
                s[run.range].foregroundColor = .white
                s[run.range].font = Theme.contentBold
            } else if intent.contains(.emphasized) {
                s[run.range].font = Theme.content.italic()
            }
            if run.link != nil { s[run.range].foregroundColor = Theme.link }
        }
        return s
    }

    /// A table as padded columns, with a rule under the header.
    static func tableText(_ rows: [[String]]) -> String {
        let columns = rows.map(\.count).max() ?? 0
        var widths = Array(repeating: 0, count: columns)
        let plain = rows.map { $0.map { $0.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") } }
        for row in plain { for (i, c) in row.enumerated() { widths[i] = max(widths[i], c.count) } }
        func line(_ row: [String]) -> String {
            (0..<columns).map { i in
                let c = i < row.count ? row[i] : ""
                return c + String(repeating: " ", count: widths[i] - c.count)
            }.joined(separator: "  │  ")
        }
        var out = [line(plain[0])]
        out.append(widths.map { String(repeating: "─", count: $0) }.joined(separator: "──┼──"))
        out += plain.dropFirst().map(line)
        return out.joined(separator: "\n")
    }
}

/// A reply's Markdown, laid out.
struct MarkdownView: View {
    let text: String
    @Environment(\.fileRoot) private var root

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
    }

    @ViewBuilder private func view(for block: Markdown.Block) -> some View {
        switch block {
        case .paragraph(let s):
            SelectableText(text: Markdown.nsInline(s, root: root))
        case .heading(_, let s):
            SelectableText(text: Markdown.nsInline(s, color: .white, bold: true, root: root))
        case .item(let marker, let indent, let s):
            // Top-aligned: a text view has no baseline for SwiftUI to match.
            HStack(alignment: .top, spacing: 10) {
                Text(marker).foregroundStyle(Theme.accent).font(Theme.content)
                SelectableText(text: Markdown.nsInline(s, root: root))
            }
            .padding(.leading, CGFloat(indent) * 20)
        case .quote(let s):
            HStack(spacing: 10) {
                Rectangle().fill(Theme.faint).frame(width: 2)
                SelectableText(text: Markdown.nsInline(s, color: NSColor.white.withAlphaComponent(0.55), root: root))
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(_, let code):
            CodeBlock(code: code)
        case .table(let rows):
            ScrollView(.horizontal) {
                SelectableText(text: Markdown.nsPlain(Markdown.tableText(rows), size: 13), wraps: false)
            }
            .scrollIndicators(.never)
        case .rule:
            Rectangle().fill(Theme.separator).frame(height: 0.5)
        }
    }
}

/// Code in a well, in the chrome colour.
struct CodeBlock: View {
    let code: String
    var maxHeight: CGFloat? = nil

    var body: some View {
        ScrollView([.horizontal]) {
            // A text view, so a selection can run through it.
            SelectableText(text: Markdown.nsPlain(code, size: 12), wraps: false)
                .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chrome, in: RoundedRectangle(cornerRadius: 9))
    }
}
