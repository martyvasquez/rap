import Foundation
import Testing

/// Phase 3's measurements (docs/PERFORMANCE.md): run with RAP_PERF=1.
/// They print `PERF` lines rather than assert, so they can be rerun to
/// compare. The agent ones drive real processes through Rap's own
/// transport, session and conversation (a stand-in `claude`,
/// Fixtures/fake-claude.py); SwiftUI's drawing isn't in them.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RAP_PERF"] == "1"), .serialized)
struct PerformanceTests {
    static let fake = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake-claude.py").path

    // MARK: Instruments

    /// How late a 5 ms timer on the main thread fires: the main thread's
    /// stalls, as a user would feel them.
    final class StallMeter {
        private var timer: DispatchSourceTimer?
        private var last = DispatchTime.now().uptimeNanoseconds
        private(set) var lateness: [Double] = []   // ms, per tick
        private var started = Date()

        func start() {
            started = Date()
            last = DispatchTime.now().uptimeNanoseconds
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(5), leeway: .nanoseconds(0))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                self.lateness.append(max(0, Double(now - self.last) / 1e6 - 5))
                self.last = now
            }
            t.resume()
            timer = t
        }

        func stop() -> String {
            timer?.cancel()
            let sorted = lateness.sorted()
            func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
            let elapsed = Date().timeIntervalSince(started)
            let busy = lateness.reduce(0, +) / 1000 / max(elapsed, 0.001) * 100
            return String(format: "max stall %.0f ms, p99 %.1f ms, p95 %.1f ms, main thread busy ~%.0f%% of %.1f s",
                          sorted.last ?? 0, pct(0.99), pct(0.95), busy, elapsed)
        }
    }

    /// The process's memory footprint (what Activity Monitor shows), in MB.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// CPU time used by finished child processes (git), in seconds.
    nonisolated static func childCPU() -> Double {
        var u = rusage()
        getrusage(RUSAGE_CHILDREN, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    private func until(_ seconds: Double, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    private func report(_ line: String) { print("PERF \(line)") }

    // MARK: Agents

    private func conversations(_ n: Int, _ settings: [String: String]) -> [Conversation] {
        var env = ProcessInfo.processInfo.environment
        env.merge(settings) { _, new in new }
        return (0..<n).map { _ in
            Conversation(cwd: NSTemporaryDirectory(), makeSession: { cwd, launch in
                ClaudeCodeSession(claude: Self.fake, cwd: cwd, launch: launch, environment: env)
            })
        }
    }

    /// Posts one prompt to each and waits for every reply to end.
    private func streamOnce(_ convs: [Conversation], timeout: Double = 120) async -> Bool {
        let before = convs.map { c in c.items.filter { $0.kind == .assistant }.count }
        for c in convs { c.post("go") }
        await until(1) { convs.allSatisfy { $0.phase == .working } }
        await until(timeout) {
            zip(convs, before).allSatisfy { c, n in c.phase == .idle && c.items.filter { $0.kind == .assistant }.count > n }
        }
        return convs.allSatisfy { $0.phase == .idle }
    }

    private func stop(_ convs: [Conversation]) async {
        for c in convs { c.session?.prepareToQuit() }
        await until(3) { convs.allSatisfy { $0.session?.isRunning != true } }
    }

    /// Replies streamed as fast as the agent can write them: the worst case.
    @Test func agentsStreamingFlatOut() async {
        for n in [1, 4, 8] {
            let convs = conversations(n, ["FAKE_DELTAS": "3000", "FAKE_DELTA_SIZE": "16"])
            for c in convs { c.startIfNeeded() }
            await until(10) { convs.allSatisfy { $0.phase == .idle } }
            let meter = StallMeter()
            meter.start()
            let ok = await streamOnce(convs)
            report("agents flat out: \(n) × 3000 deltas: \(ok ? "" : "TIMED OUT, ")\(meter.stop())")
            await stop(convs)
        }
    }

    /// At a model's pace (100 deltas a second each, ~10 s).
    @Test func agentsStreamingAtAModelsPace() async {
        for n in [4, 8] {
            let convs = conversations(n, ["FAKE_DELTAS": "1000", "FAKE_DELTA_SIZE": "16", "FAKE_RATE": "100"])
            for c in convs { c.startIfNeeded() }
            await until(10) { convs.allSatisfy { $0.phase == .idle } }
            let meter = StallMeter()
            meter.start()
            let ok = await streamOnce(convs)
            report("agents at 100 deltas/s: \(n) at once: \(ok ? "" : "TIMED OUT, ")\(meter.stop())")
            await stop(convs)
        }
    }

    /// One very large message (a tool reading a big file): parsed on the
    /// main thread, all at once.
    @Test func aHugeToolResult() async {
        for mb in [1, 5, 20] {
            let convs = conversations(1, ["FAKE_DELTAS": "10", "FAKE_TOOL_BYTES": "\(mb << 20)"])
            convs[0].startIfNeeded()
            await until(10) { convs[0].phase == .idle }
            let meter = StallMeter()
            meter.start()
            let ok = await streamOnce(convs)
            report("a \(mb) MB tool result: \(ok ? "" : "TIMED OUT, ")\(meter.stop())")
            await stop(convs)
        }
    }

    /// A long conversation's memory: 150 turns, each reply 32 KB of text.
    @Test func aLongConversationsMemory() async {
        let convs = conversations(1, ["FAKE_DELTAS": "2000", "FAKE_DELTA_SIZE": "16"])
        let c = convs[0]
        c.startIfNeeded()
        await until(10) { c.phase == .idle }
        let start = Self.footprintMB()
        var marks: [String] = []
        for turn in 1...150 {
            _ = await streamOnce(convs)
            if [10, 50, 100, 150].contains(turn) { marks.append(String(format: "%d turns +%.0f MB", turn, Self.footprintMB() - start)) }
        }
        let text = c.items.reduce(0) { $0 + $1.text.utf8.count }
        report(String(format: "long conversation: %d items, %.1f MB of text; footprint %@ (from %.0f MB)",
                      c.items.count, Double(text) / 1_048_576, marks.joined(separator: ", "), start))
        await stop(convs)
    }

    // MARK: Git

    @discardableResult
    private func sh(_ command: String, in dir: URL) -> String {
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

    /// The test runner's environment without what Xcode injects into it
    /// (DYLD_*): children started with it load the injected libraries,
    /// which made every git call ~90 ms here and ~6 ms in the app.
    static var cleanEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("__XPC_DYLD") && !$0.key.hasPrefix("XCTest")
                && !$0.key.hasPrefix("__XCODE") && $0.key != "NSUnbufferedIO"
        }
    }

    /// One git command with a given executable, as `GitChanges.git` runs it.
    nonisolated private static func runGit(_ executable: String, _ args: [String], in dir: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["-c", "core.quotepath=off"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.environment = GitChanges.environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try? p.run()
        _ = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
    }

    /// One refresh as the poll does it, averaged, and each git command's
    /// share of it; and what that comes to in an hour of polling every 4 s.
    /// Off the main thread, as Rap's reads are (`Process.waitUntilExit`
    /// on the main thread made every call ~85 ms here).
    private func measureGit(_ name: String, at dir: String) async {
        let clean = Self.cleanEnvironment
        GitChanges.shellEnvironment.withLock { $0 = clean }
        let lines = await Task.detached { Self.measureGitOffMain(name, at: dir) }.value
        for line in lines { report(line) }
    }

    nonisolated private static func measureGitOffMain(_ name: String, at dir: String) -> [String] {
        var out: [String] = []
        _ = GitChanges.read(folder: dir)  // warm caches
        let runs = 10
        let cpu0 = childCPU(), t0 = Date()
        var files = 0
        for _ in 0..<runs { files = GitChanges.read(folder: dir).files.count }
        let wall = Date().timeIntervalSince(t0) / Double(runs), cpu = (childCPU() - cpu0) / Double(runs)
        out.append(String(format: "git %@: a refresh takes %.0f ms, %.0f ms of CPU (%d changed files listed); polling every 4 s for an hour: %.0f s of CPU",
                          name, wall * 1000, cpu * 1000, files, cpu * 900))
        let commands: [[String]] = [
            ["rev-parse", "--show-toplevel"],
            ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"],
            ["rev-parse", "--verify", "--quiet", "HEAD"],
            ["diff", "HEAD", "--numstat", "-z", "-M"],
            ["symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD"],
            ["remote"],
            ["rev-list", "--count", "HEAD", "--not", "--remotes"],
        ]
        let real = GitChanges.gitURL.path
        for (label, executable) in [("/usr/bin/git", "/usr/bin/git"), ("the real git", real)] {
            var parts: [String] = []
            var total = (0.0, 0.0)
            for args in commands {
                let c0 = childCPU(), w0 = Date()
                for _ in 0..<runs { runGit(executable, args, in: dir) }
                let w = Date().timeIntervalSince(w0) / Double(runs) * 1000, c = (childCPU() - c0) / Double(runs) * 1000
                total = (total.0 + w, total.1 + c)
                parts.append(String(format: "%@ %.1f/%.1f", args[0] == "rev-parse" ? "rev-parse" : args.prefix(2).joined(separator: " "), w, c))
            }
            out.append(String(format: "git %@: with %@, per command, wall/CPU ms: %@; the 7 together %.0f/%.0f ms",
                              name, label, parts.joined(separator: ", "), total.0, total.1))
        }
        return out
    }

    @Test func gitRefreshCost() async throws {
        // This repository (about 150 files).
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        await measureGit("this repository", at: here.path)

        // A large one: 50,000 files in 500 folders, with a remote, 100
        // files changed and 50 new ones.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-perf-git-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        sh("""
           python3 -c "
           import os
           for d in range(500):
               os.makedirs(f'src/d{d:03}', exist_ok=True)
               for f in range(100):
                   open(f'src/d{d:03}/f{f:03}.txt', 'w').write(f'line {d} {f}\\\\n' * 20)
           "
           git init -q -b main && git config user.email t@example.com && git config user.name T && git config commit.gpgsign false
           git add -A && git commit -q -m first
           git clone -q --bare . ../\(dir.lastPathComponent)-remote.git && git remote add origin ../\(dir.lastPathComponent)-remote.git
           git fetch -q origin && git branch -q -u origin/main && git remote set-head origin main
           """, in: dir)
        sh("for i in $(seq 0 99); do echo changed >> src/d$(printf %03d $i)/f000.txt; done; for i in $(seq 0 49); do echo new > src/d000/new$i.txt; done", in: dir)
        await measureGit("50,000 files", at: dir.path)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent().appendingPathComponent("\(dir.lastPathComponent)-remote.git"))
    }
}
