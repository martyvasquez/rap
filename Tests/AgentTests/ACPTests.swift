import Foundation
import Testing

/// ACP agents (Antigravity first): the session over a scripted transport,
/// and the P5 gate's real session replayed.
@MainActor
@Suite struct ACPTests {
    let transport = ScriptedTransport()

    init() {
        transport.rpcAnswers = [
            "initialize": ["protocolVersion": 1, "agentCapabilities": ["loadSession": true,
                           "sessionCapabilities": ["resume": [:], "fork": [:]], "promptCapabilities": ["image": true]],
                           "agentInfo": ["name": "Antigravity ACP Server", "version": "1.6.0"]],
            "session/new": ["sessionId": "s1", "configOptions": [
                ["id": "model", "category": "model", "type": "select", "currentValue": "gemini-4-hydrogen",
                 "options": [["value": "gemini-4-hydrogen", "name": "Gemini 4 Hydrogen"]]],
                ["id": "thought_level", "category": "thought_level", "type": "select", "currentValue": "high",
                 "options": [["value": "low", "name": "Low"], ["value": "high", "name": "High"]]],
                ["id": "mode", "category": "mode", "type": "select", "currentValue": "default",
                 "options": [["value": "default", "name": "Default"], ["value": "plan", "name": "Plan"]]],
            ]],
            "session/set_config_option": ["configOptions": [
                ["id": "mode", "category": "mode", "type": "select", "currentValue": "plan", "options": []]]],
        ]
    }

    func conversation() -> Conversation {
        let t = transport
        return Conversation(cwd: "/tmp/acp-gate", provider: Providers.antigravity,
                            makeSession: { cwd, launch in ACPSession(transport: t, provider: ACPProvider.antigravity, cwd: cwd, launch: launch) })
    }

