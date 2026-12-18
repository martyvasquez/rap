import SwiftUI

/// Markdown's views (the parser and text composition: MarkdownBlocks.swift).
extension Markdown {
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

}

/// A reply's Markdown, laid out.
struct MarkdownView: View {
    let text: String
    @Environment(\.fileRoot) private var root

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // A run of paragraphs, headings and list items is one text view.
            ForEach(Array(Markdown.segments(Markdown.blocks(text)).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let blocks): SelectableText(text: Markdown.nsText(blocks, root: root))
                case .other(let block): view(for: block)
                }
            }
        }
    }

    @ViewBuilder private func view(for block: Markdown.Block) -> some View {
        switch block {
        case .paragraph, .heading, .item:
            SelectableText(text: Markdown.nsText([block], root: root))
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
