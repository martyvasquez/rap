import Foundation
import Testing

/// Recorded real sessions (Fixtures/, made by LiveConversationTests with
/// CLAUDIA_RECORD_FIXTURE), replayed through the client and the model. A
/// Claude Code update that changes its messages shows up here once a new
/// recording is made with it.
@MainActor
@Suite struct ReplayTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// Feeds a recording: control responses answer our requests by order of
    /// subtype, everything else arrives as Claude Code wrote it.
    private func replay(_ name: String, prompt: String, allow: Bool = true) async throws -> Conversation {
        let lines = try String(contentsOf: Self.fixtures.appendingPathComponent(name), encoding: .utf8)
            .split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSONObject }
        let transport = ScriptedTransport()
        // Our requests are answered from the recording's responses, in order.
        var answers = lines.filter { $0["type"] as? String == "control_response" }
            .compactMap { ($0["response"] as? JSONObject)?["response"] as? JSONObject }
        transport.answers["initialize"] = answers.removeFirst()
        for subtype in ["set_model", "set_permission_mode", "get_context_usage", "interrupt"] { transport.answers[subtype] = [:] }
        let c = Conversation(cwd: NSTemporaryDirectory(), makeSession: { _, _ in ClaudeCodeSession(transport: transport) })
        c.post(prompt)
        await settle()
        let sentUUID = transport.written.last { $0["type"] as? String == "user" }?["uuid"] as? String
        for var m in lines where m["type"] as? String != "control_response" {
            // The echo of our prompt carries the uuid we sent this time.
            if m["type"] as? String == "user", m["isReplay"] as? Bool == true, let sentUUID { m["uuid"] = sentUUID }
            transport.feed(m)
            await settle()
            if allow, let r = c.requests.first { c.respond(to: r, .allow()) }
        }
        await settle()
        return c
    }

    @Test func aTurnWithAWriteToolCall() async throws {
        let c = try await replay("turn-with-write.jsonl", prompt: "Create live.txt…")
        // Thinking comes and goes between recordings; the rest is the turn.
        let items = c.items.filter { $0.kind != .thinking }
        #expect(items.map(\.kind) == [.user, .tool, .assistant], "\(c.items.map(\.kind))")
        #expect(c.items.allSatisfy { $0.kind != .thinking || ($0.finalized && !$0.text.isEmpty) })
        let tool = items[1]
        #expect(tool.toolName == "Write" && tool.finalized && !tool.resultIsError && tool.result != nil)
        #expect((tool.input["file_path"] as? String)?.hasSuffix("live.txt") == true)
        #expect(items[2].text.contains("DONE") && items[2].endsTurn)
        #expect(c.phase == .idle && c.requests.isEmpty && c.sessionID != nil)
        #expect(c.modelName?.lowercased().contains("haiku") == true)
    }
}