    private func requests(_ method: String) -> [JSONObject] { transport.written.filter { $0["method"] as? String == method } }
    private func update(_ u: JSONObject) { transport.feed(["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": "s1", "update": u]]) }
    private func answerPrompt(_ stop: String = "end_turn") {
        guard let id = requests("session/prompt").last?["id"] else { return }
        transport.feed(["jsonrpc": "2.0", "id": id, "result": ["stopReason": stop]])
    }

    @Test func startsASessionWithItsModelsLevelsAndMode() async {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        #expect(requests("initialize").first?["jsonrpc"] as? String == "2.0")
        #expect(c.sessionID == "s1")
        #expect(c.models.map(\.value) == ["gemini-4-hydrogen"])
        #expect(c.currentModel?.efforts == ["low", "high"])
        #expect(c.effectiveEffort == "high")
        #expect(c.permissionMode == "default")
    }

    /// The level a fresh session starts on is the agent's default, so the
    /// picker can tick it before a restored tab's session starts.
    @Test func aFreshSessionsLevelIsTheDefault() async {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        #expect(c.currentModel?.defaultEffort == "high")
    }

    /// A list that doesn't say (a resumed ACP session) keeps the default
    /// learned before; one that does say wins.
    @Test func theCatalogKeepsAKnownDefault() {
        let id = "test-catalog-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "RapModels.\(id)") }
        let m = AgentInfo.Model(value: "g", name: "G", detail: "", efforts: ["low", "high"], defaultEffort: "high", isDefault: true)
        ModelCatalog.remember([m], for: id)
        var silent = m; silent.defaultEffort = nil
        #expect(ModelCatalog.remember([silent], for: id).first?.defaultEffort == "high")
        #expect(ModelCatalog.models(id).first?.defaultEffort == "high")
        var low = m; low.defaultEffort = "low"
        #expect(ModelCatalog.remember([low], for: id).first?.defaultEffort == "low")
    }

    @Test func aPromptStreamsAndEndsWithItsStopReason() async {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.post("hi")
        await settle()
        update(["sessionUpdate": "agent_message_chunk", "messageId": "step-1", "content": ["type": "text", "text": "Hel"]])
        update(["sessionUpdate": "agent_message_chunk", "messageId": "step-1", "content": ["type": "text", "text": "lo"]])
        update(["sessionUpdate": "tool_call", "toolCallId": "t1", "kind": "execute", "title": "ls", "status": "in_progress"])
        update(["sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed",
                "content": [["type": "content", "content": ["type": "text", "text": "a.md"]]]])
        update(["sessionUpdate": "agent_message_chunk", "messageId": "step-2", "content": ["type": "text", "text": "Done."]])
        await settle()
        answerPrompt()
        await settle()
        #expect(c.items.map(\.text) == ["hi", "Hello", "", "Done."])
        #expect(c.items[2].toolName == "Run" && c.items[2].result == "a.md")
        #expect(c.phase == .idle)
    }

    @Test func promptsSentWhileWorkingWaitTheirTurn() async {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.post("one")
        c.post("two")
        await settle()
        #expect(requests("session/prompt").count == 1)
        answerPrompt()
        await settle()
        #expect(requests("session/prompt").count == 2)
    }

    @Test func aPermissionRequestOffersTheAgentsOptions() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.post("touch it")
        await settle()
        transport.feed(["jsonrpc": "2.0", "id": 9, "method": "session/request_permission", "params": [
            "sessionId": "s1", "toolCall": ["toolCallId": "t1", "kind": "execute", "title": "touch a.txt"],
            "options": [["optionId": "allow", "name": "Allow", "kind": "allow_once"], ["optionId": "deny", "name": "Deny", "kind": "reject_once"]]]])
        await settle()
        let r = try #require(c.requests.first)
        #expect(r.permission.summary == "touch a.txt" && r.permission.choices.map(\.label) == ["Allow", "Deny"])
        c.respond(to: r, .choice("deny"))
        let answer = transport.written.first { ($0["id"] as? Int) == 9 }
        #expect(((answer?["result"] as? JSONObject)?["outcome"] as? JSONObject)?["optionId"] as? String == "deny")
    }

    @Test func anOptionsKindIsWhatTheAgentSaidAndOneRapDoesNotKnowIsNotAnApproval() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.post("run it")
        await settle()
        // Grok's four, in its order, and one of a kind ACP doesn't have.
        transport.feed(["jsonrpc": "2.0", "id": 9, "method": "session/request_permission", "params": [
            "sessionId": "s1", "toolCall": ["toolCallId": "t1", "kind": "execute", "title": "rm -rf build"],
            "options": [["optionId": "always-allow", "name": "Yes, and don't ask again for bash commands", "kind": "allow_always"],
                        ["optionId": "allow-once", "name": "Yes, proceed", "kind": "allow_once"],
                        ["optionId": "reject-once", "name": "No, and tell Grok what to do differently", "kind": "reject_once"],
                        ["optionId": "reject-always", "name": "No, and don't ask again for this command", "kind": "reject_always"],
                        ["optionId": "later", "name": "Ask me later", "kind": "defer"], ["optionId": "bare", "name": "Bare"]]]])
        await settle()
        let p = try #require(c.requests.first).permission
        #expect(p.choices.map(\.kind) == [.allowAlways, .allowOnce, .rejectOnce, .rejectAlways, .other, .other])
        // A device's quick answers: allow once and refuse once, by what they mean.
        let answers = RemoteAnswer.answers(to: p, autoModeOffered: false, projectName: "rap")
        let quick = RemoteAnswer.quick(answers, to: p)
        #expect(quick.approve.map { answers[$0].choice.id } == "allow-once" && quick.deny.map { answers[$0].choice.id } == "reject-once")
    }

    @Test func modeAndLevelAreConfigOptions() async throws {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.setPermissionMode("plan")
        await settle()
        let p = try #require(requests("session/set_config_option").first?["params"] as? JSONObject)
        #expect(p["configId"] as? String == "mode" && p["value"] as? String == "plan")
        #expect(c.permissionMode == "plan")
    }

    @Test func cancelIsANotification() async {
        let c = conversation()
        c.startIfNeeded()
        await settle()
        c.post("count")
        await settle()
        update(["sessionUpdate": "agent_message_chunk", "messageId": "m", "content": ["type": "text", "text": "1 2"]])
        await settle()
        c.interrupt()
        await settle()
        let cancel = transport.written.first { $0["method"] as? String == "session/cancel" }
        #expect(cancel != nil && cancel?["id"] == nil)
        answerPrompt("cancelled")
        await settle()
        #expect(c.phase == .idle && !c.items.contains { $0.kind == .error })
    }

    /// The gate's real session: what session/load replayed, read as history.
    @Test func theGatesLoadedHistoryReadsAsAConversation() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/acp-antigravity-1.6.0.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        // The second process's notifications: after its session/load request.
        var loading = false
        let translator = ACPTranslator(live: false)
        let c = Conversation(cwd: "/tmp/acp-gate", provider: Providers.antigravity, makeSession: { _, _ in fatalError() })
        for line in lines {
            guard let r = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSONObject,
                  let m = r["message"] as? JSONObject else { continue }
            if r["dir"] as? String == "out", m["method"] as? String == "session/load" { loading = true; continue }
            if loading, r["dir"] as? String == "out", m["method"] as? String == "session/prompt" { break }
            guard loading, m["method"] as? String == "session/update", let u = (m["params"] as? JSONObject)?["update"] as? JSONObject else { continue }
            for up in translator.translate(u) { c.apply(up, live: false) }
        }
        for up in translator.settle() { c.apply(up, live: false) }
        let prompts = c.items.filter { $0.kind == .user }.map(\.text)
        #expect(prompts.first == "Reply with exactly the word HELLO.")
        #expect(c.items.contains { $0.kind == .assistant && $0.text.contains("HELLO") })
        #expect(c.items.contains { $0.kind == .tool && $0.toolName == "Run" })
    }

    // MARK: Grok

    private func grokConversation() -> Conversation {
        let t = transport
        return Conversation(cwd: "/tmp/acp-gate", provider: Providers.grok,
                            makeSession: { cwd, launch in ACPSession(transport: t, provider: ACPProvider.grok, cwd: cwd, launch: launch) })
    }

    private func grokModes() -> [JSONObject] {
        transport.written.filter { $0["method"] as? String == "_x.ai/yolo_mode_changed" }.compactMap { $0["params"] as? JSONObject }
    }

    /// Grok would start in whatever Claude Code's settings say (auto-review
    /// for an "auto" there), so Rap sets Ask itself when a session starts.
    @Test func grokStartsInAsk() async throws {
        let c = grokConversation()
        c.startIfNeeded()
        await settle()
        let first = try #require(grokModes().first)
        #expect(first["sessionId"] as? String == "s1")
        #expect(first["yolo_mode"] as? Bool == false && first["auto_mode"] as? Bool == false)
        #expect(c.permissionMode == "ask")
        #expect(requests("session/set_mode").isEmpty && requests("session/set_config_option").isEmpty)
    }

    @Test func groksModesAreItsFlags() async throws {
        let c = grokConversation()
        c.startIfNeeded()
        await settle()
        c.setPermissionMode("auto")
        await settle()
        c.setPermissionMode("always-approve")
        await settle()
        c.setPermissionMode("ask")
        await settle()
        let flags = grokModes().map { [$0["auto_mode"] as? Bool ?? true, $0["yolo_mode"] as? Bool ?? true] }
        #expect(flags == [[false, false], [true, false], [false, true], [false, false]])
        #expect(c.permissionMode == "ask")
    }

    /// A restored tab's mode is set again when its session loads (a loaded
    /// session doesn't keep it).
    @Test func aRestoredGrokTabGetsItsModeBack() async throws {
        transport.rpcAnswers["session/resume"] = [:]
        let c = Conversation(cwd: "/tmp/acp-gate", sessionID: "s1", mode: "always-approve", provider: Providers.grok,
                             makeSession: { [transport] cwd, launch in ACPSession(transport: transport, provider: ACPProvider.grok, cwd: cwd, launch: launch) })
        c.startIfNeeded()
        await settle()
        let flags = grokModes().map { $0["yolo_mode"] as? Bool ?? false }
        #expect(flags == [false, true])
        #expect(c.permissionMode == "always-approve")
    }

    /// Grok's calls start as "other", titled with the tool's name; Rap shows
    /// the command from its raw input.
    @Test func grokCommandsReadAsCommands() {
        let t = ACPTranslator(live: true)
        let ups = t.translate(["sessionUpdate": "tool_call", "toolCallId": "c1", "kind": "other", "title": "run_terminal_command",
                               "rawInput": ["command": "echo ok > a.txt"]])
        guard case .tool(let call)? = ups.first else { Issue.record("no tool"); return }
        #expect(call.kind == .execute && call.name == "Run" && call.title == "echo ok > a.txt")
    }

    /// Claude's list doesn't say a model's default level: it's learned
    /// from what's in force when none was chosen, for the model and its
    /// other names ("Default" is Opus).
    @Test func aDefaultLevelIsLearnedForEveryNameOfTheModel() {
        let id = "test-learn-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "RapModels.\(id)") }
        let levels = ["low", "medium", "high"]
        let list = [AgentInfo.Model(value: "default", name: "Default", detail: "", efforts: levels, defaultEffort: nil, isDefault: true, resolved: "opus-5"),
                    AgentInfo.Model(value: "opus", name: "Opus", detail: "", efforts: levels, defaultEffort: nil, isDefault: false, resolved: "opus-5"),
                    AgentInfo.Model(value: "haiku", name: "Haiku", detail: "", efforts: levels, defaultEffort: nil, isDefault: false, resolved: "haiku-5")]
        let learned = ModelCatalog.learnDefaultEffort("medium", for: list[0], provider: id, in: list)
        #expect(learned.map(\.defaultEffort) == ["medium", "medium", nil])
        #expect(ModelCatalog.models(id).map(\.defaultEffort) == ["medium", "medium", nil])
    }
}
