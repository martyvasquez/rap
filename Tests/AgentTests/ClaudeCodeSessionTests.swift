import Foundation
import Testing

/// The rules the SDK follows that Rap's client must copy (PLAN.md,
/// NO_NODE_REVIEW.md "Swift speaking the protocol directly").
@MainActor
@Suite struct ClaudeCodeSessionTests {
    let transport = ScriptedTransport()
    let session: ClaudeCodeSession
    var events: EventLog

    init() {
        session = ClaudeCodeSession(transport: transport)
        events = EventLog()
        let log = events
        session.onEvent = { log.all.append($0) }
        session.onMessage = { log.messages.append($0) }
        transport.answers["initialize"] = [
            "claude_code_version": "2.1.348",
            "models": [["value": "opus", "displayName": "Opus 5.5", "description": "Most capable"]],
            "commands": [["name": "review", "description": "Review a PR", "argumentHint": "<pr>"]],
            "current_permission_mode": "default",
        ]
    }

    final class EventLog {
        var all: [AgentEvent] = []
        var permissionRequests: [PermissionRequest] {
            all.compactMap { if case .permissionRequest(let r) = $0 { r } else { nil } }
        }
        /// Stream messages as Claude Code wrote them (onMessage).
        var messages: [JSONObject] = []
    }

    private func canUseTool(_ id: String, tool: String = "Write", toolUseID: String = "toolu_1") -> JSONObject {
        ["type": "control_request", "request_id": id,
         "request": ["subtype": "can_use_tool", "tool_name": tool, "input": ["file_path": "/tmp/x"],
                     "tool_use_id": toolUseID, "permission_suggestions": [["type": "addRules"]],
                     "blocked_path": "/tmp/x", "decision_reason": "Not allowed by default"]]
    }

    // MARK: Start

    @Test func startSendsInitializeAndReadsTheAnswer() async throws {
        let info = try await session.start()
        let first = try #require(transport.written.first)
        #expect((first["request"] as? JSONObject)?["subtype"] as? String == "initialize")
        #expect(info.version == "2.1.348")
        #expect(info.models == [.init(value: "opus", name: "Opus 5.5", detail: "Most capable")])
        #expect(info.commands.first?.argumentHint == "<pr>")
        #expect(info.permissionMode == "default")
    }

    @Test func remoteControlFlagsComeFromInitialize() async throws {
        var info = try await session.start()
        #expect(info.remoteControlAvailable && !info.remoteControlAutoEnable)
        transport.answers["initialize"]?["remote_control_available"] = false
        transport.answers["initialize"]?["remote_control_auto_enable"] = true
        info = try await ClaudeCodeSession(transport: transport).start()
        #expect(!info.remoteControlAvailable && info.remoteControlAutoEnable)
    }

    @Test func remoteControlIsAControlRequestAnsweredWithTheSessionLink() async throws {
        transport.answers["remote_control"] = ["session_url": "https://claude.ai/code/session_1", "connect_url": "https://claude.ai/x"]
        _ = try await session.start()
        let url = try await session.setRemoteControl(true, name: "Port to phone")
        #expect(url?.absoluteString == "https://claude.ai/code/session_1")
        let sent = try #require(transport.written.last?["request"] as? JSONObject)
        #expect(sent["subtype"] as? String == "remote_control")
        #expect(sent["enabled"] as? Bool == true)
        #expect(sent["name"] as? String == "Port to phone")
        _ = try await session.setRemoteControl(false, name: "Port to phone")
        let off = try #require(transport.written.last?["request"] as? JSONObject)
        #expect(off["enabled"] as? Bool == false && off["name"] == nil)
    }

    @Test func pendingPromptsInTheInitializeAnswerAreRedelivered() async throws {
        transport.answers["initialize"]?["pending_permission_requests"] = [canUseTool("cli-7")]
        _ = try await session.start()
        #expect(events.permissionRequests.map(\.id) == ["cli-7"])
    }

    @Test func launchFlagsMatchTheSDK() {
        let args = ClaudeCodeSession.arguments(resume: "abc", chrome: false)
        for flag in ["--output-format", "stream-json", "--input-format", "--permission-prompt-tool=stdio",
                     "--tools=default", "--setting-sources=user,project,local", "--include-partial-messages",
                     "--replay-user-messages", "--verbose"] {
            #expect(args.contains(flag), "missing \(flag)")
        }
        #expect(Array(args.suffix(2)) == ["--resume", "abc"])
        #expect(!args.contains("--chrome"))
        #expect(ClaudeCodeSession.arguments(resume: nil, chrome: true).contains("--chrome"))
    }

