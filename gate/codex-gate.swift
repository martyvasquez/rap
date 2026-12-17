// P2: the Codex gate (docs/PROVIDERS.md, docs/CODEX.md ▸ C0).
//
// Drives the installed `codex app-server` (JSON-RPC over stdio) directly,
// as Rap would, and checks what the provider inventory needs. Each check
// tests the effect (a file written or not, a reply), not only the response.
//
//   swiftc -swift-version 5 -O gate/codex-gate.swift -o /tmp/codex-gate && /tmp/codex-gate [project-dir]
//
// Makes real model calls on the cheapest model the account lists. Writes
// only inside the project dir (a new temp dir by default). Every line sent
// and received is recorded to <project-dir>/codex-gate.jsonl (account
// details left out), for replay tests.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

typealias JSON = [String: Any]

// MARK: - Output

let t0 = Date()
func log(_ s: String) {
    print(String(format: "%7.0fms  ", Date().timeIntervalSince(t0) * 1000) + s)
    fflush(stdout)
}

struct Check { let name: String; let pass: Bool; let detail: String }
var checks: [Check] = []
func record(_ name: String, _ pass: Bool, _ detail: String = "") {
    checks.append(Check(name: name, pass: pass, detail: detail))
    log("\(pass ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  (\(detail))")")
}

func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

