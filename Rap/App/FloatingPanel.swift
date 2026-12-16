import AppKit
import SwiftUI

/// A dropdown panel under a title-bar control, as in the design: a
/// borderless child window in the floating colour, radius 12, no arrow.
/// Esc, a click elsewhere or the app going inactive closes it. It takes
/// the keyboard (for a filter field), so it can become key.
final class FloatingPanel {
    static let shared = FloatingPanel()

    private var panel: KeyPanel?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var onClose: (() -> Void)?
    /// What had the keyboard in the window when the panel opened (the
    /// composer, say), and its selection: given back when the panel closes.
    private weak var returnFocus: NSResponder?
    private var returnSelection: [NSValue]?

    var isOpen: Bool { panel?.isVisible == true }
    var parentWindow: NSWindow? { panel?.parent }
    /// Who opened the panel (a control's id), and when the last one closed:
    /// a click on the control that opened it closes it, rather than closing
    /// and opening it again.
    private(set) var owner: AnyHashable?
    private var lastClosed: (owner: AnyHashable?, at: Date, click: (window: NSWindow?, point: NSPoint)?)?
    /// The mouse-down that's closing the panel (a click outside it).
    private var closingClick: (window: NSWindow?, point: NSPoint)?

    /// The panel from `owner` was closed by the click now asking: its
    /// mouse-down (outside the panel, on the control) closed it, and the
    /// control acts on the mouse-up, at the same spot.
    func justClosed(by owner: AnyHashable) -> Bool {
        guard let last = lastClosed, last.owner == owner else { return false }
        let age = Date().timeIntervalSince(last.at)
        guard let click = last.click, let event = NSApp.currentEvent, event.type == .leftMouseUp else { return age < 0.3 }
        return event.window === click.window && age < 5
            && hypot(event.locationInWindow.x - click.point.x, event.locationInWindow.y - click.point.y) < 6
    }

    /// Shows `content` above `anchor` (a control, in the window's own
    /// coordinates), its right edge at the anchor's, kept inside the window:
    /// for the composer's menus, which open upward over the transcript.
    func show<V: View>(_ content: V, in window: NSWindow, above anchor: NSRect, width: CGFloat, owner: AnyHashable,
                       style: PanelStyle = .field, onClose: @escaping () -> Void = {}) {
        let screen = window.convertToScreen(anchor)
        let frame = window.frame
        let x = min(max(screen.maxX - width + 6, frame.minX + 8), frame.maxX - width - 8)
        show(content, in: window, topLeft: CGPoint(x: x - frame.minX, y: 0), width: width, style: style,
             bottom: screen.maxY + 6, owner: owner, onClose: onClose)
    }

