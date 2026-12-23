import Foundation
import RapLinkCore
import RapLinkHost
import RapSessionContract
import Testing

/// The phone's list of a Mac's conversations (RapPhone/Logic/MacSessions.swift) against the
/// Mac's real `LinkSessionService`, across the link in one process (`LoopbackLink`): no iCloud,
/// no QUIC, no phone.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PhoneListTests {
    let transport = ScriptedTransport()
    let conversation: Conversation
    let other: Conversation
    let hosted: Hosted
    let service: LinkSessionService
    let link: LoopbackLink

    /// The Mac's open conversations, changeable by a test.
    @MainActor final class Hosted { var list: [HostedConversation] = [] }

    init() {
        let t = transport
        transport.answers = ["initialize": ["claude_code_version": "2.1.348", "current_permission_mode": "default"]]
        conversation = Conversation(cwd: "/tmp/project", title: "First", makeSession: { _, _ in ClaudeCodeSession(transport: t) })
        other = Conversation(cwd: "/tmp/elsewhere", title: "Another", makeSession: { _, _ in fatalError() })
        let h = Hosted()
        h.list = [HostedConversation(conversation: conversation, project: "project"),
                  HostedConversation(conversation: other, project: "claudia › server")]
        hosted = h
        service = LinkSessionService(hosted: { h.list })
        link = LoopbackLink(sessions: service)
    }

    /// The phone's side: a connection to the Mac and the list kept from its updates.
    @MainActor final class Phone {
        let client: HostConnection
        let sessions = MacSessions()
        private var listening: Task<Void, Never>?

        init(_ client: HostConnection) {
            self.client = client
            sessions.retryDelay = .milliseconds(20)
            listening = Task { [sessions] in
                for await update in client.updates { sessions.take(update, from: client) }
            }
            // Signed in before anyone listened: what the link says at sign-in, said again.
            sessions.take(.sessionsChanged, from: client)
        }

        func stop() async {
            listening?.cancel()
            await client.stop()
        }
    }

    private func phone() async throws -> Phone { Phone(try await link.connect(contract: SessionContract.id)) }

    private func eventually(_ what: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if what() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return what()
    }

    private var id: String { SessionContract.sessionID(for: conversation.id) }
    private var otherID: String { SessionContract.sessionID(for: other.id) }

    @Test func thePhoneListsTheMacsConversationsByProject() async throws {
        let p = try await phone()
        #expect(await eventually { p.sessions.listed })
        #expect(p.sessions.connected && p.sessions.problem == nil && p.sessions.launch == service.launch)
        #expect(p.sessions.conversations.map(\.id) == [id, otherID])
        #expect(p.sessions.projects.map(\.name) == ["project", "claudia › server"])
        #expect(p.sessions.projects[0].conversations.map(\.title) == ["First"])
        #expect(p.sessions.conversations[0].agentName == "Claude" && p.sessions.conversations[0].phase == .idle)
        #expect(p.sessions.waiting == 0)
        await p.stop()
    }

    @Test func theListFollowsTheMacWorkingWaitingRenamedOpenedAndClosed() async throws {
        let p = try await phone()
        #expect(await eventually { p.sessions.listed })

        // Working.
        conversation.post("push it")
        await settle()
        service.checkList()
        #expect(await eventually { p.sessions.conversations.first?.phase == .working })

        // Waiting on its person, and no longer.
        transport.feed(["type": "control_request", "request_id": "r1",
                        "request": ["subtype": "can_use_tool", "tool_name": "Bash", "input": ["command": "git push"], "tool_use_id": "t1"]])
        await settle()
        service.checkList()
        #expect(await eventually { p.sessions.conversations.first?.waiting == true && p.sessions.waiting == 1 })
        conversation.respond(to: conversation.requests[0], .deny(message: "no"))
        await settle()
        service.checkList()
        #expect(await eventually { p.sessions.waiting == 0 })

        // Renamed.
        other.title = "Renamed"
        service.checkList()
        #expect(await eventually { p.sessions.conversations.last?.title == "Renamed" })

        // Another opened in the first project, and one closed.
        let third = Conversation(cwd: "/tmp/project", title: "Third", makeSession: { _, _ in fatalError() })
        hosted.list.insert(HostedConversation(conversation: third, project: "project"), at: 1)
        service.checkList()
        #expect(await eventually { p.sessions.projects.first?.conversations.map(\.title) == ["First", "Third"] })
        hosted.list.removeLast()
        service.checkList()
        #expect(await eventually { p.sessions.projects.map(\.name) == ["project"] })
        await p.stop()
    }

    @Test func aLostConnectionKeepsTheListAndComesBackCurrent() async throws {
        let p = try await phone()
        #expect(await eventually { p.sessions.listed })
        await link.dropConnections()
        // What changed while the phone was away is there when it's back.
        other.title = "Changed meanwhile"
        #expect(p.sessions.conversations.count == 2)
        #expect(await eventually { p.sessions.connected && p.sessions.conversations.last?.title == "Changed meanwhile" })
        #expect(p.sessions.problem == nil)
        await p.stop()
    }

    @Test func aRestartedMacIsListedAgainUnderItsNewLaunch() async throws {
        let p = try await phone()
        #expect(await eventually { p.sessions.listed })
        let first = p.sessions.launch

        // Rap quits and starts again: the same conversations by id, a new service, a new launch.
        let h = hosted
        let again = LinkSessionService(hosted: { h.list })
        other.title = "After the restart"
        await link.restart(sessions: again)
        #expect(await eventually { p.sessions.launch == again.launch && p.sessions.connected })
        #expect(first != again.launch)
        #expect(p.sessions.conversations.map(\.id) == [id, otherID])
        #expect(p.sessions.conversations.last?.title == "After the restart")
        await p.stop()
    }

    @Test func anAnswerThePhoneCantReadIsAProblemNotACrash() async throws {
        struct Odd: MacLink {
            func call(_ request: Data, timeout: Duration?) async throws -> Data { Data("{\"future\":{}}".utf8) }
            func attach(_ id: SessionID, afterSeq: UInt64?) async throws -> AttachResult { throw ProtocolError(.notFound, "") }
            func detach(_ id: SessionID) async throws {}
        }
        let s = MacSessions()
        s.retries = 0
        s.take(.sessionsChanged, from: Odd())
        #expect(await eventually { s.problem != nil })
        #expect(!s.listed && s.conversations.isEmpty)
    }
}