func findCodex() -> String? {
    let fm = FileManager.default
    let known = ["\(NSHomeDirectory())/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
    if let hit = known.first(where: { fm.isExecutableFile(atPath: $0) }) { return hit }
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    return path.split(separator: ":").map { "\($0)/codex" }.first { fm.isExecutableFile(atPath: $0) }
}

// MARK: - The JSON-RPC client: one `codex app-server` process

enum Decision: String { case accept, decline }

/// What happened in one turn.
final class TurnLog {
    var id: String?
    var completed: JSON?
    var text = ""
    var deltas = 0
    var approvals: [String] = []   // the server request methods
    var items: [String] = []       // item types started
}

final class Codex {
    let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var buffer = Data()
    private(set) var stderr = ""
    let recording: FileHandle?

    /// The turn being watched, and what to answer approvals with.
    var turn = TurnLog()
    var decide: (String, JSON) -> Decision = { _, _ in .accept }
    var notificationsSeen: Set<String> = []

    init(codex: String, cwd: String, recording: FileHandle?) {
        self.recording = recording
        process.executableURL = URL(fileURLWithPath: codex)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.receive(d)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.lock.lock(); self?.stderr += String(decoding: d, as: UTF8.self); self?.lock.unlock()
        }
    }

    func start() throws { try process.run() }

    private func write(_ m: JSON) {
        let data = try! JSONSerialization.data(withJSONObject: m)
        rec("out", m)
        input.fileHandleForWriting.write(data + Data([0x0A]))
    }

    private func rec(_ dir: String, _ m: JSON) {
        guard let recording else { return }
        // Account details stay out of the recording.
        if let method = m["method"] as? String, method.hasPrefix("account/") { return }
        if let r = m["result"] as? JSON, r["account"] != nil { return }
        let line: JSON = ["dir": dir, "message": m]
        if let d = try? JSONSerialization.data(withJSONObject: line) { recording.write(d + Data([0x0A])) }
    }

    func request(_ method: String, _ params: JSON = [:], timeout: TimeInterval = 60) async throws -> JSON {
        lock.lock(); let id = nextID; nextID += 1; lock.unlock()
        return try await withCheckedThrowingContinuation { c in
            lock.lock(); waiting[id] = c; lock.unlock()
            write(["id": id, "method": method, "params": params])
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let w = self.waiting.removeValue(forKey: id); self.lock.unlock()
                w?.resume(throwing: NSError(domain: "codex", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(method) timed out"]))
            }
        }
    }

    func notify(_ method: String, _ params: JSON = [:]) { write(["method": method, "params": params]) }

    private func receive(_ d: Data) {
        lock.lock()
        buffer.append(d)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer[buffer.startIndex..<nl])
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        lock.unlock()
        for line in lines where !line.isEmpty {
            guard let m = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            rec("in", m)
            handle(m)
        }
    }

    private func handle(_ m: JSON) {
        let method = m["method"] as? String
        if let id = m["id"] as? Int, method == nil {
            lock.lock(); let c = waiting.removeValue(forKey: id); lock.unlock()
            if let error = m["error"] as? JSON {
                c?.resume(throwing: NSError(domain: "codex", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(error["message"] ?? error)"]))
            } else {
                c?.resume(returning: m["result"] as? JSON ?? [:])
            }
            return
        }
        guard let method else { return }
        let params = m["params"] as? JSON ?? [:]
        if let id = m["id"] {
            // A request from the server: approvals.
            lock.lock(); turn.approvals.append(method); lock.unlock()
            let decision = decide(method, params)
            log("      \(method) → \(decision.rawValue)  \((params["command"] as? String) ?? "")")
            write(["id": id, "result": ["decision": decision.rawValue]])
            return
        }
        lock.lock()
        notificationsSeen.insert(method)
        switch method {
        case "turn/started":
            turn.id = (params["turn"] as? JSON)?["id"] as? String ?? turn.id
        case "item/agentMessage/delta":
            turn.deltas += 1
            turn.text += params["delta"] as? String ?? ""
        case "item/started":
            if let t = (params["item"] as? JSON)?["type"] as? String { turn.items.append(t) }
        case "turn/completed":
            turn.completed = params["turn"] as? JSON ?? params
        default: break
        }
        lock.unlock()
    }

    /// Starts a turn and waits for it to complete.
    @discardableResult
    func runTurn(thread: String, _ input: [JSON], extra: JSON = [:], timeout: TimeInterval = 180,
                 during: ((TurnLog) async -> Void)? = nil) async throws -> TurnLog {
        let log = TurnLog()
        lock.lock(); turn = log; lock.unlock()
        var params: JSON = ["threadId": thread, "input": input]
        for (k, v) in extra { params[k] = v }
        let r = try await request("turn/start", params)
        if let id = (r["turn"] as? JSON)?["id"] as? String { lock.lock(); log.id = log.id ?? id; lock.unlock() }
        if let during { await during(log) }
        _ = await waitUntil(timeout) { self.lock.lock(); defer { self.lock.unlock() }; return log.completed != nil }
        return log
    }

    func closeInput() { try? input.fileHandleForWriting.close() }
}

func text(_ s: String) -> JSON { ["type": "text", "text": s] }
func status(_ t: TurnLog) -> String { t.completed?["status"] as? String ?? "none" }

// MARK: - Helpers

func descendants(of root: Int32) -> [Int32] {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-A", "-o", "pid=,ppid="]
    let pipe = Pipe()
    ps.standardOutput = pipe
    try? ps.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    ps.waitUntilExit()
    var children: [Int32: [Int32]] = [:]
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let f = line.split(separator: " ").compactMap { Int32($0) }
        if f.count == 2 { children[f[1], default: []].append(f[0]) }
    }
    var out: [Int32] = [], queue = [root]
    while let p = queue.popLast() {
        for c in children[p] ?? [] { out.append(c); queue.append(c) }
    }
    return out
}

func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

func bluePNG(at url: URL) {
    let w = 64, h = 64
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 30 / 255, green: 90 / 255, blue: 230 / 255, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

/// Processes whose command line mentions an app-server daemon.
func daemons() -> [String] {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-A", "-o", "pid=,command="]
    let pipe = Pipe()
    ps.standardOutput = pipe
    try? ps.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    ps.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        .filter { $0.contains("codex") && $0.contains("app-server") && $0.contains("daemon") }
}

// MARK: - The gate

func gate() async -> Bool {
    guard let path = findCodex() else { log("codex not found"); return false }
    let versionOut = Pipe()
    let v = Process()
    v.executableURL = URL(fileURLWithPath: path)
    v.arguments = ["--version"]
    v.standardOutput = versionOut
    try? v.run(); v.waitUntilExit()
    let version = String(decoding: versionOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    log("codex: \(path) (\(version))")

    let dir: URL
    if CommandLine.arguments.count > 1 {
        dir = URL(fileURLWithPath: CommandLine.arguments[1])
    } else {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-gate-\(UUID().uuidString.prefix(8))")
    }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // A git repo, so the workspace is a project Codex trusts like any other.
    let g = Process(); g.executableURL = URL(fileURLWithPath: "/usr/bin/git"); g.arguments = ["init", "-q", dir.path]
    try? g.run(); g.waitUntilExit()
    log("project: \(dir.path)")
    FileManager.default.createFile(atPath: dir.appendingPathComponent("codex-gate.jsonl").path, contents: nil)
    let recording = try? FileHandle(forWritingTo: dir.appendingPathComponent("codex-gate.jsonl"))
    let daemonsBefore = Set(daemons())

    let codex = Codex(codex: path, cwd: dir.path, recording: recording)
    do { try codex.start() } catch { log("couldn't start: \(error)"); return false }
    let pid = codex.process.processIdentifier

    // Handshake, account, models
    log("— handshake")
    var model = ""
    var otherModel: String?
    var efforts: [String] = []
    do {
        let start = Date()
        let r = try await codex.request("initialize", ["clientInfo": ["name": "rap-gate", "title": "Rap gate", "version": "0.1"]])
        codex.notify("initialized")
        record("initialize", true, "\(Int(Date().timeIntervalSince(start) * 1000)) ms, \(r["userAgent"] as? String ?? "no userAgent")")
        let account = try await codex.request("account/read", ["refreshToken": false])
        let signedIn = account["account"] != nil && !(account["account"] is NSNull)
        let kind = (account["account"] as? JSON)?["type"] as? String ?? "none"
        record("account/read: signed in", signedIn, "account type \(kind), requiresOpenaiAuth \(account["requiresOpenaiAuth"] ?? "?")")
        let models = try await codex.request("model/list", [:])
        let list = models["data"] as? [JSON] ?? []
        let ids = list.compactMap { $0["id"] as? String ?? $0["model"] as? String }
        // The cheapest: a "mini", else the last listed; another for the switch.
        model = ids.first { $0.contains("mini") } ?? ids.last ?? ""
        otherModel = ids.first { $0 != model }
        if let m = list.first(where: { ($0["id"] as? String ?? $0["model"] as? String) == model }) {
            efforts = (m["supportedReasoningEfforts"] as? [JSON] ?? []).compactMap { $0["reasoningEffort"] as? String }
        }
        record("model/list", !ids.isEmpty, "\(ids.count) models; using \(model), efforts \(efforts)")
    } catch {
        record("handshake", false, error.localizedDescription)
        return finish(codex, version)
    }

    // A thread that asks before anything that isn't a plain read.
    log("— thread")
    var thread = ""
    do {
        let r = try await codex.request("thread/start", ["cwd": dir.path, "model": model,
                                                         "approvalPolicy": "untrusted", "sandbox": "read-only"])
        thread = (r["thread"] as? JSON)?["id"] as? String ?? ""
        record("thread/start", !thread.isEmpty, "thread \(thread)")
    } catch {
        record("thread/start", false, error.localizedDescription)
        return finish(codex, version)
    }

    var firstTurn: String?
    do {
        log("— prompt, streamed reply")
        let t = try await codex.runTurn(thread: thread, [text("Reply with exactly the word HELLO and nothing else.")])
        firstTurn = t.id
        record("turn/start, streamed reply", status(t) == "completed" && t.text.contains("HELLO"),
               "status \(status(t)), \(t.deltas) deltas, reply \(t.text.prefix(40).debugDescription)")

        log("— command approval: accept")
        codex.decide = { _, _ in .accept }
        let a = try await codex.runTurn(thread: thread, [text("Run this shell command exactly: touch allowed.txt — then reply DONE.")])
        record("command approval, accepted", a.approvals.contains("item/commandExecution/requestApproval") && exists(dir.appendingPathComponent("allowed.txt")),
               "asked \(a.approvals), file \(exists(dir.appendingPathComponent("allowed.txt")) ? "written" : "missing")")

        log("— command approval: decline")
        codex.decide = { _, _ in .decline }
        let d = try await codex.runTurn(thread: thread, [text("Run this shell command exactly: touch declined.txt — then reply DONE, or DENIED if it was refused.")])
        record("command approval, declined", d.approvals.contains("item/commandExecution/requestApproval") && !exists(dir.appendingPathComponent("declined.txt")),
               "asked \(d.approvals), file \(exists(dir.appendingPathComponent("declined.txt")) ? "written" : "not written"), reply \(d.text.prefix(30).debugDescription)")

        log("— file change approval: accept")
        codex.decide = { _, _ in .accept }
        let fa = try await codex.runTurn(thread: thread, [text("Without running shell commands, use your file editing tool (apply_patch) to create a file named patched.txt containing the word toasted. Then reply DONE.")])
        let patched = (try? String(contentsOf: dir.appendingPathComponent("patched.txt"), encoding: .utf8)) ?? ""
        record("file change approval, accepted", fa.approvals.contains("item/fileChange/requestApproval") && patched.contains("toasted"),
               "asked \(fa.approvals), items \(Array(Set(fa.items)).sorted()), file \(patched.isEmpty ? "missing" : "written")")

        log("— file change approval: decline")
        codex.decide = { _, _ in .decline }
        let fd = try await codex.runTurn(thread: thread, [text("Without running shell commands, use your file editing tool (apply_patch) to create a file named refused.txt containing the word nope. Then reply DONE, or DENIED if it was refused.")])
        record("file change approval, declined", fd.approvals.contains("item/fileChange/requestApproval") && !exists(dir.appendingPathComponent("refused.txt")),
               "asked \(fd.approvals), file \(exists(dir.appendingPathComponent("refused.txt")) ? "written" : "not written")")
        codex.decide = { _, _ in .accept }

        log("— interrupt")
        let i = try await codex.runTurn(thread: thread, [text("Count from 1 to 400, one number per line, with no other text.")]) { t in
            _ = await waitUntil(60) { t.deltas >= 5 }
            if let id = t.id { _ = try? await codex.request("turn/interrupt", ["threadId": thread, "turnId": id]) }
        }
        record("turn/interrupt", status(i) == "interrupted", "status \(status(i)) after \(i.deltas) deltas")
        let after = try await codex.runTurn(thread: thread, [text("Reply with exactly the word AFTER.")])
        record("thread continues after interrupt", after.text.contains("AFTER"), "reply \(after.text.prefix(20).debugDescription)")

        log("— steer")
        var steered: JSON?
        let s = try await codex.runTurn(thread: thread, [text("Count slowly from 1 to 300, one number per line, nothing else.")]) { t in
            _ = await waitUntil(60) { t.deltas >= 5 }
            if let id = t.id {
                steered = try? await codex.request("turn/steer", ["threadId": thread, "expectedTurnId": id,
                                                                   "input": [text("Stop counting now. Reply with only the word STEERED.")]])
            }
        }
        record("turn/steer", steered != nil && s.text.contains("STEERED"),
               "accepted \(steered != nil), status \(status(s)), ends \(s.text.suffix(20).debugDescription)")

        log("— model and effort on turn/start")
        if let other = otherModel {
            var extra: JSON = ["model": other]
            if let low = efforts.first { extra["effort"] = low }
            let m = try await codex.runTurn(thread: thread, [text("Reply with exactly the word SWITCHED.")], extra: extra)
            record("model and effort change", status(m) == "completed" && m.text.contains("SWITCHED"),
                   "model \(other), effort \(extra["effort"] ?? "default"), status \(status(m))")
            // Back to the cheap model for the rest.
            _ = try await codex.runTurn(thread: thread, [text("Reply with exactly OK.")], extra: ["model": model])
        } else {
            record("model and effort change", false, "only one model listed")
        }

        log("— image")
        let png = dir.appendingPathComponent("blue.png")
        bluePNG(at: png)
        let img = try await codex.runTurn(thread: thread, [["type": "localImage", "path": png.path],
                                                            text("What colour is this image? One word.")])
        record("image prompt (localImage)", img.text.lowercased().contains("blue"), "reply \(img.text.prefix(20).debugDescription)")

        log("— read and fork")
        let read = try await codex.request("thread/read", ["threadId": thread, "includeTurns": true])
        let turns = (read["thread"] as? JSON)?["turns"] as? [JSON] ?? []
        record("thread/read", turns.count >= 8, "\(turns.count) turns")
        if let first = firstTurn {
            let f = try await codex.request("thread/fork", ["threadId": thread, "lastTurnId": first])
            let forkID = (f["thread"] as? JSON)?["id"] as? String ?? ""
            let ft = try await codex.runTurn(thread: forkID, [text("How many messages have I sent you before this one? Reply with just the number.")])
            record("thread/fork at the end of the first turn", !forkID.isEmpty && forkID != thread && ft.text.contains("1"),
                   "fork \(forkID), reply \(ft.text.prefix(20).debugDescription) (expected 1)")
        }
    } catch {
        record("turns", false, error.localizedDescription)
    }

    // Shutdown: close stdin, then signals if needed.
    log("— shutdown")
    let kids = descendants(of: pid)
    codex.closeInput()
    var exited = await waitUntil(3) { !codex.process.isRunning }
    var how = "stdin closed"
    if !exited { codex.process.terminate(); how = "SIGTERM"; exited = await waitUntil(5) { !codex.process.isRunning } }
    if !exited { kill(pid, SIGKILL); how = "SIGKILL"; exited = await waitUntil(2) { !codex.process.isRunning } }
    record("clean shutdown", exited, "\(how), status \(codex.process.isRunning ? -1 : codex.process.terminationStatus)")
    _ = await waitUntil(3) { kids.allSatisfy { !alive($0) } }
    record("no orphaned processes", kids.allSatisfy { !alive($0) }, "\(kids.count) descendant(s)")
    let newDaemons = Set(daemons()).subtracting(daemonsBefore)
    record("no app-server daemon left running", newDaemons.isEmpty, newDaemons.isEmpty ? "" : newDaemons.joined(separator: "; "))

    // Resume in a new process.
    log("— resume in a new process")
    let again = Codex(codex: path, cwd: dir.path, recording: recording)
    do {
        try again.start()
        _ = try await again.request("initialize", ["clientInfo": ["name": "rap-gate", "version": "0.1"]])
        again.notify("initialized")
        _ = try await again.request("thread/resume", ["threadId": thread, "model": model])
        let t = try await again.runTurn(thread: thread, [text("What word did you write into patched.txt? One word.")])
        record("thread/resume by id", t.text.lowercased().contains("toasted"), "reply \(t.text.prefix(20).debugDescription)")
    } catch {
        record("thread/resume by id", false, error.localizedDescription)
    }
    again.closeInput()
    if !(await waitUntil(3) { !again.process.isRunning }) { again.process.terminate() }
    _ = await waitUntil(5) { !again.process.isRunning }
    log("notifications seen: \(codex.notificationsSeen.sorted().joined(separator: ", "))")
    try? recording?.close()
    return finish(nil, version)
}

func finish(_ codex: Codex?, _ version: String) -> Bool {
    if let codex, codex.process.isRunning { codex.process.terminate() }
    let passed = checks.filter(\.pass).count
    print("\n\(passed)/\(checks.count) checks passed (\(version))\n")
    print(passed == checks.count ? "GATE: PASS" : "GATE: FAIL")
    return passed == checks.count
}

let done = DispatchSemaphore(value: 0)
var result = false
Task {
    result = await gate()
    done.signal()
}
done.wait()
exit(result ? 0 : 1)
