import Foundation
import Testing

/// A real turn through the conversation model and the installed `claude`
/// (CLAUDIA_LIVE=1). With CLAUDIA_RECORD_FIXTURE=<path> it also saves what
/// Claude Code wrote, home folder scrubbed, as a replay fixture.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CLAUDIA_LIVE"] == "1"))
struct LiveConversationTests {
    @Test func aTurnWithAToolCall() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("claudia-live-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let recorder = Recorder()
        let c = Conversation(cwd: dir.path, pickedModel: "haiku", makeSession: { cwd, resume in
            let env = ClaudeEnvironment.loginShellEnvironment()
            let claude = try #require(ClaudeEnvironment.findClaude(in: env))
            let real = ProcessTransport(executable: claude, arguments: ClaudeCodeSession.arguments(resume: resume),
                                        environment: ClaudeCodeSession.environment(env), cwd: cwd)
            return ClaudeCodeSession(transport: RecordingTransport(real, recorder: recorder))
        })
        // The user's settings may start in another mode; this turn needs a prompt.
        c.setPermissionMode("default")
        c.post("Create a file named live.txt containing exactly the word toasted, using the Write tool. Then reply with exactly: DONE")
        let end = Date().addingTimeInterval(120)
        while c.phase != .idle || c.items.count < 2 {
            if let r = c.requests.first { c.respond(to: r, .allow()) }
            if Date() > end { Issue.record("timed out"); break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let kinds = c.items.map(\.kind)
        #expect(kinds.first == .user && kinds.contains(.tool) && kinds.last == .assistant, "\(kinds)")
        let tool = try #require(c.items.first { $0.kind == .tool })
        #expect(tool.toolName == "Write" && tool.result != nil && !tool.resultIsError)
        #expect(c.items.last?.text.contains("DONE") == true && c.items.last?.endsTurn == true)
        #expect(!c.items.contains { $0.kind == .error })
        await c.stop()

        if let path = ProcessInfo.processInfo.environment["CLAUDIA_RECORD_FIXTURE"] {
            try recorder.save(to: path, scrubbing: [dir.path, dir.resolvingSymlinksInPath().path, NSHomeDirectory(), NSUserName()])
        }
    }
}

final class Recorder {
    var lines: [String] = []
    func save(to path: String, scrubbing secrets: [String]) throws {
        // Account details (email, organization) come in the initialize answer.
        func dropAccount(_ v: Any) -> Any {
            if let d = v as? JSONObject {
                return d.filter { $0.key != "account" }.mapValues(dropAccount)
            }
            if let a = v as? [Any] { return a.map(dropAccount) }
            return v
        }
        // The user's setup (skills, commands, plugins, MCP servers, hook
        // output) isn't needed to replay a turn: keep only what's read.
        func trim(_ m: JSONObject) -> JSONObject {
            func keep(_ d: JSONObject, _ keys: Set<String>) -> JSONObject { d.filter { keys.contains($0.key) } }
            if m["type"] as? String == "system" {
                switch m["subtype"] as? String {
                case "init": return keep(m, ["type", "subtype", "session_id", "model", "permissionMode", "uuid", "claude_code_version"])
                case let s? where s.hasPrefix("hook_"): return keep(m, ["type", "subtype", "hook_event", "uuid", "session_id"])
                default: return m
                }
            }
            if m["type"] as? String == "control_response", var r = m["response"] as? JSONObject,
               let body = r["response"] as? JSONObject, body["commands"] != nil || body["percentage"] != nil {
                r["response"] = keep(body, ["claude_code_version", "models", "current_permission_mode",
                                            "totalTokens", "maxTokens", "percentage"])
                var out = m
                out["response"] = r
                return out
            }
            return m
        }
        var text = lines.map { line -> String in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSONObject,
                  let data = try? JSONSerialization.data(withJSONObject: trim(dropAccount(obj) as! JSONObject), options: [.withoutEscapingSlashes]) else { return line }
            return String(decoding: data, as: UTF8.self)
        }.joined(separator: "\n") + "\n"
        // Longest first, so a path is replaced before its parent folder.
        for (i, s) in secrets.sorted(by: { $0.count > $1.count }).enumerated() where !s.isEmpty {
            text = text.replacingOccurrences(of: s, with: i == secrets.count - 1 ? "user" : "/scrubbed\(i)")
        }
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// Passes everything through, keeping a copy of what Claude Code writes.
final class RecordingTransport: AgentTransport {
    private let inner: AgentTransport
    private let recorder: Recorder
    var onLine: ((Data) -> Void)?
    var onExit: ((Int32, String) -> Void)?

    init(_ inner: AgentTransport, recorder: Recorder) {
        self.inner = inner
        self.recorder = recorder
        inner.onLine = { [weak self] line in
            self?.recorder.lines.append(String(decoding: line, as: UTF8.self))
            self?.onLine?(line)
        }
        inner.onExit = { [weak self] in self?.onExit?($0, $1) }
    }

    var isRunning: Bool { inner.isRunning }
    func start() throws { try inner.start() }
    func write(_ line: Data) { inner.write(line) }
    func closeInput() { inner.closeInput() }
    func signal(_ sig: Int32) { inner.signal(sig) }
}
