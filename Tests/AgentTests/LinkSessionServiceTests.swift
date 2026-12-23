import AppKit
import Foundation
import RapLinkCore
import RapLinkHost
import RapSessionContract
import Testing

/// Rap's conversations as the link serves them (Rap/Link/LinkSessionService.swift), against
/// conversations whose agent is a scripted transport: what a device is told, and what it may ask.
@MainActor
@Suite struct LinkSessionServiceTests {
    let transport = ScriptedTransport()
    let conversation: Conversation
    let other: Conversation
    let service: LinkSessionService
    let device = DeviceID(unchecked: "dev_test")

    final class Hosted { var list: [HostedConversation] = [] }
    let hosted = Hosted()

    init() {
        let t = transport
        transport.answers = [
            "initialize": ["claude_code_version": "2.1.348", "current_permission_mode": "default",
                           "models": [["value": "opus", "displayName": "Opus 5.5"], ["value": "haiku", "displayName": "Haiku 5.5"]]],
            "set_model": [:], "set_permission_mode": ["mode": "plan"], "interrupt": [:], "get_context_usage": ["percentage": 12.5],
        ]
        conversation = Conversation(cwd: "/tmp/project", makeSession: { _, _ in ClaudeCodeSession(transport: t) })
        other = Conversation(cwd: "/tmp/elsewhere", title: "Another", makeSession: { _, _ in fatalError() })
        let h = hosted
        h.list = [HostedConversation(conversation: conversation, project: "project"),
                  HostedConversation(conversation: other, project: "claudia › server")]
        service = LinkSessionService(hosted: { h.list })
    }

    private var session: String { SessionContract.sessionID(for: conversation.id) }
    private var sessionID: SessionID { SessionID(unchecked: session) }

    private func ask(_ r: WireRequest) async throws -> WireReply {
        try WireReply(data: try await service.call(try r.data(), from: device))
    }

    /// What a device that attached at the start has received.
    private func events(_ log: EventLog) throws -> [WireEvent] {
        var assembler = WireEventAssembler()
        return try log.retained().compactMap { try assembler.take($0.payload) }
    }

    private func updates(_ log: EventLog) throws -> [WireUpdate] {
        try events(log).compactMap { if case .update(let u) = $0.kind { u } else { nil } }
    }

    /// A transcript built only from what a device received, as the contract says to build it:
    /// the updates, the prompts, and no line of its own.
    private func mirror(_ log: EventLog) throws -> [String] {
        let c = Conversation(cwd: "/tmp/mirror", makeSession: { _, _ in fatalError() })
        for e in try events(log) {
            switch e.kind {
            case .update(.turnEnded): c.apply(.turnEnded(error: nil), live: true)
            case .update(let u): c.apply(AgentUpdate(wire: u), live: true)
            case .prompt(let p): c.apply(.userPrompt(text: p.text, images: []), live: true)
            default: break
            }
        }
        return lines(c)
    }

    private func lines(_ c: Conversation) -> [String] {
        c.items.map { "\($0.kind) | \($0.text) | \($0.toolName) | \($0.result ?? "-") | \($0.finalized)" }
    }

    private func echo() {
        let users = transport.written.filter { $0["type"] as? String == "user" }
        transport.feed(["type": "user", "isReplay": true, "uuid": users.last!["uuid"]!, "message": ["role": "user", "content": "x"]])
    }
    private func reply(_ text: String) {
        transport.feed(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "msg_1"]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_start", "index": 0, "content_block": ["type": "text"]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(text.prefix(2))]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(text.dropFirst(2))]]])
        transport.feed(["type": "assistant", "uuid": "entry-1", "message": ["id": "msg_1", "model": "claude-opus-5-5", "content": [["type": "text", "text": text]]]])
    }
    /// Rap's last answer to a permission request, as Claude Code receives it.
    private var lastAnswer: JSONObject {
        (transport.responses.last?["response"] as? JSONObject) ?? [:]
    }
    private var lastBehavior: String? { lastAnswer["behavior"] as? String }
    private func result() { transport.feed(["type": "result", "subtype": "success", "is_error": false, "result": ""]) }
    private func permission(_ id: String, _ tool: String, _ input: JSONObject) {
        transport.feed(["type": "control_request", "request_id": id,
                        "request": ["subtype": "can_use_tool", "tool_name": tool, "input": input, "tool_use_id": "t-\(id)"]])
    }

