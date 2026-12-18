import Foundation

/// Claude Code, driven directly: Rap starts the installed `claude` the
/// way the Agent SDK does and speaks its stream-json control protocol. No
/// Node, no SDK. Proven by milestone 0 (`gate/gate.swift`).
///
/// It copies what the SDK does, read from SDK 0.3.347 (see PLAN.md and
/// toasty/docs/NO_NODE_REVIEW.md): the launch flags and environment;
/// `toolUseID` on every permission answer; requests it leaves unanswered;
/// `elicitation` declined; a duplicate request id skipped while in flight;
/// a cancelled request answered with a deny; prompts redelivered from the
/// `initialize` response; host-only frames dropped; the shutdown order.
final class ClaudeCodeSession: AgentSession {
    var onEvent: ((AgentEvent) -> Void)?
    /// Every stream message as Claude Code wrote it (for tests and recording).
    var onMessage: ((JSONObject) -> Void)?
    /// Claude Code's messages as Rap's updates.
    private let translator = ClaudeTranslator(live: true)

    let transport: AgentTransport
    private var nextRequest = 0
    private var waiting: [String: CheckedContinuation<JSONBox, Error>] = [:]
    /// can_use_tool requests not answered yet, by request id.
    private var inFlight: [String: PermissionRequest] = [:]
    private var stopping = false
    private var lastResultWasError = false
    private(set) var isRunning = false

    /// The SDK version whose behaviour this copies.
    static let sdkVersion = "0.3.347"

    init(transport: AgentTransport) {
        self.transport = transport
        transport.onLine = { [weak self] in self?.receive($0) }
        transport.onExit = { [weak self] status, stderr in self?.didExit(status, stderr: stderr) }
    }

    /// A session for `cwd` with the installed `claude`.
    convenience init(claude: String, cwd: String, launch: AgentLaunch, environment: [String: String]) {
        self.init(transport: ProcessTransport(executable: claude,
                                              arguments: Self.arguments(resume: launch.resume, forkAt: launch.forkAt),
                                              environment: Self.environment(environment), cwd: cwd))
    }

    convenience init(claude: String, cwd: String, resume: String?, environment: [String: String]) {
        self.init(claude: claude, cwd: cwd, launch: AgentLaunch(resume: resume), environment: environment)
    }

    // MARK: Launch, as the SDK does it

    /// `forkAt`: a fork of `resume` cut after that transcript entry. The
    /// flag isn't in `claude --help` but is accepted (checked on 2.1.348);
    /// it fails for a cut before a compaction (toasty/docs/NO_NODE_REVIEW.md).
    static func arguments(resume: String?, forkAt: String? = nil, chrome: Bool = chromeEnabled()) -> [String] {
        var args = ["--output-format", "stream-json", "--verbose", "--input-format", "stream-json",
                    "--permission-prompt-tool=stdio", "--tools=default",
                    "--setting-sources=user,project,local",
                    "--include-partial-messages", "--replay-user-messages",
                    // Bypass Permissions can be chosen in the mode menu, as the
                    // CLI allows; sessions still start in the user's own mode.
                    "--allow-dangerously-skip-permissions"]
        if chrome { args.append("--chrome") }
        if let resume {
            args += ["--resume", resume]
            if let forkAt { args += ["--fork-session", "--resume-session-at", forkAt] }
        }
        return args
    }

    static func environment(_ base: [String: String]) -> [String: String] {
        var env = base.filter {
            $0.key != "NODE_OPTIONS" && $0.key != "DEBUG" && $0.key != "CLAUDECODE" && $0.key != "CLAUDE_CODE_ENTRYPOINT"
        }
        env["CLAUDE_CODE_ENTRYPOINT"] = "sdk-ts"
        env["CLAUDE_AGENT_SDK_VERSION"] = sdkVersion
        env["CLAUDE_AGENT_SDK_CLIENT_APP"] = "rap"
        if env.keys.allSatisfy({ $0.uppercased() != "CLAUDE_CODE_SDK_READS_SESSION_STATE" }) {
            env["CLAUDE_CODE_SDK_READS_SESSION_STATE"] = "1"
        }
        // The interactive CLI has its Artifact tools; SDK sessions only when asked.
        if env["CLAUDE_CODE_ARTIFACT"] == nil { env["CLAUDE_CODE_ARTIFACT"] = "1" }
        return env
    }

