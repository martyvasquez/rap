import AppKit
import SwiftUI

extension View {
    /// An attached image's thumbnail: click it to see the image full size.
    func imagePreview(_ image: NSImage) -> some View {
        contentShape(Rectangle())
            .onTapGesture { ImagePreview.shared.show(image) }
            .pointerStyle(.link)
            .help("Click to view full size")
    }
}

/// An image at full size, in a window of its own: as big as the image, up
/// to most of the screen, resizable. Esc, ⌘W or the close button closes it.
/// One at a time: another image replaces it.
final class ImagePreview {
    static let shared = ImagePreview()

    private var window: PreviewWindow?

    func show(_ image: NSImage) {
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = Self.fit(image.size, in: CGSize(width: screen.width * 0.85, height: screen.height * 0.85))

        let window = self.window ?? PreviewWindow(contentRect: NSRect(origin: .zero, size: size),
                                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                                  backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.NS.chrome
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 160, height: 120)
        window.contentView = NSHostingView(rootView: PreviewContent(image: image))
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: screen.midX - window.frame.width / 2, y: screen.midY - window.frame.height / 2))
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    /// The image's size, scaled down (never up) to fit `box`, and no smaller than a usable window.
    static func fit(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: 480, height: 360) }
        let scale = min(1, box.width / size.width, box.height / size.height)
        return CGSize(width: max(240, (size.width * scale).rounded()), height: max(180, (size.height * scale).rounded()))
    }
}

private struct PreviewContent: View {
    let image: NSImage

    var body: some View {
        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.chrome)
    }
}

private final class PreviewWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }

    /// ⌘W closes this window, not the main window's tab (the menu's Close Tab).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Esc (also when nothing in the window takes keys) or space, as in Quick Look.
        if event.keyCode == 53 || event.charactersIgnoringModifiers == " " { close() } else { super.keyDown(with: event) }
    }
}
