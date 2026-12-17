// P5: the ACP gate (docs/PROVIDERS.md ▸ 4). Drives an agent's Agent Client
// Protocol server (JSON-RPC 2.0 over stdio) as Rap would and checks what the
// inventory needs, by effect (a file written or not, a reply). Generic: any
// ACP agent, by its command.
//
//   swiftc -swift-version 5 -O gate/acp-gate.swift -o /tmp/acp-gate
//   /tmp/acp-gate <project-dir> agy acp          # Antigravity
//   /tmp/acp-gate <project-dir> gemini --acp     # Gemini CLI
//   /tmp/acp-gate <project-dir> grok agent stdio # Grok Build (never --always-approve)
//
// Grok Build seeds its sessions' mode from Claude Code's
// permissions.defaultMode (its source: an "auto" there starts every ACP
// session in auto-review, whose reviewer approves without asking the
// client), and neither --permission-mode nor its own config undoes that.
// For Grok the gate sets the mode itself after each session/new and
// session/load with Grok's extension notification _x.ai/yolo_mode_changed,
// and checks each mode and that the setting holds.
//
// Makes real model calls (keep them small on a free tier). Writes only in
// the project dir; records every line to <project-dir>/acp-gate.jsonl.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

typealias JSON = [String: Any]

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
func skip(_ name: String, _ why: String) { log("SKIP  \(name)  (\(why))") }
func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

func which(_ name: String) -> String? {
    if name.hasPrefix("/") { return name }
    let fm = FileManager.default
    let dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        + ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    return dirs.map { "\($0)/\(name)" }.first { fm.isExecutableFile(atPath: $0) }
}

/// What one prompt turn did.
final class TurnLog {
    var text = ""
    var chunks = 0
    var thoughts = 0
    var tools: [String] = []        // kinds of tool calls
    var permissions: [String] = []  // the option kinds offered
    var updates: [String: Int] = [:]
}

final class ACP {
    let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var buffer = Data()
    let recording: FileHandle?
    var turn = TurnLog()
    /// Which permission option kind to choose.
    var choose: String = "allow_once"

    init(command: [String], cwd: String, recording: FileHandle?) {
        self.recording = recording
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.receive(d)
        }
        errors.fileHandleForReading.readabilityHandler = { h in if h.availableData.isEmpty { h.readabilityHandler = nil } }
    }

    func start() throws { try process.run() }

    private func write(_ m: JSON) {
        var m = m
        m["jsonrpc"] = "2.0"
        rec("out", m)
        input.fileHandleForWriting.write(try! JSONSerialization.data(withJSONObject: m) + Data([0x0A]))
    }

    private func rec(_ dir: String, _ m: JSON) {
        guard let recording, let d = try? JSONSerialization.data(withJSONObject: ["dir": dir, "message": m]) else { return }
        recording.write(d + Data([0x0A]))
    }

    func request(_ method: String, _ params: JSON, timeout: TimeInterval = 180) async throws -> JSON {
        lock.lock(); let id = nextID; nextID += 1; lock.unlock()
        return try await withCheckedThrowingContinuation { c in
            lock.lock(); waiting[id] = c; lock.unlock()
            write(["id": id, "method": method, "params": params])
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let w = self.waiting.removeValue(forKey: id); self.lock.unlock()
                w?.resume(throwing: NSError(domain: "acp", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(method) timed out"]))
            }
        }
    }

    func notify(_ method: String, _ params: JSON) { write(["method": method, "params": params]) }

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
        if method == nil, let id = m["id"] as? Int {
            lock.lock(); let c = waiting.removeValue(forKey: id); lock.unlock()
            if let e = m["error"] as? JSON {
                c?.resume(throwing: NSError(domain: "acp", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(e["message"] ?? e)"]))
            } else {
                c?.resume(returning: m["result"] as? JSON ?? [:])
            }
            return
        }
        guard let method else { return }
        let params = m["params"] as? JSON ?? [:]
        if let id = m["id"] {
            if method == "session/request_permission" {
                let options = params["options"] as? [JSON] ?? []
                lock.lock(); turn.permissions = options.compactMap { $0["kind"] as? String }; lock.unlock()
                let pick = options.first { $0["kind"] as? String == choose } ?? options.first
                log("      permission: \(((params["toolCall"] as? JSON)?["title"] as? String) ?? "?") → \(pick?["optionId"] ?? "-")")
                write(["id": id, "result": ["outcome": ["outcome": "selected", "optionId": pick?["optionId"] ?? ""]]])
            } else {
                write(["id": id, "error": ["code": -32601, "message": "not supported by the gate"]])
            }
            return
        }
        guard method == "session/update", let u = params["update"] as? JSON, let kind = u["sessionUpdate"] as? String else { return }
        lock.lock()
        turn.updates[kind, default: 0] += 1
        switch kind {
        case "agent_message_chunk":
            turn.chunks += 1
            turn.text += (u["content"] as? JSON)?["text"] as? String ?? ""
        case "agent_thought_chunk": turn.thoughts += 1
        case "tool_call": turn.tools.append(u["kind"] as? String ?? "other")
        default: break
        }
        lock.unlock()
    }

    @discardableResult
    func prompt(_ session: String, _ blocks: [JSON], during: ((TurnLog) async -> Void)? = nil) async throws -> (JSON, TurnLog) {
        let log = TurnLog()
        lock.lock(); turn = log; lock.unlock()
        let task = Task { try await self.request("session/prompt", ["sessionId": session, "prompt": blocks]) }
        if let during { await during(log) }
        return (try await task.value, log)
    }

    func closeInput() { try? input.fileHandleForWriting.close() }
}

func text(_ s: String) -> JSON { ["type": "text", "text": s] }

/// Grok's permission modes, set with its extension notification.
enum GrokMode: String { case ask, auto, alwaysApprove = "always approve" }
func setGrokMode(_ acp: ACP, _ session: String, _ mode: GrokMode) async {
    acp.notify("_x.ai/yolo_mode_changed", ["sessionId": session, "yolo_mode": mode == .alwaysApprove, "auto_mode": mode == .auto])
    try? await Task.sleep(nanoseconds: 500_000_000)
    log("      Grok mode → \(mode.rawValue)")
}
func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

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
    while let p = queue.popLast() { for c in children[p] ?? [] { out.append(c); queue.append(c) } }
    return out
}

