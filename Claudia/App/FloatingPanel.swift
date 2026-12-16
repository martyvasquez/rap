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

    var isOpen: Bool { panel?.isVisible == true }
    var parentWindow: NSWindow? { panel?.parent }

    /// Shows `content` with its top-left corner at `topLeft`, in the
    /// window's coordinates measured from its top-left corner.
    func show<V: View>(_ content: V, in window: NSWindow, topLeft: CGPoint, width: CGFloat, style: PanelStyle = .floating,
                       onClose: @escaping () -> Void = {}) {
        close()
        self.onClose = onClose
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
            var f = panel.frame
            f.origin.y += f.height - s.height
            f.size = s
            panel.setFrame(f, display: true)
        }
        host.postsFrameChangedNotifications = true

        let frame = window.frame
        panel.setFrameOrigin(NSPoint(x: frame.minX + topLeft.x, y: frame.maxY - topLeft.y - size.height))
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel

        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            guard let self, let panel = self.panel else { return e }
            if e.window !== panel { self.close() }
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
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        parent?.makeKey()
        let done = onClose
        onClose = nil
        done?()
    }

    final class KeyPanel: NSPanel {
        var onResize: (() -> Void)?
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
