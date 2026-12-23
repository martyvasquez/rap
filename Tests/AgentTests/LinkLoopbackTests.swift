import Foundation
import RapLinkCore
import RapLinkHost
import RapSessionContract
import Testing

/// Rap's conversations across the link itself, in one process: rap-link's `LoopbackLink` runs
/// the real host engine around `LinkSessionService` and a real client signs in to it (no
/// iCloud, no QUIC, no second device). What LinkSessionServiceTests reads from the log, this
/// reads as a device receives it: the contract's bytes through the link's frames, an attach's
/// replay, a connection lost and resumed.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LinkLoopbackTests {
    let transport = ScriptedTransport()
    let conversation: Conversation
    let other: Conversation
    let service: LinkSessionService
    let link: LoopbackLink

    init() {
        let t = transport
        transport.answers = [
            "initialize": ["claude_code_version": "2.1.348", "current_permission_mode": "default",
                           "models": [["value": "opus", "displayName": "Opus 5.5"], ["value": "haiku", "displayName": "Haiku 5.5"]]],
            "set_model": [:], "set_permission_mode": ["mode": "plan"], "interrupt": [:], "get_context_usage": ["percentage": 12.5],
        ]
        let c = Conversation(cwd: "/tmp/project", makeSession: { _, _ in ClaudeCodeSession(transport: t) })
        let o = Conversation(cwd: "/tmp/elsewhere", title: "Another", makeSession: { _, _ in fatalError() })
        conversation = c
        other = o
        service = LinkSessionService(hosted: {
            [HostedConversation(conversation: c, project: "project"), HostedConversation(conversation: o, project: "claudia › server")]
        })
        link = LoopbackLink(sessions: service)
    }

    private var session: String { SessionContract.sessionID(for: conversation.id) }
    private var sessionID: SessionID { SessionID(unchecked: session) }

    /// What a device holds: everything the link gave it, in the order it came.
    @MainActor final class Device {
        let client: HostConnection
        private(set) var seqs: [UInt64] = []
        private(set) var events: [WireEvent] = []
        private(set) var attached: [AttachResult] = []
        private(set) var gaps = 0
        private(set) var undecodable = 0
        private var assembler = WireEventAssembler()
        private var listening: Task<Void, Never>?

        init(_ client: HostConnection) {
            self.client = client
            listening = Task { [weak self] in
                for await update in client.updates { self?.took(update) }
            }
        }

        private func took(_ update: HostConnection.Update) {
            switch update {
            case .attached(let r): attached.append(r)
            case .event(let e):
                seqs.append(e.seq)
                do { if let event = try assembler.take(e.payload) { events.append(event) } } catch { undecodable += 1 }
            case .gap: gaps += 1
            default: break
            }
        }

        func ask(_ r: WireRequest) async throws -> WireReply { try WireReply(data: try await client.call(try r.data())) }

        var updates: [WireUpdate] { events.compactMap { if case .update(let u) = $0.kind { u } else { nil } } }
        var states: [WireState] { events.compactMap { if case .state(let s) = $0.kind { s } else { nil } } }

        /// The transcript built from what came, as the contract says to build it.
        var mirror: [String] {
            let c = Conversation(cwd: "/tmp/mirror", makeSession: { _, _ in fatalError() })
            for e in events {
                switch e.kind {
                case .update(.turnEnded): c.apply(.turnEnded(error: nil), live: true)
                case .update(let u): c.apply(AgentUpdate(wire: u), live: true)
                case .prompt(let p): c.apply(.userPrompt(text: p.text, images: []), live: true)
                default: break
                }
            }
            return LinkLoopbackTests.lines(c)
        }

        func stop() async {
            listening?.cancel()
            await client.stop()
        }
    }

    private func device() async throws -> Device { Device(try await link.connect(contract: SessionContract.id)) }

    static func lines(_ c: Conversation) -> [String] {
        c.items.map { "\($0.kind) | \($0.text) | \($0.toolName) | \($0.result ?? "-") | \($0.finalized)" }
    }

    private func eventually(_ what: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if what() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return what()
    }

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

    @Test func aDeviceListsAttachesIsSentTheTranscriptAndThenWhatHappens() async throws {
        await turn("hello", "Hi there.", message: "m1")
        let d = try await device()
        #expect(await d.client.hostContracts?.contains(SessionContract.id) == true)

        guard case .conversations(let launch, let list) = try await d.ask(.list) else { Issue.record("not a list"); return }
        #expect(launch == service.launch)
        #expect(list.map(\.id) == [session, SessionContract.sessionID(for: other.id)])
        #expect(list[0].title == "hello" && list[1].project == "claudia › server")

        // The attach's descriptor is the contract's, and the transcript as it stands follows.
        let attached = try await d.client.attach(sessionID, afterSeq: 0)
        let descriptor = try WireDescriptor(data: attached.descriptor)
        #expect(descriptor.launch == service.launch && descriptor.summary.id == session && descriptor.state.phase == .idle)
        #expect(attached.replayFrom == 1 && !attached.truncated && attached.logEpoch != nil)
        #expect(await eventually { d.mirror == Self.lines(conversation) })
        #expect(d.mirror == ["user | hello |  | - | true", "assistant | Hi there. |  | - | true"])
        let replayed = d.seqs.count
        #expect(d.states.first?.models != nil && d.states.first?.modes == descriptor.modes)

        // Then each thing as it happens.
        await turn("and again", "Once more.", message: "m2")
        #expect(await eventually { d.mirror == Self.lines(conversation) && d.states.last?.phase == .idle })
        #expect(d.mirror.count == 4 && d.seqs.count > replayed)
        #expect(d.seqs == Array(1...UInt64(d.seqs.count)) && d.gaps == 0 && d.undecodable == 0)
        await d.stop()
    }

    @Test func whatADeviceAsksIsDoneOnTheMac() async throws {
        conversation.startIfNeeded()
        await settle()
        let d = try await device()
        _ = try await d.client.attach(sessionID, afterSeq: 0)

        #expect(try await d.ask(.send(session: session, text: "push it")) == .ok)
        #expect(conversation.items.map(\.text) == ["push it"] && conversation.phase == .working)
        #expect(await eventually { d.events.contains { if case .prompt(let p) = $0.kind { p.text == "push it" } else { false } } })

        // A request reaches the device with its choices, and its answer reaches Claude Code.
        await settle()
        transport.feed(["type": "control_request", "request_id": "r1",
                        "request": ["subtype": "can_use_tool", "tool_name": "Bash", "input": ["command": "git push"], "tool_use_id": "t1"]])
        #expect(await eventually { d.events.contains { if case .permissionRequested(let p) = $0.kind { p.id == "r1" } else { false } } })
        guard case .permissionRequested(let asked)? = d.events.last(where: { if case .permissionRequested = $0.kind { true } else { false } })?.kind
        else { return }
        #expect(asked.summary == "git push" && asked.choices.map(\.id) == ["allow", "deny"])
        #expect(try await d.ask(.respond(session: session, request: "r1", choice: "deny")) == .ok)
        #expect(conversation.requests.isEmpty)
        #expect(((transport.responses.last?["response"] as? JSONObject)?["behavior"] as? String) == "deny")
        #expect(await eventually { d.events.contains { $0.kind == .permissionCancelled(id: "r1") } })

        #expect(try await d.ask(.setModel(session: session, model: "haiku")) == .ok)
        #expect(try await d.ask(.setMode(session: session, mode: "plan")) == .ok)
        #expect(conversation.model == "haiku" && conversation.permissionMode == "plan")
        #expect(await eventually { d.states.last?.model == "haiku" && d.states.last?.mode == "plan" })

        #expect(try await d.ask(.interrupt(session: session)) == .ok)
        #expect(await eventually { transport.written.contains { ($0["request"] as? JSONObject)?["subtype"] as? String == "interrupt" } })

        // A refusal crosses as one: the call throws on the device, and nothing was done.
        await #expect(throws: (any Error).self) { _ = try await d.ask(.setModel(session: session, model: "gpt-9")) }
        await #expect(throws: (any Error).self) { _ = try await d.ask(.send(session: SessionContract.sessionID(for: UUID()), text: "hi")) }
        #expect(conversation.model == "haiku")
        await d.stop()
    }

    @Test func aLargeEventCrossesInPartsAndIsWholeOnTheDevice() async throws {
        let d = try await device()
        _ = try await d.client.attach(sessionID, afterSeq: 0)
        conversation.post("write a big file")
        await settle()
        echo()
        let big = String(repeating: "a line of a large file\n", count: 10_000)   // 230 KB: six parts
        transport.feed(["type": "assistant", "uuid": "e", "message": ["id": "m", "content": [
            ["type": "tool_use", "id": "toolu_big", "name": "Write", "input": ["file_path": "/tmp/project/big.txt", "content": big]]]]])
        result()
        #expect(await eventually { d.updates.contains { if case .turnEnded(nil, _) = $0 { true } else { false } } })
        let tool = d.updates.compactMap { if case .tool(let t) = $0 { t } else { nil } }.last
        #expect(tool?.name == "Write" && tool?.input["content"]?.string == big)
        #expect(d.seqs == Array(1...UInt64(d.seqs.count)) && d.gaps == 0 && d.undecodable == 0)
        #expect(d.seqs.count >= d.events.count + 5)
        #expect(d.mirror == Self.lines(conversation))
        await d.stop()
    }

    @Test func aLostConnectionIsResumedWithNothingMissingOrTwice() async throws {
        let d = try await device()
        _ = try await d.client.attach(sessionID, afterSeq: 0)
        conversation.post("count")
        await settle()
        echo()
        stream(["One, ", "two, "], message: "m1")
        #expect(await eventually { d.events.contains { if case .prompt = $0.kind { true } else { false } } })
        let before = d.seqs.count

        // The network fails mid-reply; the reply goes on while the device is away.
        await link.dropConnections()
        transport.feed(["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "three."]]])
        settled("One, two, three.", message: "m1")
        result()
        await settle()

        // The link redials and resumes from where the device was: no start-over, no gap, no repeat.
        #expect(await eventually { d.updates.contains { if case .turnEnded(nil, _) = $0 { true } else { false } } && d.mirror == Self.lines(conversation) })
        #expect(d.mirror == ["user | count |  | - | true", "assistant | One, two, three. |  | - | true"])
        #expect(d.seqs == Array(1...UInt64(d.seqs.count)) && d.seqs.count > before && d.gaps == 0 && d.undecodable == 0)
        let metrics = await d.client.metrics
        #expect(metrics.reconnects == 1 && metrics.logsReplaced == 0 && metrics.duplicatesDropped == 0)
        #expect(d.attached.count == 2 && d.attached.last?.replayFrom ?? 0 > 1)
        #expect(d.attached.first?.logEpoch == d.attached.last?.logEpoch)

        // Goodbye, as when Rap quits.
        await link.sayGoodbye()
        var reasons: [String] = []
        for _ in 0..<200 where !reasons.contains(where: { $0.contains("goodbye") }) {
            try? await Task.sleep(for: .milliseconds(10))
            reasons = await d.client.metrics.disconnects.map(\.reason)
        }
        #expect(reasons.contains { $0.contains("goodbye") }, "\(reasons)")
        await d.stop()
    }

    /// Rap quits and starts again (rap-link 0.3.2's `LoopbackLink.restart`): the same
    /// conversation under the same id, a new service, so a new `launch` and a new log. The link
    /// starts the conversation over by itself, and a device that throws away what it held at a
    /// replay from the first event has the Mac's transcript again, once.
    @Test func afterTheMacRestartsAFollowedConversationStartsOverByItself() async throws {
        await turn("hello", "Hi there.", message: "m1")
        let d = try await device()
        _ = try await d.client.attach(sessionID, afterSeq: 0)
        #expect(await eventually { d.mirror == Self.lines(conversation) })
        let held = d.events.count

        let c = conversation, o = other
        let again = LinkSessionService(hosted: {
            [HostedConversation(conversation: c, project: "project"), HostedConversation(conversation: o, project: "claudia › server")]
        })
        await link.restart(sessions: again)
        #expect(await eventually { d.attached.count == 2 })
        guard d.attached.count == 2 else { return }
        let second = d.attached[1]
        #expect(second.replayFrom == 1 && second.logEpoch != d.attached[0].logEpoch)
        #expect(try WireDescriptor(data: second.descriptor).launch == again.launch && again.launch != service.launch)

        // What came after the restart, alone, is the whole transcript; then live events follow it.
        await turn("and again", "Once more.", message: "m2")
        #expect(await eventually { Self.lines(mirror(d.events.dropFirst(held))) == Self.lines(conversation) })
        #expect(conversation.items.count == 4)
        // Each turn's end comes with the time the Mac shows under it: the first from the
        // transcript as it stood, the second as it happened.
        let ends: [Int?] = d.events.dropFirst(held).compactMap {
            if case .update(.turnEnded(nil, let s)) = $0.kind { .some(s) } else { nil }
        }
        #expect(ends == conversation.items.filter(\.endsTurn).map(\.turnDuration) && ends.allSatisfy { $0 != nil })
        let after = Array(d.seqs.dropFirst(d.seqs.lastIndex(of: 1) ?? 0))
        #expect(after == Array(1...UInt64(after.count)) && d.gaps == 0 && d.undecodable == 0)
        let metrics = await d.client.metrics
        #expect(metrics.logsReplaced == 1 && metrics.duplicatesDropped == 0)
        #expect(metrics.disconnects.contains { $0.reason.contains("goodbye") })
        await d.stop()
    }

    private func mirror(_ events: some Sequence<WireEvent>) -> Conversation {
        let c = Conversation(cwd: "/tmp/mirror", makeSession: { _, _ in fatalError() })
        for e in events {
            switch e.kind {
            case .update(.turnEnded): c.apply(.turnEnded(error: nil), live: true)
            case .update(let u): c.apply(AgentUpdate(wire: u), live: true)
            case .prompt(let p): c.apply(.userPrompt(text: p.text, images: []), live: true)
            default: break
            }
        }
        return c
    }
}
