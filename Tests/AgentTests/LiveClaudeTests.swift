import Foundation
import Testing

/// The client against the installed `claude`: the milestone 0 gate, run
/// through Claudia's own client. Real model calls on Haiku (a few cents),
/// so only when asked: `CLAUDIA_LIVE=1`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CLAUDIA_LIVE"] == "1"))
struct LiveClaudeTests {
    @Test func aTurnWithAPermissionPromptThenResume() async throws {
        let env = ClaudeEnvironment.loginShellEnvironment()
        let claude = try #require(ClaudeEnvironment.findClaude(in: env))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("claudia-live-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let session = ClaudeCodeSession(claude: claude, cwd: dir.path, resume: nil, environment: env)
        var messages: [JSONObject] = []
        var asked: [String] = []
        session.onEvent = { e in
            switch e {
            case .message(let m): messages.append(m)
            case .permissionRequest(let r):
                asked.append(r.toolName)
                session.respond(to: r, with: .allow())
            default: break
            }
        }
        let info = try await session.start()
        #expect(info.version != nil && !info.models.isEmpty && info.permissionMode != nil)
        try await session.setModel("haiku")
        // The user's own settings may start in another mode (auto, acceptEdits).
        #expect(try await session.setPermissionMode("default") == "default")
        session.send(text: "Create a file named live.txt containing exactly the word toasted, using the Write tool. Then reply with exactly: DONE",
                     images: [], uuid: UUID().uuidString.lowercased())
        try await waitFor(120) { messages.contains { $0["type"] as? String == "result" } }
        #expect(asked.contains("Write"))
        #expect((try? String(contentsOf: dir.appendingPathComponent("live.txt"), encoding: .utf8))?.contains("toasted") == true)
        #expect(messages.contains { $0["type"] as? String == "stream_event" })
        let sessionID = try #require(messages.first { $0["subtype"] as? String == "init" }?["session_id"] as? String)
        await session.stop()
        #expect(!session.isRunning)

        let resumed = ClaudeCodeSession(claude: claude, cwd: dir.path, resume: sessionID, environment: env)
        var replies: [JSONObject] = []
        resumed.onEvent = { if case .message(let m) = $0 { replies.append(m) } else if case .permissionRequest(let r) = $0 { resumed.respond(to: r, with: .deny(message: "No tools")) } }
        _ = try await resumed.start()
        try await resumed.setModel("haiku")
        resumed.send(text: "Without tools: what word did you write into live.txt? One word.", images: [], uuid: UUID().uuidString.lowercased())
        try await waitFor(120) { replies.contains { $0["type"] as? String == "result" } }
        let text = replies.compactMap { m -> String? in
            guard m["type"] as? String == "assistant" else { return nil }
            return ((m["message"] as? JSONObject)?["content"] as? [JSONObject])?.compactMap { $0["text"] as? String }.joined()
        }.joined()
        #expect(text.lowercased().contains("toasted"))
        await resumed.stop()
    }

    private func waitFor(_ seconds: Double, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { Issue.record("timed out"); return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