    // MARK: The list

    @Test func theListIsEveryConversationWithItsProjectAndHowItStands() async throws {
        guard case .conversations(let launch, let list) = try await ask(.list) else { Issue.record("not a list"); return }
        #expect(launch == service.launch && !launch.isEmpty)
        #expect(list.map(\.id) == [session, SessionContract.sessionID(for: other.id)])
        #expect(list[0] == WireSummary(id: session, project: "project", folder: "project", provider: "claude", agentName: "Claude",
                                       title: "New Conversation", phase: .idle, waiting: false))
        #expect(list[1].project == "claudia › server" && list[1].folder == "elsewhere" && list[1].title == "Another")
        #expect(await service.sessionCount() == 2)
    }

    @Test func devicesAreToldWhenTheListChanges() async throws {
        service.start()
        defer { service.stop() }
        var changes = service.changes.makeAsyncIterator()
        service.checkList()   // nothing changed: nothing said
        hosted.list.removeLast()
        service.checkList()
        await changes.next()
        guard case .conversations(_, let list) = try await ask(.list) else { return }
        #expect(list.count == 1)
        // And when one starts working.
        conversation.post("hi")
        service.checkList()
        await changes.next()
    }

    // MARK: Nothing until a device asks

    @Test func nothingIsObservedOrKeptUntilADeviceAsksAndNothingAfterItStops() async throws {
        _ = try await ask(.list)
        _ = try await service.descriptor(for: sessionID)
        #expect(conversation.linkObserver == nil)
        _ = try await service.eventLog(for: sessionID)
        #expect(conversation.linkObserver != nil && other.linkObserver == nil)
        service.stop()
        #expect(conversation.linkObserver == nil)
    }

    @Test func aConversationThatClosedIsLetGo() async throws {
        _ = try await service.eventLog(for: sessionID)
        hosted.list.removeFirst()
        service.checkList()
        #expect(conversation.linkObserver == nil)
        await #expect(throws: ProtocolError.self) { _ = try await service.eventLog(for: sessionID) }
    }

    // MARK: Following

    @Test func theLogStartsWithTheTranscriptAsItStands() async throws {
        conversation.post("hello")
        await settle()
        echo(); reply("Hi there."); result()
        await settle()
        conversation.post("and again")   // a turn in mid-stream when the device arrives
        await settle()
        echo()
        transport.feed(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "msg_2"]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_start", "index": 0, "content_block": ["type": "text"]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Par"]]])
        await settle()

        let log = try await service.eventLog(for: sessionID)
        #expect(try await service.eventLog(for: sessionID) === log)
        #expect(try mirror(log) == lines(conversation))
        #expect(lines(conversation).last == "assistant | Par |  | - | false")
        guard case .state(let state)? = try events(log).last?.kind else { Issue.record("no state"); return }
        #expect(state.phase == .working && state.title == "hello")

        // What streams next continues the same block.
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "tial"]]])
        transport.feed(["type": "assistant", "uuid": "entry-2", "message": ["id": "msg_2", "content": [["type": "text", "text": "Partial"]]]])
        result()
        await settle()
        #expect(try mirror(log) == lines(conversation))
        #expect(lines(conversation).last == "assistant | Partial |  | - | true")
    }

    @Test func aPromptSentByADeviceIsItsOwnTurnAndTheMacsDraftStays() async throws {
        let log = try await service.eventLog(for: sessionID)
        conversation.draft = "half a thought"
        #expect(try await ask(.send(session: session, text: "  run the tests \n")) == .ok)
        #expect(conversation.draft == "half a thought")
        #expect(conversation.items.map(\.text) == ["run the tests"] && conversation.phase == .working)
        await settle()
        let sent = transport.written.last { $0["type"] as? String == "user" }
        #expect((sent?["message"] as? JSONObject)?["content"] as? String == "run the tests")
        guard case .prompt(let p)? = try events(log).first(where: { if case .prompt = $0.kind { true } else { false } })?.kind else {
            Issue.record("no prompt event"); return
        }
        #expect(p.text == "run the tests" && !p.queued && p.id == sent?["uuid"] as? String)

        echo(); reply("All 227 pass."); result()
        await settle()
        #expect(try mirror(log) == lines(conversation))
        let all = try updates(log)
        #expect(all.contains(.promptTakenUp(id: p.id)))
        // The two pieces it streamed in are one entry.
        #expect(all.compactMap { if case .blockDelta(_, let t) = $0 { t } else { nil } } == ["All 227 pass."])
        // The turn's end carries the time the Mac shows under it.
        let ends: [Int?] = all.compactMap { if case .turnEnded(nil, let s) = $0 { .some(s) } else { nil } }
        #expect(ends.count == 1 && ends[0] != nil && ends[0] == conversation.items.last?.turnDuration)
        // Each state is the whole of it (phase, title, model, mode), sent when any of them changes.
        let states = try events(log).compactMap { if case .state(let s) = $0.kind { s } else { nil } }
        var phases: [WirePhase] = []
        for s in states where phases.last != s.phase { phases.append(s.phase) }
        #expect(phases == [.idle, .working, .idle])
        #expect(states.first?.title == "New Conversation" && states.last?.title == "run the tests")
    }

    @Test func aPromptWhileATurnRunsIsQueued() async throws {
        let log = try await service.eventLog(for: sessionID)
        _ = try await ask(.send(session: session, text: "first"))
        await settle()
        _ = try await ask(.send(session: session, text: "second"))
        let prompts = try events(log).compactMap { if case .prompt(let p) = $0.kind { p } else { nil } }
        #expect(prompts.map(\.text) == ["first", "second"] && prompts.map(\.queued) == [false, true])
    }

    @Test func linesRapWritesItselfAreSentAndTheAgentsAreNotSentTwice() async throws {
        let log = try await service.eventLog(for: sessionID)
        _ = try await ask(.send(session: session, text: "count to 300"))
        await settle()
        echo()
        transport.feed(["type": "system", "subtype": "local_command_output", "content": "A line from Claude Code"])
        await settle()
        #expect(try await ask(.interrupt(session: session)) == .ok)
        await settle()
        result()
        await settle()
        let notices = try updates(log).compactMap { if case .notice(let t) = $0 { t } else { nil } }
        #expect(notices.count == 2, "\(notices)")
        #expect(notices.first == "A line from Claude Code")
        #expect(notices.last?.hasPrefix("Interrupted") == true)
        #expect(try mirror(log) == lines(conversation))
        #expect(transport.written.contains { ($0["request"] as? JSONObject)?["subtype"] as? String == "interrupt" })
    }

    @Test func anEventTooLargeForOneFrameIsSentInPartsAndArrivesWhole() async throws {
        let log = try await service.eventLog(for: sessionID)
        _ = try await ask(.send(session: session, text: "write a big file"))
        await settle()
        echo()
        let big = String(repeating: "a line of a large file\n", count: 10_000)
        transport.feed(["type": "assistant", "uuid": "e", "message": ["id": "m", "content": [
            ["type": "tool_use", "id": "toolu_big", "name": "Write", "input": ["file_path": "/tmp/project/big.txt", "content": big]]]]])
        await settle()
        #expect(log.retained().allSatisfy { $0.payload.count <= SessionContract.maxPayloadBytes })
        let tool = try updates(log).compactMap { if case .tool(let t) = $0 { t } else { nil } }.last
        #expect(tool?.name == "Write" && tool?.input["content"]?.string == big)
    }

    // MARK: What streams is joined

    private func delta(_ index: Int, _ delta: JSONObject) {
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": index, "delta": delta]])
    }

    @Test func aLargeWriteIsAFewEntriesNotOneForEachPieceOfItsInput() async throws {
        let log = try await service.eventLog(for: sessionID)
        _ = try await ask(.send(session: session, text: "write a big file"))
        await settle()
        echo()
        let before = log.retained().count
        // As the device session saw it: 58,661 bytes of input in 11,570 pieces.
        let content = String(repeating: "a line of a large file\n", count: 2_550)
        let input: JSONObject = ["file_path": "/tmp/project/big.txt", "content": content]
        transport.feed(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "m"]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_start", "index": 0,
                                                          "content_block": ["type": "tool_use", "id": "toolu_big", "name": "Write"]]])
        var streamed = 0
        for _ in 0..<11_570 {
            delta(0, ["type": "input_json_delta", "partial_json": "12345"])
            streamed += 5
        }
        transport.feed(["type": "assistant", "uuid": "e", "message": ["id": "m", "content": [
            ["type": "tool_use", "id": "toolu_big", "name": "Write", "input": input]]]])
        // Its result, with Claude Code's own (which repeats the file).
        transport.feed(["type": "user", "uuid": "r", "message": ["role": "user", "content": [
            ["type": "tool_result", "tool_use_id": "toolu_big", "content": "File created successfully at: /tmp/project/big.txt"]]],
            "tool_use_result": ["type": "create", "filePath": "/tmp/project/big.txt", "content": content]])
        result()
        await settle()

        let entries = log.retained().count - before
        #expect(entries < 20, "\(entries) entries")
        let all = try updates(log)
        let counts = all.compactMap { if case .inputDelta(let n) = $0 { n } else { nil } }
        #expect(counts.reduce(0, +) == streamed && counts.count <= 2)
        // The counts come before the settled call, which has the input whole.
        let order = all.compactMap { u -> String? in
            switch u {
            case .inputDelta: "count"
            case .tool: "tool"
            case .toolResult: "result"
            default: nil
            }
        }
        #expect(order.first == "count" && order.suffix(2) == ["tool", "result"])
        // The result is its text: the tool's own result would be the file a second time.
        guard case .toolResult(_, let text, _, let raw, _)? = all.last(where: { if case .toolResult = $0 { true } else { false } }) else {
            Issue.record("no result"); return
        }
        #expect(text.hasPrefix("File created") && raw == nil)
        let size = log.retained().suffix(entries).map(\.payload.count)
        #expect(size.filter { $0 > 2_048 }.count == 2, "only the call itself is large (two parts): \(size)")
        #expect(try mirror(log) == lines(conversation))
    }

    @Test func aStreamedReplyIsJoinedUpToAKilobyteAndSentBeforeWhateverHappensNext() async throws {
        // (Not by the clock here: that's the next test.)
        let service = LinkSessionService(hosted: { [hosted] in hosted.list }, textDelay: .seconds(60), inputDelay: .seconds(60))
        let log = try await service.eventLog(for: sessionID)
        _ = try await service.call(try WireRequest.send(session: session, text: "count").data(), from: device)
        await settle()
        echo()
        transport.feed(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "m"]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking"]]])
        delta(0, ["type": "thinking_delta", "thinking": "Hm"])
        delta(0, ["type": "thinking_delta", "thinking": "m."])
        // Another block starts: the first one's text is sent before it.
        transport.feed(["type": "stream_event", "event": ["type": "content_block_start", "index": 1, "content_block": ["type": "text"]]])
        var said = ""
        for i in 1...600 {
            delta(1, ["type": "text_delta", "text": "\(i) "])
            said += "\(i) "
        }
        await settle()
        let streamed = try updates(log)
        let pieces = streamed.compactMap { if case .blockDelta(_, let t) = $0 { t } else { nil } }
        #expect(pieces.first == "Hmm.")
        // 2,292 characters: two entries of a kilobyte so far, and the rest waiting.
        #expect(pieces.count == 3 && pieces.dropFirst().allSatisfy { $0.utf8.count >= 1_024 && $0.utf8.count < 1_040 })
        let kinds = streamed.suffix(4).map { u -> String in
            switch u {
            case .blockStarted: "start"
            case .blockDelta: "delta"
            default: "other"
            }
        }
        #expect(kinds == ["delta", "start", "delta", "delta"])

        // Interrupted mid-stream: what was waiting comes first, then the line.
        _ = try await service.call(try WireRequest.interrupt(session: session).data(), from: device)
        result()
        await settle()
        let after = try updates(log).compactMap { if case .blockDelta(_, let t) = $0 { t } else { nil } }
        #expect(after.dropFirst().joined() == said)
        #expect(try mirror(log) == lines(conversation))
    }

    @Test func whatStreamedIsSentAfterAMomentWhenNothingElseHappens() async throws {
        let quick = LinkSessionService(hosted: { [hosted] in hosted.list }, textDelay: .milliseconds(30), inputDelay: .milliseconds(30))
        let log = try await quick.eventLog(for: sessionID)
        conversation.post("go")
        await settle()
        echo()
        transport.feed(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "m"]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_start", "index": 0, "content_block": ["type": "text"]]])
        await settle()
        let before = log.retained().count
        delta(0, ["type": "text_delta", "text": "Wor"])
        delta(0, ["type": "text_delta", "text": "king"])
        #expect(log.retained().count == before)
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.retained().count == before + 1)
        #expect(try updates(log).last == .blockDelta(id: try #require(conversation.streaming.keys.first), text: "Working"))
        // And again for what streams after it.
        delta(0, ["type": "text_delta", "text": " on it"])
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.retained().count == before + 2)
        #expect(try mirror(log) == lines(conversation))
    }

    @Test func aToolsOwnResultCrossesOnlyWhenItIsSmall() throws {
        let small: JSONObject = ["stdout": "a.md", "interrupted": false]
        guard case .toolResult(_, _, _, let kept, _) = AgentUpdate.toolResult(id: "t", text: "a.md", isError: false, raw: small, parent: nil).wire
        else { return }
        #expect(kept?["stdout"]?.string == "a.md")
        let large: JSONObject = ["type": "create", "content": String(repeating: "x", count: 3_000)]
        guard case .toolResult(_, let text, _, let dropped, _) = AgentUpdate.toolResult(id: "t", text: "File created", isError: false, raw: large,
                                                                                         parent: nil).wire else { return }
        #expect(text == "File created" && dropped == nil)
        // The same in a transcript as it stands (what a device that arrives later is sent).
        let item = ConversationItem.tool(id: "t", name: "Write", input: ["file_path": "/tmp/a"], finalized: true)
        item.result = "File created"
        item.toolUseResult = large
        let c = Conversation(cwd: "/tmp/project", makeSession: { _, _ in fatalError() })
        c.items = [item]
        let results = c.wireTranscript.compactMap { e -> JSONValue?? in
            if case .update(.toolResult(_, _, _, let raw, _)) = e.kind { .some(raw) } else { nil }
        }
        #expect(results.count == 1 && results[0] == nil)
    }

    // MARK: Permission requests

    @Test func aRequestIsOfferedWithItsChoicesAndAnsweredByOne() async throws {
        let log = try await service.eventLog(for: sessionID)
        _ = try await ask(.send(session: session, text: "push it"))
        await settle()
        permission("r1", "Bash", ["command": "git push origin main"])
        await settle()
        let asked = try events(log).compactMap { if case .permissionRequested(let p) = $0.kind { p } else { nil } }
        #expect(asked.count == 1)
        #expect(asked[0].id == "r1" && asked[0].toolName == "Bash" && asked[0].summary == "git push origin main")
        #expect(asked[0].choices.map(\.id) == ["allow", "deny"])
        // The descriptor says it's waiting, and so does the list.
        let d = try WireDescriptor(data: try await service.descriptor(for: sessionID))
        #expect(d.requests == asked && d.summary.waiting && d.launch == service.launch)

        await #expect(throws: ProtocolError.self) { _ = try await ask(.respond(session: session, request: "r1", choice: "always")) }
        await #expect(throws: ProtocolError.self) { _ = try await ask(.respond(session: session, request: "r9", choice: "allow")) }
        #expect(conversation.requests.count == 1)

        #expect(try await ask(.respond(session: session, request: "r1", choice: "allow")) == .ok)
        #expect(conversation.requests.isEmpty)
        #expect(lastBehavior == "allow")
        await settle()
        #expect(try events(log).contains { $0.kind == .permissionCancelled(id: "r1") })
        // Answered: a second answer finds nothing waiting.
        await #expect(throws: ProtocolError.self) { _ = try await ask(.respond(session: session, request: "r1", choice: "allow")) }
    }

    @Test func aRequestAnsweredOnTheMacOrWithdrawnIsCancelledForTheDevice() async throws {
        let log = try await service.eventLog(for: sessionID)
        conversation.post("go")
        await settle()
        permission("r1", "Write", ["file_path": "/tmp/project/a.txt", "content": "a"])
        permission("r2", "Bash", ["command": "ls"])
        await settle()
        conversation.respond(to: conversation.requests[0], .allow())
        transport.feed(["type": "control_cancel_request", "request_id": "r2"])
        await settle()
        let kinds = try events(log).map(\.kind)
        #expect(kinds.contains(.permissionCancelled(id: "r1")) && kinds.contains(.permissionCancelled(id: "r2")))
        #expect(try WireDescriptor(data: try await service.descriptor(for: sessionID)).requests.isEmpty)
    }

    @Test func approvingAPlanFromADeviceSetsItsMode() async throws {
        conversation.post("plan it")
        await settle()
        permission("r1", "ExitPlanMode", ["plan": "1. Do it"])
        await settle()
        #expect(try await ask(.respond(session: session, request: "r1", choice: "plan-acceptEdits")) == .ok)
        #expect(conversation.permissionMode == "acceptEdits")
        let rule = (lastAnswer["updatedPermissions"] as? [JSONObject])?.first
        let mode = rule?["mode"] as? String
        #expect(lastBehavior == "allow" && mode == "acceptEdits")
    }

    // MARK: Model and mode

    @Test func aDeviceMayChooseAModelOrModeTheConversationOffersAndNoOther() async throws {
        conversation.startIfNeeded()
        await settle()
        let log = try await service.eventLog(for: sessionID)
        let d = try WireDescriptor(data: try await service.descriptor(for: sessionID))
        #expect(d.models.map(\.value) == ["opus", "haiku"])
        // The modes in the Mac's own menu, the one that never asks included.
        #expect(d.modes.map(\.id) == conversation.menuModes.map(\.id) && d.modes.contains { $0.id == "bypassPermissions" })

        #expect(try await ask(.setModel(session: session, model: "haiku")) == .ok)
        #expect(conversation.model == "haiku")
        #expect(try await ask(.setMode(session: session, mode: "plan")) == .ok)
        #expect(conversation.permissionMode == "plan")
        await settle()
        guard case .state(let state)? = try events(log).last?.kind else { Issue.record("no state"); return }
        #expect(state.model == "haiku" && state.mode == "plan")

        await #expect(throws: ProtocolError.self) { _ = try await ask(.setModel(session: session, model: "gpt-9")) }
        await #expect(throws: ProtocolError.self) { _ = try await ask(.setMode(session: session, mode: "dontAsk")) }
        #expect(conversation.model == "haiku" && conversation.permissionMode == "plan")
    }

    @Test func aDeviceIsToldWhenTheModelsOrModesItMayChooseChange() async throws {
        // Before the agent starts: the list kept from last time (here, none).
        conversation.models = []
        let log = try await service.eventLog(for: sessionID)
        func states() throws -> [WireState] { try events(log).compactMap { if case .state(let s) = $0.kind { s } else { nil } } }
        let first = try #require(try states().first)
        #expect(first.models == conversation.wireModels && first.modes == conversation.wireModes)
        let listed = try states().count

        conversation.startIfNeeded()
        await settle()
        // The agent said what it has: the list comes with a state, without attaching again.
        let told = try #require(try states().dropFirst(listed).last { $0.models != nil })
        #expect(told.models?.map(\.value) == ["opus", "haiku"] && told.models?.map(\.name) == ["Opus 5.5", "Haiku 5.5"])
        #expect(try WireDescriptor(data: try await service.descriptor(for: sessionID)).models == told.models)

        // A state for anything else doesn't repeat the lists.
        _ = try await ask(.setModel(session: session, model: "haiku"))
        await settle()
        let last = try #require(try states().last)
        #expect(last.model == "haiku" && last.models == nil && last.modes == nil)

        // A mode that becomes available (auto, once the agent offers it) is told the same way.
        let modesBefore = conversation.wireModes
        conversation.noteModeChange("auto")
        await settle()
        if conversation.wireModes != modesBefore {
            #expect(try states().last?.modes == conversation.wireModes)
        }
    }

    @Test func beforeTheAgentStartsTheModelIsTheOneItWillStartWith() {
        let c = Conversation(cwd: "/tmp/project", pickedModel: "haiku", makeSession: { _, _ in fatalError() })
        #expect(c.model == nil && c.wireState.model == "haiku")
    }

    @Test func aStateWithoutListsReadsAsItDidBeforeTheyWereAdded() throws {
        let bare = try SessionContract.encode(WireState(phase: .idle, title: "t", model: nil, mode: "default"))
        #expect(String(decoding: bare, as: UTF8.self) == #"{"mode":"default","phase":"idle","title":"t"}"#)
        let with = WireState(phase: .idle, title: "t", model: "opus", mode: "default", models: [WireModel(value: "opus", name: "Opus 5.5")],
                             modes: [])
        #expect(try SessionContract.decode(WireState.self, from: try SessionContract.encode(with)) == with)
    }

    // MARK: Refusals

    @Test func whatCantBeDoneIsRefusedWithAReason() async throws {
        func code(_ f: () async throws -> Void) async -> ProtocolError.Code? {
            do { try await f(); return nil } catch let e as ProtocolError { return e.code } catch { return nil }
        }
        let unknown = SessionContract.sessionID(for: UUID())
        #expect(await code { _ = try await ask(.send(session: unknown, text: "hi")) } == .notFound)
        #expect(await code { _ = try await ask(.interrupt(session: "ses_nonsense")) } == .notFound)
        #expect(await code { _ = try await service.eventLog(for: SessionID(unchecked: unknown)) } == .notFound)
        #expect(await code { _ = try await service.descriptor(for: SessionID(unchecked: unknown)) } == .notFound)
        #expect(await code { _ = try await ask(.send(session: session, text: "  \n ")) } == .invalid)
        #expect(await code { _ = try await ask(.send(session: session, text: String(repeating: "x", count: 40_000))) } == .tooLarge)
        #expect(await code { _ = try await service.call(Data("{}".utf8), from: device) } == .invalid)
        #expect(conversation.items.isEmpty)
    }

    // MARK: Attention (a notification on a device that isn't connected)

    @Test func theLinkIsToldAtOnceWhenARequestStartsOrStopsWaiting() async throws {
        var told = 0
        service.attentionChanged = { told += 1 }
        service.start()
        defer { service.stop() }
        conversation.post("push it")
        await settle()
        #expect(told == 0)
        permission("r1", "Bash", ["command": "git push"])
        await settle()
        #expect(told == 1 && conversation.requests.count == 1)
        // Answered on the Mac: told again, and nothing waits when the link asks.
        conversation.respond(to: conversation.requests[0], .deny(message: "no"))
        await settle()
        #expect(told == 2)
        #expect(await service.blocked().isEmpty)
        // A conversation this Mac isn't offering to devices says nothing.
        let other = Conversation(cwd: "/tmp/elsewhere", makeSession: { _, _ in fatalError() })
        other.requests = [conversation.requests.first].compactMap { $0 }
        NotificationCenter.default.post(name: Conversation.requestsChanged, object: other)
        #expect(told == 2)
        // Stopped: nothing is heard.
        service.stop()
        NotificationCenter.default.post(name: Conversation.requestsChanged, object: conversation)
        #expect(told == 2)
    }

    @Test func aWaitingConversationIsOfferedForAttentionAndAnsweredByALabel() async throws {
        #expect(await service.blocked().isEmpty)
        conversation.post("push it")
        await settle()
        permission("r1", "Bash", ["command": "git push"])
        await settle()
        let blocked = await service.blocked()
        #expect(blocked.count == 1)
        #expect(blocked[0].sessionID == sessionID && blocked[0].title == "push it" && blocked[0].program == "Claude")
        #expect(blocked[0].message == "git push" && blocked[0].choices == ["Allow once", "Deny"])
        await #expect(throws: ProtocolError.self) { try await service.answer(sessionID, "Always allow") }
        try await service.answer(sessionID, "Deny")
        #expect(conversation.requests.isEmpty)
        #expect(lastBehavior == "deny")
        #expect(await service.blocked().isEmpty)
    }

    @Test func eachWaitingRequestIsItsOwnAttentionAndAnAnswerReachesTheOneItNames() async throws {
        conversation.post("write two files")
        await settle()
        permission("r1", "Write", ["file_path": "/tmp/project/a.txt", "content": "a"])
        let q: JSONObject = ["question": "Which?", "options": [["label": "A"], ["label": "B"]]]
        permission("r2", "AskUserQuestion", ["questions": [q, q]])   // only the Mac can answer: left out
        permission("r3", "Write", ["file_path": "/tmp/project/b.txt", "content": "b"])
        await settle()
        let blocked = await service.blocked()
        #expect(blocked.map(\.request) == ["r1", "r3"] && Set(blocked.map(\.key)).count == 2)
        #expect(blocked.allSatisfy { $0.sessionID == sessionID && $0.choices == ["Allow once", "Deny"] })
        #expect(blocked[0].message.contains("a.txt") && blocked[1].message.contains("b.txt"))

        // The second is answered; the first still waits.
        try await service.answer(sessionID, request: "r3", "Deny")
        #expect(conversation.requests.map(\.id) == ["r1", "r2"] && lastBehavior == "deny")
        #expect(transport.responses.last?["request_id"] as? String == "r3")
        // Answered already, or never there, or one a device can't answer: nothing else is answered in its place.
        for gone in ["r3", "r9", "r2"] {
            await #expect(throws: ProtocolError.self) { try await service.answer(sessionID, request: gone, "Allow once") }
        }
        await #expect(throws: ProtocolError.self) { try await service.answer(sessionID, request: "r1", "Always allow") }
        #expect(conversation.requests.count == 2)
        // Naming none (a device on an older link): the first.
        try await service.answer(sessionID, "Allow once")
        #expect(conversation.requests.map(\.id) == ["r2"] && lastBehavior == "allow")
        #expect(await service.blocked().isEmpty)
    }

    @Test func anAttentionOffersTheCardsChoicesAndADeviceMayAlwaysAllowAsTheCardDoes() async throws {
        let log = try await service.eventLog(for: sessionID)
        conversation.post("push it")
        await settle()
        let rule: JSONObject = ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "git push:*"]], "destination": "localSettings"]
        transport.feed(["type": "control_request", "request_id": "r1", "request": [
            "subtype": "can_use_tool", "tool_name": "Bash", "input": ["command": "git push"], "tool_use_id": "t1", "permission_suggestions": [rule]]])
        permission("r2", "ExitPlanMode", ["plan": "1. Do it"])
        let q: JSONObject = ["question": "Which?", "options": [["label": "A"], ["label": "B"]]]
        permission("r3", "AskUserQuestion", ["questions": [q]])
        await settle()

        let blocked = await service.blocked()
        #expect(blocked.map(\.request) == ["r1", "r2", "r3"])
        // The project as the card names it (here the hosted project's own name).
        #expect(blocked[0].choices == ["Allow once", "Always allow git push in project", "Deny"])
        #expect(blocked[2].choices == ["A", "B", "Skip"])

        // In the app the device is offered the same three, and "always" allows with Claude Code's rule.
        let asked = try events(log).compactMap { if case .permissionRequested(let p) = $0.kind { p } else { nil } }.first { $0.id == "r1" }
        #expect(asked?.choices.map(\.id) == ["allow", "always", "deny"] && asked?.choices[1].kind == .allowAlways)
        #expect(asked?.choices[1].label == "Always allow git push in project")
        #expect(try await ask(.respond(session: session, request: "r1", choice: "always")) == .ok)
        let answered = transport.responses.last { $0["request_id"] as? String == "r1" }?["response"] as? JSONObject
        #expect(answered?["behavior"] as? String == "allow")
        #expect((answered?["updatedPermissions"] as? NSArray)?.isEqual([rule]) == true)
        #expect(conversation.requests.map(\.id) == ["r2", "r3"])
    }

    @Test func aRequestOnlyTheMacCanAnswerIsNotOfferedForAttention() async throws {
        conversation.post("ask me")
        await settle()
        let q: JSONObject = ["question": "Which?", "options": [["label": "A"], ["label": "B"]]]
        permission("r1", "AskUserQuestion", ["questions": [q, q]])
        await settle()
        #expect(conversation.requests.count == 1)
        #expect(await service.blocked().isEmpty)
        #expect(try WireDescriptor(data: try await service.descriptor(for: sessionID)).requests.first?.choices.isEmpty == true)
    }
}