    /// Claude in Chrome: the CLI turns it on from the user's /chrome default,
    /// which a stream-json session doesn't read, so it's passed as a flag.
    static func chromeEnabled() -> Bool {
        let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        let file = dir.map { ($0 as NSString).appendingPathComponent(".claude.json") }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(".claude.json")
        guard let data = FileManager.default.contents(atPath: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return true }
        return json["claudeInChromeDefaultEnabled"] as? Bool != false
    }

    // MARK: AgentSession

    func start() async throws -> AgentInfo {
        try transport.start()
        isRunning = true
        // Prompt suggestions on: after a turn, Claude Code guesses the next
        // prompt (a `prompt_suggestion` message), shown in the empty composer.
        let r = try await request(["subtype": "initialize", "promptSuggestions": true], timeout: 60)
        // Prompts waiting from before (a resumed session): redeliver them.
        for pending in r["pending_permission_requests"] as? [JSONObject] ?? [] {
            handleRequest(pending)
        }
        return AgentInfo(
            version: r["claude_code_version"] as? String,
            models: (r["models"] as? [JSONObject] ?? []).compactMap { m in
                guard let value = m["value"] as? String else { return nil }
                return .init(value: value, name: m["displayName"] as? String ?? value, detail: m["description"] as? String ?? "",
                             efforts: m["supportsEffort"] as? Bool == false ? [] : m["supportedEffortLevels"] as? [String] ?? [],
                             isDefault: value == "default", resolved: m["resolvedModel"] as? String)
            },
            commands: (r["commands"] as? [JSONObject] ?? []).compactMap { c in
                guard let name = c["name"] as? String else { return nil }
                return .init(name: name, detail: c["description"] as? String ?? "", argumentHint: c["argumentHint"] as? String ?? "")
            },
            permissionMode: r["current_permission_mode"] as? String,
            remoteControlAvailable: r["remote_control_available"] as? Bool != false,
            remoteControlAutoEnable: r["remote_control_auto_enable"] as? Bool == true)
    }

