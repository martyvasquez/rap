import AppKit
import Combine
import os

/// A project folder's git state for the Git button and popover: the
/// branch, how far it is from its upstream and from the repository's main
/// branch, every uncommitted file with its line counts, and the commits not
/// yet pushed. The reads never take the index lock. The popover commits,
/// pushes and pulls (`GitActions.swift`); it never discards. (From Toasty.)
final class GitChanges: ObservableObject {
    nonisolated struct File: Identifiable, Equatable {
        /// Path relative to the repository root.
        let path: String
        /// The path before a rename or copy.
        let oldPath: String?
        let status: Status
        /// Lines added and removed; nil for binary files.
        let added: Int?
        let removed: Int?
        /// The repository root, to resolve `path`.
        let root: String
        /// It has changes in the index (staged), in the working tree
        /// (unstaged), or both (partly staged). A new file is unstaged.
        var staged = false
        var unstaged = true
        /// The index's blob for it: what a commit of the staged changes
        /// would record. Restaging the file changes it.
        var indexHash: String?

        var id: String { path }
        var url: URL { URL(fileURLWithPath: root).appendingPathComponent(path) }
        var name: String { (path as NSString).lastPathComponent }
        var directory: String {
            let d = (path as NSString).deletingLastPathComponent
            return d.isEmpty ? "" : d
        }
    }

    nonisolated enum Status: String {
        case modified = "M"
        case added = "A"
        case deleted = "D"
        case renamed = "R"
        case copied = "C"
        case untracked = "U"
        case conflicted = "!"
        case typeChanged = "T"

        /// The letter shown on the row. A new file reads "N" whether or
        /// not it's staged: git's "A" vs "U" split means nothing to most people.
        var mark: String {
            switch self {
            case .added, .untracked: "N"
            default: rawValue
            }
        }

        var label: String {
            switch self {
            case .modified: "Modified"
            case .added: "New"
            case .deleted: "Deleted"
            case .renamed: "Renamed"
            case .copied: "Copied"
            case .untracked: "New"
            case .conflicted: "Conflicted"
            case .typeChanged: "Type Changed"
            }
        }
    }

