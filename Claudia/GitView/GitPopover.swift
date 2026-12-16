import SwiftUI

/// The Git button's popover (MonoGit.dc.html), pinned to the window's right
/// edge: the branch and what's to push, the changed files (a click opens
/// the diff), a commit message, Commit & Push, Commit, and a ⋯ menu.
struct GitPopover: View {
    @ObservedObject var git: GitChanges
    let openDiff: (GitChanges.File) -> Void
    let close: () -> Void
    @FocusState private var messageFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch git.state {
            case .loading:
                Text("Reading…").font(Theme.small).foregroundStyle(Theme.secondary)
            case .notRepository:
                Text("This project isn’t a git repository.").font(Theme.small).foregroundStyle(Theme.secondary)
            case .failed(let error):
                Text(error).font(Theme.codeSmall).foregroundStyle(Theme.error)
            case .loaded:
                files
                if !git.files.isEmpty { messageField }
                if let error = git.actionError {
                    ScrollView {
                        Text(error).font(Theme.codeSmall).foregroundStyle(Theme.error).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120).fixedSize(horizontal: false, vertical: true)
                }
                buttons
            }
        }
        .padding(8)
        .onAppear {
            git.refresh()
            git.draftMessage()
            messageFocused = true
        }
        .onChange(of: git.files) {
            FloatingPanel.shared.fitToContent()
            git.draftMessage()
        }
        .onChange(of: git.drafting) { FloatingPanel.shared.fitToContent() }
        .onChange(of: git.actionError) { FloatingPanel.shared.fitToContent() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            BranchGlyph().stroke(Theme.secondary, style: .init(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .frame(width: 14, height: 14)
            Text("Git").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            if let branch = git.branch { Text(branch).font(Theme.codeControl).foregroundStyle(Theme.secondary).lineLimit(1) }
            Spacer()
            Text(remoteLine).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.secondary)
        }
    }

    /// "1 commit to push", "3 to pull", "up to date", "not on a remote".
    private var remoteLine: String {
        if let busy = git.busy { return busy }
        var parts: [String] = []
        if git.unpushedCount > 0 { parts.append(git.unpushedCount == 1 ? "1 commit to push" : "\(git.unpushedCount) commits to push") }
        if git.behind > 0 { parts.append("\(git.behind) to pull") }
        if parts.isEmpty {
            if git.upstream != nil { return "up to date" }
            return git.canPush ? "not pushed" : git.branch == nil ? "" : "no remote"
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var files: some View {
        if git.files.isEmpty {
            Text("No changes").font(Theme.small).foregroundStyle(Theme.secondary)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(git.files) { file in
                        Button { openDiff(file) } label: {
                            HStack(spacing: 10) {
                                Text(file.status == .untracked || file.status == .added ? "A" : file.status.rawValue)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(file.status == .conflicted ? Theme.attention : Theme.secondary)
                                    .frame(width: 12)
                                Text(file.path).font(Theme.codeControl).foregroundStyle(Theme.text)
                                    .lineLimit(1).truncationMode(.head)
                                Spacer(minLength: 8)
                                HStack(spacing: 6) {
                                    if let a = file.added, a > 0 { Text("+\(a)") }
                                    if let r = file.removed, r > 0 { Text("−\(r)") }
                                    if file.added == nil { Text("binary") }
                                }
                                .font(Theme.codeSmall).foregroundStyle(Theme.secondary)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowStyle())
                        .help(file.oldPath.map { "Renamed from \($0)" } ?? "Show the diff")
                        .contextMenu {
                            Button("Show Diff") { openDiff(file) }
                            if file.status != .deleted {
                                Button(FileActions.appName(for: file.url).map { "Open in \($0)" } ?? "Open") { FileActions.open(file.url) }
                                Button("Show in Finder") { FileActions.reveal(file.url) }
                            }
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, -8)
        }
    }

    /// The message, with "Message drafted by Claude" over a draft (MonoGit).
    private var messageField: some View {
        VStack(alignment: .leading, spacing: 8) {
            if git.drafting || (git.messageIsDraft && !git.message.isEmpty) || git.draftError != nil {
                HStack(spacing: 6) {
                    SparkleGlyph().stroke(Theme.accent, style: .init(lineWidth: 1.4, lineJoin: .round)).frame(width: 11, height: 11)
                    Text(git.drafting ? "Claude is drafting a message…" : git.draftError != nil ? "Couldn’t draft a message" : "Message drafted by Claude")
                    Spacer()
                    if !git.drafting {
                        Button("Draft Again") { git.draftMessage(force: true) }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
                .help(git.draftError ?? "")
            }
            TextField("", text: Binding(get: { git.message }, set: { git.message = $0; git.messageIsDraft = false }),
                      prompt: Text("Commit message").foregroundStyle(Theme.faint), axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.content)
                .foregroundStyle(Theme.text)
                .lineLimit(1...6)
                .focused($messageFocused)
                .onSubmit { commit(push: git.canPush) }
        }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    private var canCommit: Bool {
        git.busy == nil && !git.files.isEmpty && !git.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if !git.files.isEmpty {
                if git.canPush {
                    Button("Commit & Push") { commit(push: true) }.buttonStyle(GitButtonStyle(primary: true, wide: true))
                        .disabled(!canCommit)
                    Button("Commit") { commit(push: false) }.buttonStyle(GitButtonStyle()).disabled(!canCommit)
                } else {
                    Button("Commit") { commit(push: false) }.buttonStyle(GitButtonStyle(primary: true, wide: true))
                        .disabled(!canCommit)
                }
            } else if git.unpushedCount > 0 {
                Button("Push") { git.push() }.buttonStyle(GitButtonStyle(primary: true, wide: true)).disabled(git.busy != nil)
            } else if git.behind > 0 {
                Button("Pull") { git.pull() }.buttonStyle(GitButtonStyle(primary: true, wide: true)).disabled(git.busy != nil)
            } else {
                Spacer()
            }
            Menu {
                Button("Push") { git.push() }.disabled(git.busy != nil || git.unpushedCount == 0)
                Button("Pull") { git.pull() }.disabled(git.busy != nil || git.upstream == nil)
                Button("Check Remote") { git.checkRemote() }.disabled(git.upstream == nil)
                Divider()
                Button("Copy Branch Name") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(git.branch ?? "", forType: .string)
                }
                .disabled(git.branch == nil)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("More Git actions")
        }
    }

    private func commit(push: Bool) {
        guard canCommit else { return }
        git.commit(git.message, push: push)
    }
}

struct GitButtonStyle: ButtonStyle {
    var primary = false
    var wide = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: primary ? .medium : .regular))
            .foregroundStyle(primary ? Color.white : Theme.text)
            .padding(.horizontal, 12)
            .frame(maxWidth: wide ? .infinity : nil)
            .frame(height: 30)
            .background(primary ? Theme.accent : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
    }
}

/// The design's four-point sparkle (16-unit viewBox).
nonisolated struct SparkleGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(8, 2.5))
        for (x, y) in [(9.3, 6.7), (13.5, 8), (9.3, 9.3), (8, 13.5), (6.7, 9.3), (2.5, 8), (6.7, 6.7)] { path.addLine(to: p(x, y)) }
        path.closeSubpath()
        return path
    }
}

/// The design's branch glyph (16-unit viewBox).
nonisolated struct BranchGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        for (x, y) in [(5.0, 3.5), (5.0, 12.5), (11.0, 6.0)] {
            path.addEllipse(in: CGRect(x: rect.minX + (x - 1.3) * s, y: rect.minY + (y - 1.3) * s, width: 2.6 * s, height: 2.6 * s))
        }
        path.move(to: p(5, 4.8)); path.addLine(to: p(5, 11.2))
        path.move(to: p(11, 7.3)); path.addCurve(to: p(5, 11.3), control1: p(11, 9.8), control2: p(5, 8.8))
        return path
    }
}
