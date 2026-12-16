import Foundation
import Testing

/// Git status, commit and diffs, against throwaway repositories.
@MainActor
@Suite struct GitTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("claudia-git-\(UUID().uuidString.prefix(8))")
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
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("claudia-plain-\(UUID().uuidString.prefix(8))")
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

/// The commit message drafter against the installed `claude` (CLAUDIA_LIVE=1).
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CLAUDIA_LIVE"] == "1"))
struct LiveCommitDraftTests {
    @Test func draftsOneCleanLine() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("claudia-draft-\(UUID().uuidString.prefix(8))")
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
