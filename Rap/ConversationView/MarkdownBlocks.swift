import AppKit

/// Claude's replies as the Monospace design draws them: 13/22 SF Mono,
/// bold in white, list bullets as blue en dashes, inline code in light blue
/// with no background. A small block parser; inline styles come from
/// Foundation's Markdown. Tables are padded into columns (it's monospace).
///
/// This file is the part with no SwiftUI (the tests build it): the blocks,
/// how a reply's text blocks become one text (`compose`), and updating a
/// text view's text in place (`replaceChanged`). The views are in
/// Markdown.swift.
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

    // MARK: Text blocks as one text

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

    /// A run of text blocks as one text, laid out as the separate views
    /// were: `gap` points between blocks (as the stack's spacing), a list
    /// item's marker in `markerColor`, then `markerGap` points, its lines
    /// lined up after the marker, `indentStep` points per level. `style`
    /// styles a block's own text. The newline between two blocks is marked
    /// `.rapBlockBreak`, so a selection's text has an empty line there, as
    /// when it ran across views (`plainText`).
    static func compose(_ blocks: [Block], font: NSFont, markerColor: NSColor, gap: CGFloat = 10,
                        markerGap: CGFloat = 10, indentStep: CGFloat = 20,
                        style: (Block) -> NSAttributedString) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, block) in blocks.enumerated() {
            let part = NSMutableAttributedString(attributedString: style(block))
            if case .item(let marker, let indent, _) = block {
                let lead = CGFloat(indent) * indentStep
                let width = ceil((marker as NSString).size(withAttributes: [.font: font]).width)
                let at = part.length > 0 ? part.attributes(at: 0, effectiveRange: nil) : [:]
                var markerAttrs = at
                markerAttrs[.font] = font
                markerAttrs[.foregroundColor] = markerColor
                markerAttrs.removeValue(forKey: .link)
                part.insert(NSAttributedString(string: marker + "\t", attributes: markerAttrs), at: 0)
                restyle(part, in: NSRange(location: 0, length: part.length)) { p in
                    p.firstLineHeadIndent = lead
                    p.headIndent = lead + width + markerGap
                    p.tabStops = [NSTextTab(textAlignment: .left, location: lead + width + markerGap)]
                    p.defaultTabInterval = 0
                }
            }
            let last = i == blocks.count - 1
            if !last {
                var attrs = part.length > 0 ? part.attributes(at: part.length - 1, effectiveRange: nil) : [:]
                attrs[.rapBlockBreak] = true
                attrs.removeValue(forKey: .link)
                part.append(NSAttributedString(string: "\n", attributes: attrs))
            }
            // The space after the block: on its last line, with the newline
            // that ends it.
            let text = part.string as NSString
            let end = last ? text.length : text.length - 1
            var lineStart = 0
            if end > 0 {
                let r = text.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: end))
                if r.location != NSNotFound { lineStart = r.location + 1 }
            }
            restyle(part, in: NSRange(location: lineStart, length: text.length - lineStart)) { p in
                p.paragraphSpacing = last ? 0 : gap
            }
            out.append(part)
        }
        return out
    }

    /// Changes the paragraph style over `range` (each run's own, copied).
    private static func restyle(_ s: NSMutableAttributedString, in range: NSRange, _ change: (NSMutableParagraphStyle) -> Void) {
        guard range.length > 0 else { return }
        var runs: [(NSRange, NSMutableParagraphStyle)] = []
        s.enumerateAttribute(.paragraphStyle, in: range) { value, r, _ in
            let p = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            change(p)
            runs.append((r, p))
        }
        for (r, p) in runs { s.addAttribute(.paragraphStyle, value: p, range: r) }
    }

    /// A selection's text: an empty line where blocks meet, as when each
    /// block was a view of its own.
    static func plainText(_ s: NSAttributedString) -> String {
        let m = NSMutableString(string: s.string)
        var breaks: [Int] = []
        s.enumerateAttribute(.rapBlockBreak, in: NSRange(location: 0, length: s.length)) { value, r, _ in
            if value != nil { breaks += r.location..<NSMaxRange(r) }
        }
        for i in breaks.reversed() { m.insert("\n", at: i) }
        return m as String
    }

    /// Puts `text` in `storage`, replacing only what changed: from the
    /// start of the first line that differs. A reply streaming in changes
    /// its end, so the rest keeps its layout rather than being laid out
    /// again for every piece.
    static func replaceChanged(_ storage: NSTextStorage, with text: NSAttributedString) {
        let old = storage.string as NSString, new = text.string as NSString
        let common = commonPrefix(old, new)
        if common == old.length, common == new.length {
            if !storage.isEqual(to: text) { storage.setAttributedString(text) }
            return
        }
        let start = common == 0 ? 0 : {
            let r = new.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: common))
            return r.location == NSNotFound ? 0 : r.location + 1
        }()
        // What stays must be the same, attributes and all.
        if start > 0, !storage.attributedSubstring(from: NSRange(location: 0, length: start))
            .isEqual(to: text.attributedSubstring(from: NSRange(location: 0, length: start))) {
            storage.setAttributedString(text)
            return
        }
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: start, length: old.length - start),
                                  with: text.attributedSubstring(from: NSRange(location: start, length: new.length - start)))
        storage.endEditing()
    }

    /// How many UTF-16 units two strings share at the start.
    static func commonPrefix(_ a: NSString, _ b: NSString) -> Int {
        let n = min(a.length, b.length)
        guard n > 0 else { return 0 }
        var x = [unichar](repeating: 0, count: n), y = [unichar](repeating: 0, count: n)
        a.getCharacters(&x, range: NSRange(location: 0, length: n))
        b.getCharacters(&y, range: NSRange(location: 0, length: n))
        var i = 0
        while i < n, x[i] == y[i] { i += 1 }
        return i
    }
}

extension NSAttributedString.Key {
    /// The newline between two blocks of one text (Markdown.compose).
    static let rapBlockBreak = NSAttributedString.Key("RapBlockBreak")
}
