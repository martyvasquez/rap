import AppKit
import SwiftUI

/// Open a file in its default app, or show it in the Finder.
enum FileActions {
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    /// The default app's name, for "Open in Xcode".
    static func appName(for url: URL) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }
}

/// The two buttons on a file's bar.
struct FileButtons: View {
    let url: URL

    var body: some View {
        HStack(spacing: 2) {
            button("arrow.up.forward.app", help: FileActions.appName(for: url).map { "Open in \($0)" } ?? "Open") {
                FileActions.open(url)
            }
            button("folder", help: "Show in Finder") { FileActions.reveal(url) }
        }
    }

    private func button(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(HoverFill())
        .help(help)
    }
}
