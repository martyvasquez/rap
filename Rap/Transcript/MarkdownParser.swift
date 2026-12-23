import Foundation

/// A reply's Markdown as blocks: a small block parser, shared by the Mac and the phone (each
/// draws the blocks its own way; inline styles come from Foundation's Markdown). Tables are
/// padded into columns (the content is monospaced).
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

    // MARK: Runs of text blocks

    /// A reply's blocks as views: a run of text blocks (paragraphs,
    /// headings, list items) is one text view; code, tables, quotes and
    /// rules are views of their own. A reply was a text view per block,
    /// and a long conversation thousands of them, laid out again as a
    /// reply streamed in (docs/PERFORMANCE.md).
    enum Segment: Equatable {
        case text([Block])
        case other(Block)
    }

    static func segments(_ blocks: [Block]) -> [Segment] {
        var out: [Segment] = []
        var run: [Block] = []
        for block in blocks {
            switch block {
            case .paragraph, .heading, .item:
                run.append(block)
            default:
                if !run.isEmpty { out.append(.text(run)); run = [] }
                out.append(.other(block))
            }
        }
        if !run.isEmpty { out.append(.text(run)) }
        return out
    }
}
