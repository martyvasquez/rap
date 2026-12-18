import Foundation
import Testing

/// Git status, commit and diffs, against throwaway repositories.
@MainActor
@Suite struct GitTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-git-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        sh("git init -q -b main && git config user.email t@example.com && git config user.name Test && git config commit.gpgsign false")
        write("a.txt", "one\ntwo\nthree\n")
        write("old.txt", "keep\nthese\nlines\nhere\n")
        write("gone.txt", "bye\n")
        sh("git add -A && git commit -q -m first")
    }

    @discardableResult
    private func sh(_ command: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.currentDirectoryURL = dir
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try! p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func write(_ name: String, _ text: String) {
        try! text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func read() async -> GitChanges {
        let git = GitChanges(folder: dir.path)
        git.refresh()
        for _ in 0..<200 where git.state != .loaded { try? await Task.sleep(nanoseconds: 10_000_000) }
        return git
    }

    @Test func statusListsEveryKindOfChangeWithCounts() async {
        write("a.txt", "one\nTWO\nthree\nfour\n")
        write("new.txt", "fresh\nfile\n")
        sh("git mv old.txt renamed.txt && rm gone.txt")
        let git = await read()
        #expect(git.state == .loaded && git.branch == "main")
        let byPath = Dictionary(uniqueKeysWithValues: git.files.map { ($0.path, $0) })
        #expect(byPath["a.txt"]?.status == .modified && byPath["a.txt"]?.added == 2 && byPath["a.txt"]?.removed == 1)
        #expect(byPath["new.txt"]?.status == .untracked && byPath["new.txt"]?.added == 2)
        #expect(byPath["renamed.txt"]?.status == .renamed && byPath["renamed.txt"]?.oldPath == "old.txt")
        #expect(byPath["gone.txt"]?.status == .deleted)
        #expect(git.upstream == nil && git.unpushedCount == 0 && !git.canPush)  // no remote
    }

    @Test func notARepository() async throws {
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("rap-plain-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let git = GitChanges(folder: plain.path)
        git.refresh()
        for _ in 0..<200 where git.state == .loading { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(git.state == .notRepository)
    }

    @Test func commitTakesEverythingListed() async {
        write("a.txt", "changed\n")
        write("new.txt", "new\n")
        let git = await read()
        #expect(git.files.count == 2)
        var ok: Bool?
        git.commit("Change a, add new", push: false) { ok = $0 }
        for _ in 0..<300 where ok == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(ok == true && git.actionError == nil)
        #expect(sh("git log -1 --format=%s").trimmingCharacters(in: .whitespacesAndNewlines) == "Change a, add new")
        #expect(sh("git status --porcelain").isEmpty)
    }

    @Test func aRefusingHookIsShownAndNothingIsPushed() async {
        sh("mkdir -p .git/hooks && printf '#!/bin/sh\\necho \"lint failed\" >&2\\nexit 1\\n' > .git/hooks/pre-commit && chmod +x .git/hooks/pre-commit")
        write("a.txt", "changed\n")
        let git = await read()
        var ok: Bool?
        git.commit("Should fail", push: true) { ok = $0 }
        for _ in 0..<300 where ok == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(ok == false)
        #expect(git.actionError?.contains("lint failed") == true)
        #expect(sh("git log -1 --format=%s").trimmingCharacters(in: .whitespacesAndNewlines) == "first")
    }

    private func commit(_ git: GitChanges, _ message: String, push: Bool = false) async -> Bool? {
        git.message = message
        var ok: Bool?
        git.commit(message, push: push) { ok = $0 }
        for _ in 0..<500 where ok == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        return ok
    }

    private func lastSubject() -> String {
        sh("git log -1 --format=%s").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func withNothingStagedItsCommitAll() async {
        write("a.txt", "changed\n")
        let git = await read()
        #expect(git.commitScope == .all && git.committing.count == 1)
        #expect(git.files.allSatisfy { !$0.staged && $0.unstaged })
    }

    /// Staged one change, left another unfinished in the same file: only
    /// the staged one is committed; the rest stays, unstaged, as it was.
    @Test func aPartlyStagedFileCommitsOnlyItsStagedPart() async {
        write("a.txt", "one\nTWO\nthree\n")
        sh("git add a.txt")
        write("a.txt", "one\nTWO\nthree\nunfinished\n")
        write("new.txt", "not staged\n")
        let git = await read()
        #expect(git.commitScope == .staged)
        #expect(git.committing.map(\.path) == ["a.txt"])
        let a = git.files.first { $0.path == "a.txt" }
        #expect(a?.staged == true && a?.unstaged == true)
        #expect(git.files.first { $0.path == "new.txt" }?.staged == false)

        #expect(await commit(git, "Capitalise two") == true)
        #expect(lastSubject() == "Capitalise two")
        #expect(sh("git show HEAD:a.txt") == "one\nTWO\nthree\n")
        #expect(sh("cat a.txt") == "one\nTWO\nthree\nunfinished\n")
        #expect(sh("git status --porcelain").split(separator: "\n").sorted() == [" M a.txt", "?? new.txt"])
        #expect(git.message.isEmpty)
    }

    /// A file appears after the list was read (an agent wrote it): nothing
    /// is committed, and the list is read again to be looked at.
    @Test func aNewChangeAfterListingStopsTheCommit() async {
        write("a.txt", "changed\n")
        let git = await read()
        write("sneaky.txt", "an agent wrote this\n")
        #expect(await commit(git, "Change a") == false)
        #expect(git.actionError?.contains("changed them") == true)
        #expect(lastSubject() == "first")
        #expect(git.message == "Change a")  // kept, to commit again
        for _ in 0..<200 where git.files.count < 2 { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(git.files.map(\.path).contains("sneaky.txt"))
    }

    /// Staging something after the list was read changes what a commit takes.
    @Test func stagingAfterListingStopsTheCommit() async {
        write("a.txt", "changed\n")
        write("new.txt", "new\n")
        let git = await read()
        #expect(git.commitScope == .all)
        sh("git add new.txt")
        #expect(await commit(git, "Everything") == false)
        #expect(lastSubject() == "first")
    }

    /// The staged content changed after the list was read (restaged from a
    /// terminal), though the file's status reads the same (MM): nothing is
    /// committed. An unstaged edit alone still doesn't stop a staged commit.
    @Test func restagingAFileAfterListingStopsTheCommit() async {
        write("a.txt", "one\nTWO\nthree\n")
        sh("git add a.txt")
        write("a.txt", "one\nTWO\nthree\nwip\n")
        let git = await read()
        write("a.txt", "one\nTWO\nTHREE\n")
        sh("git add a.txt")
        write("a.txt", "one\nTWO\nTHREE\nwip\n")
        #expect(await commit(git, "Reviewed one thing") == false)
        #expect(lastSubject() == "first")
        #expect(git.actionError?.contains("changed them") == true)

        let reread = await read()
        write("a.txt", "one\nTWO\nTHREE\nmore wip\n")  // unstaged only
        #expect(await commit(reread, "Capitalise two and three") == true)
        #expect(sh("git show HEAD:a.txt") == "one\nTWO\nTHREE\n")
    }

    /// Waits for `condition` (at most 3 s).
    private func until(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// A draft started for Commit All; a file is staged while it drafts.
    /// The draft (about everything) is dropped, and one is drafted for
    /// what Commit Staged takes.
    @Test func aDraftForChangesThatMovedIsDroppedAndRedrafted() async {
        write("a.txt", "changed\n")
        write("new.txt", "new\n")
        let git = await read()
        var calls: [(staged: Bool, paths: [String])] = []
        var release: CheckedContinuation<Void, Never>?
        git.draftOverride = { _, files, staged in
            calls.append((staged, files.map(\.path)))
            if calls.count == 1 {
                await withCheckedContinuation { release = $0 }
                return .success("Change a and add new")
            }
            return .success("Change a")
        }
        git.draftMessage()
        await until { release != nil }
        sh("git add a.txt")
        git.refresh()
        await until { git.commitScope == .staged }
        git.draftMessage()  // as the popover asks on a change: busy, so ignored
        release?.resume()
        await until { calls.count == 2 && !git.drafting }
        #expect(calls.count == 2)
        #expect(calls.last?.staged == true && calls.last?.paths == ["a.txt"])
        #expect(git.message == "Change a" && git.messageIsDraft)
    }

    /// The same, with a message typed meanwhile: it's kept, and not redrafted.
    @Test func aMessageTypedWhileDraftingIsKept() async {
        write("a.txt", "changed\n")
        let git = await read()
        var calls = 0
        var release: CheckedContinuation<Void, Never>?
        git.draftOverride = { _, _, _ in
            calls += 1
            await withCheckedContinuation { release = $0 }
            return .success("Drafted")
        }
        git.draftMessage()
        await until { release != nil }
        git.message = "My own words"
        git.messageIsDraft = false
        sh("git add a.txt")
        git.refresh()
        await until { git.commitScope == .staged }
        release?.resume()
        await until { !git.drafting }
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(git.message == "My own words" && calls == 1)
    }

    /// An untouched draft is cleared once the changes move, so it never
    /// stands beside a commit it doesn't describe.
    @Test func aStaleDraftIsClearedWhenTheChangesMove() async {
        write("a.txt", "changed\n")
        write("new.txt", "new\n")
        let git = await read()
        git.draftOverride = { _, files, _ in .success(files.count == 2 ? "Both" : "Just a") }
        git.draftMessage()
        await until { git.message == "Both" }
        sh("git add a.txt")
        git.refresh()
        await until { git.commitScope == .staged }
        git.draftOverride = { _, _, _ in
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .success("Just a")
        }
        git.draftMessage()
        #expect(git.message.isEmpty && git.drafting)  // "Both" is gone at once
        await until { !git.drafting }
        #expect(git.message == "Just a")
    }

    /// Draft Again keeps the current draft up while it works. If a file is
    /// staged meanwhile, that draft (about both files) is cleared at once,
    /// not left beside Commit Staged until the new one comes.
    @Test func stagingDuringDraftAgainClearsTheOldDraftAtOnce() async {
        write("a.txt", "changed\n")
        write("new.txt", "new\n")
        let git = await read()
        git.draftOverride = { _, _, _ in .success("Both") }
        git.draftMessage()
        await until { git.message == "Both" }
        var release: CheckedContinuation<Void, Never>?
        var calls = 0
        git.draftOverride = { _, files, _ in
            calls += 1
            if calls == 1 { await withCheckedContinuation { release = $0 } }  // only Draft Again's waits
            return .success(files.count == 2 ? "Both, again" : "Just a")
        }
        git.draftMessage(force: true)  // Draft Again
        await until { release != nil }
        #expect(git.message == "Both")  // kept while it drafts: still true
        sh("git add a.txt")
        git.refresh()
        await until { git.commitScope == .staged }
        git.draftMessage()  // as the popover asks on a change
        #expect(git.message.isEmpty && !git.messageIsDraft)
        release?.resume()
        await until { git.message == "Just a" }
        #expect(git.message == "Just a" && git.messageIsDraft)
    }

    /// A message the user typed is never cleared that way.
    @Test func aTypedMessageSurvivesStagingDuringADraft() async {
        write("a.txt", "changed\n")
        write("new.txt", "new\n")
        let git = await read()
        git.message = "Mine"
        var release: CheckedContinuation<Void, Never>?
        git.draftOverride = { _, _, _ in
            await withCheckedContinuation { release = $0 }
            return .success("Drafted")
        }
        git.draftMessage(force: true)
        await until { release != nil }
        sh("git add a.txt")
        git.refresh()
        await until { git.commitScope == .staged }
        git.draftMessage()
        #expect(git.message == "Mine")
        release?.resume()
        await until { !git.drafting }
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(git.message == "Mine")
    }

    /// Names git would read as patterns or options, or that have a newline.
    @Test func oddFileNamesAreCommittedAsTheyAre() async {
        for name in ["[ab].txt", "star*.txt", "-dash.txt", "line\nbreak.txt", "space d.txt", "ünï.txt"] {
            write(name, "x\n")
        }
        write("a.txt", "changed\n")
        sh("rm gone.txt")
        let git = await read()
        #expect(git.files.count == 8)
        #expect(await commit(git, "Odd names") == true)
        #expect(git.actionError == nil)
        #expect(sh("git status --porcelain").isEmpty)
        #expect(sh("git ls-files -z").split(separator: "\0").contains("line\nbreak.txt"))
    }

    /// The commit went in and the push didn't: said as much, and the
    /// message is cleared (it was used).
    @Test func aFailedPushAfterACommitSaysTheCommitWorked() async {
        sh("git remote add origin \(dir.path)/no-such-remote.git")
        write("a.txt", "changed\n")
        let git = await read()
        #expect(git.canPush)
        #expect(await commit(git, "Commit then fail to push", push: true) == false)
        #expect(lastSubject() == "Commit then fail to push")
        #expect(git.actionError?.hasPrefix("Committed, but the push failed") == true)
        #expect(git.message.isEmpty)
    }

    /// The drafted message describes what the commit takes: staged only
    /// when that's the scope.
    @Test func theDraftPromptMatchesTheCommitScope() async {
        write("a.txt", "one\nTWO\nthree\n")
        sh("git add a.txt")
        write("a.txt", "one\nTWO\nthree\nunfinished\n")
        write("new.txt", "brand new\n")
        let git = await read()
        let root = try! #require(git.root)
        let staged = GitChanges.draftPrompt(root: root, files: git.committing, staged: true)
        #expect(staged.contains("+TWO"))
        #expect(!staged.contains("unfinished") && !staged.contains("new.txt"))

        sh("git reset -q")
        let all = await read()
        #expect(all.commitScope == .all)
        let everything = GitChanges.draftPrompt(root: root, files: all.committing, staged: false)
        #expect(everything.contains("+TWO") && everything.contains("unfinished") && everything.contains("brand new"))
    }

    // MARK: What a refresh reuses

    /// A changed file changed again: the status reads the same (" M"), the
    /// line counts must not.
    @Test func lineCountsFollowAFileEditedAgain() async {
        write("a.txt", "one\ntwo\nthree\nfour\n")
        var git = await read()
        #expect(git.files.first { $0.path == "a.txt" }?.added == 1)
        write("a.txt", "one\ntwo\nthree\nfour\nfive\nsix\n")
        git = await read()
        #expect(git.files.first { $0.path == "a.txt" }?.added == 3)
    }

    /// A commit made in a terminal, on a branch with an upstream: the
    /// count and the list of commits to push follow it.
    @Test func aCommitFromATerminalShowsAsOneToPush() async {
        let remote = dir.appendingPathExtension("remote.git")
        sh("git clone -q --bare . \(remote.path) && git remote add origin \(remote.path) && git fetch -q origin && git branch -q -u origin/main")
        var git = await read()
        #expect(git.upstream == "origin/main" && git.unpushedCount == 0)
        write("a.txt", "changed\n")
        sh("git commit -q -am 'From a terminal'")
        git = await read()
        #expect(git.unpushedCount == 1)
        #expect(git.unpushed.map(\.subject) == ["From a terminal"])
        sh("git push -q origin main")
        git = await read()
        #expect(git.unpushedCount == 0 && git.unpushed.isEmpty)
    }

    /// A branch with no upstream yet, in a repository with a remote: its
    /// commits are on no remote branch, and a terminal commit adds one.
    @Test func aBranchNotOnTheRemoteCountsItsCommits() async {
        let remote = dir.appendingPathExtension("remote2.git")
        sh("git clone -q --bare . \(remote.path) && git remote add origin \(remote.path) && git fetch -q origin && git checkout -q -b topic")
        write("a.txt", "on topic\n")
        sh("git commit -q -am 'Topic one'")
        var git = await read()
        #expect(git.upstream == nil && git.unpushedCount == 1)
        write("a.txt", "on topic, again\n")
        sh("git commit -q -am 'Topic two'")
        git = await read()
        #expect(git.unpushedCount == 2 && git.unpushed.first?.subject == "Topic two")
    }

    @Test func diffLinesHaveTheirNumbers() async throws {
        write("a.txt", "one\nTWO\nthree\n")
        let git = await read()
        let file = try #require(git.files.first)
        let lines = GitChanges.diffLines(file)
        let changed = lines.filter { $0.kind != .context }
        #expect(changed.map(\.kind) == [.removed, .added])
        #expect(changed[0].text == "two" && changed[0].old == 2)
        #expect(changed[1].text == "TWO" && changed[1].new == 2)
    }

    @Test func aNewFileDiffsAgainstNothing() async throws {
        write("new.txt", "x\ny\n")
        let git = await read()
        let file = try #require(git.files.first { $0.path == "new.txt" })
        #expect(GitChanges.diffLines(file).map(\.kind) == [.added, .added])
    }
}

/// The commit message drafter against the installed `claude` (RAP_LIVE=1).
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RAP_LIVE"] == "1"))
struct LiveCommitDraftTests {
    @Test func draftsOneCleanLine() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-draft-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func sh(_ c: String) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", c]
            p.currentDirectoryURL = dir; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try! p.run(); p.waitUntilExit() }
        sh("git init -q -b main && git config user.email t@example.com && git config user.name T && git config commit.gpgsign false")
        sh("printf 'def greet(name):\\n    print(\"hi \" + name)\\n' > greet.py && git add -A && git commit -q -m 'Add greet'")
        sh("printf 'def greet(name):\\n    print(f\"hi {name}\")\\n' > greet.py")
        let env = ClaudeEnvironment.loginShellEnvironment()
        let claude = try #require(ClaudeEnvironment.findClaude(in: env))
        let git = GitChanges(folder: dir.path)
        git.refresh()
        for _ in 0..<200 where git.state != .loaded { try await Task.sleep(nanoseconds: 10_000_000) }
        let started = Date()
        let files = git.files, root = dir.resolvingSymlinksInPath().path
        let result = await Task.detached { GitChanges.draft(root: root, files: files, claude: claude, env: env) }.value
        let message = try result.get()
        print("Drafted in \(String(format: "%.1f", Date().timeIntervalSince(started)))s: \(message)")
        #expect(!message.isEmpty && message.count <= 80 && !message.contains("\n"))
    }
}
