import SwiftUI

/// A diff tab: one changed file against the last commit, with a bar to step
/// to the previous or next changed file. Reloads when the file changes.
struct DiffTabView: View {
    @ObservedObject var git: GitChanges
    let path: String
    let open: (String) -> Void
    @State private var lines: [DiffLine]?
    @State private var loads = 0

    private var file: GitChanges.File? { git.files.first { $0.path == path } }
    private var index: Int? { git.files.firstIndex { $0.path == path } }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            if let file {
                if let lines {
                    if lines.isEmpty {
                        message(file.status == .renamed ? "Renamed, no line changes" : "No line changes")
                    } else {
                        DiffTextView(lines: lines, path: file.path)
                            .id(loads)   // a new text view when the diff changes
                    }
                } else {
                    message("Reading…")
                }
            } else {
                message(git.state == .loaded ? "No changes in \(path) now: it was committed or reverted." : "Reading…")
            }
        }
        .background(Theme.page)
        .environment(\.colorScheme, .dark)
        .task(id: file) {
            guard let f = file else { return }
            let loaded = await Task.detached(priority: .userInitiated) { GitChanges.diffLines(f) }.value
            guard !Task.isCancelled else { return }
            lines = loaded
            loads += 1
        }
        .onAppear { git.refresh() }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            if let file {
                Text(file.status == .untracked || file.status == .added ? "A" : file.status.rawValue)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.secondary)
            }
            Text(path).font(Theme.codeControl).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.head)
                .textSelection(.enabled)
            if let file {
                HStack(spacing: 6) {
                    if let a = file.added, a > 0 { Text("+\(a)") }
                    if let r = file.removed, r > 0 { Text("−\(r)") }
                }
                .font(Theme.codeSmall).foregroundStyle(Theme.secondary)
            }
            Spacer()
            if let file, file.status != .deleted {
                FileButtons(url: file.url)
            }
            if let i = index {
                Text("\(i + 1) of \(git.files.count)").font(Theme.small.monospacedDigit()).foregroundStyle(Theme.faint)
                step("chevron.up", to: i - 1, help: "Previous changed file")
                step("chevron.down", to: i + 1, help: "Next changed file")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    private func step(_ symbol: String, to i: Int, help: String) -> some View {
        Button { open(git.files[i].path) } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(HoverFill())
        .disabled(!git.files.indices.contains(i))
        .help(help)
    }

    private func message(_ text: String) -> some View {
        Text(text).font(Theme.content).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
