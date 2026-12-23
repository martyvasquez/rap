import AppKit
import Foundation
import RapSessionContract
import Testing

/// Rap's values in the session contract's wire form (Rap/Link/SessionWire.swift): nothing a
/// transcript is built from is lost between the Mac and a device.
@MainActor
@Suite struct SessionWireTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// An update as a device receives it: to bytes as a log entry, and back.
    private func crossed(_ u: AgentUpdate) throws -> AgentUpdate {
        var assembler = WireEventAssembler()
        var out: WireEvent?
        for p in try WireEvent(.update(u.wire)).payloads() { out = try assembler.take(p) ?? out }
        guard case .update(let w)? = out?.kind else { throw SessionContract.Malformed(description: "not an update") }
        return AgentUpdate(wire: w)
    }

    // MARK: Every update

    static let input: JSONObject = ["command": "ls", "timeout": 30, "ratio": 0.5, "background": false,
                                    "edits": [["old": "a", "new": "b"]], "nothing": NSNull()]

    /// One of each case. The switch has no default: a new case of AgentUpdate doesn't compile
    /// until it is listed here (and SessionWire.swift's own switch makes it cross).
    static func name(_ u: AgentUpdate) -> String {
        switch u {
        case .session: "session"; case .title: "title"; case .status: "status"; case .backgroundTasks: "backgroundTasks"
        case .suggestion: "suggestion"; case .commands: "commands"; case .mode: "mode"; case .activity: "activity"
        case .promptTakenUp: "promptTakenUp"; case .userPrompt: "userPrompt"; case .turnEnded: "turnEnded"
        case .messageStarted: "messageStarted"; case .blockStarted: "blockStarted"; case .blockDelta: "blockDelta"
        case .inputDelta: "inputDelta"; case .outputTokens: "outputTokens"; case .messageStopped: "messageStopped"
        case .reply: "reply"; case .thinking: "thinking"; case .tool: "tool"; case .toolResult: "toolResult"
        case .toolElapsed: "toolElapsed"; case .notice: "notice"; case .warning: "warning"; case .error: "error"
        case .progressLine: "progressLine"
        }
    }

    static let everyUpdate: [AgentUpdate] = [
        .session(id: "s", model: "claude-opus-5-5", mode: "plan"), .session(id: "s", model: nil, mode: nil),
        .title("T"), .status("Compacting…"), .status(nil),
        .backgroundTasks([AgentTask(id: "b1", description: "npm run dev")]),
        .suggestion("next"), .commands([AgentInfo.Command(name: "review", detail: "Review", argumentHint: "[pr]")]),
        .mode("acceptEdits"), .activity, .promptTakenUp(id: "p"),
        .userPrompt(text: "hi", images: []), .turnEnded(error: nil), .turnEnded(error: "Overloaded"),
        .messageStarted, .blockStarted(id: "0", kind: .text), .blockStarted(id: "1", kind: .thinking),
        .blockStarted(id: "2", kind: .tool(id: "t1", name: "Bash")), .blockDelta(id: "0", text: "He"),
        .inputDelta(characters: 9), .outputTokens(42), .messageStopped,
        .reply(text: "Hello", block: "0", entry: "e1"), .reply(text: "Hello", block: nil, entry: nil),
        .thinking(text: "hm", block: "1"),
        .tool(ToolCall(id: "t1", name: "Bash", input: input, parent: nil, kind: .execute, title: "List")),
        .tool(ToolCall(id: "t2", name: "Read", input: [:], parent: "t1", kind: .read, title: nil)),
        .toolResult(id: "t1", text: "a.md", isError: false, raw: ["stdout": "a.md", "interrupted": false, "code": 0], parent: nil),
        .toolResult(id: "t2", text: "no", isError: true, raw: nil, parent: "t1"),
        .toolElapsed(id: "t1", seconds: 2.5), .toolElapsed(id: "t1", seconds: nil),
        .notice("n"), .warning("w"), .error("e"), .progressLine(key: "k", warning: true, text: "Retrying"),
    ]

    @Test func everyUpdateCrossesUnchanged() throws {
        #expect(Set(Self.everyUpdate.map(Self.name)).count == 26)
        for u in Self.everyUpdate {
            let back = try crossed(u)
            #expect(back.wire == u.wire, "\(u)")
            #expect(Self.name(back) == Self.name(u))
        }
    }

    @Test func aToolsInputAndResultComeBackAsTheJSONTheyWere() throws {
        guard case .tool(let call) = try crossed(Self.everyUpdate[25]) else { Issue.record("not a tool"); return }
        #expect((call.input as NSDictionary).isEqual(Self.input))
        #expect(call.input["background"] as? Bool == false && call.input["timeout"] as? Int == 30 && call.input["ratio"] as? Double == 0.5)
        #expect(call.kind == .execute && call.title == "List" && call.parent == nil)
        guard case .toolResult(_, _, _, let raw, _) = try crossed(Self.everyUpdate[27]) else { Issue.record("not a result"); return }
        #expect((raw as? NSDictionary)?.isEqual(["stdout": "a.md", "interrupted": false, "code": 0] as JSONObject) == true)
    }

    @Test func aPromptsImagesCrossAsACount() throws {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        #expect(AgentUpdate.userPrompt(text: "look", images: [image, image]).wire == .userPrompt(text: "look", imageCount: 2))
        guard case .userPrompt(let text, let images) = try crossed(.userPrompt(text: "look", images: [image])) else { return }
        #expect(text == "look" && images.isEmpty)
    }

    // MARK: Recorded sessions

    /// Everything a transcript shows, as text (not the ids Rap makes up, or the clock).
    private func dump(_ c: Conversation) -> String {
        func json(_ v: Any?) -> String {
            guard let v, JSONSerialization.isValidJSONObject(v),
                  let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]) else { return v.map { "\($0)" } ?? "-" }
            return String(decoding: d, as: UTF8.self)
        }
        func line(_ i: ConversationItem, _ depth: Int) -> [String] {
            let own = [String(repeating: "  ", count: depth) + "\(i.kind)", i.kind == .tool ? i.id : "", i.text, "\(i.finalized)", "\(i.queued)",
                       i.toolName, i.toolKind.rawValue, json(i.input), i.result ?? "-", "\(i.resultIsError)", json(i.toolUseResult),
                       i.elapsed.map { "\($0)" } ?? "-", "\(i.endsTurn)", i.turnText, i.entryUUID ?? "-"].joined(separator: " | ")
            return [own] + i.children.flatMap { line($0, depth + 1) }
        }
        let state = ["\(c.phase)", c.title ?? "-", c.status ?? "-", c.model ?? "-", c.permissionMode, c.sessionID ?? "-",
                     c.suggestion ?? "-", "\(c.backgroundTasks.map(\.id))", "\(c.commands.map(\.name))",
                     "\(c.activity.outputTokens)"].joined(separator: " | ")
        return ([state] + c.items.flatMap { line($0, 0) }).joined(separator: "\n")
    }

    /// The same updates applied as they are, and after crossing the wire.
    private func bothWays(_ updates: [AgentUpdate], provider: Provider = Providers.claude) throws -> (direct: Conversation, crossed: Conversation) {
        let a = Conversation(cwd: "/tmp/wire", provider: provider, makeSession: { _, _ in fatalError() })
        let b = Conversation(cwd: "/tmp/wire", provider: provider, makeSession: { _, _ in fatalError() })
        for u in updates {
            a.apply(u, live: true)
            b.apply(try crossed(u), live: true)
        }
        return (a, b)
    }

    private func lines(_ name: String) throws -> [JSONObject] {
        try String(contentsOf: Self.fixtures.appendingPathComponent(name), encoding: .utf8)
            .split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSONObject }
    }

    @Test func aRecordedClaudeCodeSessionGivesTheSameTranscriptAcrossTheWire() throws {
        for live in [true, false] {
            let translator = ClaudeTranslator(live: live)
            let updates = try lines("turn-with-write.jsonl").filter { $0["type"] as? String != "control_response" }
                .flatMap { translator.translate($0) }
            #expect(updates.count > 5)
            let (a, b) = try bothWays(updates)
            #expect(a.items.contains { $0.kind == .tool && $0.toolName == "Write" && $0.result != nil })
            #expect(a.items.contains { $0.kind == .assistant && $0.text.contains("DONE") })
            #expect(dump(a) == dump(b))
        }
    }

    @Test func aRecordedCodexSessionGivesTheSameTranscriptAcrossTheWire() throws {
        let translator = CodexTranslator(live: true, cwd: "/tmp/wire")
        var updates: [AgentUpdate] = []
        for r in try lines("codex-gate-0.178.0.jsonl") where r["dir"] as? String == "in" {
            guard let m = r["message"] as? JSONObject, let method = m["method"] as? String, m["id"] == nil else { continue }
            updates += translator.translate(method: method, params: m["params"] as? JSONObject ?? [:])
        }
        #expect(updates.count > 5)
        let (a, b) = try bothWays(updates, provider: Providers.codex)
        #expect(a.items.contains { $0.kind == .assistant && $0.text == "HELLO" })
        #expect(a.items.contains { $0.kind == .tool && $0.toolName == "Run" && $0.result != nil })
        #expect(dump(a) == dump(b))
    }

    @Test func aRecordedACPSessionGivesTheSameTranscriptAcrossTheWire() throws {
        let translator = ACPTranslator(live: true)
        var updates: [AgentUpdate] = []
        for r in try lines("acp-antigravity-1.6.0.jsonl") {
            guard let m = r["message"] as? JSONObject, m["method"] as? String == "session/update",
                  let u = (m["params"] as? JSONObject)?["update"] as? JSONObject else { continue }
            updates += translator.translate(u)
        }
        updates += translator.settle()
        #expect(updates.count > 5)
        let (a, b) = try bothWays(updates, provider: Providers.antigravity)
        #expect(a.items.contains { $0.kind == .assistant && $0.text.contains("HELLO") })
        #expect(dump(a) == dump(b))
    }

    // MARK: State

    @Test func aConversationsStateIsItsPhaseNameModelAndMode() {
        let c = Conversation(cwd: "/tmp/wire", makeSession: { _, _ in fatalError() })
        // Before the agent says: the model it will start with (the kept list's default), if any is known.
        #expect(c.wireState == WireState(phase: .idle, title: "New Conversation", model: c.currentModel?.value, mode: c.permissionMode,
                                            modelLabel: c.modelLabel))
        c.apply(.session(id: "s", model: "claude-opus-5-5", mode: "plan"), live: true)
        c.apply(.title("Fix the build"), live: true)
        c.apply(.activity, live: true)
        // A running turn says when it started, for a device's "working for 23s".
        #expect(c.turnStarted != nil)
        #expect(c.wireState == WireState(phase: .working, title: "Fix the build", model: "claude-opus-5-5", mode: "plan",
                                         turnStarted: c.turnStarted?.timeIntervalSince1970, modelLabel: c.modelLabel))
        // The menu's own words go with it, so a device's menu reads as the Mac's.
        #expect(c.wireState.modelLabel == c.modelLabel && !c.modelLabel.isEmpty)
    }
}

