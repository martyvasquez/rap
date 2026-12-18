import AppKit
import Combine
import Foundation
import Testing

/// The conversation model, driven through the real client over a scripted
/// transport: what Claude Code would write goes in, the transcript and what
/// Rap wrote back come out.
@MainActor
@Suite struct ConversationTests {
    let transport = ScriptedTransport()
    let conversation: Conversation

    init() {
        let t = transport
        transport.answers = [
            "initialize": ["claude_code_version": "2.1.348", "current_permission_mode": "default",
                           "models": [["value": "opus", "displayName": "Opus 5.5"], ["value": "haiku", "displayName": "Haiku 5.5"]]],
            "set_model": [:], "set_permission_mode": ["mode": "acceptEdits"], "interrupt": [:],
            "get_context_usage": ["percentage": 12.5],
        ]
        conversation = Conversation(cwd: NSTemporaryDirectory(), makeSession: { _, _ in ClaudeCodeSession(transport: t) })
    }

    private var users: [JSONObject] { transport.written.filter { $0["type"] as? String == "user" } }
    private func subtypes() -> [String] {
        transport.written.compactMap { ($0["request"] as? JSONObject)?["subtype"] as? String }
    }
    private func echo(_ i: Int = 0) {
        transport.feed(["type": "user", "isReplay": true, "uuid": users[i]["uuid"]!, "message": ["role": "user", "content": "x"]])
    }
    private func reply(_ text: String, id: String = "msg_1") {
        transport.feed(["type": "stream_event", "event": ["type": "message_start", "message": ["id": id]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_start", "index": 0, "content_block": ["type": "text"]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(text.prefix(2))]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(text.dropFirst(2))]]])
        transport.feed(["type": "assistant", "uuid": "entry-1", "message": ["id": id, "model": "claude-opus-5-5", "content": [["type": "text", "text": text]]]])
    }
    private func result(_ subtype: String = "success", isError: Bool = false) {
        transport.feed(["type": "result", "subtype": subtype, "is_error": isError, "result": ""])
    }

    @Test func firstPromptStartsTheAgentThenSendsIt() async throws {
        conversation.post("hi")
        #expect(conversation.phase == .working)
        await settle()
        #expect(subtypes().first == "initialize")
        #expect(users.count == 1)
        #expect((users[0]["message"] as? JSONObject)?["content"] as? String == "hi")
        #expect(conversation.models.map(\.value) == ["opus", "haiku"])
    }

    // MARK: Prompt suggestions

    private func suggest(_ text: String) {
        transport.feed(["type": "prompt_suggestion", "suggestion": text, "uuid": "s-1", "session_id": "sess-1"])
    }

    @Test func aSuggestionAfterATurnFillsTheComposerOnTab() async throws {
        conversation.post("hi")
        await settle()
        echo()
        reply("Hello there")
        result()
        suggest("  Run the tests  ")
        await settle()
        #expect(conversation.phase == .idle)
        #expect(conversation.suggestion == "Run the tests")
        conversation.acceptSuggestion()
        #expect(conversation.draft == "Run the tests")
        #expect(conversation.suggestion == nil)
    }

    @Test func aSuggestionDoesntReplaceWhatsTyped() async throws {
        conversation.post("hi")
        await settle()
        echo()
        reply("Hello there")
        result()
        suggest("Run the tests")
        await settle()
        conversation.draft = "Something else"
        conversation.acceptSuggestion()
        #expect(conversation.draft == "Something else")
    }

    @Test func sendingClearsTheSuggestion() async throws {
        conversation.post("hi")
        await settle()
        echo()
        reply("Hello there")
        result()
        suggest("Run the tests")
        await settle()
        conversation.post("Do something else")
        #expect(conversation.suggestion == nil)
        // A late guess about the turn before isn't shown while the new prompt waits.
        suggest("Run the tests")
        await settle()
        #expect(conversation.suggestion == nil)
    }

    @Test func promptSuggestionsAreAskedFor() async throws {
        conversation.startIfNeeded()
        await settle()
        let initialize = transport.written.compactMap { $0["request"] as? JSONObject }.first { $0["subtype"] as? String == "initialize" }
        #expect(initialize?["promptSuggestions"] as? Bool == true)
    }

    // MARK: Remote Control

    private var remoteControlRequests: [JSONObject] {
        transport.written.compactMap { $0["request"] as? JSONObject }.filter { $0["subtype"] as? String == "remote_control" }
    }

    @Test func remoteControlTurnsOnAndOff() async throws {
        transport.answers["remote_control"] = ["session_url": "https://claude.ai/code/s1"]
        conversation.startIfNeeded()
        await settle()
        #expect(conversation.remoteControl == .off && remoteControlRequests.isEmpty)
        conversation.setRemoteControl(true)
        #expect(conversation.remoteControl == .connecting)
        await settle()
        #expect(conversation.remoteControl == .on(URL(string: "https://claude.ai/code/s1")))
        conversation.setRemoteControl(false)
        await settle()
        #expect(conversation.remoteControl == .off)
        #expect(remoteControlRequests.map { $0["enabled"] as? Bool } == [true, false])
    }

    @Test func remoteControlStartsWithTheSessionWhenSettingsSaySo() async throws {
        transport.answers["initialize"]?["remote_control_auto_enable"] = true
        transport.answers["remote_control"] = ["session_url": "https://claude.ai/code/s1"]
        conversation.startIfNeeded()
        await settle()
        #expect(remoteControlRequests.count == 1)
        #expect(conversation.remoteControl == .on(URL(string: "https://claude.ai/code/s1")))
    }

    @Test func remoteControlTurnedOnBeforeStartingStartsTheAgent() async throws {
        transport.answers["remote_control"] = ["session_url": "https://claude.ai/code/s1"]
        conversation.setRemoteControl(true)
        #expect(conversation.remoteControl == .connecting)
        await settle()
        #expect(subtypes().first == "initialize")
        #expect(conversation.remoteControl == .on(URL(string: "https://claude.ai/code/s1")))
    }

    @Test func remoteControlThatCantStartSaysWhy() async throws {
        transport.refusals["remote_control"] = "Remote Control requires a claude.ai subscription"
        conversation.startIfNeeded()
        await settle()
        conversation.setRemoteControl(true)
        await settle()
        #expect(conversation.remoteControl == .failed("Remote Control requires a claude.ai subscription"))
    }

    @Test func remoteControlIsHiddenWhereItCantWork() async throws {
        transport.answers["initialize"]?["remote_control_available"] = false
        transport.answers["initialize"]?["remote_control_auto_enable"] = true
        conversation.startIfNeeded()
        await settle()
        #expect(!conversation.remoteControlAvailable)
        #expect(remoteControlRequests.isEmpty && conversation.remoteControl == .off)
    }

    @Test func aWholeTurn() async throws {
        conversation.post("hi")
        await settle()
        transport.feed(["type": "system", "subtype": "init", "session_id": "sess-1", "model": "claude-opus-5-5", "permissionMode": "default"])
        echo()
        reply("Hello there")
        await settle()
        #expect(conversation.items.map(\.kind) == [.user, .assistant])
        #expect(conversation.items[1].text == "Hello there")
        #expect(conversation.phase == .working)
        result()
        await settle()
        #expect(conversation.phase == .idle)
        #expect(conversation.items[1].endsTurn && conversation.items[1].entryUUID == "entry-1")
        #expect(conversation.sessionID == "sess-1" && conversation.modelName == "Opus 5.5")
        #expect(conversation.contextPercent == 12.5)
    }

    @Test func pickedModelIsSetBeforeThePromptGoes() async throws {
        conversation.setModel("haiku")
        conversation.post("hi")
        await settle()
        let order = transport.written.compactMap { ($0["request"] as? JSONObject)?["subtype"] as? String ?? $0["type"] as? String }
        #expect(order.prefix(3) == ["initialize", "set_model", "user"])
    }

    @Test func permissionPromptsComeAndGo() async throws {
        conversation.post("write it")
        await settle()
        transport.feed(["type": "control_request", "request_id": "r1",
                        "request": ["subtype": "can_use_tool", "tool_name": "Write", "input": [:], "tool_use_id": "t1"]])
        transport.feed(["type": "control_request", "request_id": "r2",
                        "request": ["subtype": "can_use_tool", "tool_name": "Bash", "input": [:], "tool_use_id": "t2"]])
        await settle()
        #expect(conversation.requests.map(\.id) == ["r1", "r2"])
        conversation.respond(to: conversation.requests[0], .allow())
        #expect(conversation.requests.map(\.id) == ["r2"])
        transport.feed(["type": "control_cancel_request", "request_id": "r2"])
        await settle()
        #expect(conversation.requests.isEmpty)
        #expect(transport.responses.count == 2)
    }

    // MARK: Notifications (Conversation.alerts)

    private func recordAlerts() -> (AnyCancellable, () -> [Conversation.Alert]) {
        let box = AlertBox()
        let sub = conversation.alerts.sink { box.alerts.append($0) }
        return (sub, { box.alerts })
    }

    @Test func aFinishedTurnIsDone() async throws {
        let (sub, alerts) = recordAlerts()
        conversation.post("hi")
        await settle()
        echo()
        reply("Hello")
        result()
        await settle()
        #expect(alerts() == [.done])
        _ = sub
    }

    @Test func aTurnEndingInAnErrorIsAnError() async throws {
        let (sub, alerts) = recordAlerts()
        conversation.post("hi")
        await settle()
        echo()
        result("error_during_execution", isError: true)
        await settle()
        #expect(alerts() == [.error])
        _ = sub
    }

    @Test func aPermissionPromptNeedsAttention() async throws {
        let (sub, alerts) = recordAlerts()
        conversation.post("write it")
        await settle()
        transport.feed(["type": "control_request", "request_id": "r1",
                        "request": ["subtype": "can_use_tool", "tool_name": "Write", "input": [:], "tool_use_id": "t1"]])
        await settle()
        #expect(alerts() == [.attention])
        _ = sub
    }

    @Test func aTurnYouStoppedSaysNothing() async throws {
        let (sub, alerts) = recordAlerts()
        conversation.post("count to 300")
        await settle()
        echo()
        reply("1 2 3")
        await settle()
        conversation.interrupt()
        await settle()
        result("error_during_execution", isError: true)
        await settle()
        #expect(alerts().isEmpty)
        _ = sub
    }

    @Test func interruptEndsTheTurnQuietly() async throws {
        conversation.post("count to 300")
        await settle()
        echo()
        reply("1 2 3")
        await settle()
        conversation.interrupt()
        await settle()
        #expect(subtypes().contains("interrupt"))
        result("error_during_execution", isError: true)
        await settle()
        #expect(conversation.phase == .idle)
        #expect(!conversation.items.contains { $0.kind == .error })
        #expect(conversation.items.last?.text == "Interrupted · What should Claude do instead?")
    }

    @Test func aPromptSentWhileWorkingIsQueuedUntilTakenUp() async throws {
        conversation.post("first")
        await settle()
        echo(0)
        conversation.post("second")
        await settle()
        let second = try #require(conversation.items.last)
        #expect(second.queued)
        result()   // the first turn ends; the second is still waiting
        await settle()
        #expect(conversation.phase == .working)
        echo(1)
        await settle()
        #expect(!second.queued)
        reply("done")
        result()
        await settle()
        #expect(conversation.phase == .idle)
    }

    @Test func modeFromClaudeCodeWins() async throws {
        transport.answers["initialize"]?["current_permission_mode"] = "auto"
        conversation.startIfNeeded()
        await settle()
        #expect(conversation.permissionMode == "auto" && conversation.autoModeAvailable)
    }

    @Test func refusedModeChangeIsUndoneAndExplained() async throws {
        transport.refusals["set_permission_mode"] = "Auto mode isn't available"
        conversation.startIfNeeded()
        await settle()
        conversation.setPermissionMode("auto")
        await settle()
        #expect(conversation.permissionMode == "default")
        #expect(conversation.items.last?.kind == .error)
    }

    @Test func aPromptThatCantBeSentEndsTheTurnWithAnError() async throws {
        conversation.startIfNeeded()
        await settle()
        transport.failWrites = true  // Claude Code stopped reading its input
        conversation.post("hi")
        await settle()
        #expect(conversation.phase == .idle)
        #expect(conversation.items.last?.kind == .error)
        #expect(conversation.items.last?.text.contains("Couldn’t send to Claude Code") == true)
    }

    @Test func unexpectedExitIsShown() async throws {
        conversation.post("hi")
        await settle()
        transport.exit(1, stderr: "segfault")
        await settle()
        #expect(conversation.phase == .idle)
        #expect(conversation.items.last?.text.contains("exited with code 1") == true)
    }

    @Test func stopBeforeTheAgentStartsPutsThePromptBack() async throws {
        let gate = Gate()
        let t = transport
        let c = Conversation(cwd: NSTemporaryDirectory(), makeSession: { _, _ in
            await gate.wait()
            return ClaudeCodeSession(transport: t)
        })
        c.draft = "more"
        c.post("hello")
        c.interrupt()
        #expect(c.items.isEmpty && c.phase != .working)
        #expect(c.draft == "hello\n\nmore")
        gate.open()
        await settle()
        #expect(users.isEmpty)
    }

    @Test func toolCallsGetTheirResults() async throws {
        conversation.post("write")
        await settle()
        transport.feed(["type": "assistant", "message": ["id": "m", "content": [
            ["type": "tool_use", "id": "toolu_1", "name": "Write", "input": ["file_path": "/tmp/a"]]]]])
        transport.feed(["type": "user", "message": ["role": "user", "content": [
            ["type": "tool_result", "tool_use_id": "toolu_1", "content": "The user doesn't want to proceed with this tool use.", "is_error": true]]]])
        await settle()
        let tool = try #require(conversation.items.first { $0.kind == .tool })
        #expect(tool.toolName == "Write" && tool.result == "You rejected this." && tool.resultIsError)
    }

    @Test func renamingSendsASilentRenameOnceIdle() async throws {
        conversation.post("hi")
        await settle()
        echo()
        // Renamed mid-turn: it waits for the turn to end.
        conversation.rename("heading-rename")
        #expect(conversation.title == "heading-rename")
        #expect(users.count == 1)
        reply("Hello")
        result()
        await settle()
        let rename = try #require(users.last)
        #expect((rename["message"] as? JSONObject)?["content"] as? String == "/rename heading-rename")
        let before = conversation.items.count
        // What Claude Code answers isn't part of the conversation.
        transport.feed(["type": "user", "isReplay": true, "uuid": rename["uuid"]!,
                        "message": ["role": "user", "content": "<command-name>/rename</command-name><command-args>heading-rename</command-args>"]])
        transport.feed(["type": "system", "subtype": "local_command_output", "content": "Session renamed to: heading-rename"])
        transport.feed(["type": "result", "subtype": "success", "is_error": false, "result": "Session renamed to: heading-rename"])
        await settle()
        #expect(conversation.items.count == before)
        #expect(conversation.phase == .idle)
    }

    @Test func savedTranscriptIsShownOnResume() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-config-\(UUID().uuidString.prefix(6))")
        let project = dir.appendingPathComponent("projects/-tmp-x")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let entries: [JSONObject] = [
            ["type": "user", "timestamp": "2026-12-15T10:00:00.000Z", "message": ["role": "user", "content": "Rename the heading"]],
            ["type": "user", "isMeta": true, "message": ["role": "user", "content": "<system-reminder>x</system-reminder>"]],
            ["type": "assistant", "uuid": "e1", "message": ["id": "m1", "content": [
                ["type": "tool_use", "id": "t1", "name": "Edit", "input": ["file_path": "/x"]]]]],
            ["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "ok"]]]],
            ["type": "assistant", "uuid": "e2", "message": ["id": "m2", "content": [["type": "text", "text": "Done."]]]],
            ["type": "user", "message": ["role": "user", "content": "<command-name>/model</command-name><command-args>haiku</command-args>"]],
            ["type": "custom-title", "customTitle": "heading-rename"],
        ]
        let text = entries.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n")
        try text.write(to: project.appendingPathComponent("sess-9.jsonl"), atomically: true, encoding: .utf8)
        setenv("CLAUDE_CONFIG_DIR", dir.path, 1)
        defer { unsetenv("CLAUDE_CONFIG_DIR") }

        let c = Conversation(cwd: NSTemporaryDirectory(), sessionID: "sess-9", makeSession: { _, _ in fatalError() })
        #expect(c.items.map(\.kind) == [.user, .tool, .assistant, .user])
        #expect(c.items[0].date != nil)
        #expect(c.items[1].result == "ok" && c.items[1].finalized)
        #expect(c.items[2].endsTurn)
        #expect(c.items[3].text == "/model haiku")
        #expect(c.title == "heading-rename" && c.displayTitle == "heading-rename")
    }
}

/// Holds an async call until opened.
@MainActor
final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// Quoting and forking.
@MainActor
@Suite struct QuoteAndForkTests {
    @Test func quotesAndTheirCommentsGoAheadOfTheTypedText() {
        let quotes = [Quote(text: "one line", note: "Why this?"), Quote(text: "two\n\nlines"), Quote(text: "x", note: "a\n\nb")]
        let sent = QuoteFormat.prompt(quotes, typed: "And overall?")
        #expect(sent == "> one line\nWhy this?\n\n> two\n>\n> lines\n\n> x\na\nb\n\nAnd overall?")
        // Read back the same way, for showing the sent message.
        let back = QuoteFormat.split(sent)
        #expect(back.quotes.map(\.text) == ["one line", "two\n\nlines", "x"])
        #expect(back.quotes.map(\.note) == ["Why this?", "", "a\nb"])
        #expect(back.text == "And overall?")
        #expect(QuoteFormat.split("no quotes here").quotes.isEmpty)
    }

    @Test func quotingStacksOpensTheLastAndFindsItsSource() {
        let c = Conversation(cwd: NSTemporaryDirectory(), makeSession: { _, _ in fatalError() })
        c.addQuotes(["  the passage  "], source: "item-1")
        c.addQuotes(["the passage", "another"], source: "item-2")
        #expect(c.quotes.map(\.text) == ["the passage", "another"])
        #expect(c.quoteToComment == c.quotes.last?.id)
        let reply = ConversationItem(kind: .assistant, text: "Here is **the passage** in a reply.")
        c.items = [ConversationItem(kind: .user, text: "q"), reply, ConversationItem(kind: .user, text: "> the passage")]
        c.revealQuote("the passage", source: "gone", before: c.items[2].id)
        #expect(c.revealItemID == reply.id)
    }

    @Test func forkFlags() {
        let args = ClaudeCodeSession.arguments(resume: "src", forkAt: "entry-7", chrome: false)
        #expect(Array(args.suffix(5)) == ["--resume", "src", "--fork-session", "--resume-session-at", "entry-7"])
        #expect(!ClaudeCodeSession.arguments(resume: nil, forkAt: "x", chrome: false).contains("--fork-session"))
    }

    @Test func aForkShowsHistoryUpToItsReplyAndBecomesItsOwnSession() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-fork-\(UUID().uuidString.prefix(6))")
        let project = dir.appendingPathComponent("projects/-tmp-y")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let entries: [JSONObject] = [
            ["type": "user", "uuid": "u1", "message": ["role": "user", "content": "First question"]],
            ["type": "assistant", "uuid": "a1", "parentUuid": "u1", "message": ["id": "m1", "content": [["type": "text", "text": "First answer"]]]],
            ["type": "user", "uuid": "u2", "parentUuid": "a1", "message": ["role": "user", "content": "Second question"]],
            ["type": "assistant", "uuid": "a2", "parentUuid": "u2", "message": ["id": "m2", "content": [["type": "text", "text": "Second answer"]]]],
        ]
        let text = entries.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n")
        try text.write(to: project.appendingPathComponent("src.jsonl"), atomically: true, encoding: .utf8)
        setenv("CLAUDE_CONFIG_DIR", dir.path, 1)
        defer { unsetenv("CLAUDE_CONFIG_DIR") }

        let transport = ScriptedTransport()
        transport.answers = ["initialize": ["models": []], "get_context_usage": [:]]
        var launched: AgentLaunch?
        let c = Conversation(cwd: NSTemporaryDirectory(), forkSource: .init(sessionID: "src", entryUUID: "a1", title: "Src"),
                             makeSession: { _, launch in launched = launch; return ClaudeCodeSession(transport: transport) })
        #expect(c.items.map(\.text) == ["First question", "First answer", "Forked from “Src” · the next prompt continues from here"])
        #expect(c.items[1].entryUUID == "a1")
        #expect(c.launch == AgentLaunch(resume: "src", forkAt: "a1"))
        c.post("Go on")
        await settle()
        #expect(launched == AgentLaunch(resume: "src", forkAt: "a1"))
        transport.feed(["type": "system", "subtype": "init", "session_id": "new-1"])
        await settle()
        #expect(c.forkSource == nil && c.launch == AgentLaunch(resume: "new-1"))
    }
}

/// File paths in replies, found only when they exist.
@Suite struct FileLinksTests {
    let files: Set<String> = ["/proj/Rap/App/Theme.swift", "/proj/README.md", "/home/u/.claude.json", "/abs/file.txt"]

    private func links(_ text: String) -> [String] {
        let ns = text as NSString
        return FileLinks.find(in: text, root: "/proj", exists: { files.contains($0) || $0.hasPrefix(NSHomeDirectory()) && $0.hasSuffix(".claude.json") })
            .map { ns.substring(with: $0.0) }
    }

    @Test func relativeAbsoluteAndNamedFiles() {
        #expect(links("Changed Rap/App/Theme.swift and README.md.") == ["Rap/App/Theme.swift", "README.md"])
        #expect(links("See /abs/file.txt:42, then go on") == ["/abs/file.txt:42"])
        #expect(links("Your ~/.claude.json has it") == ["~/.claude.json"])
    }

    @Test func wordsAndMissingFilesAreLeftAlone() {
        #expect(links("This is v2.1.348 and a/b testing of e.g. things") == [])
        #expect(links("Open https://example.com/a.html now") == [])
        #expect(links("Rap/Missing.swift") == [])
    }

    @Test func lineSuffixesResolveToTheFile() {
        #expect(FileLinks.resolve("Rap/x.swift:12:3", root: "/r") == "/r/Rap/x.swift")
    }
}

private final class AlertBox { var alerts: [Conversation.Alert] = [] }

/// Reasoning effort with Claude Code: set mid-session with
/// apply_flag_settings, read back with get_settings (it answers "success"
/// even to a level it doesn't take).
@MainActor
@Suite struct ClaudeEffortTests {
    let transport = ScriptedTransport()

    func conversation(settings effort: String) -> Conversation {
        let t = transport
        transport.answers = [
            "initialize": ["models": [["value": "default", "displayName": "Default", "supportsEffort": true,
                                       "resolvedModel": "claude-opus-5-5",
                                       "supportedEffortLevels": ["low", "medium", "high", "max"]]]],
            "get_settings": ["applied": ["effort": effort], "effective": ["effortLevel": effort]],
            "apply_flag_settings": [:],
        ]
        return Conversation(cwd: NSTemporaryDirectory(), makeSession: { _, _ in ClaudeCodeSession(transport: t) })
    }

    private func sent(_ subtype: String) -> [JSONObject] {
        transport.written.compactMap { $0["request"] as? JSONObject }.filter { $0["subtype"] as? String == subtype }
    }

    @Test func theLevelsAndTheEffortInForceShow() async {
        let c = conversation(settings: "medium")
        c.startIfNeeded()
        await settle()
        #expect(c.currentModel?.efforts == ["low", "medium", "high", "max"])
        #expect(c.effectiveEffort == "medium")
        // Once started, Claude Code names the model by its full id: still found.
        transport.feed(["type": "system", "subtype": "init", "session_id": "s1", "model": "claude-opus-5-5"])
        await settle()
        #expect(c.model == "claude-opus-5-5")
        #expect(c.currentModel?.value == "default")
    }

    @Test func aLevelItTakesIsSentAndKept() async {
        let c = conversation(settings: "high")
        c.startIfNeeded()
        await settle()
        c.setEffort("high")
        await settle()
        #expect((sent("apply_flag_settings").last?["settings"] as? JSONObject)?["effortLevel"] as? String == "high")
        #expect(c.effort == "high")
        #expect(!c.items.contains { $0.kind == .error })
    }

    @Test func aLevelItDidntTakeIsNotShown() async {
        let c = conversation(settings: "medium")   // stays medium whatever is asked
        c.startIfNeeded()
        await settle()
        c.setEffort("max")
        await settle()
        #expect(c.effort == "medium")
        #expect(c.items.contains { $0.kind == .error && $0.text.contains("max") })
    }
}

