import Foundation
import Testing

/// Codex as a provider: the session over a scripted transport, the gate's
/// recorded session replayed into a conversation, and the mappings.
@MainActor
@Suite struct CodexTests {
    let transport = ScriptedTransport()
    static let cwd = "/tmp/codex-gate"

    init() {
        transport.rpcAnswers = [
            "initialize": ["userAgent": "rap/0.178.0 (Mac OS; arm64)"],
            "model/list": ["data": [["id": "gpt-5.6-luna", "displayName": "GPT-5.6 Luna", "description": "Small",
                                     "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "medium"]],
                                     "defaultReasoningEffort": "medium"],
                                    ["id": "gpt-6.3-astra", "displayName": "GPT-6.3 Astra", "description": "Big", "isDefault": true,
                                     "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "ultra"]],
                                     "defaultReasoningEffort": "low"]]],
            "thread/start": ["thread": ["id": "th-1"], "model": "gpt-5.6-luna", "approvalPolicy": "on-request",
                             "sandbox": ["type": "workspaceWrite"]],
            "turn/start": ["turn": ["id": "turn-1", "status": "inProgress"]],
            "thread/settings/update": [:],
        ]
    }

    func conversation() -> Conversation {
        let t = transport
        return Conversation(cwd: Self.cwd, provider: Providers.codex,
                            makeSession: { cwd, launch in CodexSession(transport: t, cwd: cwd, launch: launch) })
    }

    private func requests(_ method: String) -> [JSONObject] { transport.written.filter { $0["method"] as? String == method } }

