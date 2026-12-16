import Foundation

/// What the Git popover's buttons do: commit, push, pull, check the remote.
/// One at a time; each reads the status again when done, and a failure's
/// message is kept for the popover to show. Nothing here discards work.
extension GitChanges {
    /// Commits everything the popover lists (staged, unstaged and new
    /// files) with `message`, then pushes if asked.
    func commit(_ message: String, push: Bool, done: @escaping (Bool) -> Void = { _ in }) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busy == nil, let root, !text.isEmpty, !files.isEmpty else { return }
        let needsUpstream = upstream == nil
        run(push ? "Committing and pushing…" : "Committing…", done: { [weak self] ok in
            if ok { self?.message = ""; self?.messageIsDraft = false; self?.draftedFor = nil }
            done(ok)
        }) {
            let add = Self.git(["add", "-A"], in: root)
            guard add.status == 0 else { return add }
            // Hooks (a formatter, tests) can take a while.
            let commit = Self.git(["commit", "-m", text], in: root, timeout: 300)
            guard commit.status == 0, push else { return commit }
            return Self.git(needsUpstream ? ["push", "-u", "origin", "HEAD"] : ["push"], in: root, timeout: 120)
        }
    }

    func push() {
        guard busy == nil, let root else { return }
        let needsUpstream = upstream == nil
        run("Pushing…") {
            Self.git(needsUpstream ? ["push", "-u", "origin", "HEAD"] : ["push"], in: root, timeout: 120)
        }
    }

    func pull() {
        guard busy == nil, let root else { return }
        run("Pulling…") { Self.git(["pull", "--ff-only"], in: root, timeout: 120) }
    }

    /// Whether this branch has a remote to push to.
    var canPush: Bool { upstream != nil || unpushedCount > 0 }

    private func run(_ label: String, done: @escaping (Bool) -> Void = { _ in },
                     _ work: @escaping @Sendable () -> GitResult) {
        busy = label
        actionError = nil
        Task {
            let r = await Task.detached(priority: .userInitiated) { work() }.value
            busy = nil
            if r.status != 0 {
                let text = (r.error.isEmpty ? r.text : r.error).trimmingCharacters(in: .whitespacesAndNewlines)
                actionError = text.isEmpty ? "git failed" : String(text.prefix(400))
            }
            refresh()
            done(r.status == 0)
        }
    }
}
