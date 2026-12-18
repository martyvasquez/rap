import SwiftUI

/// The Git button's popover, in the project dropdown's look (MonoGroups):
/// the field-coloured panel, small grey section labels, 28 pt rows with a
/// hover fill, a message field like the dropdown's filter, and the actions
/// as rows with their keys. A changed file opens its diff; right-click the
/// branch for Check Remote and Copy Branch Name.
struct GitPopover: View {
    @ObservedObject var git: GitChanges
    let openDiff: (GitChanges.File) -> Void
    let close: () -> Void
    @FocusState private var messageFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            switch git.state {
            case .loading:
                note("Reading…")
            case .notRepository:
                note("This project isn’t a git repository.")
            case .failed(let error):
                Text(error).font(Theme.codeSmall).foregroundStyle(Theme.error).padding(10)
            case .loaded:
                branchLabel
                if !git.files.isEmpty {
                    messageField.padding(.top, 4)
                    if git.commitScope == .staged {
                        // Only what's staged goes in: say so, and how much of the list that is.
                        sectionLabel("Staged", detail: "\(git.committing.count) of \(git.files.count)").padding(.top, 4)
                    } else {
                        sectionLabel("Changes", count: git.files.count).padding(.top, 4)
                    }
                    files
                } else {
                    note(git.unpushedCount > 0 || git.behind > 0 ? "No changes to commit" : "No changes")
                }
                if git.unpushedCount > 0, !git.unpushed.isEmpty {
                    sectionLabel("Commits to Push", count: git.unpushedCount).padding(.top, 4)
                    commits
                }
                if let error = git.actionError {
                    ScrollView {
                        Text(error).font(Theme.codeSmall).foregroundStyle(Theme.error).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                }
                if !actions.isEmpty {
                    Rectangle().fill(Theme.separator).frame(height: 0.5).padding(.horizontal, 8).padding(.vertical, 4)
                    ForEach(actions) { a in actionRow(a) }
                }
            }
        }
        .onAppear {
            git.refresh()
            git.draftMessage()
            messageFocused = true
        }
        .onChange(of: git.unpushed) { FloatingPanel.shared.fitToContent() }
        .onChange(of: git.files) {
            FloatingPanel.shared.fitToContent()
            git.draftMessage()
        }
        .onChange(of: git.drafting) { FloatingPanel.shared.fitToContent() }
        .onChange(of: git.actionError) { FloatingPanel.shared.fitToContent() }
        .onChange(of: git.busy) { FloatingPanel.shared.fitToContent() }
    }

    // MARK: Labels

    /// The branch, and how it stands against its remote (a group header's look).
    private var branchLabel: some View {
        HStack(spacing: 6) {
            BranchGlyph().stroke(Theme.secondary, style: .init(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .frame(width: 11, height: 11)
            Text(git.branch ?? "detached").font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(remoteLine).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Check Remote") { git.checkRemote() }.disabled(git.upstream == nil)
            Button("Copy Branch Name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(git.branch ?? "", forType: .string)
            }
            .disabled(git.branch == nil)
        }
        .help("Right-click to check the remote or copy the branch name")
    }

    /// "1 commit to push", "3 to pull", "up to date", "no remote".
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

    private func sectionLabel(_ title: String, count: Int) -> some View {
        sectionLabel(title, detail: "\(count)")
    }

    private func sectionLabel(_ title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
            Spacer()
            Text(detail).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.control).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 10).frame(height: 28, alignment: .leading)
    }

    // MARK: Files

    private var files: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(git.files) { file in
                    Button { openDiff(file) } label: {
                        HStack(spacing: 8) {
                            Text(file.status == .untracked || file.status == .added ? "A" : file.status.rawValue)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(file.status == .conflicted ? Theme.attention : Theme.secondary)
                                .frame(width: 16)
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
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                        // Committing only what's staged: a file with nothing staged stays out.
                        .opacity(git.commitScope == .staged && !file.staged ? 0.45 : 1)
                    }
                    .buttonStyle(RowStyle())
                    .help(fileHelp(file))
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
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func fileHelp(_ file: GitChanges.File) -> String {
        var lines: [String] = []
        if let old = file.oldPath { lines.append("Renamed from \(old).") }
        if git.commitScope == .staged {
            if !file.staged {
                lines.append("Not staged: not in this commit.")
            } else if file.unstaged {
                lines.append("Partly staged: only the staged changes are committed.")
            }
        }
        lines.append("Click for the diff.")
        return lines.joined(separator: " ")
    }

    // MARK: Commits

    /// The commits a push would send, newest first, as in Toasty: the
    /// subject and the short hash; "+N more" past the ones read
    /// (`GitChanges.unpushedLimit`).
    private var commits: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(git.unpushed) { commit in
                    HStack(spacing: 8) {
                        Text(commit.subject).font(Theme.control).foregroundStyle(Theme.text)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 8)
                        Text(commit.hash).font(Theme.codeSmall).foregroundStyle(Theme.secondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                    .help("\(commit.subject)\n\(commit.hash) · committed \(Self.ago(commit.date)), not pushed yet")
                    .contextMenu {
                        Button("Copy Hash") { Self.copy(commit.hash) }
                        Button("Copy Message") { Self.copy(commit.subject) }
                    }
                }
                let more = git.unpushedCount - git.unpushed.count
                if more > 0 {
                    Text("+\(more) more").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 200)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    private static func ago(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? "just now" : relative.localizedString(for: date, relativeTo: Date())
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: The message

    /// Like the dropdown's filter field; "Drafted by Claude" over a draft.
    private var messageField: some View {
        VStack(alignment: .leading, spacing: 6) {
            if git.drafting || (git.messageIsDraft && !git.message.isEmpty) || git.draftError != nil {
                HStack(spacing: 6) {
                    SparkleGlyph().stroke(Theme.accent, style: .init(lineWidth: 1.4, lineJoin: .round)).frame(width: 10, height: 10)
                    Text(git.drafting ? "Claude is drafting a message…" : git.draftError != nil ? "Couldn’t draft a message" : "Drafted by Claude")
                    Spacer()
                    if !git.drafting {
                        Button("Draft Again") { git.draftMessage(force: true) }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
                .help(git.draftError ?? "")
            }
            // Only a real edit makes it the user's own: the field can write back
            // the text it was given (on focus), which isn't one.
            TextField("", text: Binding(get: { git.message }, set: { text in
                guard text != git.message else { return }
                git.message = text
                git.messageIsDraft = false
            }),
                      prompt: Text("Commit message").foregroundStyle(Theme.faint), axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.control)
                .foregroundStyle(Theme.text)
                .lineLimit(1...6)
                .focused($messageFocused)
                .onSubmit { if let a = actions.first, a.enabled { a.run() } }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.filterField, in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Actions

    struct Action: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let key: String?
        let enabled: Bool
        let run: () -> Void
    }

    /// What applies now, the default (⏎) first.
    private var actions: [Action] {
        let idle = git.busy == nil
        let ok = idle && !git.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var list: [Action] = []
        if !git.files.isEmpty {
            // "Commit Staged" when only the staged changes go in, else "Commit All".
            let title = git.commitScope == .staged ? "Commit Staged" : "Commit All"
            if git.canPush {
                list.append(Action(id: "cp", symbol: "arrow.up.circle", title: "\(title) & Push", key: "⏎", enabled: ok) { commit(push: true) })
                list.append(Action(id: "c", symbol: "checkmark.circle", title: title, key: nil, enabled: ok) { commit(push: false) })
            } else {
                list.append(Action(id: "c", symbol: "checkmark.circle", title: title, key: "⏎", enabled: ok) { commit(push: false) })
            }
        }
        if git.unpushedCount > 0 {
            list.append(Action(id: "push", symbol: "arrow.up", title: "Push", key: list.isEmpty ? "⏎" : nil, enabled: idle) { git.push() })
        }
        if git.behind > 0 {
            list.append(Action(id: "pull", symbol: "arrow.down", title: "Pull", key: list.isEmpty ? "⏎" : nil, enabled: idle) { git.pull() })
        }
        return list
    }

    private func actionRow(_ a: Action) -> some View {
        Button(action: a.run) {
            HStack(spacing: 8) {
                Image(systemName: a.symbol).font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 16)
                Text(a.title).font(Theme.control).foregroundStyle(Theme.text)
                Spacer()
                if let key = a.key { Text(key).font(Theme.shortcut).foregroundStyle(Theme.secondary) }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
            .opacity(a.enabled ? 1 : 0.4)
        }
        .buttonStyle(RowStyle())
        .disabled(!a.enabled)
        .help(a.key.map { "\(a.title) (\($0))" } ?? a.title)
    }

    private func commit(push: Bool) {
        guard git.busy == nil, !git.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        git.commit(git.message, push: push)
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
