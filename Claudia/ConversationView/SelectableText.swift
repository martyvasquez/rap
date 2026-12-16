import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Where Quote sends selected transcript text; nil outside a transcript.
    @Entry var quoteAction: (([String]) -> Void)? = nil
    /// "Fork from here" on a turn's last reply.
    @Entry var forkAction: ((ConversationItem) -> Void)? = nil
    /// The project's folder: relative file paths in replies are found from it.
    @Entry var fileRoot: String? = nil
}

/// Reply text in a real text view, so a selection can be read: Return (or
/// ⌘', the Quote pill over the selection, or the menu's Quote in Reply)
/// quotes it in the composer, as in Toasty. SwiftUI's own selectable text
/// can't say what's selected.
struct SelectableText: View {
    let text: NSAttributedString
    @Environment(\.quoteAction) private var quote
    /// Where the Quote pill sits: the selection's top centre.
    @State private var pill: CGPoint?
    @State private var handle = Handle()

    final class Handle { weak var view: QuoteTextView? }

    var body: some View {
        ReplyTextView(text: text, quote: quote, handle: handle) { point in
            if point != pill { pill = point }
        }
        .overlay(alignment: .topLeading) {
            if let pill, quote != nil {
                QuotePill { handle.view?.quoteSelection(nil) }
                    .offset(x: max(0, pill.x - QuotePill.size.width / 2), y: pill.y - QuotePill.size.height - 6)
            }
        }
    }
}

struct ReplyTextView: NSViewRepresentable {
    let text: NSAttributedString
    let quote: (([String]) -> Void)?
    let handle: SelectableText.Handle
    let onPill: (CGPoint?) -> Void

    func makeNSView(context: Context) -> QuoteTextView {
        let v = QuoteTextView(frame: .zero)
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.isRichText = true
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = true
        v.isVerticallyResizable = false
        v.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        v.delegate = v
        v.selectedTextAttributes = [.backgroundColor: NSColor(hex: 0x0A84FF, alpha: 0.35)]
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.textStorage?.setAttributedString(text)
        update(v)
        return v
    }

    func updateNSView(_ v: QuoteTextView, context: Context) {
        if v.textStorage?.isEqual(to: text) == false { v.textStorage?.setAttributedString(text) }
        update(v)
    }

    private func update(_ v: QuoteTextView) {
        v.quote = quote
        v.onPill = onPill
        handle.view = v
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: QuoteTextView, context: Context) -> CGSize? {
        guard let container = v.textContainer, let layout = v.layoutManager else { return nil }
        // No width offered (SwiftUI asking for an ideal size): the reply
        // column's, so heights are right from the first layout and the
        // transcript opens scrolled to its end.
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? (Theme.column - 22)
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: width, height: ceil(used.height))
    }
}

final class QuoteTextView: NSTextView, NSTextViewDelegate {
    var quote: (([String]) -> Void)?

    /// A file path clicked: shown in the Finder. Web links open as usual.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, url.isFileURL else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    }

    @objc private func revealFile(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc private func openFile(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }

    @objc private func copyFilePath(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    /// The file a link at a point names, for its menu.
    private func fileLink(at point: NSPoint) -> URL? {
        let i = characterIndexForInsertion(at: point)
        guard let storage = textStorage, i < storage.length,
              let url = storage.attribute(.link, at: i, effectiveRange: nil) as? URL, url.isFileURL else { return nil }
        return url
    }
    var onPill: ((CGPoint?) -> Void)?

    /// One selection at a time across the transcript's replies: starting
    /// one clears the others (and their pills).
    private static let began = Notification.Name("ClaudiaReplySelectionBegan")
    private var observer: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = window == nil ? nil : NotificationCenter.default.addObserver(forName: Self.began, object: nil, queue: .main) { [weak self] n in
            let sender = (n.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, sender != ObjectIdentifier(self) else { return }
                if self.selectedRange().length > 0 { self.setSelectedRange(NSRange(location: self.selectedRange().location, length: 0)) }
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        NotificationCenter.default.post(name: Self.began, object: self)
        return super.becomeFirstResponder()
    }

    private var selectedStrings: [String] {
        guard let storage = textStorage else { return [] }
        return selectedRanges.map(\.rangeValue)
            .filter { $0.length > 0 && NSMaxRange($0) <= storage.length }
            .map { storage.attributedSubstring(from: $0).string }
    }

    @objc func quoteSelection(_ sender: Any?) {
        let texts = selectedStrings
        guard let quote, !texts.isEmpty else { return }
        quote(texts)
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        let point = pillPoint()
        // Not during SwiftUI's update.
        DispatchQueue.main.async { [weak self] in self?.onPill?(point) }
    }

    /// The top centre of the selection's first line, in this view.
    private func pillPoint() -> CGPoint? {
        guard quote != nil, let r = selectedRanges.first?.rangeValue, r.length > 0,
              let layout = layoutManager, let container = textContainer else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let line = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let first = rect.intersection(line).isNull ? rect : rect.intersection(line)
        return CGPoint(x: first.midX, y: rect.minY)
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, event.keyCode == 36 || event.keyCode == 76, quote != nil, !selectedStrings.isEmpty {
            quoteSelection(nil)
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "'", window?.firstResponder === self, !selectedStrings.isEmpty {
            quoteSelection(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        // On a file path: Show in Finder, Open, Copy Path.
        if let menu, let url = fileLink(at: convert(event.locationInWindow, from: nil)) {
            func item(_ title: String, _ action: Selector) -> NSMenuItem {
                let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
                i.target = self
                i.representedObject = url
                return i
            }
            let open = NSWorkspace.shared.urlForApplication(toOpen: url).map {
                "Open in " + FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "")
            } ?? "Open"
            let items: [NSMenuItem] = [
                item("Show in Finder", #selector(revealFile(_:))),
                item(open, #selector(openFile(_:))),
                item("Copy Path", #selector(copyFilePath(_:))),
                .separator(),
            ]
            for (i, item) in items.enumerated() { menu.insertItem(item, at: i) }
        }
        if let menu, quote != nil, !selectedStrings.isEmpty {
            let item = NSMenuItem(title: "Quote in Reply", action: #selector(quoteSelection(_:)), keyEquivalent: "'")
            item.target = self
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
        }
        return menu
    }
}

extension Markdown {
    /// Inline Markdown as AppKit text, in the design's colours: 13/22 SF
    /// Mono, bold in white, code in light blue, links in the link blue.
    static func nsInline(_ text: String, color: NSColor = NSColor(hex: 0xDFE0E0), bold: Bool = false,
                         root: String? = nil) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        let regular = NSFont.monospacedSystemFont(ofSize: 13, weight: bold ? .semibold : .regular)
        let semibold = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 6
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            var font = regular
            var fg = color
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                fg = NSColor(hex: 0x60AFFF)
            } else if intent.contains(.stronglyEmphasized) {
                font = semibold
                fg = .white
            } else if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg, .paragraphStyle: para]
            if let link = run.link {
                attrs[.link] = link
                attrs[.foregroundColor] = NSColor(hex: 0x419CFF)
            }
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attrs))
        }
        // Paths to files that exist: click to show them in the Finder.
        for (range, url) in FileLinks.find(in: out.string, root: root)
        where out.attribute(.link, at: range.location, effectiveRange: nil) == nil {
            out.addAttribute(.link, value: url, range: range)
        }
        return out
    }
}
