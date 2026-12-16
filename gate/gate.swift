// Milestone 0: the no-Node gate.
//
// Drives the installed `claude` directly over stream-json, with no Node and no
// Agent SDK, and checks every feature milestone 2 needs. Each check tests the
// effect (a file written, a reply), not only that `claude` answered "success".
//
//   swiftc -swift-version 5 -O gate/gate.swift -o /tmp/gate && /tmp/gate [project-dir]
//
// Makes real model calls on Haiku (a few cents). Writes only inside the
// project dir (a new temp dir by default); `claude` keeps its transcripts in
// ~/.claude/projects as usual.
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

// MARK: - Finding claude (a GUI app has no shell PATH, so try known places first)

func findClaude() -> String? {
    let fm = FileManager.default
    let known = ["\(NSHomeDirectory())/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    if let hit = known.first(where: { fm.isExecutableFile(atPath: $0) }) { return hit }
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    return path.split(separator: ":").map { "\($0)/claude" }.first { fm.isExecutableFile(atPath: $0) }
}

// MARK: - Session: one `claude` process

enum Decision { case allow, deny(String) }

struct Turn {
    var result: JSON?
    var text = ""
    var deltas = 0
    var asks: [String] = []
    var ok: Bool { result?["subtype"] as? String == "success" }
}

final class Session: @unchecked Sendable {
    let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var messages: [JSON] = []
    private var responses: [String: JSON] = [:]
    private var inFlight = Set<String>()
    private var stderrText = ""
    private var asks: [String] = []
    private(set) var unknownRequests: [String] = []
    private(set) var cancels = 0
    private(set) var duplicates = 0
    var policy: (String, JSON) -> Decision = { _, _ in .deny("No policy set.") }

    init(claude: String, cwd: URL, resume: String?) {
        var args = ["--output-format", "stream-json", "--verbose", "--input-format", "stream-json",
                    "--permission-prompt-tool=stdio", "--tools=default",
                    "--setting-sources=user,project,local",
                    "--include-partial-messages", "--replay-user-messages"]
        if let resume { args += ["--resume", resume] }
        process.executableURL = URL(fileURLWithPath: claude)
        process.arguments = args
        process.currentDirectoryURL = cwd

        // What the SDK does: drop inherited Claude Code session variables,
        // NODE_OPTIONS and DEBUG; identify as an SDK client.
        var env = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("CLAUDE") && $0.key != "NODE_OPTIONS" && $0.key != "DEBUG"
        }
        env["CLAUDE_CODE_ENTRYPOINT"] = "sdk-ts"
        env["CLAUDE_AGENT_SDK_CLIENT_APP"] = "claudia"
        env["CLAUDE_AGENT_SDK_VERSION"] = "0.3.319"
        env["CLAUDE_CODE_SDK_READS_SESSION_STATE"] = "1"
        process.environment = env

        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    var pid: Int32 { process.processIdentifier }

    func start() throws {
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; return }
            self?.ingest(chunk)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; return }
            guard let self else { return }
            self.lock.withLock { self.stderrText += String(decoding: chunk, as: UTF8.self) }
        }
        try process.run()
    }

    var stderrTail: String {
        lock.withLock { String(stderrText.suffix(600)) }
    }

    // MARK: Writing

    private let writeLock = NSLock()
    func send(_ obj: JSON) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        writeLock.withLock {
            try? input.fileHandleForWriting.write(contentsOf: data + Data("\n".utf8))
        }
    }

    /// A control request from us; waits for its control_response.
    func request(_ body: JSON, timeout: TimeInterval = 20) async -> JSON? {
        let id = "req_" + UUID().uuidString.prefix(12).lowercased()
        send(["type": "control_request", "request_id": id, "request": body])
        _ = await waitUntil(timeout) { self.lock.withLock { self.responses[id] != nil } }
        return lock.withLock { responses.removeValue(forKey: id) }
    }

    func sendUser(_ content: Any) {
        send(["type": "user", "uuid": UUID().uuidString.lowercased(), "parent_tool_use_id": NSNull(),
              "message": ["role": "user", "content": content]])
    }

    // MARK: Reading

    var mark: Int { lock.withLock { messages.count } }
    var askMark: Int { lock.withLock { asks.count } }
    func since(_ mark: Int) -> [JSON] { lock.withLock { Array(messages[mark...]) } }
    func asksSince(_ mark: Int) -> [String] { lock.withLock { Array(asks[mark...]) } }

    private func ingest(_ chunk: Data) {
        var lines: [Data] = []
        lock.withLock {
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                lines.append(buffer[buffer.startIndex..<nl])
                buffer = Data(buffer[(nl + 1)...])
            }
        }
        for line in lines {
            guard let m = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            handle(m)
        }
    }

    private func handle(_ m: JSON) {
        let type = m["type"] as? String ?? ""
        switch type {
        case "control_response":
            let r = m["response"] as? JSON ?? [:]
            if let id = r["request_id"] as? String { lock.withLock { responses[id] = r } }
        case "control_request":
            handleRequest(m)
        case "control_cancel_request":
            lock.withLock { cancels += 1 }
            log("      claude cancelled request \(m["request_id"] ?? "?")")
        case "keep_alive", "transcript_mirror":
            break  // the SDK filters these out
        default:
            lock.withLock { messages.append(m) }
        }
    }

    private func handleRequest(_ m: JSON) {
        let id = m["request_id"] as? String ?? ""
        let req = m["request"] as? JSON ?? [:]
        let subtype = req["subtype"] as? String ?? ""

        // The SDK skips a second request with a request_id still in flight.
        let fresh = lock.withLock { inFlight.insert(id).inserted }
        guard fresh else { lock.withLock { duplicates += 1 }; return }

        switch subtype {
        case "can_use_tool":
            let tool = req["tool_name"] as? String ?? "?"
            let toolInput = req["input"] as? JSON ?? [:]
            lock.withLock { asks.append(tool) }
            var reply: JSON
            switch policy(tool, toolInput) {
            case .allow:
                reply = ["behavior": "allow", "updatedInput": toolInput]
                log("      permission: \(tool) → allow")
            case .deny(let message):
                reply = ["behavior": "deny", "message": message]
                log("      permission: \(tool) → deny")
            }
            // The SDK adds toolUseID to every permission reply.
            if let toolUseID = req["tool_use_id"] { reply["toolUseID"] = toolUseID }
            send(["type": "control_response",
                  "response": ["subtype": "success", "request_id": id, "response": reply]])
        case "remote_tool_call", "remote_plumbing_call", "remote_tools_probe", "remote_tools_reannounce",
             "request_user_dialog":
            // The SDK leaves these unanswered.
            lock.withLock { unknownRequests.append(subtype + " (unanswered)") }
        case "elicitation":
            lock.withLock { unknownRequests.append("elicitation (declined)") }
            send(["type": "control_response",
                  "response": ["subtype": "success", "request_id": id, "response": ["action": "decline"]]])
        default:
            lock.withLock { unknownRequests.append(subtype) }
            send(["type": "control_response",
                  "response": ["subtype": "error", "request_id": id, "error": "Unsupported: \(subtype)"]])
        }
        lock.withLock { _ = inFlight.remove(id) }
    }

    // MARK: Turns

    static func summarize(_ msgs: [JSON]) -> Turn {
        var t = Turn()
        for m in msgs {
            switch m["type"] as? String {
            case "stream_event":
                let e = m["event"] as? JSON ?? [:]
                if e["type"] as? String == "content_block_delta",
                   (e["delta"] as? JSON)?["type"] as? String == "text_delta" { t.deltas += 1 }
            case "assistant":
                let blocks = (m["message"] as? JSON)?["content"] as? [JSON] ?? []
                for b in blocks where b["type"] as? String == "text" { t.text += b["text"] as? String ?? "" }
            case "result":
                t.result = m
            default: break
            }
        }
        return t
    }

    func turn(_ content: Any, timeout: TimeInterval = 120) async -> Turn {
        let start = mark, askStart = askMark
        sendUser(content)
        _ = await waitUntil(timeout) {
            self.since(start).contains { $0["type"] as? String == "result" } || !self.process.isRunning
        }
        var t = Session.summarize(since(start))
        t.asks = asksSince(askStart)
        return t
    }

    var sessionID: String? {
        lock.withLock {
            messages.last { $0["type"] as? String == "system" && $0["subtype"] as? String == "init" }?["session_id"] as? String
        }
    }

    // MARK: Shutdown, as the SDK does it: close stdin, SIGTERM after 2 s, SIGKILL 5 s later

    func shutdown() async -> String {
        try? input.fileHandleForWriting.close()
        if await waitUntil(2, { !self.process.isRunning }) {
            return "exited after stdin closed, status \(process.terminationStatus)"
        }
        kill(pid, SIGTERM)
        if await waitUntil(5, { !self.process.isRunning }) {
            return "needed SIGTERM, status \(process.terminationStatus)"
        }
        kill(pid, SIGKILL)
        _ = await waitUntil(2) { !self.process.isRunning }
        return "needed SIGKILL"
    }
}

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