    @Test func environmentIsTheSDKs() {
        let env = ClaudeCodeSession.environment(["NODE_OPTIONS": "--x", "DEBUG": "1", "CLAUDECODE": "1", "PATH": "/bin"])
        #expect(env["NODE_OPTIONS"] == nil && env["DEBUG"] == nil && env["CLAUDECODE"] == nil)
        #expect(env["CLAUDE_CODE_ENTRYPOINT"] == "sdk-ts")
        #expect(env["CLAUDE_AGENT_SDK_VERSION"] == ClaudeCodeSession.sdkVersion)
        #expect(env["CLAUDE_CODE_SDK_READS_SESSION_STATE"] == "1")
        #expect(env["PATH"] == "/bin")
    }

    // MARK: Permission prompts

    @Test func permissionRequestBecomesAnEvent() async throws {
        _ = try await session.start()
        transport.feed(canUseTool("r1"))
        await settle()
        let r = try #require(events.permissionRequests.first)
        #expect(r.toolName == "Write" && r.toolUseID == "toolu_1")
        #expect(r.blockedPath == "/tmp/x" && r.decisionReason == "Not allowed by default")
        #expect(r.suggestions.count == 1)
    }

    @Test func everyAnswerCarriesToolUseID() async throws {
        _ = try await session.start()
        transport.feed(canUseTool("r1", toolUseID: "toolu_A"))
        transport.feed(canUseTool("r2", toolUseID: "toolu_B"))
        await settle()
        let rs = events.permissionRequests
        session.respond(to: rs[0], with: .allow())
        session.respond(to: rs[1], with: .deny(message: "No", interrupt: true))
        let answers = transport.responses
        #expect(answers.count == 2)
        let allow = try #require(answers[0]["response"] as? JSONObject)
        #expect(answers[0]["request_id"] as? String == "r1")
        #expect(allow["behavior"] as? String == "allow")
        #expect(allow["toolUseID"] as? String == "toolu_A")
        #expect((allow["updatedInput"] as? JSONObject)?["file_path"] as? String == "/tmp/x")
        let deny = try #require(answers[1]["response"] as? JSONObject)
        #expect(deny["behavior"] as? String == "deny" && deny["interrupt"] as? Bool == true)
        #expect(deny["toolUseID"] as? String == "toolu_B")
    }

    @Test func duplicateRequestWhileInFlightIsSkipped() async throws {
        _ = try await session.start()
        transport.feed(canUseTool("r1"))
        transport.feed(canUseTool("r1"))
        await settle()
        #expect(events.permissionRequests.count == 1)
        // Once answered, the same id is a new request again (as the SDK).
        session.respond(to: events.permissionRequests[0], with: .allow())
        transport.feed(canUseTool("r1"))
        await settle()
        #expect(events.permissionRequests.count == 2)
    }

    @Test func cancelledRequestIsAnsweredWithDenyAndReported() async throws {
        _ = try await session.start()
        transport.feed(canUseTool("r1"))
        await settle()
        transport.feed(["type": "control_cancel_request", "request_id": "r1"])
        await settle()
        #expect(events.all.contains { if case .permissionCancelled(let id) = $0 { id == "r1" } else { false } })
        let deny = try #require(transport.responses.last?["response"] as? JSONObject)
        #expect(deny["behavior"] as? String == "deny" && deny["toolUseID"] as? String == "toolu_1")
        // A late answer from the UI writes nothing more.
        let count = transport.responses.count
        session.respond(to: events.permissionRequests[0], with: .allow())
        #expect(transport.responses.count == count)
    }

    @Test func remoteToolRequestsAreLeftUnanswered() async throws {
        _ = try await session.start()
        for (i, subtype) in ClaudeCodeSession.unanswered.sorted().enumerated() {
            transport.feed(["type": "control_request", "request_id": "x\(i)", "request": ["subtype": subtype]])
        }
        transport.feed(["type": "control_request", "request_id": "d", "request": ["subtype": "request_user_dialog"]])
        await settle()
        #expect(transport.responses.isEmpty)
    }

    @Test func elicitationIsDeclinedAndUnknownRequestsGetAnError() async throws {
        _ = try await session.start()
        transport.feed(["type": "control_request", "request_id": "e", "request": ["subtype": "elicitation"]])
        transport.feed(["type": "control_request", "request_id": "u", "request": ["subtype": "something_new"]])
        await settle()
        let rs = transport.responses
        #expect((rs.first { $0["request_id"] as? String == "e" }?["response"] as? JSONObject)?["action"] as? String == "decline")
        #expect(rs.first { $0["request_id"] as? String == "u" }?["subtype"] as? String == "error")
    }

    // MARK: Messages