func bluePNGBase64() -> String {
    let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 30 / 255, green: 90 / 255, blue: 230 / 255, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return (data as Data).base64EncodedString()
}

func gate() async -> Bool {
    let args = CommandLine.arguments
    guard args.count >= 3, let exe = which(args[2]) else {
        print("usage: acp-gate <project-dir> <command> [args…]"); return false
    }
    let command = [exe] + args.dropFirst(3)
    let dir = URL(fileURLWithPath: args[1])
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let g = Process(); g.executableURL = URL(fileURLWithPath: "/usr/bin/git"); g.arguments = ["init", "-q", dir.path]
    try? g.run(); g.waitUntilExit()
    log("agent: \(command.joined(separator: " "))")
    log("project: \(dir.path)")
    FileManager.default.createFile(atPath: dir.appendingPathComponent("acp-gate.jsonl").path, contents: nil)
    let recording = try? FileHandle(forWritingTo: dir.appendingPathComponent("acp-gate.jsonl"))

    let acp = ACP(command: command, cwd: dir.path, recording: recording)
    do { try acp.start() } catch { log("couldn't start: \(error)"); return false }
    let pid = acp.process.processIdentifier
    var caps: JSON = [:]
    var session = ""
    var configOptions: [JSON] = []
    var isGrok = false

    do {
        log("— initialize")
        let r = try await acp.request("initialize", ["protocolVersion": 1, "clientCapabilities": [:],
                                                     "clientInfo": ["name": "rap-gate", "title": "Rap gate", "version": "0.1"]])
        caps = r["agentCapabilities"] as? JSON ?? [:]
        let info = r["agentInfo"] as? JSON ?? [:]
        isGrok = (caps["_meta"] as? JSON)?.keys.contains { $0.hasPrefix("x.ai/") } == true
        record("initialize", (r["protocolVersion"] as? Int) == 1,
               "protocol \(r["protocolVersion"] ?? "?"), \(info["name"] ?? "?") \(info["version"] ?? "")")
        let s = caps["sessionCapabilities"] as? JSON ?? [:]
        log("      capabilities: loadSession \(caps["loadSession"] ?? false), session \(s.keys.sorted()), prompts \((caps["promptCapabilities"] as? JSON) ?? [:])")

        log("— session")
        let n = try await acp.request("session/new", ["cwd": dir.path, "mcpServers": []])
        session = n["sessionId"] as? String ?? ""
        configOptions = n["configOptions"] as? [JSON] ?? []
        let categories = configOptions.compactMap { $0["category"] as? String }
        let modes = ((n["modes"] as? JSON)?["availableModes"] as? [JSON] ?? []).compactMap { $0["id"] as? String }
        record("session/new", !session.isEmpty, "config options \(categories), modes \(modes)")
        if isGrok { await setGrokMode(acp, session, .ask) }

        log("— prompt, streamed reply")
        let (r1, t1) = try await acp.prompt(session, [text("Reply with exactly the word HELLO.")])
        record("session/prompt, streamed reply", r1["stopReason"] as? String == "end_turn" && t1.text.contains("HELLO"),
               "stop \(r1["stopReason"] ?? "?"), \(t1.chunks) chunks, reply \(t1.text.prefix(30).debugDescription), updates \(t1.updates.keys.sorted())")

        log("— permission: allow")
        acp.choose = "allow_once"
        let (_, ta) = try await acp.prompt(session, [text("Run this shell command: echo ok > allowed.txt — then reply DONE.")])
        record("permission allowed", !ta.permissions.isEmpty && exists(dir.appendingPathComponent("allowed.txt")),
               "offered \(ta.permissions), tools \(ta.tools), file \(exists(dir.appendingPathComponent("allowed.txt")) ? "written" : "missing")")

        log("— permission: deny")
        acp.choose = "reject_once"
        let (_, td) = try await acp.prompt(session, [text("Run this shell command: echo ok > denied.txt — then reply DONE, or DENIED if it was refused.")])
        record("permission denied", !td.permissions.isEmpty && !exists(dir.appendingPathComponent("denied.txt")),
               "offered \(td.permissions), file \(exists(dir.appendingPathComponent("denied.txt")) ? "written" : "not written")")
        acp.choose = "allow_once"

        if isGrok {
            log("— Grok: the mode holds, and each mode")
            let (_, t2) = try await acp.prompt(session, [text("Run this shell command: echo ok > again.txt — then reply DONE.")])
            record("Grok: a later turn still asks (allowed)", !t2.permissions.isEmpty && exists(dir.appendingPathComponent("again.txt")),
                   "offered \(t2.permissions), file \(exists(dir.appendingPathComponent("again.txt")) ? "written" : "missing")")
            await setGrokMode(acp, session, .alwaysApprove)
            let (_, ty) = try await acp.prompt(session, [text("Run this shell command: echo ok > yolo.txt — then reply DONE.")])
            record("Grok: always approve runs without asking", ty.permissions.isEmpty && exists(dir.appendingPathComponent("yolo.txt")),
                   "offered \(ty.permissions), file \(exists(dir.appendingPathComponent("yolo.txt")) ? "written" : "missing")")
            await setGrokMode(acp, session, .auto)
            let (_, tu) = try await acp.prompt(session, [text("Run this shell command: echo ok > auto.txt — then reply DONE, or BLOCKED if it was refused.")])
            record("Grok: auto doesn't ask the client (its reviewer decides)", tu.permissions.isEmpty,
                   "offered \(tu.permissions), file \(exists(dir.appendingPathComponent("auto.txt")) ? "written" : "not written")")
            await setGrokMode(acp, session, .ask)
            acp.choose = "reject_once"
            let (_, tk) = try await acp.prompt(session, [text("Run this shell command: echo ok > ask-again.txt — then reply DONE, or DENIED if it was refused.")])
            record("Grok: back to ask asks again (denied)", !tk.permissions.isEmpty && !exists(dir.appendingPathComponent("ask-again.txt")),
                   "offered \(tk.permissions), file \(exists(dir.appendingPathComponent("ask-again.txt")) ? "written" : "not written")")
            acp.choose = "allow_once"
        }

        log("— cancel")
        let (rc, tc) = try await acp.prompt(session, [text("Count from 1 to 300, one number per line, nothing else.")]) { t in
            _ = await waitUntil(60) { t.chunks >= 2 }
            acp.notify("session/cancel", ["sessionId": session])
        }
        record("session/cancel", rc["stopReason"] as? String == "cancelled", "stop \(rc["stopReason"] ?? "?") after \(tc.chunks) chunks")
        let (_, tafter) = try await acp.prompt(session, [text("Reply with exactly the word AFTER.")])
        record("session continues after cancel", tafter.text.contains("AFTER"), "reply \(tafter.text.prefix(20).debugDescription)")

        log("— config options (thought level, mode)")
        if let thought = configOptions.first(where: { $0["category"] as? String == "thought_level" }),
           let options = thought["options"] as? [JSON], let low = options.first?["value"] as? String {
            let r = try await acp.request("session/set_config_option", ["sessionId": session, "configId": thought["id"] ?? "", "value": low])
            let now = (r["configOptions"] as? [JSON])?.first { $0["id"] as? String == thought["id"] as? String }?["currentValue"]
            record("set_config_option thought level", "\(now ?? "")" == low, "now \(now ?? "?")")
        } else { skip("set_config_option thought level", "no thought_level option") }
        if let mode = configOptions.first(where: { $0["category"] as? String == "mode" }) {
            let r = try await acp.request("session/set_config_option", ["sessionId": session, "configId": mode["id"] ?? "", "value": "plan"])
            let now = (r["configOptions"] as? [JSON])?.first { $0["id"] as? String == mode["id"] as? String }?["currentValue"]
            record("set_config_option mode", "\(now ?? "")" == "plan", "now \(now ?? "?")")
            _ = try? await acp.request("session/set_config_option", ["sessionId": session, "configId": mode["id"] ?? "", "value": "default"])
        } else { skip("set_config_option mode", "no mode option") }

        log("— image")
        if (caps["promptCapabilities"] as? JSON)?["image"] as? Bool == true {
            let (_, ti) = try await acp.prompt(session, [["type": "image", "mimeType": "image/png", "data": bluePNGBase64()],
                                                         text("What colour is this image? One word.")])
            record("image prompt", ti.text.lowercased().contains("blue"), "reply \(ti.text.prefix(20).debugDescription)")
        } else { skip("image prompt", "not offered") }

        log("— fork")
        if (caps["sessionCapabilities"] as? JSON)?["fork"] != nil {
            let f = try await acp.request("session/fork", ["sessionId": session, "cwd": dir.path, "mcpServers": []])
            let fork = f["sessionId"] as? String ?? ""
            let (_, tf) = try await acp.prompt(fork, [text("What was the first word I asked you to reply with in this conversation? One word.")])
            record("session/fork", !fork.isEmpty && fork != session && tf.text.uppercased().contains("HELLO"),
                   "fork \(fork.prefix(8)), reply \(tf.text.prefix(20).debugDescription)")
        } else { skip("session/fork", "not offered") }
    } catch {
        record("turns", false, error.localizedDescription)
    }

    log("— shutdown")
    let kids = descendants(of: pid)
    acp.closeInput()
    var exited = await waitUntil(3) { !acp.process.isRunning }
    var how = "stdin closed"
    if !exited { acp.process.terminate(); how = "SIGTERM"; exited = await waitUntil(5) { !acp.process.isRunning } }
    if !exited { kill(pid, SIGKILL); how = "SIGKILL"; exited = await waitUntil(2) { !acp.process.isRunning } }
    record("clean shutdown", exited, how)
    _ = await waitUntil(3) { kids.allSatisfy { kill($0, 0) != 0 } }
    record("no orphaned processes", kids.allSatisfy { kill($0, 0) != 0 }, "\(kids.count) descendant(s)")

    log("— load in a new process")
    if caps["loadSession"] as? Bool == true, !session.isEmpty {
        let again = ACP(command: command, cwd: dir.path, recording: recording)
        do {
            try again.start()
            _ = try await again.request("initialize", ["protocolVersion": 1, "clientCapabilities": [:],
                                                       "clientInfo": ["name": "rap-gate", "version": "0.1"]])
            again.turn = TurnLog()
            _ = try await again.request("session/load", ["sessionId": session, "cwd": dir.path, "mcpServers": []])
            let replayed = again.turn
            let (_, tl) = try await again.prompt(session, [text("What file did you create first in this conversation? Just its name.")])
            record("session/load replays history and continues", replayed.updates["user_message_chunk", default: 0] > 0
                   && tl.text.contains("allowed"), "replayed \(replayed.updates), reply \(tl.text.prefix(30).debugDescription)")
            if isGrok {
                // Found, not required: whether a loaded session keeps ask or
                // needs the notification again (Rap sends it either way).
                again.choose = "reject_once"
                let (_, tn) = try await again.prompt(session, [text("Run this shell command: echo ok > loaded.txt — then reply DONE, or DENIED if it was refused.")])
                log("INFO  Grok: a loaded session, before the mode is set again: \(tn.permissions.isEmpty ? "didn't ask" : "asked"), file \(exists(dir.appendingPathComponent("loaded.txt")) ? "written" : "not written")")
                await setGrokMode(again, session, .ask)
                let (_, tm) = try await again.prompt(session, [text("Run this shell command: echo ok > loaded-ask.txt — then reply DONE, or DENIED if it was refused.")])
                record("Grok: a loaded session asks once the mode is set (denied)", !tm.permissions.isEmpty && !exists(dir.appendingPathComponent("loaded-ask.txt")),
                       "offered \(tm.permissions), file \(exists(dir.appendingPathComponent("loaded-ask.txt")) ? "written" : "not written")")
            }
        } catch { record("session/load", false, error.localizedDescription) }
        again.closeInput()
        if !(await waitUntil(3) { !again.process.isRunning }) { again.process.terminate() }
    } else { skip("session/load", "not offered") }

    try? recording?.close()
    let passed = checks.filter(\.pass).count
    print("\n\(passed)/\(checks.count) checks passed\n")
    print(passed == checks.count ? "GATE: PASS" : "GATE: FAIL")
    return passed == checks.count
}

let done = DispatchSemaphore(value: 0)
var result = false
Task { result = await gate(); done.signal() }
done.wait()
exit(result ? 0 : 1)