    @Test func startsAThreadAndListsModels() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        #expect(requests("initialize").count == 1)
        #expect(transport.written.contains { $0["method"] as? String == "initialized" && $0["id"] == nil })
        #expect(c.sessionID == "th-1")
        #expect(c.models.map(\.value) == ["gpt-5.6-luna", "gpt-6.3-astra"])
        #expect(c.permissionMode == "auto")
    }

    @Test func aPromptIsATurnAndItsReplyStreams() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.post("hi")
        await settle()
        let start = try #require(requests("turn/start").first?["params"] as? JSONObject)
        #expect(start["threadId"] as? String == "th-1")
        #expect((start["input"] as? [JSONObject])?.last?["text"] as? String == "hi")
        transport.feed(["method": "turn/started", "params": ["turn": ["id": "turn-1"]]])
        transport.feed(["method": "item/started", "params": ["item": ["id": "m1", "type": "agentMessage", "text": ""], "turnId": "turn-1"]])
        transport.feed(["method": "item/agentMessage/delta", "params": ["itemId": "m1", "delta": "Hel"]])
        transport.feed(["method": "item/completed", "params": ["item": ["id": "m1", "type": "agentMessage", "text": "Hello"], "turnId": "turn-1"]])
        transport.feed(["method": "turn/completed", "params": ["turn": ["id": "turn-1", "status": "completed"]]])
        await settle()
        #expect(c.items.map(\.text) == ["hi", "Hello"])
        #expect(c.items.last?.entryUUID == "turn-1")   // where "Fork from Here" cuts
        #expect(c.phase == .idle)
    }

    @Test func aCommandApprovalOffersCodexsChoices() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.post("touch it")
        await settle()
        transport.feed(["id": 7, "method": "item/commandExecution/requestApproval",
                        "params": ["itemId": "x1", "command": "/bin/zsh -lc 'touch a.txt'",
                                   "commandActions": [["type": "unknown", "command": "touch a.txt"]],
                                   "availableDecisions": ["accept", ["acceptWithExecpolicyAmendment": [:]], "cancel"]]])
        await settle()
        let r = try #require(c.requests.first)
        #expect(r.permission.summary == "touch a.txt")
        #expect(r.permission.choices.map(\.id) == ["accept", "amend", "decline", "cancel"])
        #expect(r.permission.choices[1].kind == .allowAlways)
        c.respond(to: r, .choice("amend"))
        // "Don't ask again" sends Codex's own amendment back as it was offered.
        let answer = transport.written.first { ($0["id"] as? Int) == 7 }
        #expect((answer?["result"] as? JSONObject)?["decision"] is JSONObject)
    }

    /// The mode and model go with every turn: thread/settings/update needs
    /// Codex's experimental API, and refused it (found in Rap Debug: the
    /// menu said Read only while Codex wrote files).
    @Test func theModeAndModelGoWithEachTurn() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.setPermissionMode("read-only")
        c.setModel("gpt-6.3-astra")
        await settle()
        c.post("hi")
        await settle()
        let p = try #require(requests("turn/start").first?["params"] as? JSONObject)
        #expect(p["approvalPolicy"] as? String == "on-request")
        #expect((p["sandboxPolicy"] as? JSONObject)?["type"] as? String == "readOnly")
        #expect(p["model"] as? String == "gpt-6.3-astra")
        #expect(requests("thread/settings/update").isEmpty)
        #expect(c.permissionMode == "read-only")
    }

    @Test func aModeChosenBeforeStartIsInForTheFirstTurn() async throws {
        let c = conversation()
        c.setPermissionMode("read-only")
        c.post("hi")
        await settle()
        let p = try #require(requests("turn/start").first?["params"] as? JSONObject)
        #expect((p["sandboxPolicy"] as? JSONObject)?["type"] as? String == "readOnly")
        #expect(c.permissionMode == "read-only")
    }

    @Test func modesMapBothWays() {
        #expect(CodexProvider.mode(approval: "never", sandbox: "danger-full-access") == "full-access")
        #expect(CodexProvider.mode(approval: "on-request", sandbox: ["type": "readOnly"]) == "read-only")
        #expect(CodexProvider.mode(approval: "untrusted", sandbox: "workspace-write") == "untrusted")
        #expect(CodexProvider.mode(approval: "on-request", sandbox: "workspace-write") == "auto")
        #expect(Providers.codex.modes.allSatisfy { CodexProvider.modeSettings[$0.id] != nil })
    }

    @Test func fileChangeChoicesWithoutAList() {
        #expect(CodexProvider.choices(nil, forCommand: false).choices.map(\.kind) == [.allowOnce, .allowAlways, .rejectOnce, .rejectAndStop])
    }

    /// A saved thread's turns (as thread/turns/list gives them, from a
    /// real probe) become the conversation's history.
    @Test func savedTurnsBecomeHistory() {
        let turns: [JSONObject] = [
            ["id": "t1", "status": "completed", "startedAt": 1797530352.0, "items": [
                ["type": "userMessage", "id": "u1", "content": [["type": "text", "text": "Reply HELLO"]]],
                ["type": "agentMessage", "id": "m1", "text": "HELLO"],
            ]],
            ["id": "t2", "status": "completed", "startedAt": 1797530354.0, "items": [
                ["type": "userMessage", "id": "u2", "content": [["type": "text", "text": "touch it"]]],
                ["type": "commandExecution", "id": "x1", "command": "/bin/zsh -lc 'touch a.txt'", "status": "completed", "exitCode": 0,
                 "aggregatedOutput": "", "commandActions": [["type": "unknown", "command": "touch a.txt"]]],
                ["type": "agentMessage", "id": "m2", "text": "DONE"],
            ]],
        ]
        let c = Conversation(cwd: Self.cwd, provider: Providers.codex, makeSession: { _, _ in fatalError() })
        let h = CodexHistory.shared.history(turns, Self.cwd)
        for e in h.entries { for u in e.updates { c.apply(u, live: false) } }
        #expect(c.items.map(\.text) == ["Reply HELLO", "HELLO", "touch it", "", "DONE"])
        #expect(c.items[3].toolName == "Run" && c.items[3].finalized)
        #expect(c.items[1].entryUUID == "t1")   // a fork from this reply cuts after turn t1
        #expect(h.entries.first?.date == Date(timeIntervalSince1970: 1797530352))
    }

    /// The P2 gate's real session (Fixtures/codex-gate-0.178.0.jsonl), its
    /// notifications replayed into a conversation.
    @Test func theGatesSessionReplays() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/codex-gate-0.178.0.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var fed = 0
        for line in lines {
            guard let r = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSONObject, r["dir"] as? String == "in",
                  let m = r["message"] as? JSONObject, m["method"] != nil, m["id"] == nil else { continue }
            transport.feed(m)
            fed += 1
            if fed % 50 == 0 { await settle() }
        }
        await settle()
        let replies = c.items.filter { $0.kind == .assistant }.map(\.text)
        #expect(replies.contains("HELLO"))
        #expect(replies.contains("AFTER"))
        #expect(replies.contains { $0.lowercased().contains("blue") })
        let tools = c.items.filter { $0.kind == .tool }
        #expect(tools.contains { $0.toolName == "Run" && ($0.input["command"] as? String) == "touch allowed.txt" && $0.result != nil })
        #expect(tools.contains { $0.toolName == "Edit" && ($0.input["path"] as? String) == "patched.txt" })
        #expect(tools.allSatisfy { $0.finalized })
        #expect(c.phase == .idle)
        // The 429s were retried: a status line, never an error in the transcript.
        #expect(!c.items.contains { $0.kind == .error })
    }

    @Test func effortGoesWithTheTurnAndFollowsTheModel() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        #expect(c.currentModel?.value == "gpt-5.6-luna")   // the thread's model
        #expect(c.effectiveEffort == "medium")             // its default
        c.setEffort("low")
        c.post("hi")
        await settle()
        let p = try #require(requests("turn/start").first?["params"] as? JSONObject)
        #expect(p["effort"] as? String == "low")
        // A model that doesn't take "low"? This one does; one that doesn't drops it.
        c.setEffort("medium")
        c.setModel("gpt-6.3-astra")
        #expect(c.effort == nil && c.effectiveEffort == "low")
    }
}