    @Test func hostOnlyAndKeepAliveFramesAreDropped() async throws {
        _ = try await session.start()
        transport.feed(["type": "keep_alive"])
        transport.feed(["type": "transcript_mirror"])
        transport.feed(["type": "system", "subtype": "session_state_changed", "sdk_host_only": true])
        transport.feed(["type": "system", "subtype": "init", "session_id": "s1"])
        await settle()
        #expect(events.messages.map { $0["subtype"] as? String } == ["init"])
    }

    @Test func promptIsAUserMessageWithItsUUID() async throws {
        _ = try await session.start()
        session.send(text: "hi", images: [], uuid: "u-1")
        session.send(text: "look", images: [AgentImage(mediaType: "image/png", base64: "AAAA")], uuid: "u-2")
        let users = transport.written.filter { $0["type"] as? String == "user" }
        #expect(users[0]["uuid"] as? String == "u-1")
        #expect((users[0]["message"] as? JSONObject)?["content"] as? String == "hi")
        let blocks = try #require((users[1]["message"] as? JSONObject)?["content"] as? [JSONObject])
        #expect(blocks.map { $0["type"] as? String } == ["image", "text"])
    }

    @Test func refusedControlRequestThrows() async throws {
        transport.refusals["set_permission_mode"] = "Can't enter auto mode"
        _ = try await session.start()
        await #expect(throws: AgentError.self) { _ = try await session.setPermissionMode("auto") }
    }

    // MARK: Exit and shutdown

    @Test func unexpectedExitIsAnErrorWithStderr() async throws {
        _ = try await session.start()
        transport.exit(1, stderr: "boom")
        await settle()
        guard case .exited(1, let error)? = events.all.last else { Issue.record("no exit"); return }
        #expect(error == "Claude Code process exited with code 1. stderr: boom")
    }

    @Test func exitAfterAnErrorResultIsNotReportedAgain() async throws {
        _ = try await session.start()
        transport.feed(["type": "result", "subtype": "error_during_execution", "is_error": true])
        await settle()
        transport.exit(1)
        await settle()
        guard case .exited(_, let error)? = events.all.last else { Issue.record("no exit"); return }
        #expect(error == nil)
    }

    @Test func stopClosesInputThenSignals() async throws {
        _ = try await session.start()
        await session.stop()   // the scripted process never exits by itself
        #expect(transport.inputClosed)
        #expect(transport.signals == [SIGTERM, SIGKILL])
    }

    @Test func pendingRequestsFailWhenTheProcessExits() async throws {
        _ = try await session.start()
        let s = session
        let usage = Task { _ = try await s.contextPercent() }   // never answered
        await settle()
        transport.exit(0)
        await #expect(throws: AgentError.self) { try await usage.value }
    }
}

/// The real pipes: a line ends at "\n" only, never at U+2028.
@MainActor
@Suite struct ProcessTransportTests {
    @Test func linesSplitOnNewlineOnly() async throws {
        let t = ProcessTransport(executable: "/bin/cat", arguments: [], environment: [:], cwd: "/")
        var lines: [String] = []
        t.onLine = { lines.append(String(decoding: $0, as: UTF8.self)) }
        try t.start()
        try t.write(Data("{\"a\":\"x\u{2028}y\"}".utf8))
        try t.write(Data("{\"b\":1}".utf8))
        let end = Date().addingTimeInterval(3)
        while lines.count < 2, Date() < end { try await Task.sleep(nanoseconds: 10_000_000) }
        t.closeInput()
        #expect(lines == ["{\"a\":\"x\u{2028}y\"}", "{\"b\":1}"])
    }

    /// An agent that closed its input (still running): writing to it is an
    /// error, not SIGPIPE, which would end Rap (or this test run).
    @Test func writingToAClosedInputThrowsInsteadOfRaisingSIGPIPE() async throws {
        let t = ProcessTransport(executable: "/bin/sh", arguments: ["-c", "exec 0<&-; sleep 10"], environment: [:], cwd: "/")
        try t.start()
        defer { t.signal(SIGKILL) }
        // Checked first: without it the write below would kill the test runner.
        try #require(t.inputIgnoresBrokenPipe)
        try await Task.sleep(nanoseconds: 300_000_000)  // the shell closes its stdin
        #expect(t.isRunning)
        #expect(throws: TransportError.inputClosed) { try t.write(Data(repeating: 0x41, count: 100_000)) }
    }

    @Test func writingAfterTheAgentStoppedThrows() async throws {
        let t = ProcessTransport(executable: "/usr/bin/true", arguments: [], environment: [:], cwd: "/")
        try t.start()
        let end = Date().addingTimeInterval(3)
        while t.isRunning, Date() < end { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(throws: TransportError.notRunning) { try t.write(Data("{}".utf8)) }
    }
}