/// What a device may answer to a permission request (Rap/Link/RemoteAnswers.swift).
@MainActor
@Suite struct RemoteAnswersTests {
    private func claude(_ tool: String, _ input: JSONObject, suggestions: [JSONObject] = []) -> PermissionRequest {
        PermissionRequest(id: "r1", request: ["tool_name": tool, "input": input, "tool_use_id": "toolu_1",
                                              "permission_suggestions": suggestions, "decision_reason": "not allowed yet"])
    }

    @Test func aProvidersOwnChoicesAreOfferedAsTheyAre() {
        let offered = CodexProvider.choices(nil, forCommand: true).choices
        let p = PermissionRequest(id: "7", kind: .execute, title: "Run this command?", summary: "touch a.txt", reason: "writes", choices: offered)
        let answers = RemoteAnswer.answers(to: p, autoModeOffered: false, projectName: "rap")
        #expect(answers.map(\.choice.id) == offered.map(\.id))
        #expect(answers.map(\.choice.label) == offered.map(\.label))
        #expect(answers.map(\.choice.kind) == [.allowOnce, .allowAlways, .rejectOnce, .rejectAndStop])
        for (a, c) in zip(answers, offered) {
            guard case .choice(let id) = a.decision else { Issue.record("not a choice"); continue }
            #expect(id == c.id && a.mode == nil)
        }
        let w = p.wire(cwd: "/tmp", autoModeOffered: false, projectName: "rap")
        #expect(w.title == "Run this command?" && w.summary == "touch a.txt" && w.reason == "writes" && w.kind == .execute)
        #expect(w.toolName.isEmpty && w.input == nil && w.choices.count == 4)
    }