    func send(text: String, images: [AgentImage], uuid: String) {
        var content: [JSONObject] = images.map {
            ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.base64]]
        }
        if !text.isEmpty { content.append(["type": "text", "text": text]) }
        let body: Any = content.count == 1 && images.isEmpty ? text : content
        translator.sending(text, uuid: uuid)
        write(["type": "user", "uuid": uuid, "parent_tool_use_id": NSNull(),
               "message": ["role": "user", "content": body]]) { [weak self] error in
            // Not delivered: say so, rather than wait for a reply that won't
            // come. The prompt isn't waiting any more either.
            guard let self, self.isRunning, !self.stopping else { return }
            self.onEvent?(.update(.promptTakenUp(id: uuid)))
            self.onEvent?(.update(.error(Self.notSent(error))))
            self.onEvent?(.update(.turnEnded(error: nil)))
        }
    }

    /// As /rename in the CLI; its echo, output and result aren't shown.
    func rename(_ name: String) {
        let uuid = UUID().uuidString.lowercased()
        translator.renaming(uuid: uuid)
        write(["type": "user", "uuid": uuid, "parent_tool_use_id": NSNull(),
               "message": ["role": "user", "content": "/rename \(name)"]])
    }

    func interrupt() async throws { _ = try await request(["subtype": "interrupt"]) }

    func respond(to request: PermissionRequest, with decision: PermissionDecision) {
        guard inFlight.removeValue(forKey: request.id) != nil else { return }
        answer(request, decision)
    }

    func setModel(_ model: String?) async throws {
        var body: JSONObject = ["subtype": "set_model"]
        if let model { body["model"] = model }
        _ = try await request(body)
    }

    func setPermissionMode(_ mode: String) async throws -> String? {
        let r = try await request(["subtype": "set_permission_mode", "mode": mode])
        return r["mode"] as? String
    }

    func stopTask(_ id: String) async throws { _ = try await request(["subtype": "stop_task", "task_id": id]) }

    /// As /effort in the CLI: a settings overlay (`apply_flag_settings`),
    /// then the effort read back, since Claude Code answers "success" even
    /// to a level it doesn't take (found 2026-12-17).
    func setEffort(_ effort: String?) async throws -> String? {
        if let effort { _ = try await request(["subtype": "apply_flag_settings", "settings": ["effortLevel": effort]]) }
        return try await currentEffort()
    }

    /// The effort in effect (`get_settings`).
    private func currentEffort() async throws -> String? {
        let s = try await request(["subtype": "get_settings"], timeout: 15)
        return (s["applied"] as? JSONObject)?["effort"] as? String ?? (s["effective"] as? JSONObject)?["effortLevel"] as? String
    }

    func contextPercent() async throws -> Double? {
        let usage = try await request(["subtype": "get_context_usage", "detail": "summary"])
        return usage["percentage"] as? Double ?? (usage["percentage"] as? Int).map(Double.init)
    }

    func setRemoteControl(_ enabled: Bool, name: String?) async throws -> URL? {
        var body: JSONObject = ["subtype": "remote_control", "enabled": enabled]
        if enabled, let name, !name.isEmpty { body["name"] = name }
        // Connecting to claude.ai can take a while.
        let r = try await request(body, timeout: 60)
        return (r["session_url"] as? String).flatMap(URL.init(string:))
    }

    func stop() async {
        guard isRunning else { return }
        stopping = true
        transport.closeInput()
        if await waitForExit(2) { return }
        transport.signal(SIGTERM)
        if await waitForExit(5) { return }
        transport.signal(SIGKILL)
    }

    func prepareToQuit() {
        stopping = true
        transport.closeInput()
    }

    private func waitForExit(_ seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if !transport.isRunning { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return !transport.isRunning
    }

    // MARK: Control requests (ours → Claude Code)

    private func request(_ body: JSONObject, timeout: TimeInterval = 30) async throws -> JSONObject {
        guard isRunning else { throw AgentError.notRunning }
        nextRequest += 1
        let id = "rap-\(nextRequest)"
        let subtype = body["subtype"] as? String ?? "request"
        let box: JSONBox = try await withCheckedThrowingContinuation { c in
            waiting[id] = c
            write(["type": "control_request", "request_id": id, "request": body]) { [weak self] error in
                self?.waiting.removeValue(forKey: id)?.resume(throwing: AgentError.exited(Self.notSent(error)))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.waiting.removeValue(forKey: id)?.resume(throwing: AgentError.timedOut(subtype))
            }
        }
        return box.value
    }

    /// Sends `obj`; `ifFails` (later, on the main actor) if it can't be.
    private func write(_ obj: JSONObject, ifFails: @escaping (Error) -> Void = { _ in }) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        transport.write(data, ifFails: ifFails)
    }

    /// An answer that couldn't be sent: shown, since Claude Code is left waiting.
    private func reply(_ obj: JSONObject) {
        write(obj) { [weak self] error in
            guard let self, self.isRunning, !self.stopping else { return }
            self.onEvent?(.update(.error(Self.notSent(error))))
        }
    }

    static func notSent(_ error: Error) -> String {
        "Couldn’t send to Claude Code: \(error.localizedDescription)."
    }

    // MARK: Reading

    private func receive(_ line: Data) {
        guard let m = try? JSONSerialization.jsonObject(with: line) as? JSONObject else { return }
        switch m["type"] as? String {
        case "control_response":
            let r = m["response"] as? JSONObject ?? [:]
            guard let id = r["request_id"] as? String, let c = waiting.removeValue(forKey: id) else { return }
            if r["subtype"] as? String == "success" {
                c.resume(returning: JSONBox(value: r["response"] as? JSONObject ?? [:]))
            } else {
                c.resume(throwing: AgentError.refused(r["error"] as? String ?? "Claude Code refused the request."))
            }
        case "control_request":
            handleRequest(m)
        case "control_cancel_request":
            guard let id = m["request_id"] as? String, let request = inFlight.removeValue(forKey: id) else { return }
            // As the SDK: the aborted callback still answers, with a deny.
            answer(request, .deny(message: "Cancelled", interrupt: true))
            onEvent?(.permissionCancelled(id: id))
        case "keep_alive", "transcript_mirror":
            break
        default:
            if m["sdk_host_only"] as? Bool == true { return }
            if m["type"] as? String == "result" { lastResultWasError = m["is_error"] as? Bool == true }
            onMessage?(m)
            for update in translator.translate(m) { onEvent?(.update(update)) }
        }
    }

    /// Requests that are for the machine serving a remote session's tools:
    /// the SDK leaves them unanswered, and so does Rap.
    static let unanswered: Set<String> = ["remote_tool_call", "remote_plumbing_call", "remote_tools_probe", "remote_tools_reannounce"]

    private func handleRequest(_ m: JSONObject) {
        guard let id = m["request_id"] as? String, let body = m["request"] as? JSONObject else { return }
        let subtype = body["subtype"] as? String ?? ""
        // A second delivery of a request still in flight is skipped.
        if inFlight[id] != nil { return }
        switch subtype {
        case "can_use_tool":
            let request = PermissionRequest(id: id, request: body)
            inFlight[id] = request
            onEvent?(.permissionRequest(request))
        case _ where Self.unanswered.contains(subtype):
            break
        case "request_user_dialog":
            break  // no handler: the SDK stays silent too
        case "elicitation":
            reply(["type": "control_response",
                   "response": ["subtype": "success", "request_id": id, "response": ["action": "decline"]]])
        default:
            reply(["type": "control_response",
                   "response": ["subtype": "error", "request_id": id, "error": "Unsupported control request: \(subtype)"]])
        }
    }

    private func answer(_ request: PermissionRequest, _ decision: PermissionDecision) {
        var reply: JSONObject
        switch decision {
        case .allow(let updatedInput, let updatedPermissions):
            reply = ["behavior": "allow", "updatedInput": updatedInput ?? request.input]
            if let updatedPermissions { reply["updatedPermissions"] = updatedPermissions }
        case .deny(let message, let interrupt):
            reply = ["behavior": "deny", "message": message]
            if interrupt { reply["interrupt"] = true }
        case .choice:
            // Claude Code's requests carry no choices; nothing offers one.
            reply = ["behavior": "deny", "message": "Unsupported answer"]
        }
        // The SDK adds the tool use's id to every answer.
        if let toolUseID = request.toolUseID { reply["toolUseID"] = toolUseID }
        self.reply(["type": "control_response", "response": ["subtype": "success", "request_id": request.id, "response": reply]])
    }

    // MARK: Exit

    private func didExit(_ status: Int32, stderr: String) {
        guard isRunning else { return }
        isRunning = false
        let pending = waiting
        waiting = [:]
        for c in pending.values { c.resume(throwing: AgentError.exited("Claude Code stopped.")) }
        inFlight = [:]
        // As the SDK: an exit after an error result, or one asked for, isn't
        // reported again; any other non-zero exit is.
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let error: String? = stopping || status == 0 || lastResultWasError ? nil
            : "Claude Code process exited with code \(status)." + (detail.isEmpty ? "" : " stderr: \(detail)")
        onEvent?(.exited(status: status, error: error))
    }
}

/// A JSON object handed across a continuation.
struct JSONBox: @unchecked Sendable {
    let value: JSONObject
}