func bluePNGBase64() -> String {
    let w = 64, h = 64
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 30 / 255, green: 90 / 255, blue: 230 / 255, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return (data as Data).base64EncodedString()
}

func ok(_ r: JSON?) -> Bool { r?["subtype"] as? String == "success" }
func errorText(_ r: JSON?) -> String { r == nil ? "no response" : "\(r?["error"] ?? "?")" }
func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

// MARK: - The gate

guard let claude = findClaude() else {
    print("claude not found"); exit(2)
}
let projectDir: URL = {
    if CommandLine.arguments.count > 1 { return URL(fileURLWithPath: CommandLine.arguments[1]) }
    return FileManager.default.temporaryDirectory.appendingPathComponent("claudia-gate-\(UUID().uuidString.prefix(8))")
}()
try? FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
let resolved = (try? FileManager.default.destinationOfSymbolicLink(atPath: claude)) ?? claude
log("claude:  \(claude) → \(resolved)")
log("project: \(projectDir.path)")

// --- Session A -------------------------------------------------------------

let a = Session(claude: claude, cwd: projectDir, resume: nil)
do { try a.start() } catch { print("could not start claude: \(error)"); exit(2) }
log("started claude, pid \(a.pid)")

log("— initialize")
let initStart = Date()
let ini = await a.request(["subtype": "initialize", "promptSuggestions": false])
let iniBody = ini?["response"] as? JSON ?? [:]
record("initialize", ok(ini),
       ok(ini) ? String(format: "%.0f ms, Claude Code %@, %d models",
                        Date().timeIntervalSince(initStart) * 1000,
                        "\(iniBody["claude_code_version"] ?? "?")", (iniBody["models"] as? [Any])?.count ?? 0)
               : errorText(ini))