    @Test func aClaudeCodePermissionIsAllowOnceItsCardsAlwaysAllowOrDeny() {
        let rule: JSONObject = ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "git push:*"]], "destination": "userSettings"]
        let p = claude("Bash", ["command": "git push origin main"], suggestions: [rule])
        let answers = RemoteAnswer.answers(to: p, autoModeOffered: true, projectName: "rap")
        #expect(answers.map(\.choice.id) == ["allow", "always", "deny"])
        #expect(answers.map(\.choice.kind) == [.allowOnce, .allowAlways, .rejectAndStop])
        guard case .allow(let input, let rules) = answers[0].decision else { Issue.record("not allow"); return }
        #expect(input == nil && rules == nil)
        // "Always allow" does what the card's does: allows, with the rules Claude Code suggested.
        guard case .allow(let alwaysInput, let alwaysRules) = answers[1].decision else { Issue.record("not allow"); return }
        #expect(alwaysInput == nil && (alwaysRules as NSArray?)?.isEqual([rule]) == true && answers[1].mode == nil)
        guard case .deny(_, let interrupt) = answers[2].decision else { Issue.record("not deny"); return }
        #expect(interrupt)
        let w = p.wire(cwd: "/tmp", autoModeOffered: true, projectName: "rap")
        #expect(w.toolName == "Bash" && w.summary == "git push origin main" && w.reason == "not allowed yet")
        #expect(w.input?["command"]?.string == "git push origin main")
        // Worded as the card words it, with what and where on the one line.
        #expect(w.choices.map(\.label) == ["Allow once", "Always allow git push everywhere", "Deny"])
    }

    @Test func alwaysAllowSaysWhatAndWhereAsTheCardDoesAndIsLeftOutWhenClaudeCodeSuggestsNone() {
        func label(_ suggestions: [JSONObject]) -> [String] {
            RemoteAnswer.answers(to: claude("Bash", ["command": "ls"], suggestions: suggestions), autoModeOffered: false, projectName: "rap")
                .filter { $0.choice.kind == .allowAlways }.map(\.choice.label)
        }
        let rules: [JSONObject] = [["toolName": "Bash", "ruleContent": "npm test:*"]]
        #expect(label([]) == [])
        #expect(label([["type": "addRules", "rules": rules, "destination": "session"]]) == ["Always allow npm test this session"])
        #expect(label([["type": "addRules", "rules": rules, "destination": "localSettings"]]) == ["Always allow npm test in rap"])
        #expect(label([["type": "addRules", "rules": [["toolName": "WebSearch"]], "destination": "projectSettings"]]) == ["Always allow WebSearch in rap"])
        #expect(label([["type": "addDirectories", "directories": ["/tmp/elsewhere"], "destination": "session"]])
                == ["Always allow /tmp/elsewhere this session"])
        #expect(label([["type": "setMode", "mode": "acceptEdits", "destination": "session"]]) == ["Allow all edits this session"])
        // All of what's allowed is said: a long path isn't cut partway (it was, at 60 characters).
        let path = "ls /private/tmp/claude-501/-Users-martyvasquez-Development-rap-poc/scratchpad/results"
        #expect(label([["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": path + ":*"]], "destination": "localSettings"]])
                == ["Always allow \(path) in rap"])
        // Past 300 characters it's shortened, and shows that it was.
        let many: [JSONObject] = (1...12).map { ["toolName": "Bash", "ruleContent": "cat /a/long/enough/path/to/add/up/file-\($0).txt:*"] }
        let long = label([["type": "addRules", "rules": many, "destination": "session"]])[0]
        #expect(long.hasSuffix("… this session") && long.count == "Always allow ".count + 300 + "… this session".count)
        // The card and the device are worded from the one place.
        let p = claude("Bash", ["command": "ls"], suggestions: [["type": "addRules", "rules": rules, "destination": "localSettings"]])
        let card = p.alwaysAllow(projectName: "rap")
        #expect(card?.title == "Always allow" && card?.code == "npm test in rap" && card?.detail == "You won’t be asked again in this project.")
    }

    // MARK: A notification's quick Approve and Deny

    private func quick(_ p: PermissionRequest, auto: Bool = false) -> [String?] {
        let answers = RemoteAnswer.answers(to: p, autoModeOffered: auto, projectName: "rap")
        let q = RemoteAnswer.quick(answers, to: p)
        return [q.approve.map { answers[$0].choice.label }, q.deny.map { answers[$0].choice.label }]
    }

    @Test func quickApproveAllowsOnceAndQuickDenyRefusesByWhatAChoiceMeansNotItsPlace() {
        // Claude Code, with a rule suggested: never the "always".
        let rule: JSONObject = ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "git push:*"]], "destination": "session"]
        #expect(quick(claude("Bash", ["command": "git push"], suggestions: [rule])) == ["Allow once", "Deny"])
        #expect(quick(claude("Bash", ["command": "git push"])) == ["Allow once", "Deny"])
        // Grok lists "don't ask again" first and an approval second.
        // Its choices as they arrived on the device, 2026-12-22: the fourth refuses from now on,
        // and isn't the quick Deny any more than "don't ask again" is the quick Approve.
        let grok = PermissionRequest(id: "g", kind: .execute, title: "Run?", summary: "rm -rf build", choices: [
            PermissionChoice(id: "always-allow", label: "Yes, and don't ask again for bash commands", kind: .allowAlways),
            PermissionChoice(id: "allow-once", label: "Yes, proceed", kind: .allowOnce),
            PermissionChoice(id: "reject-once", label: "No, and tell Grok what to do differently", kind: .rejectOnce),
            PermissionChoice(id: "reject-always", label: "No, and don't ask again for this command", kind: .rejectAlways),
        ])
        #expect(quick(grok) == ["Yes, proceed", "No, and tell Grok what to do differently"])
        #expect(RemoteAnswer.answers(to: grok, autoModeOffered: false, projectName: "rap").map(\.choice.kind)
                == [.allowAlways, .allowOnce, .rejectOnce, .rejectAlways])
        // Only lasting answers, or kinds Rap doesn't know: neither button answers.
        let lasting = PermissionRequest(id: "g", kind: .execute, title: "Run?", summary: "ls", choices: [
            PermissionChoice(id: "a", label: "Always", kind: .allowAlways), PermissionChoice(id: "b", label: "Never", kind: .rejectAlways),
            PermissionChoice(id: "c", label: "Maybe", kind: .other)])
        #expect(quick(lasting) == [nil, nil])
        #expect(RemoteAnswer.answers(to: lasting, autoModeOffered: false, projectName: "rap").map(\.choice.kind) == [.allowAlways, .rejectAlways, .other])
        // Codex: refusing once is preferred to refusing and stopping.
        let codex = PermissionRequest(id: "7", kind: .execute, title: "Run this command?", summary: "touch a.txt",
                                      choices: CodexProvider.choices(nil, forCommand: true).choices)
        let offered = CodexProvider.choices(nil, forCommand: true).choices
        #expect(quick(codex) == [offered.first { $0.kind == .allowOnce }?.label, offered.first { $0.kind == .rejectOnce }?.label])
    }

    @Test func aButtonThatCouldMeanSeveralThingsAnswersNothing() {
        // Only "always" and a refusal: no quick Approve.
        let onlyAlways = PermissionRequest(id: "g", kind: .execute, title: "Run?", summary: "ls", choices: [
            PermissionChoice(id: "a", label: "Yes, always", kind: .allowAlways), PermissionChoice(id: "c", label: "No", kind: .rejectAndStop)])
        #expect(quick(onlyAlways) == [nil, "No"])
        // Two that allow once, two that refuse and stop: neither.
        let several = PermissionRequest(id: "g", kind: .execute, title: "Run?", summary: "ls", choices: [
            PermissionChoice(id: "a", label: "Yes", kind: .allowOnce), PermissionChoice(id: "b", label: "Yes, in a sandbox", kind: .allowOnce),
            PermissionChoice(id: "c", label: "No", kind: .rejectAndStop), PermissionChoice(id: "d", label: "No, and stop", kind: .rejectAndStop)])
        #expect(quick(several) == [nil, nil])
        // A plan has several ways to start: no quick Approve; Deny keeps planning.
        #expect(quick(claude("ExitPlanMode", ["plan": "1. Do it"]), auto: true) == [nil, "No, keep planning"])
        // A question: neither (an option isn't an approval, and "Skip" refuses nothing).
        let q: JSONObject = ["question": "Which?", "options": [["label": "A"], ["label": "B"]]]
        #expect(quick(claude("AskUserQuestion", ["questions": [q]])) == [nil, nil])
        // Even a question with one option.
        #expect(quick(claude("AskUserQuestion", ["questions": [["question": "Sure?", "options": [["label": "Yes"]]]]])) == [nil, nil])
    }


    @Test func aFilesPathInTheSummaryIsRelativeToTheProject() {
        let w = claude("Edit", ["file_path": "/tmp/project/Sources/a.swift", "old_string": "a", "new_string": "b"])
            .wire(cwd: "/tmp/project", autoModeOffered: false, projectName: "rap")
        #expect(w.summary == "Sources/a.swift")
    }

    @Test func aPlanOffersTheCardsWaysToStartAndSetsTheirMode() {
        let p = claude("ExitPlanMode", ["plan": "1. Do it"])
        let without = RemoteAnswer.answers(to: p, autoModeOffered: false, projectName: "rap")
        #expect(without.map(\.choice.id) == ["plan-acceptEdits", "plan-default", "keep-planning"])
        let with = RemoteAnswer.answers(to: p, autoModeOffered: true, projectName: "rap")
        #expect(with.map(\.choice.id) == ["plan-acceptEdits", "plan-auto", "plan-default", "keep-planning"])
        #expect(with.map(\.mode) == ["acceptEdits", "auto", "default", nil])
        guard case .allow(_, let rules) = with[1].decision else { Issue.record("not allow"); return }
        #expect((rules as NSArray?)?.isEqual([["type": "setMode", "mode": "auto", "destination": "session"]]) == true)
        guard case .deny(_, true) = with[3].decision else { Issue.record("not deny"); return }
    }

    @Test func oneQuestionWithOneAnswerOffersItsOptions() {
        let question: JSONObject = ["question": "Which colour?", "options": [["label": "Blue", "description": "calm"], ["label": "Red"]]]
        let p = claude("AskUserQuestion", ["questions": [question]])
        let answers = RemoteAnswer.answers(to: p, autoModeOffered: false, projectName: "rap")
        #expect(answers.map(\.choice.label) == ["Blue", "Red", "Skip"])
        guard case .allow(let input, _) = answers[1].decision else { Issue.record("not allow"); return }
        #expect((input?["answers"] as? [String: String]) == ["Which colour?": "Red"])
        #expect(input?["questions"] != nil)
        guard case .deny(_, true) = answers[2].decision else { Issue.record("not deny"); return }
    }

    @Test func severalQuestionsOrSeveralAnswersAreForTheMac() {
        let q: JSONObject = ["question": "Which?", "options": [["label": "A"], ["label": "B"]]]
        var multi = q
        multi["multiSelect"] = true
        #expect(RemoteAnswer.answers(to: claude("AskUserQuestion", ["questions": [q, q]]), autoModeOffered: false, projectName: "rap").isEmpty)
        #expect(RemoteAnswer.answers(to: claude("AskUserQuestion", ["questions": [multi]]), autoModeOffered: false, projectName: "rap").isEmpty)
        #expect(RemoteAnswer.answers(to: claude("AskUserQuestion", ["questions": [["question": "Why?"]]]), autoModeOffered: false, projectName: "rap").isEmpty)
        // Told so: no choices.
        #expect(claude("AskUserQuestion", ["questions": [q, q]]).wire(cwd: "/tmp", autoModeOffered: false, projectName: "rap").choices.isEmpty)
    }
}
