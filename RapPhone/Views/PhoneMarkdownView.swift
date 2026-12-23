import SwiftUI

/// A reply's Markdown on the phone, drawn from the Mac's blocks (Rap/Transcript/
/// MarkdownParser.swift) in the Mac's colours: bold in white, list bullets as blue en dashes,
/// inline code in light blue with no background, code in a well, tables as padded columns.
struct PhoneMarkdownView: View {
    let text: String
    var base: Color = PhoneTheme.reply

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
            Text(Self.inline(s, base: base)).lineSpacing(PhoneTheme.contentLineSpacing)
        case .heading(_, let s):
            Text(Self.inline(s, base: .white)).font(PhoneTheme.contentBold).lineSpacing(PhoneTheme.contentLineSpacing)
        case .item(let marker, let indent, let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(PhoneTheme.accent)
                Text(Self.inline(s, base: base)).lineSpacing(PhoneTheme.contentLineSpacing)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .quote(let s):
            HStack(spacing: 10) {
                Rectangle().fill(PhoneTheme.faint).frame(width: 2)
                Text(Self.inline(s, base: PhoneTheme.secondary)).lineSpacing(PhoneTheme.contentLineSpacing)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(_, let code):
            PhoneCodeBlock(text: code)
        case .table(let rows):
            // Monospaced columns, wider than the screen if they must be.
            ScrollView(.horizontal) {
                Text(Markdown.tableText(rows)).foregroundStyle(base).lineSpacing(PhoneTheme.contentLineSpacing)
                    .fixedSize()
            }
            .scrollIndicators(.never)
        case .rule:
            Rectangle().fill(PhoneTheme.separator).frame(height: 0.5)
        }
    }

    /// Inline Markdown (bold, code, links, emphasis) in the design's colours.
    static func inline(_ text: String, base: Color) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var s = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        s.foregroundColor = base
        for run in s.runs {
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                s[run.range].foregroundColor = PhoneTheme.code
            } else if intent.contains(.stronglyEmphasized) {
                s[run.range].foregroundColor = .white
                s[run.range].font = PhoneTheme.contentBold
            } else if intent.contains(.emphasized) {
                s[run.range].font = PhoneTheme.content.italic()
            }
            if run.link != nil { s[run.range].foregroundColor = PhoneTheme.link }
        }
        return s
    }
}

/// Code in a well, in the chrome colour; long lines scroll sideways.
struct PhoneCodeBlock: View {
    let text: String

    var body: some View {
        ScrollView(.horizontal) {
            Text(text).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.reply).lineSpacing(3)
                .fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PhoneTheme.chrome, in: RoundedRectangle(cornerRadius: 9))
    }
}
