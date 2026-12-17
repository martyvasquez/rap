import Foundation
import Testing

/// Claude Code's messages as Rap's updates (ClaudeTranslator): the
/// Claude-only rules, on their own.
@Suite struct ClaudeTranslatorTests {
    func names(_ updates: [AgentUpdate]) -> [String] {
        updates.map { u in
            switch u {
            case .activity: "activity"
            case .messageStarted: "messageStarted"
            case .blockStarted(_, let k): "blockStarted:\(k)"
            case .blockDelta(_, let t): "delta:\(t)"
            case .reply(let t, let b, _): "reply:\(t):\(b == nil ? "new" : "settles")"
            case .tool(let c): "tool:\(c.name):\(c.kind.rawValue)"
            case .promptTakenUp(let id): "takenUp:\(id)"
            case .userPrompt(let t, _): "prompt:\(t)"
            case .notice(let t): "notice:\(t)"
            case .turnEnded(let e): "turnEnded:\(e ?? "ok")"
            case .session(let id, _, _): "session:\(id)"
            default: "other"
            }
        }
    }

    @Test func aStreamedReplySettlesItsBlock() {
        let t = ClaudeTranslator(live: true)
        var out: [AgentUpdate] = []
        out += t.translate(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "m1"]]])
        out += t.translate(["type": "stream_event", "event": ["type": "content_block_start", "index": 0, "content_block": ["type": "text"]]])
        out += t.translate(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Hi"]]])
        out += t.translate(["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": "Hi there"]]]])
        #expect(names(out) == ["activity", "messageStarted", "activity", "blockStarted:text", "activity", "delta:Hi",
                               "activity", "reply:Hi there:settles"])
    }

    @Test func toolsGetANeutralKind() {
        let t = ClaudeTranslator(live: true)
        let out = t.translate(["type": "assistant", "message": ["id": "m1", "content": [
            ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls"]],
            ["type": "tool_use", "id": "t2", "name": "Edit", "input": [:]],
            ["type": "tool_use", "id": "t3", "name": "Task", "input": [:]],
        ]]])
        #expect(names(out).dropFirst() == ["tool:Bash:execute", "tool:Edit:edit", "tool:Task:subagent"])
    }

    @Test func theEchoOfAPromptRapSentIsOnlyTakenUp() {
        let t = ClaudeTranslator(live: true)
        t.sending("hi", uuid: "u1")
        let echo = t.translate(["type": "user", "isReplay": true, "uuid": "u1", "message": ["role": "user", "content": "hi"]])
        #expect(names(echo) == ["takenUp:u1"])
        // One sent from elsewhere (Remote Control) is shown.
        let other = t.translate(["type": "user", "isReplay": true, "uuid": "u2", "message": ["role": "user", "content": "from phone"]])
        #expect(names(other) == ["prompt:from phone"])
    }

    @Test func aSilentRenameLeavesNoTrace() {
        let t = ClaudeTranslator(live: true)
        t.renaming(uuid: "r1")
        var out: [AgentUpdate] = []
        out += t.translate(["type": "user", "isReplay": true, "uuid": "r1", "message": ["role": "user", "content": "/rename x"]])
        out += t.translate(["type": "system", "subtype": "local_command_output", "content": "Session renamed to: x"])
        out += t.translate(["type": "result", "subtype": "success", "is_error": false, "result": "Session renamed to: x"])
        #expect(names(out) == ["takenUp:r1"])
    }

    @Test func placeholderRepliesShowOnlyAfterASlashCommand() {
        let t = ClaudeTranslator(live: true)
        let synthetic: JSONObject = ["type": "assistant", "message": ["id": "m", "model": "<synthetic>", "content": [["type": "text", "text": "No response requested."]]]]
        t.sending("hello", uuid: "a")
        #expect(t.translate(synthetic).isEmpty)
        t.sending("/cost", uuid: "b")
        #expect(names(t.translate(synthetic)) == ["reply:No response requested.:new"])
    }

    @Test func savedSlashCommandsReadAsTyped() {
        let t = ClaudeTranslator(live: false)
        let out = t.translate(["type": "user", "message": ["role": "user",
            "content": "<command-name>/review</command-name><command-args>42</command-args>"]])
        #expect(names(out) == ["prompt:/review 42"])
        #expect(names(t.translate(["type": "user", "message": ["role": "user", "content": "[Request interrupted by user]"]])) == ["notice:Interrupted"])
    }

    @Test func aFailedResultSaysWhy() {
        let t = ClaudeTranslator(live: true)
        #expect(names(t.translate(["type": "result", "subtype": "error_max_turns", "is_error": true])) == ["turnEnded:error_max_turns"])
        #expect(names(t.translate(["type": "result", "subtype": "success", "is_error": false])) == ["turnEnded:ok"])
    }
}
