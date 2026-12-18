import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The keys the composer acts on; the editor asks before doing its own thing.
enum ComposerKey { case submit, up, down, escape, tab, backtab }

/// The composer's text: Rap's own text view in a scroll view, in place of a
/// SwiftUI text field. It grows with its text up to `maxLines`, then
/// scrolls (keeping the caret in sight); and it takes images dragged or
/// pasted onto it, where a field's editor took any drag over the text for
/// itself, so a drop only landed around it.
struct ComposerEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var maxLines = 12
    /// Changed: the editor takes the keyboard.
    var focusToken: Int
    /// A key the composer may take (true: taken).
    var onKey: (ComposerKey) -> Bool
    var onImages: ([NSImage]) -> Void
    var onDropping: (Bool) -> Void

    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let lineHeight: CGFloat = NSLayoutManager().defaultLineHeight(for: font)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none

        let tv = ComposerTextView()
        tv.coordinator = context.coordinator
        tv.delegate = context.coordinator
        tv.font = Self.font
        tv.textColor = NSColor(Theme.text)
        tv.insertionPointColor = NSColor(Theme.text)
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        // Spelling underlined as you type (Edit ▸ Spelling and Grammar
        // turns it off, or on correcting as you type; kept for every
        // composer).
        tv.isContinuousSpellCheckingEnabled = ComposerTextView.checksSpelling
        tv.isAutomaticSpellingCorrectionEnabled = ComposerTextView.correctsSpelling
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.string = text
        scroll.documentView = tv
        context.coordinator.textView = tv
        context.coordinator.focusToken = focusToken
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let tv = c.textView else { return }
        if tv.string != text, !tv.hasMarkedText() {
            // Set from outside (sent, a suggestion taken, a command
            // completed, a prompt withdrawn): the caret at its end.
            tv.string = text
            tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            tv.scrollRangeToVisible(tv.selectedRange())
        }
        if c.focusToken != focusToken {
            c.focusToken = focusToken
            c.focus()
        }
        c.measure()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor
        weak var textView: ComposerTextView?
        var focusToken = 0

        init(_ parent: ComposerEditor) { self.parent = parent }

        func focus() {
            DispatchQueue.main.async { [weak self] in
                guard let tv = self?.textView, let window = tv.window else { return }
                window.makeFirstResponder(tv)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            if parent.text != tv.string { parent.text = tv.string }
            measure()
        }

        /// Its text's height, one line to `maxLines`; past that it scrolls.
        func measure() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, tv.bounds.width > 0 else { return }
            lm.ensureLayout(for: tc)
            let line = ComposerEditor.lineHeight
            let h = min(max(ceil(lm.usedRect(for: tc).height), line), line * CGFloat(parent.maxLines))
            guard abs(parent.height - h) > 0.5 else { return }
            DispatchQueue.main.async { [weak self] in self?.parent.height = h }
        }

        func textView(_ tv: NSTextView, doCommandBy selector: Selector) -> Bool {
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // ⇧⏎ (and ⌥⏎): a new line where the caret is.
                return shift ? false : parent.onKey(.submit)
            case #selector(NSResponder.moveUp(_:)): return parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onKey(.down)
            case #selector(NSResponder.cancelOperation(_:)):
                // Not the text view's word completion: the composer's, else
                // whoever's next (as a field passed it on).
                if !parent.onKey(.escape) { tv.nextResponder?.tryToPerform(selector, with: nil) }
                return true
            case #selector(NSResponder.insertTab(_:)):
                if !parent.onKey(.tab) { tv.window?.selectNextKeyView(nil) }
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                _ = parent.onKey(.backtab)
                return true
            default:
                return false
            }
        }
    }
}

/// The composer's text view: images dragged or pasted onto it go to the
/// composer (as attachments); anything else is text, as usual.
final class ComposerTextView: NSTextView {
    weak var coordinator: ComposerEditor.Coordinator?

    static var checksSpelling: Bool {
        UserDefaults.standard.object(forKey: "ComposerChecksSpelling") as? Bool ?? true
    }
    static var correctsSpelling: Bool { UserDefaults.standard.bool(forKey: "ComposerCorrectsSpelling") }

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        super.toggleContinuousSpellChecking(sender)
        UserDefaults.standard.set(isContinuousSpellCheckingEnabled, forKey: "ComposerChecksSpelling")
    }

    override func toggleAutomaticSpellingCorrection(_ sender: Any?) {
        super.toggleAutomaticSpellingCorrection(sender)
        UserDefaults.standard.set(isAutomaticSpellingCorrectionEnabled, forKey: "ComposerCorrectsSpelling")
    }

    /// Another composer's switch takes effect here too.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isContinuousSpellCheckingEnabled = Self.checksSpelling
        isAutomaticSpellingCorrectionEnabled = Self.correctsSpelling
    }

    private static let imageTypes: [NSPasteboard.PasteboardType] = [.fileURL, .tiff, .png,
                                                                     NSPasteboard.PasteboardType(UTType.jpeg.identifier)]

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        Array(Set(super.acceptableDragTypes + Self.imageTypes))
    }

    /// The images on a pasteboard: image files, or image data.
    static func images(on pb: NSPasteboard) -> [NSImage] {
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            return urls.filter { (UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image)) == true }
                .compactMap { NSImage(contentsOf: $0) }
        }
        if let image = NSImage(pasteboard: pb) { return [image] }
        return []
    }

    private static func hasImages(_ pb: NSPasteboard) -> Bool {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.contains { (UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image)) == true }
        }
        return NSImage.canInit(with: pb)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { coordinator?.measure() }
    }

    // MARK: Dropping

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard Self.hasImages(sender.draggingPasteboard) else { return super.draggingEntered(sender) }
        coordinator?.parent.onDropping(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.hasImages(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        coordinator?.parent.onDropping(false)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        guard Self.hasImages(pb) else { return super.performDragOperation(sender) }
        coordinator?.parent.onDropping(false)
        let images = Self.images(on: pb)
        if !images.isEmpty { coordinator?.parent.onImages(images) }
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        coordinator?.parent.onDropping(false)
        super.concludeDragOperation(sender)
    }

    // MARK: Pasting

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if Self.hasImages(pb) {
            let images = Self.images(on: pb)
            if !images.isEmpty { coordinator?.parent.onImages(images); return }
        }
        pasteAsPlainText(sender)
    }
}
