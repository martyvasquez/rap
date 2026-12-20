import Foundation
import Testing

/// Worktrees.swift, against throwaway repositories; worktrees go in a
/// temporary folder, never ~/Rap Worktrees.
@Suite struct WorktreesTests {
    let repo: URL
    let root: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("rap-wt-\(UUID().uuidString.prefix(8))")
        repo = base.appendingPathComponent("myrepo")
        root = base.appendingPathComponent("worktrees")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        sh("""
           git init -q -b main && git config user.email t@example.com && git config user.name T && git config commit.gpgsign false
           printf '.env\\nnode_modules/\\nsecrets/\\n' > .gitignore && echo 'secrets/' > .worktreeinclude
           echo one > a.txt && git add -A && git commit -q -m first
           echo 'KEY=1' > .env && mkdir -p node_modules secrets && echo x > node_modules/x.js && echo k > secrets/key.txt
           """)
    }

    @discardableResult
    private func sh(_ command: String, in dir: URL? = nil) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.currentDirectoryURL = dir ?? repo
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try! p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// A new branch in its own folder, with the ignored files (and what
    /// .worktreeinclude adds), not the ignored folders.
    @Test func aWorktreeIsANewBranchInItsOwnFolderWithTheIgnoredFiles() throws {
        let made = try Worktrees.create(from: repo.path, branch: "fix login", root: root)
        #expect(made.branch == "fix-login")
        #expect(made.path == root.appendingPathComponent("myrepo/fix-login").path)
        #expect(sh("git branch --show-current", in: URL(fileURLWithPath: made.path)) == "fix-login")
        #expect(exists(made.path + "/a.txt"))
        #expect(exists(made.path + "/.env"))                     // an ignored file: copied
        #expect(!exists(made.path + "/node_modules"))            // an ignored folder: not
        #expect(exists(made.path + "/secrets/key.txt"))          // added by .worktreeinclude
        #expect(made.copied == [".env", "secrets/key.txt"])
    }

    @Test func anExistingBranchIsCheckedOutAndABadNameRefused() throws {
        sh("git branch topic")
        let made = try Worktrees.create(from: repo.path, branch: "topic", root: root)
        #expect(sh("git branch --show-current", in: URL(fileURLWithPath: made.path)) == "topic")
        #expect(throws: Worktrees.Failure.self) { try Worktrees.create(from: repo.path, branch: "bad..name", root: root) }
        // A second worktree for the same name gets its own folder.
        sh("git branch topic2")
        let second = try Worktrees.create(from: repo.path, branch: "topic2", root: root)
        #expect(second.path != made.path)
    }

    /// Listed after the main folder; one inside the project's folder (a
    /// build script's checkout) isn't shown.
    @Test func worktreesInsideTheProjectArentShown() throws {
        let made = try Worktrees.create(from: repo.path, branch: "shown", root: root)
        sh("git worktree add -q build/publish/src HEAD")
        let entries = try #require(Worktrees.list(in: repo.path))
        #expect(entries.count == 3)
        #expect(Worktrees.normalize(entries[0].path) == Worktrees.normalize(repo.path))
        #expect(Worktrees.shown(entries).map { Worktrees.normalize($0.path) } == [Worktrees.normalize(made.path)])
    }

    /// Removing says what would be lost, then deletes the folder and branch.
    @Test func removingSaysWhatsLostThenDeletesFolderAndBranch() throws {
        let made = try Worktrees.create(from: repo.path, branch: "work", root: root)
        let wt = URL(fileURLWithPath: made.path)
        sh("echo new > b.txt && git add b.txt && git commit -q -m 'Only here' && echo changed > a.txt", in: wt)
        let r = try #require(Worktrees.removal(of: made.path))
        #expect(r.branch == "work" && r.uncommitted == 1 && r.unsaved == 1)
        #expect(Worktrees.removalMessage(r, running: false) == "1 uncommitted change and 1 commit that isn't merged or pushed will be deleted.")
        try Worktrees.remove(r, root: root)
        #expect(!exists(made.path))
        #expect(sh("git branch --list work").isEmpty)
        #expect(Worktrees.list(in: repo.path)?.count == 1)
        #expect(!exists(root.appendingPathComponent("myrepo").path))  // the empty folder tidied
    }

    @Test func aCleanWorktreesMessageNamesItsBranch() throws {
        let made = try Worktrees.create(from: repo.path, branch: "clean", root: root)
        let r = try #require(Worktrees.removal(of: made.path))
        #expect(r.uncommitted == 0 && r.unsaved == 0)
        #expect(Worktrees.removalMessage(r, running: true)
                == "Its folder and the branch “clean” will be deleted. Programs running in its tabs will be stopped.")
    }

    /// The repository's main branch is never deleted with a worktree.
    @Test func theMainBranchIsNeverDeleted() throws {
        sh("git checkout -q -b other")
        let made = try Worktrees.create(from: repo.path, branch: "main", root: root)
        let r = try #require(Worktrees.removal(of: made.path))
        #expect(r.branch == nil)
        try Worktrees.remove(r, root: root)
        #expect(sh("git branch --list main") == "main")
    }

    // MARK: Syncing

    @Test func syncAddsNewWorktreesAndDropsGoneOnes() {
        let a = UUID(), w1 = UUID(), other = UUID(), w2 = UUID()
        let projects: [(id: UUID, path: String, parent: UUID?)] = [
            (a, "/r/a", nil), (w1, "/wt/a/one", a), (other, "/r/b", nil), (w2, "/wt/b/x", other),
        ]
        let one = Worktrees.Entry(path: "/wt/a/one", branch: "one", prunable: false)
        let two = Worktrees.Entry(path: "/wt/a/two", branch: "two", prunable: false)
        // a's repository now lists one and two; b wasn't scanned (not a repository, or git failed).
        var plan = Worktrees.plan(projects: projects, found: [a: [one, two]])
        #expect(plan.add == [.init(parent: a, path: "/wt/a/two", branch: "two")])
        #expect(plan.drop.isEmpty)
        // one is gone: its project is dropped; b's are left alone.
        plan = Worktrees.plan(projects: projects, found: [a: [two]])
        #expect(plan.drop == [w1])
        // A folder that's already a project (added by hand) isn't added again.
        plan = Worktrees.plan(projects: projects + [(UUID(), "/wt/a/two", nil)], found: [a: [one, two]])
        #expect(plan.add.isEmpty)
    }
}