    nonisolated enum State: Equatable {
        case loading
        case notRepository
        case failed(String)
        case loaded
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var branch: String?
    @Published private(set) var upstream: String?
    @Published private(set) var ahead = 0
    @Published private(set) var behind = 0
    /// The remote's main branch ("origin/main"), when this branch doesn't
    /// track it, and how many of its commits this branch doesn't have:
    /// what a rebase would bring in.
    @Published private(set) var base: String?
    @Published private(set) var behindBase = 0
    @Published private(set) var files: [File] = []
    @Published private(set) var root: String?
    /// The commits a push would send, newest first (at most
    /// `unpushedLimit`): those after the upstream, or, with no upstream,
    /// those on no remote branch. None when there's no remote at all.
    @Published private(set) var unpushed: [Commit] = []
    /// How many there are in all (`unpushed` may be cut short).
    @Published private(set) var unpushedCount = 0
    /// A push or pull under way ("Pushing…").
    @Published var busy: String?
    /// The last push or pull that failed, and why.
    @Published var actionError: String?

    // The commit message (CommitDrafter.swift): kept while the app runs.
    @Published var message = ""
    /// `message` is Claude's draft, untouched.
    @Published var messageIsDraft = false
    @Published var drafting = false
    @Published var draftError: String?
    /// The changes the last draft was for.
    var draftedFor: String?
    /// Tests: drafts without `claude` (root, the files, staged only).
    var draftOverride: (@MainActor (String, [File], Bool) async -> Result<String, Error>)?

    nonisolated struct Commit: Identifiable, Equatable, Sendable {
        let hash: String
        let subject: String
        let date: Date
        var id: String { hash }
    }

    var folder: String
    private var running = false
    private var again = false
    private var fetching = false
    private var lastFetch = Date.distantPast

    init(folder: String) {
        self.folder = folder
    }

    /// "main" for "origin/main".
    nonisolated static func shortName(_ ref: String) -> String {
        ref.firstIndex(of: "/").map { String(ref[ref.index(after: $0)...]) } ?? ref
    }

    /// What a commit takes, as git's own `commit` does: only what's staged
    /// when anything is (unstaged changes, even in the same file, stay
    /// out), else every change listed.
    nonisolated enum CommitScope: Equatable, Sendable {
        case all
        case staged
    }

    var commitScope: CommitScope { Self.scope(of: files) }

    /// The files a commit takes now.
    var committing: [File] { Self.committing(files) }

    nonisolated static func scope(of files: [File]) -> CommitScope {
        files.contains(where: \.staged) ? .staged : .all
    }

    nonisolated static func committing(_ files: [File]) -> [File] {
        scope(of: files) == .staged ? files.filter(\.staged) : files
    }

    var totalAdded: Int { files.reduce(0) { $0 + ($1.added ?? 0) } }
    var totalRemoved: Int { files.reduce(0) { $0 + ($1.removed ?? 0) } }

    /// Read the status again (coalesced while a read is running).
    func refresh() {
        if running { again = true; return }
        running = true
        let folder = folder
        Task.detached(priority: .utility) {
            let snapshot = Self.read(folder: folder)
            await MainActor.run { self.apply(snapshot) }
        }
    }

    /// Ask the remote what's new, then read the status again, so "behind"
    /// is true now and not as of the last fetch. In the background, at
    /// most every couple of minutes; a remote that can't be reached (or
    /// wants a password) changes nothing.
    func checkRemote() {
        guard !fetching, Date().timeIntervalSince(lastFetch) > 120 else { refresh(); return }
        fetching = true
        lastFetch = Date()
        let folder = folder
        Task.detached(priority: .utility) {
            Self.fetch(in: folder)
            Self.forgetRemote(folder)
            await MainActor.run {
                self.fetching = false
                self.refresh()
            }
        }
    }

    private func apply(_ s: Snapshot) {
        running = false
        if state != s.state { state = s.state }
        if branch != s.branch { branch = s.branch }
        if upstream != s.upstream { upstream = s.upstream }
        if ahead != s.ahead { ahead = s.ahead }
        if behind != s.behind { behind = s.behind }
        if base != s.base { base = s.base }
        if behindBase != s.behindBase { behindBase = s.behindBase }
        if root != s.root { root = s.root }
        if files != s.files { files = s.files }
        if unpushed != s.unpushed { unpushed = s.unpushed }
        if unpushedCount != s.unpushedCount { unpushedCount = s.unpushedCount }
        if again { again = false; refresh() }
    }

    // MARK: Reading (off the main thread)

    nonisolated struct Snapshot: Sendable {
        var state: State = .loading
        var branch: String?
        var upstream: String?
        var ahead = 0
        var behind = 0
        var base: String?
        var behindBase = 0
        var root: String?
        var files: [File] = []
        var unpushed: [Commit] = []
        var unpushedCount = 0
    }

    nonisolated static let unpushedLimit = 20

    /// What a refresh reuses from the last one, per folder, while what it
    /// depends on is unchanged: the poll runs every few seconds, and each
    /// git call costs (docs/PERFORMANCE.md).
    nonisolated struct ReadCache: Sendable {
        /// The repository's root (asked again if git fails there).
        var root: String?
        /// Whether it has a remote, and the remote's main branch.
        var remote: RemoteShape?
        /// The push counts and the commits a push would send.
        var push: PushCounts?
        /// Line counts, for a status and the changed files' sizes and dates.
        var numstat: (key: String, counts: [String: (Int?, Int?)])?
    }

    nonisolated struct RemoteShape: Sendable {
        var hasRemote: Bool
        var base: String?
        var read: Date
    }

    nonisolated struct PushCounts: Sendable {
        var key: String
        var unpushedCount = 0
        var unpushed: [Commit] = []
        var base: String?
        var behindBase = 0
        var read: Date
    }

    nonisolated static let readCache = OSAllocatedUnfairLock<[String: ReadCache]>(initialState: [:])
    /// How long the remote's shape and the push counts are trusted (a
    /// fetch from a terminal moves them without Rap knowing).
    nonisolated static let remoteTTL: TimeInterval = 60

    /// After a fetch, push, pull or commit: read the remote side again.
    nonisolated static func forgetRemote(_ folder: String) {
        readCache.withLock { $0[folder]?.remote = nil; $0[folder]?.push = nil }
    }

    /// Reads the folder's state. In steady state that's one `git status`;
    /// line counts are read again only when the status or a changed file
    /// does, and the remote side when HEAD or the upstream moves (or after
    /// `remoteTTL`).
    nonisolated static func read(folder: String) -> Snapshot {
        var cache = readCache.withLock { $0[folder] } ?? ReadCache()
        defer {
            let kept = cache
            readCache.withLock { $0[folder] = kept }
        }
        var s = Snapshot()

        // The root, then the status there; a cached root git now refuses
        // (moved, deleted) is looked up again, once.
        var status = GitResult(status: -1, text: "", error: "")
        var found = ""
        for attempt in 0..<2 {
            if cache.root == nil {
                let top = git(["rev-parse", "--show-toplevel"], in: folder)
                guard top.status == 0 else {
                    s.state = top.error.contains("not a git repository") ? .notRepository : .failed(top.error.isEmpty ? "git failed" : top.error)
                    cache = ReadCache()
                    return s
                }
                cache.root = top.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            found = cache.root ?? folder
            status = git(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"], in: found)
            if status.status == 0 || attempt == 1 { break }
            cache = ReadCache()
        }
        let root = found
        s.root = root
        guard status.status == 0 else {
            s.state = .failed(status.error)
            return s
        }

        let entries = status.text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        // The headers: HEAD's commit ("(initial)" before the first one),
        // the branch, its upstream and how far apart they are.
        var oid = "(initial)"
        var tracked: [String] = []
        var i = 0
        while i < entries.count {
            let e = entries[i]
            i += 1
            if e.hasPrefix("# branch.oid ") {
                oid = String(e.dropFirst(13))
            } else if e.hasPrefix("# branch.head ") {
                let b = String(e.dropFirst(14))
                s.branch = b == "(detached)" ? nil : b
            } else if e.hasPrefix("# branch.upstream ") {
                s.upstream = String(e.dropFirst(18))
            } else if e.hasPrefix("# branch.ab ") {
                let parts = e.dropFirst(12).split(separator: " ")
                if parts.count == 2 {
                    s.ahead = Int(parts[0].dropFirst()) ?? 0
                    s.behind = Int(parts[1].dropFirst()) ?? 0
                }
            } else if e.hasPrefix("1 ") || e.hasPrefix("2 ") || e.hasPrefix("u ") {
                let fieldCount = e.hasPrefix("1 ") ? 8 : e.hasPrefix("2 ") ? 9 : 10
                let parts = e.split(separator: " ", maxSplits: fieldCount, omittingEmptySubsequences: false)
                if parts.count == fieldCount + 1 { tracked.append(String(parts[fieldCount])) }
                if e.hasPrefix("2 "), i < entries.count { i += 1 }  // the old path
            }
        }
        let hasHead = oid != "(initial)"

        // Line counts for tracked changes (staged and unstaged, against
        // HEAD): read again only if the status, or a changed file, differs.
        let numstatKey = status.text + "\u{1}" + tracked.map { statKey(URL(fileURLWithPath: root).appendingPathComponent($0)) }.joined(separator: "|")
        let counts: [String: (Int?, Int?)]
        if let known = cache.numstat, known.key == numstatKey {
            counts = known.counts
        } else {
            let numstat = git(hasHead ? ["diff", "HEAD", "--numstat", "-z", "-M"] : ["diff", "--cached", "--numstat", "-z"], in: root)
            counts = parseNumstat(numstat.text)
            cache.numstat = (numstatKey, counts)
        }

        var files: [File] = []
        var untracked: Set<URL> = []
        i = 0
        while i < entries.count {
            let e = entries[i]
            i += 1
            if e.hasPrefix("1 ") || e.hasPrefix("2 ") || e.hasPrefix("u ") {
                let isRename = e.hasPrefix("2 ")
                // Fields before the path: 1 → 8, 2 → 9, u → 10.
                let fieldCount = e.hasPrefix("1 ") ? 8 : isRename ? 9 : 10
                let parts = e.split(separator: " ", maxSplits: fieldCount, omittingEmptySubsequences: false)
                guard parts.count == fieldCount + 1 else { continue }
                let xy = Array(parts[1])
                let path = String(parts[fieldCount])
                var oldPath: String?
                if isRename, i < entries.count { oldPath = entries[i]; i += 1 }
                let status: Status
                if e.hasPrefix("u ") {
                    status = .conflicted
                } else {
                    // The more significant of the staged and unstaged codes.
                    let codes = xy.filter { $0 != "." }
                    switch codes.first(where: { "RCAD".contains($0) }) ?? codes.first ?? "M" {
                    case "A": status = .added
                    case "D": status = .deleted
                    case "R": status = .renamed
                    case "C": status = .copied
                    case "T": status = .typeChanged
                    default: status = .modified
                    }
                }
                let c = counts[path]
                // XY: the index's code, then the working tree's; "." is none.
                // A conflict counts as unstaged: resolving it is a change to stage.
                let conflicted = e.hasPrefix("u ")
                files.append(File(path: path, oldPath: oldPath, status: status,
                                  added: c?.0 ?? (status == .deleted ? nil : 0), removed: c?.1 ?? 0, root: root,
                                  staged: !conflicted && xy.first.map { $0 != "." } == true,
                                  unstaged: conflicted || (xy.count > 1 && xy[1] != "."),
                                  // "1 XY sub mH mI mW hH hI …" (and "2 …"): hI is the eighth field.
                                  indexHash: conflicted ? nil : String(parts[7])))
            } else if e.hasPrefix("? ") {
                let path = String(e.dropFirst(2))
                let url = URL(fileURLWithPath: root).appendingPathComponent(path)
                untracked.insert(url)
                let lines = lineCount(url, in: root)
                files.append(File(path: path, oldPath: nil, status: .untracked, added: lines, removed: lines == nil ? nil : 0, root: root))
            }
        }
        // Forget the counts of files that are no longer untracked.
        let current = untracked
        lineCounts.withLock { cache in
            cache[root] = cache[root]?.filter { current.contains($0.key) }
        }
        s.files = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        // The remote side: its shape (whether there's a remote, its main
        // branch), then how this branch stands against it.
        if cache.remote == nil || Date().timeIntervalSince(cache.remote!.read) > remoteTTL {
            let main = git(["symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD"], in: root)
            let base = main.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let remotes = git(["remote"], in: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
            cache.remote = RemoteShape(hasRemote: !remotes.isEmpty, base: main.status == 0 && !base.isEmpty ? base : nil, read: Date())
            cache.push = nil
        }
        let remote = cache.remote!
        let pushKey = "\(oid)|\(s.upstream ?? "-")|\(s.ahead)|\(s.behind)|\(s.branch ?? "-")"
        if let known = cache.push, known.key == pushKey, Date().timeIntervalSince(known.read) <= remoteTTL {
            s.unpushedCount = known.unpushedCount
            s.unpushed = known.unpushed
            s.base = known.base
            s.behindBase = known.behindBase
        } else {
            // A branch that tracks something else (or nothing): how far the
            // remote's main branch has moved on without it.
            if let base = remote.base, base != s.upstream, s.branch != nil, hasHead {
                let count = git(["rev-list", "--count", "HEAD..\(base)"], in: root)
                if count.status == 0 {
                    s.base = base
                    s.behindBase = Int(count.text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                }
            }
            // What a push would send: past the upstream (status's "ahead"),
            // or, a branch not on a remote yet, on no remote branch. A
            // repository with no remote has nothing to push to.
            if hasHead, remote.hasRemote {
                let range = s.upstream != nil ? ["@{upstream}..HEAD"] : ["HEAD", "--not", "--remotes"]
                if s.upstream != nil {
                    s.unpushedCount = s.ahead
                } else {
                    let count = git(["rev-list", "--count"] + range, in: root)
                    s.unpushedCount = Int(count.text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                }
                let log = s.unpushedCount == 0 ? nil
                    : git(["log", "-n", "\(unpushedLimit)", "--format=%h%x1f%s%x1f%ct"] + range, in: root)
                if let log, log.status == 0 {
                    s.unpushed = log.text.split(separator: "\n").compactMap { line in
                        let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
                        guard parts.count == 3, let t = Double(parts[2]) else { return nil }
                        return Commit(hash: parts[0], subject: parts[1], date: Date(timeIntervalSince1970: t))
                    }
                }
            }
            cache.push = PushCounts(key: pushKey, unpushedCount: s.unpushedCount, unpushed: s.unpushed,
                                    base: s.base, behindBase: s.behindBase, read: Date())
        }
        s.state = .loaded
        return s
    }

    /// `added\tremoved\tpath\0`, or for renames `added\tremoved\t\0old\0new\0`.
    nonisolated private static func parseNumstat(_ text: String) -> [String: (Int?, Int?)] {
        var out: [String: (Int?, Int?)] = [:]
        let parts = text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < parts.count {
            let fields = parts[i].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            i += 1
            guard fields.count == 3 else { continue }
            let added = Int(fields[0]), removed = Int(fields[1])
            if fields[2].isEmpty {
                // Rename: the next two entries are the old and new paths.
                guard i + 1 < parts.count else { break }
                out[parts[i + 1]] = (added, removed)
                i += 2
            } else {
                out[String(fields[2])] = (added, removed)
            }
        }
        return out
    }

    /// A file's size and modification time, to know it hasn't changed.
    nonisolated private static func statKey(_ url: URL) -> String {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return "-" }
        return "\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    }

    /// Lines in a new file; nil if it looks binary or is too big to read.
    /// Remembered until the file changes (size or modification date): the
    /// poll runs every few seconds, and a folder that isn't ignored yet
    /// (node_modules) can hold thousands of new files.
    nonisolated private static func lineCount(_ url: URL, in root: String) -> Int? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, size < 8_000_000 else { return nil }
        let modified = values.contentModificationDate
        if let known = lineCounts.withLock({ $0[root]?[url] }), known.size == size, known.modified == modified {
            return known.lines
        }
        let lines = (try? Data(contentsOf: url)).flatMap(countLines)
        lineCounts.withLock { $0[root, default: [:]][url] = (size, modified, lines) }
        return lines
    }

    nonisolated private static func countLines(_ data: Data) -> Int? {
        if data.prefix(8000).contains(0) { return nil }
        if data.isEmpty { return 0 }
        let newlines = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
            guard let base = bytes.baseAddress else { return 0 }
            var count = 0, i = 0
            while i < bytes.count, let hit = memchr(base + i, 0x0A, bytes.count - i) {
                count += 1
                i = base.distance(to: hit) + 1
            }
            return count
        }
        return newlines + (data.last == 0x0A ? 0 : 1)
    }

    /// Per repository root, the counts of its untracked files as last read.
    nonisolated private static let lineCounts =
        OSAllocatedUnfairLock<[String: [URL: (size: Int, modified: Date?, lines: Int?)]]>(initialState: [:])


    // MARK: Running git

    nonisolated struct GitResult: Sendable {
        let status: Int32
        let text: String
        let error: String
        /// The output passed the caller's limit: git was stopped, and
        /// `text` is only its start.
        var truncated = false
    }

    /// The user's login-shell environment, once known (set at launch), so
    /// hooks a commit runs find their tools; else the app's own.
    nonisolated static let shellEnvironment = OSAllocatedUnfairLock<[String: String]?>(initialState: nil)

    /// Never take the index lock (a status poll mustn't block the user's
    /// or Claude's git commands), and never prompt.
    nonisolated static var environment: [String: String] {
        var env = shellEnvironment.withLock { $0 } ?? ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_TERMINAL_PROMPT"] = "0"
        return env
    }

    /// The git `/usr/bin/git` runs, found once. `/usr/bin/git` is xcrun's
    /// launcher: it looks the real one up on every call, which cost ~90 ms
    /// and ~20 ms of CPU per command, most of a refresh in a small
    /// repository (docs/PERFORMANCE.md). The same git runs, as Xcode's
    /// developer directory says; /usr/bin/git again if that one goes.
    nonisolated static let resolvedGit: String? = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["--find", "git"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return p.terminationStatus == 0 && FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }()

    nonisolated static var gitURL: URL {
        if let path = resolvedGit, FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: "/usr/bin/git")
    }

    /// `git fetch`, quietly: only the remote-tracking branches move. It
    /// starts no housekeeping, and is given up on after 20 seconds.
    nonisolated private static func fetch(in dir: String) {
        let p = Process()
        p.executableURL = gitURL
        p.arguments = ["-c", "gc.auto=0", "-c", "maintenance.auto=false",
                       "fetch", "--quiet", "--no-recurse-submodules"]
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.environment = environment
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20) {
            if p.isRunning { p.terminate() }
        }
        p.waitUntilExit()
    }

    /// `limit`: stop git once it has written this many bytes (a diff of
    /// something huge), and return what came before.
    /// `input`: written to git's stdin (a NUL-separated pathspec list).
    nonisolated static func git(_ args: [String], in dir: String, timeout: TimeInterval = 60, limit: Int? = nil,
                                input: Data? = nil) -> GitResult {
        let p = Process()
        p.executableURL = gitURL
        p.arguments = ["-c", "core.quotepath=off"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.environment = environment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let stdin = input.map { _ in Pipe() }
        if let stdin {
            p.standardInput = stdin
            stdin.fileHandleForWriting.ignoreBrokenPipe()  // git may stop before reading it all
        } else {
            p.standardInput = FileHandle.nullDevice
        }
        do { try p.run() } catch { return GitResult(status: -1, text: "", error: error.localizedDescription) }
        if let stdin, let input {
            // Written alongside the reads below, so neither side can block the other.
            DispatchQueue.global(qos: .userInitiated).async {
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
            }
        }
        // A git that hangs (a network volume, a stuck filter) is given up
        // on, so the caller's next refresh can run.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
            if p.isRunning { p.terminate() }
        }
        // Read both before waiting so a large output can't fill a pipe.
        let errRead = DispatchQueue(label: "rap.git.stderr")
        nonisolated(unsafe) var errData = Data()
        errRead.async { errData = err.fileHandleForReading.readDataToEndOfFile() }
        var data = Data()
        var truncated = false
        while true {
            let chunk = out.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if let limit, data.count >= limit {
                truncated = true
                p.terminate()
                break
            }
        }
        errRead.sync {}
        p.waitUntilExit()
        return GitResult(status: p.terminationStatus,
                         text: String(decoding: data, as: UTF8.self),
                         error: String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                         truncated: truncated)
    }
}
