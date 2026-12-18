import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Where Quote sends selected transcript text; nil outside a transcript.
    @Entry var quoteAction: (([String]) -> Void)? = nil
    /// "Fork from here" on a turn's last reply.
    @Entry var forkAction: ((ConversationItem) -> Void)? = nil
    /// "Continue in a new tab with…": another agent (and model), carrying
    /// the conversation up to an item (nil: all of it) (P4).
    @Entry var handoffAction: ((Provider, String?, ConversationItem?) -> Void)? = nil
    /// Before anything is sent: the tab becomes another agent's conversation.
    @Entry var switchAgentAction: ((Provider, String?, String?) -> Void)? = nil
    /// The project's folder: relative file paths in replies are found from it.
    @Entry var fileRoot: String? = nil
    /// The transcript a text view is in: a selection runs across the text
    /// views of one transcript (see QuoteTextView).
    @Entry var selectionGroup: ObjectIdentifier? = nil
}

/// Reply text in a real text view, so a selection can be read: Return (or
/// ⌘', the Quote pill over the selection, or the menu's Quote in Reply)
/// quotes it in the composer, as in Toasty. SwiftUI's own selectable text
/// can't say what's selected.
struct SelectableText: View {
    let text: NSAttributedString
    /// False for code and tables: one line per line, as wide as it is (in a
    /// horizontal scroll view).
    var wraps = true
    @Environment(\.quoteAction) private var quote
    @Environment(\.selectionGroup) private var group
    /// Where the Quote pill sits: the selection's top centre.
    @State private var pill: CGPoint?
    @State private var handle = Handle()

    final class Handle { weak var view: QuoteTextView? }