let pendingKeys = iniBody.keys.filter { $0.hasPrefix("pending_") }.sorted()
if !pendingKeys.isEmpty { log("      initialize carries \(pendingKeys) (redeliver these in the app)") }

log("— set model and permission mode")
let setModel = await a.request(["subtype": "set_model", "model": "haiku"])
record("set_model haiku", ok(setModel), ok(setModel) ? "" : errorText(setModel))
let setDefault = await a.request(["subtype": "set_permission_mode", "mode": "default"])
record("set_permission_mode default", ok(setDefault), ok(setDefault) ? "" : errorText(setDefault))

log("— permission: allow")
a.policy = { _, _ in .allow }
let allowTurn = await a.turn(
    "Create a file named gate.txt containing exactly the word toasted, using the Write tool. Then reply with exactly: DONE")
let gateFile = read(projectDir.appendingPathComponent("gate.txt"))
record("permission prompt, allowed",
       allowTurn.ok && allowTurn.asks.contains("Write") && gateFile?.contains("toasted") == true,
       "asks \(allowTurn.asks), file \(gateFile == nil ? "missing" : "written"), reply \(allowTurn.text.prefix(20).debugDescription)")
let usage = (allowTurn.result?["modelUsage"] as? JSON)?.keys.sorted() ?? []
record("model in use is Haiku", usage.contains { $0.contains("haiku") }, "modelUsage \(usage)")

log("— permission: deny")
a.policy = { _, _ in .deny("The user denied this.") }
let denyTurn = await a.turn(
    "Create a file named denied.txt containing the word nope, using the Write tool. If you are not allowed to, reply with exactly: DENIED")
let deniedExists = FileManager.default.fileExists(atPath: projectDir.appendingPathComponent("denied.txt").path)
record("permission prompt, denied",
       denyTurn.ok && !denyTurn.asks.isEmpty && !deniedExists,
       "asks \(denyTurn.asks), file \(deniedExists ? "WRITTEN" : "not written"), reply \(denyTurn.text.prefix(20).debugDescription)")

log("— permission mode acceptEdits takes effect")
let setAccept = await a.request(["subtype": "set_permission_mode", "mode": "acceptEdits"])
a.policy = { _, _ in .deny("Should not have been asked.") }
let modeTurn = await a.turn(
    "Create a file named mode.txt containing the word edits, using the Write tool. Then reply with exactly: DONE")
