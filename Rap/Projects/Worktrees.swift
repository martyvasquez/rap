import AppKit
import Darwin

/// Git worktrees (as in Toasty): a project's branch checked out in its own
/// folder under `~/Rap Worktrees/<repo>/<branch>`, shown nested under the
/// project in the switcher, a project of its own in every other way (its
/// tabs, terminals, Git button and agents all work in its folder).
///
/// Creating one copies the repository's ignored *files* (`.env`,
/// `config/local.json`, …) into it, but not ignored *folders*
/// (`node_modules/`, `.venv/`, `build/`): those are big, rebuildable or
/// hold absolute paths. A `.worktreeinclude` (Claude Code's convention,
/// gitignore syntax) adds ignored paths to copy. Removing one deletes its
/// folder and branch: worktrees are for experiments.
///
/// Worktrees made outside Rap (`git worktree add`, Claude Code's own) are
/// shown too, except those inside the project's own folder: those are
/// tooling (a release script's checkout under build/), not work.
nonisolated enum Worktrees {    /// Where Rap makes worktrees: `~/Rap Worktrees/<repo>/<branch>`.
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Rap Worktrees", isDirectory: true)
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    // MARK: Listing

    struct Entry: Equatable, Sendable {
        let path: String
        /// nil when detached.
        let branch: String?
        let prunable: Bool
    }

    /// The repository's worktrees; the first is the main one.
    static func list(in folder: String) -> [Entry]? {
        let r = git(["worktree", "list", "--porcelain"], in: folder)
        guard r.status == 0 else { return nil }
        var entries: [Entry] = []
        for block in r.text.components(separatedBy: "\n\n") {
            var path: String?, branch: String?, prunable = false, bare = false
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { path = String(line.dropFirst(9)) }
                else if line.hasPrefix("branch ") {
                    let ref = line.dropFirst(7)
                    branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst(11)) : String(ref)
                }
                else if line.hasPrefix("prunable") { prunable = true }
                else if line == "bare" { bare = true }
            }
            if let path, !bare { entries.append(Entry(path: path, branch: branch, prunable: prunable)) }
        }
        return entries
    }

    /// Whether `folder` is in a git repository (cheap: looks for `.git`).
    static func isInRepository(_ folder: String) -> Bool {
        var dir = URL(fileURLWithPath: folder).standardizedFileURL
        while dir.path != "/" {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { return true }
            dir.deleteLastPathComponent()
        }
        return false
    }

    // MARK: Creating

    struct Created: Sendable {
        let path: String
        let branch: String
        /// Ignored files copied in, relative to the worktree.
        let copied: [String]
    }

    /// A branch name from what the user typed: spaces become dashes.
    static func branchName(_ typed: String) -> String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    /// Check out `branch` (made from the main worktree's HEAD if it doesn't
    /// exist) in a new folder, then copy the ignored files in.
    static func create(from folder: String, branch typed: String, root: URL = root) throws -> Created {
        guard let main = list(in: folder)?.first?.path else {
            throw Failure("“\((folder as NSString).abbreviatingWithTildeInPath)” isn't in a git repository.")
        }
        let branch = branchName(typed)
        guard !branch.isEmpty, git(["check-ref-format", "--branch", branch], in: main).status == 0 else {
            throw Failure("“\(typed)” isn't a valid branch name.")
        }
        let repoDir = root.appendingPathComponent((main as NSString).lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let base = branch.replacingOccurrences(of: "/", with: "-")
        var dir = repoDir.appendingPathComponent(base).path
        var n = 2
        while FileManager.default.fileExists(atPath: dir) {
            dir = repoDir.appendingPathComponent("\(base)-\(n)").path
            n += 1
        }
        let exists = git(["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], in: main).status == 0
        let add = git(exists ? ["worktree", "add", dir, branch] : ["worktree", "add", "-b", branch, dir], in: main)
        guard add.status == 0 else {
            throw Failure(add.error.isEmpty ? "git worktree add failed." : add.error)
        }
        return Created(path: dir, branch: branch, copied: copyIgnoredFiles(from: main, to: dir))
    }

    /// The ignored files to bring into a new worktree, relative to `main`.
    static func ignoredFilesToCopy(in main: String) -> [String] {
        // With --directory, a wholly ignored folder is one entry ending in
        // "/" (skipped); loose ignored files are listed one by one.
        let listed = git(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], in: main)
        var paths = listed.text.split(separator: "\0").map(String.init)
            .filter { !$0.hasSuffix("/") && ($0 as NSString).lastPathComponent != ".DS_Store" }
        // .worktreeinclude: more paths, copied only if they're ignored too.
        let include = (main as NSString).appendingPathComponent(".worktreeinclude")
        if FileManager.default.fileExists(atPath: include) {
            let matched = git(["ls-files", "-z", "--others", "--ignored", "--exclude-from=\(include)"], in: main)
                .text.split(separator: "\0").map(String.init)
            if !matched.isEmpty {
                let ignored = git(["check-ignore", "-z", "--stdin"], in: main,
                                  input: Data(matched.joined(separator: "\0").utf8))
                paths += ignored.text.split(separator: "\0").map(String.init)
            }
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }.sorted()
    }

    /// APFS clones (instant, no extra space until changed); never
    /// overwrites a file git checked out.
    static func copyIgnoredFiles(from main: String, to worktree: String) -> [String] {
        let fm = FileManager.default
        var copied: [String] = []
        for path in ignoredFilesToCopy(in: main) {
            let src = (main as NSString).appendingPathComponent(path)
            let dst = (worktree as NSString).appendingPathComponent(path)
            guard !fm.fileExists(atPath: dst) else { continue }
            try? fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if copyfile(src, dst, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_NOFOLLOW)) == 0 {
                copied.append(path)
            }
        }
        return copied
    }

    // MARK: Removing

    struct Removal: Sendable {
        let main: String
        let path: String
        /// The branch to delete with it (nil when detached, or when it's the
        /// repository's main branch).
        let branch: String?
        /// Changed and untracked files.
        let uncommitted: Int
        /// Commits on the branch that aren't on any other branch or remote.
        let unsaved: Int
    }

    /// What removing the worktree at `path` would delete.
    static func removal(of path: String) -> Removal? {
        guard let entries = list(in: path), let main = entries.first?.path,
              let entry = entries.dropFirst().first(where: { Worktrees.normalize($0.path) == Worktrees.normalize(path) })
        else { return nil }
        let exists = FileManager.default.fileExists(atPath: entry.path)
        let uncommitted = exists
            ? git(["status", "--porcelain"], in: entry.path).text.split(separator: "\n").count : 0
        var branch = entry.branch
        let ref = branch.map { "refs/heads/\($0)" } ?? "HEAD"
        var args = ["rev-list", "--count", ref, "--not"]
        if let branch { args.append("--exclude=\(branch)") }  // bare name with --branches
        args += ["--branches", "--remotes"]
        let unsaved = Int(git(args, in: exists ? entry.path : main).text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        // Never delete the main branch, whatever is checked out here.
        if let b = branch, b == defaultBranch(in: main) || b == entries.first?.branch { branch = nil }
        return Removal(main: main, path: entry.path, branch: branch, uncommitted: uncommitted, unsaved: unsaved)
    }

    private static func defaultBranch(in main: String) -> String {
        let r = git(["symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD"], in: main)
        let name = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.status == 0, let slash = name.firstIndex(of: "/") { return String(name[name.index(after: slash)...]) }
        return "main"
    }

    /// Delete the worktree's folder (whatever is in it) and its branch.
    static func remove(_ r: Removal, root: URL = root) throws {
        let gone = !FileManager.default.fileExists(atPath: r.path)
        let result = git(["worktree", "remove", "--force", "--force", r.path], in: r.main)
        if result.status != 0 {
            if gone { _ = git(["worktree", "prune"], in: r.main) }
            else { throw Failure(result.error.isEmpty ? "git worktree remove failed." : result.error) }
        }
        if let branch = r.branch { _ = git(["branch", "-D", branch], in: r.main) }
        // Tidy the repository's folder under ~/Rap Worktrees.
        let parent = (r.path as NSString).deletingLastPathComponent
        if Worktrees.normalize((parent as NSString).deletingLastPathComponent) == Worktrees.normalize(root.path),
           (try? FileManager.default.contentsOfDirectory(atPath: parent).filter { $0 != ".DS_Store" }.isEmpty) == true {
            try? FileManager.default.removeItem(atPath: parent)
        }
    }

    // MARK: Which to show

    /// The worktrees to show under a project whose repository lists
    /// `entries`: all but the main one, whose folders exist, outside the
    /// main folder.
    static func shown(_ entries: [Entry]) -> [Entry] {
        guard let main = entries.first?.path else { return [] }
        return entries.dropFirst().filter { e in
            !e.prunable && FileManager.default.fileExists(atPath: e.path) && !isPath(e.path, inside: main)
        }
    }

    /// What syncing changes: for each project scanned (`found`, by its id:
    /// the worktrees to show), the ones to add (no project has that folder
    /// yet) and the worktree projects to drop (theirs isn't shown any more).
    struct SyncPlan: Equatable {
        var add: [Added] = []
        var drop: [UUID] = []
        struct Added: Equatable {
            let parent: UUID
            let path: String
            let branch: String?
        }
    }

    /// `projects`: every project as (id, folder, parent).
    static func plan(projects: [(id: UUID, path: String, parent: UUID?)], found: [UUID: [Entry]]) -> SyncPlan {
        var plan = SyncPlan()
        let known = Set(projects.map { normalize($0.path) })
        for (parent, entries) in found.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let paths = Set(entries.map { normalize($0.path) })
            for e in entries where !known.contains(normalize(e.path)) {
                plan.add.append(.init(parent: parent, path: e.path, branch: e.branch))
            }
            for p in projects where p.parent == parent && !paths.contains(normalize(p.path)) {
                plan.drop.append(p.id)
            }
        }
        return plan
    }

    // MARK: Paths and git

    /// A folder's path as git and Rap compare it: absolute, symlinks
    /// resolved (/var is /private/var), no trailing slash.
    static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func isPath(_ path: String, inside folder: String) -> Bool {
        let p = normalize(path), f = normalize(folder)
        return p.hasPrefix(f.hasSuffix("/") ? f : f + "/")
    }

    static func git(_ args: [String], in dir: String, input: Data? = nil) -> GitChanges.GitResult {
        GitChanges.git(args, in: dir, timeout: 120, input: input)
    }

    /// The text for Remove Worktree's confirmation: what would be lost.
    static func removalMessage(_ r: Removal, running: Bool) -> String {
        var lost: [String] = []
        if r.uncommitted > 0 { lost.append(r.uncommitted == 1 ? "1 uncommitted change" : "\(r.uncommitted) uncommitted changes") }
        if r.unsaved > 0 { lost.append(r.unsaved == 1 ? "1 commit that isn't merged or pushed" : "\(r.unsaved) commits that aren't merged or pushed") }
        var text = lost.isEmpty
            ? (r.branch.map { "Its folder and the branch “\($0)” will be deleted." } ?? "Its folder will be deleted.")
            : "\(lost.joined(separator: " and ")) will be deleted."
        text = text.prefix(1).uppercased() + text.dropFirst()
        if running { text += " Programs running in its tabs will be stopped." }
        return text
    }
}