    var body: some View {
        ReplyTextView(text: text, wraps: wraps, quote: quote, group: group, handle: handle) { point in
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
    var wraps = true
    let quote: (([String]) -> Void)?
    var group: ObjectIdentifier? = nil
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
        v.textContainer?.widthTracksTextView = wraps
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
        // Only what changed: a reply streaming in keeps the rest's layout.
        if let storage = v.textStorage { Markdown.replaceChanged(storage, with: text) }
        update(v)
    }

    private func update(_ v: QuoteTextView) {
        v.quote = quote
        v.group = group
        v.onPill = onPill
        handle.view = v
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: QuoteTextView, context: Context) -> CGSize? {
        guard let container = v.textContainer, let layout = v.layoutManager else { return nil }
        // No width offered (SwiftUI asking for an ideal size): the reply
        // column's, so heights are right from the first layout and the
        // transcript opens scrolled to its end.
        // The container's size is set only when it changes: setting it, even
        // to the same size, throws the layout away, and every row is asked
        // its size whenever any row changes (docs/PERFORMANCE.md).
        if !wraps {
            let size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            if container.containerSize != size { container.containerSize = size }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            return CGSize(width: ceil(used.width), height: ceil(used.height))
        }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? (Theme.column - 22)
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        if container.containerSize != size { container.containerSize = size }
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
    private static let began = Notification.Name("RapReplySelectionBegan")
    private var observer: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Self.all.add(self) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = window == nil ? nil : NotificationCenter.default.addObserver(forName: Self.began, object: nil, queue: .main) { [weak self] n in
            let sender = (n.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, sender != ObjectIdentifier(self) else { return }
                if self.selectedRange().length > 0 { self.setSelectedRange(NSRange(location: self.selectedRange().location, length: 0)) }
                if Self.dragAnchor == nil { self.setGroupRange(nil) }
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        NotificationCenter.default.post(name: Self.began, object: self)
        return super.becomeFirstResponder()
    }

    /// This view's own part of the selection: its selected text, or its
    /// part of a selection that started in another view.
    private var ownStrings: [String] {
        guard let storage = textStorage else { return [] }
        let ranges = groupRange.map { [$0] } ?? selectedRanges.map(\.rangeValue)
        return ranges
            .filter { $0.length > 0 && NSMaxRange($0) <= storage.length }
            .map { Markdown.plainText(storage.attributedSubstring(from: $0)) }
    }

    /// What's selected: across the transcript's text views, top to bottom,
    /// when the selection runs across them.
    private var selectedStrings: [String] {
        let views = peers
        guard views.contains(where: { $0.groupRange != nil }) else { return ownStrings }
        let joined = views.flatMap(\.ownStrings).joined(separator: "\n\n")
        return joined.isEmpty ? [] : [joined]
    }

    @objc func quoteSelection(_ sender: Any?) {
        let texts = selectedStrings
        guard let quote, !texts.isEmpty else { return }
        quote(texts)
        clearSelection()
        for v in peers where v !== self { v.clearSelection() }
    }

    // MARK: Selecting across the transcript

    /// The transcript this view is in (a conversation's).
    var group: ObjectIdentifier?
    /// Its part of a selection that started in another of the transcript's
    /// text views, shown in the selection's colour.
    private var groupRange: NSRange?

    private static let all = NSHashTable<QuoteTextView>.weakObjects()
    /// While a drag is selecting: the view it started in, and where.
    private static weak var dragAnchor: QuoteTextView?
    private static var anchorIndex = 0
    private static let highlight = NSColor(hex: 0x0A84FF, alpha: 0.35)

    /// The text views of this view's transcript that are showing, top to bottom.
    private var peers: [QuoteTextView] {
        guard let group, let window else { return [self] }
        let views: [QuoteTextView] = Self.all.allObjects.filter { v in
            v.group == group && v.window === window && !v.isHiddenOrHasHiddenAncestor
        }
        let framed: [(view: QuoteTextView, frame: NSRect)] = views.map { ($0, $0.convert($0.bounds, to: nil)) }
        // Top to bottom (the window's y goes up), then left to right.
        let sorted = framed.sorted { (a: (view: QuoteTextView, frame: NSRect), b: (view: QuoteTextView, frame: NSRect)) -> Bool in
            if abs(a.frame.maxY - b.frame.maxY) > 0.5 { return a.frame.maxY > b.frame.maxY }
            return a.frame.minX < b.frame.minX
        }
        return sorted.map(\.view)
    }

    private func clearSelection() {
        if selectedRange().length > 0 { setSelectedRange(NSRange(location: selectedRange().location, length: 0)) }
        setGroupRange(nil)
    }

    private func setGroupRange(_ range: NSRange?) {
        let length = textStorage?.length ?? 0
        let r = range.map { NSIntersectionRange($0, NSRange(location: 0, length: length)) }.flatMap { $0.length > 0 ? $0 : nil }
        guard r != groupRange else { return }
        if let old = groupRange {
            layoutManager?.removeTemporaryAttribute(.backgroundColor,
                                                   forCharacterRange: NSIntersectionRange(old, NSRange(location: 0, length: length)))
        }
        groupRange = r
        if let r { layoutManager?.addTemporaryAttribute(.backgroundColor, value: Self.highlight, forCharacterRange: r) }
    }

    /// The character at a point in the window: the start if it's above this
    /// view, the end if it's below.
    private func characterIndex(at p: NSPoint) -> Int {
        let frame = convert(bounds, to: nil)
        if p.y > frame.maxY { return 0 }
        if p.y < frame.minY { return textStorage?.length ?? 0 }
        return characterIndexForInsertion(at: convert(p, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        // A new selection: nothing stays selected in the other views.
        for v in peers where v !== self { v.clearSelection() }
        setGroupRange(nil)
        Self.dragAnchor = self
        Self.anchorIndex = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        // Tracks the drag until the mouse goes up; setSelectedRanges below
        // carries the selection on into the views the drag reaches.
        super.mouseDown(with: event)
        Self.dragAnchor = nil
    }

    /// While a drag that started here is outside this view: this view's
    /// part of the selection (from where it started to its end, or from its
    /// start), after selecting the views between in full and the one under
    /// the mouse up to it. Nil while the drag is in this view.
    private func extendSelection(to p: NSPoint) -> NSRange? {
        let views = peers
        guard let a = views.firstIndex(where: { $0 === self }) else { return nil }
        // The view under the mouse, or the last one above it.
        let t = views.lastIndex { $0.convert($0.bounds, to: nil).maxY >= p.y } ?? 0
        for (i, v) in views.enumerated() where v !== self {
            guard t != a, i >= min(a, t), i <= max(a, t) else { v.setGroupRange(nil); continue }
            let length = v.textStorage?.length ?? 0
            if i == t {
                let c = v.characterIndex(at: p)
                v.setGroupRange(t > a ? NSRange(location: 0, length: c) : NSRange(location: c, length: length - c))
            } else {
                v.setGroupRange(NSRange(location: 0, length: length))
            }
        }
        guard t != a else { return nil }
        let length = textStorage?.length ?? 0
        let c = min(Self.anchorIndex, length)
        return t > a ? NSRange(location: c, length: length - c) : NSRange(location: 0, length: c)
    }

    override func copy(_ sender: Any?) {
        guard peers.contains(where: { $0.groupRange != nil }) else { return super.copy(sender) }
        let text = selectedStrings.joined(separator: "\n\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)), peers.contains(where: { $0.groupRange != nil }) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        var ranges = ranges
        if Self.dragAnchor === self, let event = NSApp.currentEvent, event.window === window,
           event.type == .leftMouseDragged || event.type == .leftMouseUp,
           let own = extendSelection(to: event.locationInWindow) {
            ranges = [NSValue(range: own)]
        }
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
    /// Text as it is (code, a table): SF Mono in the reply colour, 4 between lines.
    static func nsPlain(_ text: String, size: CGFloat) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
            .foregroundColor: NSColor(hex: 0xDFE0E0),
            .paragraphStyle: para,
        ])
    }

    /// A run of text blocks as one text view's text (MarkdownBlocks.swift).
    static func nsText(_ blocks: [Block], root: String?) -> NSAttributedString {
        compose(blocks, font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), markerColor: NSColor(hex: 0x0A84FF)) { block in
            switch block {
            case .heading(_, let s): nsInline(s, color: .white, bold: true, root: root)
            case .paragraph(let s), .item(_, _, let s): nsInline(s, root: root)
            default: NSAttributedString()
            }
        }
    }

    /// `nsInline`'s results, by text, style and folder: a reply is drawn
    /// again for each piece of it that streams in, and styling its
    /// paragraphs (with a disk check for each word that might be a file
    /// path) was much of that (docs/PERFORMANCE.md). Kept 30 s, so a path
    /// to a file made later becomes a link soon after; bounded by the
    /// text it holds.
    private final class Styled {
        let text: NSAttributedString
        let made = Date()
        init(_ text: NSAttributedString) { self.text = text }
    }

    private static let styled: NSCache<NSString, Styled> = {
        let cache = NSCache<NSString, Styled>()
        cache.totalCostLimit = 2_000_000
        return cache
    }()

    /// Inline Markdown as AppKit text, in the design's colours: 13/22 SF
    /// Mono, bold in white, code in light blue, links in the link blue.
    static func nsInline(_ text: String, color: NSColor = NSColor(hex: 0xDFE0E0), bold: Bool = false,
                         root: String? = nil) -> NSAttributedString {
        let c = color.usingColorSpace(.sRGB)
        let colorKey = c.map { "\($0.redComponent),\($0.greenComponent),\($0.blueComponent),\($0.alphaComponent)" } ?? color.description
        let key = "\(colorKey)\u{1}\(bold)\u{1}\(root ?? "")\u{1}\(text)" as NSString
        if let hit = styled.object(forKey: key), Date().timeIntervalSince(hit.made) < 30 { return hit.text }
        let made = styleInline(text, color: color, bold: bold, root: root)
        // A block this long is almost always one still streaming in: it would
        // be stored at every length it passes through.
        if text.utf16.count <= 8_000 { styled.setObject(Styled(made), forKey: key, cost: text.utf16.count) }
        return made
    }

    private static func styleInline(_ text: String, color: NSColor, bold: Bool, root: String?) -> NSAttributedString {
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