let modeFile = read(projectDir.appendingPathComponent("mode.txt"))
record("set_permission_mode acceptEdits",
       ok(setAccept) && modeTurn.ok && !modeTurn.asks.contains("Write") && modeFile != nil,
       "asks \(modeTurn.asks), file \(modeFile == nil ? "missing" : "written")")
_ = await a.request(["subtype": "set_permission_mode", "mode": "default"])

log("— streaming and interrupt")
a.policy = { _, _ in .allow }
let streamStart = a.mark
a.sendUser("Count from 1 to 300, one number per line, with a different short word after each number. No tools.")
let streamed = await waitUntil(60) { Session.summarize(a.since(streamStart)).deltas >= 3 }
let before = Session.summarize(a.since(streamStart))
record("streaming (partial messages)", streamed && before.result == nil,
       "\(before.deltas) text deltas before the turn ended")
try? await Task.sleep(nanoseconds: 500_000_000)
let interruptReply = await a.request(["subtype": "interrupt"])
let ended = await waitUntil(15) { a.since(streamStart).contains { $0["type"] as? String == "result" } }
let interrupted = Session.summarize(a.since(streamStart))
record("interrupt", ok(interruptReply) && ended,
       "result \(interrupted.result?["subtype"] ?? "none"), \(interrupted.text.split(separator: "\n").count) lines streamed")
let afterTurn = await a.turn("Reply with exactly: AFTER")
record("session continues after interrupt", afterTurn.ok && afterTurn.text.contains("AFTER"),
       "reply \(afterTurn.text.prefix(20).debugDescription)")

log("— image")
let imageTurn = await a.turn([
    ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": bluePNGBase64()]],
    ["type": "text", "text": "What single colour fills this image? Answer in one word."],
] as [Any])
record("image attachment", imageTurn.ok && imageTurn.text.lowercased().contains("blue"),
       "reply \(imageTurn.text.prefix(20).debugDescription)")

log("— shutdown with a background process running")
let bgTurn = await a.turn(
    "Use the Bash tool with run_in_background set to true to run: sleep 300. Then reply with exactly: STARTED. Do not wait for it.")
let sessionID = a.sessionID
let kids = descendants(of: a.pid)
log("      claude has \(kids.count) descendant process(es): \(kids)")
let how = await a.shutdown()
try? await Task.sleep(nanoseconds: 1_000_000_000)
let orphans = kids.filter(alive)
record("clean shutdown", !a.process.isRunning, how)
record("no orphaned processes", bgTurn.ok && orphans.isEmpty,
       orphans.isEmpty ? "\(kids.count) descendant(s) all gone" : "left running: \(orphans)")
for p in orphans { kill(p, SIGKILL) }
if !a.unknownRequests.isEmpty { log("      other requests from claude: \(a.unknownRequests)") }
if a.cancels > 0 || a.duplicates > 0 { log("      cancels \(a.cancels), duplicate request ids \(a.duplicates)") }

// --- Session B: resume ------------------------------------------------------

log("— resume in a new process")
if let sessionID {
    let b = Session(claude: claude, cwd: projectDir, resume: sessionID)
    try? b.start()
    let iniB = await b.request(["subtype": "initialize", "promptSuggestions": false])
    _ = await b.request(["subtype": "set_model", "model": "haiku"])
    b.policy = { _, _ in .deny("No tools for this question.") }
    let resumeTurn = await b.turn(
        "Without using any tools: what word did you write into gate.txt earlier in this conversation? Answer in one word.")
    record("resume by session id", ok(iniB) && resumeTurn.ok && resumeTurn.text.lowercased().contains("toasted"),
           "session \(sessionID), reply \(resumeTurn.text.prefix(20).debugDescription)")
    let howB = await b.shutdown()
    log("      resumed session: \(howB)")
} else {
    record("resume by session id", false, "no session id from session A")
}

// --- Summary ------------------------------------------------------------------

let failed = checks.filter { !$0.pass }
print("\n\(checks.count - failed.count)/\(checks.count) checks passed")
for c in failed { print("  FAIL  \(c.name): \(c.detail)") }
if !failed.isEmpty { print("\nclaude stderr (tail):\n\(a.stderrTail)") }
print(failed.isEmpty ? "\nGATE: PASS" : "\nGATE: FAIL")
exit(failed.isEmpty ? 0 : 1)
