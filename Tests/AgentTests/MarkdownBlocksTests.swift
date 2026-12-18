import AppKit
import Testing

/// A reply's text blocks as one text (MarkdownBlocks.swift).
@MainActor
@Suite struct MarkdownBlocksTests {
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    /// As nsInline does: the text, with a 6 pt line spacing.
    private func style(_ block: Markdown.Block) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 6
        let s: String
        switch block {
        case .paragraph(let t), .heading(_, let t), .item(_, _, let t): s = t
        default: s = ""
        }
        return NSAttributedString(string: s, attributes: [.font: font, .paragraphStyle: p])
    }

    private func compose(_ blocks: [Markdown.Block]) -> NSAttributedString {
        Markdown.compose(blocks, font: font, markerColor: .blue, style: style)
    }

    private func paragraph(_ s: NSAttributedString, at i: Int) -> NSParagraphStyle? {
        s.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle
    }

    @Test func textBlocksRunTogetherAndOthersStandAlone() {
        let blocks = Markdown.blocks("One\n\n# Two\n\n- three\n\n```\ncode\n```\n\nFour")
        #expect(Markdown.segments(blocks) == [
            .text([.paragraph("One"), .heading(1, "Two"), .item(marker: "–", indent: 0, text: "three")]),
            .other(.code(language: "", text: "code")),
            .text([.paragraph("Four")]),
        ])
    }

    /// The gap between blocks is the last line's paragraph spacing; a line
    /// break inside a paragraph keeps only the line spacing.
    @Test func blocksAreSpacedAsTheirViewsWere() {
        let s = compose([.paragraph("a\nb"), .heading(2, "H"), .paragraph("c")])
        #expect(s.string == "a\nb\nH\nc")
        #expect(paragraph(s, at: 0)?.paragraphSpacing == 0)   // "a": inside its paragraph
        #expect(paragraph(s, at: 2)?.paragraphSpacing == 10)  // "b": the block's last line
        #expect(paragraph(s, at: 4)?.paragraphSpacing == 10)  // "H"
        #expect(paragraph(s, at: 6)?.paragraphSpacing == 0)   // "c": the last block
        #expect(paragraph(s, at: 2)?.lineSpacing == 6)
    }

    /// A list item: its marker, a tab, and its lines lined up after it.
    @Test func aListItemsLinesLineUpAfterItsMarker() {
        let s = compose([.item(marker: "–", indent: 1, text: "nested item")])
        #expect(s.string == "–\tnested item")
        let p = paragraph(s, at: 0)
        let width = ceil(("–" as NSString).size(withAttributes: [.font: font]).width)
        #expect(p?.firstLineHeadIndent == 20)
        #expect(p?.headIndent == 20 + width + 10)
        #expect(p?.tabStops.first?.location == 20 + width + 10)
        #expect(s.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .blue)
    }

    /// A selection's text has an empty line between blocks, as it did when
    /// it ran across separate views; not inside a paragraph.
    @Test func aSelectionsTextHasEmptyLinesBetweenBlocks() {
        let s = compose([.paragraph("a\nb"), .paragraph("c"), .item(marker: "1.", indent: 0, text: "d")])
        #expect(Markdown.plainText(s) == "a\nb\n\nc\n\n1.\td")
        #expect(Markdown.plainText(s.attributedSubstring(from: NSRange(location: 2, length: 3))) == "b\n\nc")
    }

    // MARK: Replacing only what changed

    /// Records what the text storage re-lays out.
    final class Edits: NSObject, NSTextStorageDelegate {
        var ranges: [NSRange] = []
        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            ranges.append(editedRange)
        }
    }

    /// Whatever the change, the text ends up exactly as given.
    @Test func theTextEndsUpAsGiven() {
        let steps: [[Markdown.Block]] = [
            [.paragraph("Hel")],
            [.paragraph("Hello")],                                   // the last line grows
            [.paragraph("Hello"), .paragraph("wor")],                // a new block
            [.paragraph("Hello"), .heading(1, "world")],             // the last block's kind changes
            [.paragraph("Hello")],                                   // shorter
            [.paragraph("Goodbye"), .item(marker: "–", indent: 0, text: "x")],  // the start changes
            [],
            [.paragraph("again")],
        ]
        let storage = NSTextStorage()
        for blocks in steps {
            let text = compose(blocks)
            Markdown.replaceChanged(storage, with: text)
            #expect(storage.isEqual(to: text), "after \(blocks)")
        }
    }

    /// A reply streaming in: only its last line is replaced, so the lines
    /// before keep their layout.
    @Test func streamingReplacesOnlyTheLastLine() {
        let storage = NSTextStorage(attributedString: compose([.paragraph("First paragraph."), .paragraph("Seco")]))
        let edits = Edits()
        storage.delegate = edits
        Markdown.replaceChanged(storage, with: compose([.paragraph("First paragraph."), .paragraph("Second")]))
        #expect(edits.ranges.map(\.location) == [17])  // "Seco…" starts at 17
        Markdown.replaceChanged(storage, with: compose([.paragraph("First paragraph."), .paragraph("Second")]))
        #expect(edits.ranges.count == 1)  // the same: nothing done
    }

    @Test func theSharedStartIsCountedInUTF16() {
        #expect(Markdown.commonPrefix("héllo 👋 a" as NSString, "héllo 👋 b" as NSString) == 9)
        #expect(Markdown.commonPrefix("" as NSString, "x" as NSString) == 0)
        #expect(Markdown.commonPrefix("abc" as NSString, "abc" as NSString) == 3)
    }
}
