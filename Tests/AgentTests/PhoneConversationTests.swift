import Foundation
import RapLinkCore
import RapLinkHost
import RapSessionContract
import Testing

/// The phone following a conversation (RapPhone/Logic/PhoneConversation.swift) against the
/// Mac's real `LinkSessionService`, across the link in one process (`LoopbackLink`). The
/// phone's transcript is compared with the Mac's own, item for item: it's built by the same
/// `Transcript`, from what crossed.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PhoneConversationTests {
    let transport = ScriptedTransport()
    let conversation: Conversation
    let hosted: PhoneListTests.Hosted
    let service: LinkSessionService
    let link: LoopbackLink

    init() {
        let t = transport
        transport.answers = [
            "initialize": ["claude_code_version": "2.1.348", "current_permission_mode": "default",
                           "models": [["value": "opus", "displayName": "Opus 5.5"], ["value": "haiku", "displayName": "Haiku 5.5"]]],
            "set_model": [:], "set_permission_mode": ["mode": "plan"], "interrupt": [:], "get_context_usage": ["percentage": 12.5],
        ]
        conversation = Conversation(cwd: "/tmp/project", makeSession: { _, _ in ClaudeCodeSession(transport: t) })
        let h = PhoneListTests.Hosted()
        h.list = [HostedConversation(conversation: conversation, project: "project")]
        hosted = h
        service = LinkSessionService(hosted: { h.list })
        link = LoopbackLink(sessions: service)
    }

    private var id: String { SessionContract.sessionID(for: conversation.id) }

    private func phone(on link: LoopbackLink? = nil) async throws -> PhoneListTests.Phone {
        PhoneListTests.Phone(try await (link ?? self.link).connect(contract: SessionContract.id))
    }

    private func eventually(_ what: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if what() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return what()
    }

    /// An item as it shows: what it says, whether it's settled, the turn's time under it,
    /// whether it waits in the queue.
    static func lines(_ items: [ConversationItem]) -> [String] {
        items.map {
            "\($0.kind) | \($0.text) | \($0.toolName) | \($0.result ?? "-") | \($0.finalized) | \($0.endsTurn) | \($0.turnDuration.map(String.init) ?? "-") | \($0.queued) | \($0.children.count)"
        }
    }
    private var mac: [String] { Self.lines(conversation.items) }
    private func same(_ c: PhoneConversation) -> Bool { Self.lines(c.transcript.items) == mac }

    private func echo() {
        let users = transport.written.filter { $0["type"] as? String == "user" }
        transport.feed(["type": "user", "isReplay": true, "uuid": users.last!["uuid"]!, "message": ["role": "user", "content": "x"]])
    }
    private func stream(_ pieces: [String], message: String) {
        transport.feed(["type": "stream_event", "event": ["type": "message_start", "message": ["id": message]]])
        transport.feed(["type": "stream_event", "event": ["type": "content_block_start", "index": 0, "content_block": ["type": "text"]]])
        for p in pieces {
            transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": p]]])
        }
    }
    private func settled(_ text: String, message: String) {
        transport.feed(["type": "assistant", "uuid": "entry-\(message)", "message": ["id": message, "content": [["type": "text", "text": text]]]])
    }
    private func result() { transport.feed(["type": "result", "subtype": "success", "is_error": false, "result": ""]) }
    private func turn(_ prompt: String, _ reply: String, message: String) async {
        conversation.post(prompt)
        await settle()
        echo()
        stream([String(reply.prefix(3)), String(reply.dropFirst(3))], message: message)
        settled(reply, message: message)
        result()
        await settle()
    }

    // MARK: -

    @Test func anOpenedConversationShowsTheMacsTranscriptAndThenWhatHappens() async throws {
        await turn("hello", "Hi there.", message: "m1")
        let p = try await phone()
        #expect(await eventually { p.sessions.listed })
        let c = p.sessions.open(id)
        #expect(c.following == .opening && c.title == "hello")
        #expect(await eventually { c.following == .following && same(c) })
        #expect(c.transcript.items.count == 2 && c.transcript.items[1].endsTurn && c.transcript.items[1].turnDuration != nil)
        let (ended, onMac) = (c.transcript.items[1].finishedAt, conversation.items[1].finishedAt)
        #expect(ended != nil && onMac != nil && abs(ended!.timeIntervalSince(onMac!)) < 0.001)
        #expect(c.phase == .idle && c.mode == "default" && c.models.map(\.value) == ["opus", "haiku"] && !c.incomplete)
        #expect(p.sessions.open(id) === c)

        // A turn as it happens: working while it streams, the reply unfinished until it settles.
        conversation.post("and again")
        await settle()
        echo()
        stream(["Once ", "more"], message: "m2")
        #expect(await eventually { c.phase == .working && c.transcript.items.last?.text == "Once more" })
        #expect(c.transcript.items.last?.finalized == false && c.transcript.activity.step == .writing)
        settled("Once more.", message: "m2")
        result()
        #expect(await eventually { c.phase == .idle && same(c) })
        #expect(c.transcript.items.count == 4 && c.title == "hello" && c.skipped == 0 && c.startedOver == 0)
        await p.stop()
    }

    @Test func whatThePhoneAsksIsDoneOnTheMacAndShownOnBoth() async throws {
        conversation.startIfNeeded()
        await settle()
        let p = try await phone()
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following })

        // A prompt from the phone is the Mac's turn, and comes back as the transcript's.
        #expect(await c.send("push it"))
        #expect(conversation.items.map(\.text) == ["push it"])
        #expect(await eventually { c.phase == .working && same(c) })

        // One sent while that runs waits in the queue on both, until it's taken up.
        #expect(await c.send("then tag it"))
        #expect(await eventually { c.transcript.items.last?.queued == true && same(c) })
        let queued = transport.written.last { $0["type"] as? String == "user" }!["uuid"] as! String
        transport.feed(["type": "user", "isReplay": true, "uuid": queued, "message": ["role": "user", "content": "x"]])
        #expect(await eventually { c.transcript.items.last?.queued == false && same(c) })

        // A request reaches the phone with its choices; answered there, it's gone on both.
        transport.feed(["type": "control_request", "request_id": "r1",
                        "request": ["subtype": "can_use_tool", "tool_name": "Bash", "input": ["command": "git push"], "tool_use_id": "t1"]])
        #expect(await eventually { c.requests.map(\.id) == ["r1"] })
        #expect(c.requests[0].summary == "git push" && c.requests[0].choices.map(\.id) == ["allow", "deny"])
        #expect(await c.respond(to: "r1", choice: "allow"))
        #expect(conversation.requests.isEmpty)
        #expect(await eventually { c.requests.isEmpty })

        // Answered on the Mac, it goes away on the phone.
        transport.feed(["type": "control_request", "request_id": "r2",
                        "request": ["subtype": "can_use_tool", "tool_name": "Bash", "input": ["command": "git tag v1"], "tool_use_id": "t2"]])
        #expect(await eventually { c.requests.map(\.id) == ["r2"] })
        conversation.respond(to: conversation.requests[0], .deny(message: "no"))
        #expect(await eventually { c.requests.isEmpty })

        // Model and mode: asked of the Mac, shown when the Mac says so.
        #expect(await c.setModel("haiku"))
        #expect(await c.setMode("plan"))
        #expect(await eventually { c.model == "haiku" && c.mode == "plan" })
        #expect(conversation.model == "haiku" && conversation.permissionMode == "plan")

        // A refusal is said, and nothing is done.
        #expect(await c.setModel("gpt-9") == false)
        #expect(c.refusal == "not one of its models" && conversation.model == "haiku")
        #expect(await c.respond(to: "r2", choice: "allow") == false)

        // Interrupt: the Mac stops the turn, and nothing is left queued on the phone.
        #expect(await c.interrupt())
        #expect(c.refusal == nil)
        result()
        #expect(await eventually { c.phase == .idle && same(c) })
        #expect(c.transcript.items.contains { $0.kind == .notice && $0.text.hasPrefix("Interrupted") })
        await p.stop()
    }

    @Test func aToolCallALargeOneAndItsResultReadAsOnTheMac() async throws {
        let p = try await phone()
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following })
        conversation.post("write a big file")
        await settle()
        echo()
        let big = String(repeating: "a line of a large file\n", count: 10_000)   // 230 KB: in parts
        transport.feed(["type": "assistant", "uuid": "e", "message": ["id": "m", "content": [
            ["type": "tool_use", "id": "toolu_big", "name": "Write", "input": ["file_path": "/tmp/project/big.txt", "content": big]]]]])
        transport.feed(["type": "user", "uuid": "r", "message": ["role": "user", "content": [
            ["type": "tool_result", "tool_use_id": "toolu_big", "content": "File created successfully"]]]])
        result()
        #expect(await eventually { c.phase == .idle && same(c) })
        let tool = c.transcript.items.first { $0.kind == .tool }
        #expect(tool?.toolName == "Write" && tool?.input["content"] as? String == big && tool?.result == "File created successfully")
        #expect(ToolInfo.line("Write", tool?.input ?? [:], cwd: "/tmp/project") == "Write(big.txt)")
        #expect(c.skipped == 0)
        await p.stop()
    }

    @Test func aLostConnectionIsResumedWithoutStartingOver() async throws {
        let p = try await phone()
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following })
        conversation.post("count")
        await settle()
        echo()
        stream(["One, ", "two, "], message: "m1")
        #expect(await eventually { c.transcript.items.last?.text == "One, two, " })
        let built = c.transcript

        await link.dropConnections()
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "three."]]])
        settled("One, two, three.", message: "m1")
        result()
        #expect(await eventually { c.phase == .idle && same(c) })
        #expect(c.transcript === built && c.startedOver == 0 && c.transcript.items.count == 2)
        await p.stop()
    }

    @Test func afterTheMacRestartsTheConversationIsReadAgainOnce() async throws {
        await turn("hello", "Hi there.", message: "m1")
        let p = try await phone()
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following && same(c) })
        let built = c.transcript

        let h = hosted
        let again = LinkSessionService(hosted: { h.list })
        await link.restart(sessions: again)
        #expect(await eventually { c.transcript !== built && same(c) })
        await turn("and again", "Once more.", message: "m2")
        #expect(await eventually { same(c) })
        #expect(c.transcript.items.count == 4 && c.startedOver == 1 && c.following == .following)
        await p.stop()
    }

    @Test func aLogThatLostItsBeginningIsShownFromWhereItStartsAndSaysSo() async throws {
        let h = hosted
        let short = LinkSessionService(hosted: { h.list }, retention: 6)
        let link = LoopbackLink(sessions: short)
        for i in 1...4 { await turn("prompt \(i)", "Reply \(i).", message: "m\(i)") }
        let p = try await phone(on: link)
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following && c.phase == .idle && !c.transcript.items.isEmpty })
        await settle()
        // It doesn't ask again for what's gone, and what it has is the transcript's end.
        #expect(c.incomplete && c.startedOver == 0)
        #expect(c.transcript.items.last?.text == "Reply 4." && c.transcript.items.count < conversation.items.count)
        await p.stop()
    }

    @Test func aGapStartsTheConversationOver() async throws {
        await turn("hello", "Hi there.", message: "m1")
        let p = try await phone()
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following && same(c) })
        let built = c.transcript
        // (The link reports one when events it should have delivered are gone.)
        p.sessions.take(.gap(SessionID(unchecked: id), from: 3, to: 5), from: p.client)
        #expect(c.transcript !== built && c.transcript.items.isEmpty)
        #expect(await eventually { same(c) })
        #expect(c.startedOver == 1 && c.following == .following)
        await p.stop()
    }

    @Test func whatNobodyOpenedIsNotFollowedAndAClosedOneIsLetGo() async throws {
        let p = try await phone()
        p.sessions.keeps = 0
        #expect(await eventually { p.sessions.listed })
        // As the link does by itself after the app relaunches: an attach nobody here asked for.
        try await p.client.attach(SessionID(unchecked: id), afterSeq: 0)
        var points = await p.client.resumePoints()
        for _ in 0..<200 where points[SessionID(unchecked: id)] != nil {
            try? await Task.sleep(for: .milliseconds(10))
            points = await p.client.resumePoints()
        }
        #expect(points[SessionID(unchecked: id)] == nil)

        // Opened, then closed on the phone: detached again.
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following })
        p.sessions.close(id)
        for _ in 0..<200 {
            points = await p.client.resumePoints()
            if points[SessionID(unchecked: id)] == nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(points[SessionID(unchecked: id)] == nil && p.sessions.open(id) !== c)
        await p.stop()
    }

    private func detached(_ p: PhoneListTests.Phone) async -> Bool {
        for _ in 0..<200 {
            if await p.client.resumePoints()[SessionID(unchecked: id)] == nil { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func eventsAreTakenTogetherAndInOrder() async throws {
        await turn("hello", "Hi there.", message: "m1")
        let p = try await phone()
        #expect(await eventually { p.sessions.listed })
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following && same(c) })
        // Held back, as while a replay's thousands arrive: nothing changes until they're taken.
        c.batch = .seconds(60)
        await turn("and again", "Once more.", message: "m2")
        try? await Task.sleep(for: .milliseconds(200))
        #expect(c.transcript.items.count == 2 && c.phase == .idle)
        c.flush()
        #expect(same(c) && c.transcript.items.count == 4 && c.phase == .idle && c.skipped == 0)
        // Leaving takes what's waiting first, so coming back asks from the right place.
        await turn("a third", "Yes.", message: "m3")
        try? await Task.sleep(for: .milliseconds(200))
        p.sessions.close(id)
        #expect(c.transcript.items.count == 6)
        c.batch = .milliseconds(30)
        #expect(await detached(p))
        await turn("a fourth", "And this.", message: "m4")
        #expect(p.sessions.open(id) === c)
        #expect(await eventually { same(c) && c.transcript.items.count == 8 })
        #expect(c.startedOver == 0)
        await p.stop()
    }

    @Test func aConversationLeftAndOpenedAgainGoesOnFromWhereItWas() async throws {
        await turn("hello", "Hi there.", message: "m1")
        let p = try await phone()
        #expect(await eventually { p.sessions.listed })
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following && same(c) })
        let built = c.transcript

        // Left: the Mac stops sending it, and what happens meanwhile doesn't arrive.
        p.sessions.close(id)
        #expect(await detached(p))
        await turn("while away", "Noted.", message: "m2")
        #expect(c.transcript.items.count == 2)

        // Opened again: what was built is there at once, and only what was missed is sent.
        #expect(p.sessions.open(id) === c && c.transcript.items.count == 2 && c.following == .following)
        #expect(await eventually { same(c) })
        #expect(c.transcript.items.count == 4 && c.transcript === built && c.startedOver == 0 && c.skipped == 0)

        // And it's followed again.
        await turn("and now", "Here.", message: "m3")
        #expect(await eventually { c.transcript.items.count == 6 && same(c) })
        #expect(c.transcript === built)
        await p.stop()
    }

    @Test func aConversationLeftWhileTheMacRestartsIsReadAgain() async throws {
        await turn("hello", "Hi there.", message: "m1")
        let p = try await phone()
        #expect(await eventually { p.sessions.listed })
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following && same(c) })
        let built = c.transcript
        p.sessions.close(id)
        #expect(await detached(p))

        // The Mac's app starts again: the same conversation, a new log.
        let h = hosted
        await link.restart(sessions: LinkSessionService(hosted: { h.list }))
        #expect(await eventually { p.sessions.connected })
        #expect(p.sessions.open(id) === c)
        #expect(await eventually { c.transcript !== built && c.following == .following && same(c) })
        #expect(c.transcript.items.count == 2)
        await p.stop()
    }

    @Test func aConversationClosedOnTheMacIsGone() async throws {
        let p = try await phone()
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following })
        hosted.list = []
        service.checkList()
        #expect(await eventually { c.following == .gone })
        #expect(await c.send("anyone?") == false)
        await p.stop()
    }

    @Test func anEventFromANewerMacIsSkipped() async throws {
        let p = try await phone()
        let c = p.sessions.open(id)
        #expect(await eventually { c.following == .following })
        let session = SessionID(unchecked: id)
        c.took(SessionEvent(sessionID: session, seq: 900, time: 0, payload: Data(#"{"kind":{"update":{"type":"hologram"}}}"#.utf8)))
        c.took(SessionEvent(sessionID: session, seq: 901, time: 0, payload: try WireEvent(.update(.notice("still here"))).payloads()[0]))
        c.flush()   // events are taken in batches now
        #expect(c.skipped == 1 && c.transcript.items.map(\.text) == ["still here"])
        await p.stop()
    }
}