    /// Shows `content` with its top-left corner at `topLeft`, in the
    /// window's coordinates measured from its top-left corner.
    /// With `bottom` (a screen y), it opens upward from there instead, and
    /// its bottom edge stays put.
    func show<V: View>(_ content: V, in window: NSWindow, topLeft: CGPoint, width: CGFloat, style: PanelStyle = .floating,
                       bottom: CGFloat? = nil, owner: AnyHashable? = nil, onClose: @escaping () -> Void = {}) {
        close()
        self.owner = owner
        self.onClose = onClose
        rememberFocus(in: window)
        let host = NSHostingView(rootView: PanelChrome(content: content, style: style).frame(width: width))
        let size = host.fittingSize
        let panel = KeyPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = host
        panel.onResize = { [weak panel] in
            // Grow and shrink with the content, keeping the top edge put.
            guard let panel else { return }
            let s = host.fittingSize
            guard s != panel.frame.size else { return }
            let y = panel.growsUp ? panel.anchorBottom : panel.anchorTop - s.height
            panel.setFrame(NSRect(x: panel.frame.minX, y: y, width: s.width, height: s.height), display: true)
        }
        host.postsFrameChangedNotifications = true

        let frame = window.frame
        panel.setFrameOrigin(NSPoint(x: frame.minX + topLeft.x, y: frame.maxY - topLeft.y - size.height))
        // Where its top stays, under the button that opened it: a window
        // grows from its bottom-left corner, so without this, content that
        // arrives later (files, a drafted message) pushes it up over the button.
        panel.anchorTop = frame.maxY - topLeft.y
        if let bottom {
            panel.growsUp = true
            panel.anchorBottom = bottom
            panel.setFrameOrigin(NSPoint(x: frame.minX + topLeft.x, y: bottom))
        }
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel

        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            guard let self, let panel = self.panel else { return e }
            if e.window !== panel {
                self.closingClick = (e.window, e.locationInWindow)
                self.close()
            }
            return e
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53, self?.panel?.isKeyWindow == true { self?.close(); return nil }  // Esc
            return e
        } as Any)
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: host, queue: .main) { [weak panel] _ in
                MainActor.assumeIsolated { panel?.onResize?() }
            })
        // AppKit resizing the panel itself (its hosting view's size changed):
        // back under the button.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak panel] _ in
                MainActor.assumeIsolated {
                    guard let panel else { return }
                    if panel.growsUp {
                        guard abs(panel.frame.minY - panel.anchorBottom) > 0.5 else { return }
                        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: panel.anchorBottom))
                    } else {
                        guard abs(panel.frame.maxY - panel.anchorTop) > 0.5 else { return }
                        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: panel.anchorTop - panel.frame.height))
                    }
                }
            })
    }

    /// Re-measures after the content changed height (rows filtered, a group collapsed).
    func fitToContent() { panel?.onResize?() }

    func close() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        guard let panel else { return }
        self.panel = nil
        lastClosed = (owner, Date(), closingClick)
        closingClick = nil
        owner = nil
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        parent?.makeKey()
        let done = onClose
        onClose = nil
        done?()
        if let parent { restoreFocus(in: parent) }
    }

    private func rememberFocus(in window: NSWindow) {
        returnFocus = nil
        returnSelection = nil
        guard let responder = window.firstResponder else { return }
        // A text field being typed in: the field editor has the keyboard; the
        // field is what takes it back, then the caret goes where it was.
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSTextField {
            returnFocus = field
            returnSelection = editor.selectedRanges
        } else {
            returnFocus = responder
            returnSelection = (responder as? NSTextView)?.selectedRanges
        }
    }

    private func restoreFocus(in window: NSWindow) {
        let responder = returnFocus
        let selection = returnSelection
        returnFocus = nil
        returnSelection = nil
        // Only if it's still there, and nothing else took the keyboard (a
        // project opened in a new tab, say).
        guard let responder, (responder as? NSView)?.window === window else { return }
        let current = window.firstResponder
        let ownEditor = (current as? NSTextView)?.isFieldEditor == true && (current as? NSTextView)?.delegate === responder as AnyObject
        let otherText = (current is NSText || current is NSTextField) && current !== responder && !ownEditor
        guard !otherText else { return }
        guard window.makeFirstResponder(responder) else { return }
        // Focusing a field selects all of it: the caret back where it was.
        let editor = (responder as? NSTextField)?.currentEditor() as? NSTextView ?? responder as? NSTextView
        if let editor, let selection {
            let length = (editor.string as NSString).length
            let ranges = selection.map(\.rangeValue).filter { NSMaxRange($0) <= length }
            if !ranges.isEmpty { editor.selectedRanges = ranges.map { NSValue(range: $0) } }
        }
    }

    final class KeyPanel: NSPanel {
        var onResize: (() -> Void)?
        /// The screen y its top edge stays at.
        var anchorTop: CGFloat = 0
        /// Opened upward: the screen y its bottom edge stays at instead.
        var growsUp = false
        var anchorBottom: CGFloat = 0
        override var canBecomeKey: Bool { true }
    }
}

/// The panel's look. `.floating` (the Git popover, MonoGit): the floating
/// colour, a dark outer edge and a faint inner one. `.field` (the project
/// dropdown, MonoGroups): the composer's colour, a faint edge, a deeper shadow.
enum PanelStyle { case floating, field }

private struct PanelChrome<Content: View>: View {
    let content: Content
    let style: PanelStyle

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        content
            .padding(6)
            .background(style == .floating ? Theme.floating : Theme.field, in: shape)
            .overlay {
                if style == .floating {
                    shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    shape.stroke(Color.black.opacity(0.6), lineWidth: 0.5)
                } else {
                    shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                }
            }
            .clipShape(shape)
            .environment(\.colorScheme, .dark)
    }
}
