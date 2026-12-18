import Foundation

/// What the Git popover's buttons do: commit, push, pull, check the remote.
/// One at a time; each reads the status again when done, and a failure's
/// message is kept for the popover to show. Nothing here discards work.
extension GitChanges {
    /// Commits what the popover shows as going in (`committing`), with
    /// `message`, then pushes if asked. As git's own `commit`: when anything
    /// is staged, only the staged changes (a partly staged file keeps its
    /// unstaged ones); else every change listed, new files included.
    ///
    /// The status is read again first. If what would be committed isn't
    /// what the popover showed (an agent or a terminal changed it since),
    /// nothing is committed: the popover refreshes, to be looked at again.
    /// `done`: true when everything asked for happened.
    func commit(_ message: String, push: Bool, done: @escaping (Bool) -> Void = { _ in }) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busy == nil, let root, !text.isEmpty, !files.isEmpty else { return }
        let needsUpstream = upstream == nil
        let shown = files
        let folder = folder
        run(push ? "Committing and pushing…" : "Committing…", done: { [weak self] outcome in
            // A commit that went in is done with its message, even if the push then failed.
            if outcome.committed { self?.message = ""; self?.messageIsDraft = false; self?.draftedFor = nil }
            done(outcome.error == nil)
        }) {
            let now = Self.read(folder: folder)
            guard now.state == .loaded, Self.commitKey(now.files) == Self.commitKey(shown) else {
                return ActionOutcome(error: "The changes moved since they were listed (an agent or a terminal changed them). Look them over, then commit again.")
            }
            if Self.scope(of: shown) == .all {
                // Exactly the listed paths (and a rename's old path), as
                // literal paths, NUL-separated on stdin: no globbing, no
                // trouble with odd names, no limit on how many.
                var paths: [String] = []
                for f in shown {
                    paths.append(f.path)
                    if let old = f.oldPath { paths.append(old) }
                }
                let list = Data(paths.joined(separator: "\0").utf8)
                let add = Self.git(["--literal-pathspecs", "add", "--pathspec-from-file=-", "--pathspec-file-nul"],
                                   in: root, input: list)
                guard add.status == 0 else { return ActionOutcome(add) }
            }
            // Hooks (a formatter, tests) can take a while.
            let commit = Self.git(["commit", "-m", text], in: root, timeout: 300)
            guard commit.status == 0 else { return ActionOutcome(commit) }
            guard push else { return ActionOutcome(committed: true) }
            let pushed = Self.git(needsUpstream ? ["push", "-u", "origin", "HEAD"] : ["push"], in: root, timeout: 120)
            guard pushed.status == 0 else {
                return ActionOutcome(error: "Committed, but the push failed:\n" + ActionOutcome(pushed).text, committed: true)
            }
            return ActionOutcome(committed: true)
        }
    }

    /// What a commit of `files` would take, to compare before committing:
    /// the scope, each file going in with its kind of change, and for a
    /// staged commit the staged content itself (the index's blob), so
    /// restaging a file is caught even when its status reads the same. A
    /// working-tree file's contents may still move (an agent writing it);
    /// that's what Commit All takes, and unstaged edits stay out of Commit
    /// Staged, so neither stops a commit.
    nonisolated static func commitKey(_ files: [File]) -> [String] {
        let scope = scope(of: files)
        return ["\(scope)"] + committing(files).map {
            "\($0.status.rawValue) \($0.oldPath ?? "")\u{0} \($0.path)\u{0} \(scope == .staged ? $0.indexHash ?? "" : "")"
        }
    }

    func push() {
        guard busy == nil, let root else { return }
        let needsUpstream = upstream == nil
        run("Pushing…") {
            ActionOutcome(Self.git(needsUpstream ? ["push", "-u", "origin", "HEAD"] : ["push"], in: root, timeout: 120))
        }
    }

    func pull() {
        guard busy == nil, let root else { return }
        run("Pulling…") { ActionOutcome(Self.git(["pull", "--ff-only"], in: root, timeout: 120)) }
    }

    /// Whether this branch has a remote to push to.
    var canPush: Bool { upstream != nil || unpushedCount > 0 }

    /// How an action went: the error to show (nil: all of it worked), and
    /// whether a commit was made along the way.
    nonisolated struct ActionOutcome: Sendable {
        var error: String?
        var committed = false

        init(error: String? = nil, committed: Bool = false) {
            self.error = error
            self.committed = committed
        }

        init(_ r: GitResult) {
            error = r.status == 0 ? nil : Self.describe(r)
        }

        /// The failure's text (for "Committed, but the push failed").
        var text: String { error ?? "" }

        static func describe(_ r: GitResult) -> String {
            let text = (r.error.isEmpty ? r.text : r.error).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "git failed" : String(text.prefix(400))
        }
    }

    private func run(_ label: String, done: @escaping (ActionOutcome) -> Void = { _ in },
                     _ work: @escaping @Sendable () -> ActionOutcome) {
        busy = label
        actionError = nil
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { work() }.value
            // A commit, push or pull moves HEAD or the remote's branches.
            Self.forgetRemote(folder)
            busy = nil
            actionError = outcome.error
            refresh()
            done(outcome)
        }
    }
}
