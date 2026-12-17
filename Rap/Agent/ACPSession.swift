import Foundation

/// A conversation with an Agent Client Protocol agent (Antigravity's
/// `agy acp`, later Gemini CLI, Grok Build): JSON-RPC 2.0 over stdio. Starts
/// a session (or resumes, or forks one), sends prompts (queued while one
/// runs: ACP has no queue), answers permission requests with the agent's own
/// options, and changes model, thinking level and mode through config
/// options. Checked by the P5 gate (docs/PROVIDERS.md ▸ P5).
final class ACPSession: AgentSession {
    var onEvent: ((AgentEvent) -> Void)?
    var onMessage: ((JSONObject) -> Void)?

    let transport: AgentTransport
    private let rpc: JSONRPCClient
    private let provider: ACPProvider
    private let cwd: String
    private let launch: AgentLaunch
    private let translator = ACPTranslator(live: true)
    private var stopping = false
    private(set) var isRunning = false

    private(set) var sessionID: String?
    private var configOptions: [JSONObject] = []
    private var prompting = false
    private var queue: [(blocks: [JSONObject], uuid: String)] = []
    /// Permission requests waiting on the user: the JSON-RPC id, by request id.
    private var pending: [String: Any] = [:]
    private var used: Double?
    private var size: Double?

    init(transport: AgentTransport, provider: ACPProvider, cwd: String, launch: AgentLaunch = AgentLaunch()) {
        self.transport = transport
        self.provider = provider
        self.cwd = cwd
        self.launch = launch
        rpc = JSONRPCClient(transport: transport, jsonrpcField: true)
        rpc.agentName = provider.productName
        rpc.onMessage = { [weak self] in self?.onMessage?($0) }
        rpc.onNotification = { [weak self] in self?.notification($0, $1) }
        rpc.onRequest = { [weak self] in self?.agentRequest($0, $1, id: $2) }
        rpc.onExit = { [weak self] status, stderr in self?.exited(status, stderr) }
    }

    // MARK: AgentSession

    func start() async throws -> AgentInfo {
        try transport.start()
        isRunning = true
        let hello = try await rpc.request("initialize", ["protocolVersion": 1, "clientCapabilities": [:],
                                                         "clientInfo": ["name": "rap", "title": "Rap", "version": CodexSession.clientVersion]])
        let caps = hello["agentCapabilities"] as? JSONObject ?? [:]
        let sessionCaps = caps["sessionCapabilities"] as? JSONObject ?? [:]
        let r: JSONObject
        if let resume = launch.resume, launch.forkAt != nil, sessionCaps["fork"] != nil {
            r = try await rpc.request("session/fork", ["sessionId": resume, "cwd": cwd, "mcpServers": []])
        } else if let resume = launch.resume, sessionCaps["resume"] != nil {
            r = try await rpc.request("session/resume", ["sessionId": resume, "cwd": cwd, "mcpServers": []])
            sessionID = resume
        } else {
            r = try await rpc.request("session/new", ["cwd": cwd, "mcpServers": []])
        }
        sessionID = r["sessionId"] as? String ?? sessionID
        configOptions = r["configOptions"] as? [JSONObject] ?? []
        // A fresh session's level is the agent's default; a resumed or
        // forked one's may be the user's own choice (ModelCatalog keeps the
        // default learned before).
        if r["sessionId"] != nil, launch.resume == nil { defaultLevel = option("thought_level")?["currentValue"] as? String }
        let mode = option("mode")?["currentValue"] as? String ?? (r["modes"] as? JSONObject)?["currentModeId"] as? String
        if let id = sessionID {
            onEvent?(.update(.session(id: id, model: option("model")?["currentValue"] as? String, mode: mode)))
        }
        return AgentInfo(version: (hello["agentInfo"] as? JSONObject)?["version"] as? String, models: models(),
                         commands: [], permissionMode: mode, remoteControlAvailable: false,
                         effort: option("thought_level")?["currentValue"] as? String)
    }

    func send(text: String, images: [AgentImage], uuid: String) {
        var blocks: [JSONObject] = images.map { ["type": "image", "mimeType": $0.mediaType, "data": $0.base64] }
        if !text.isEmpty { blocks.append(["type": "text", "text": text]) }
        queue.append((blocks, uuid))
        promptNext()
    }

    /// One prompt at a time: ACP's prompt request lasts the whole turn.
    private func promptNext() {
        guard !prompting, let session = sessionID, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        prompting = true
        onEvent?(.update(.promptTakenUp(id: next.uuid)))
        Task { [weak self] in
            guard let self else { return }
            var failure: String?
            do {
                let r = try await self.rpc.request("session/prompt", ["sessionId": session, "prompt": next.blocks], timeout: 24 * 3600)
                switch r["stopReason"] as? String {
                case "refusal": failure = "\(self.provider.productName) declined to answer."
                case "max_tokens": failure = "The reply hit its length limit."
                case "max_turn_requests": failure = "\(self.provider.productName) stopped after too many steps in one turn."
                default: break
                }
            } catch {
                failure = error.localizedDescription
            }
            for u in self.translator.settle() { self.onEvent?(.update(u)) }
            self.onEvent?(.update(.turnEnded(error: failure)))
            self.prompting = false
            self.promptNext()
        }
    }

    func rename(_ name: String) {}

    func interrupt() async throws {
        guard let session = sessionID else { return }
        // Requests still waiting are answered "cancelled", as ACP asks.
        for (_, id) in pending { rpc.respond(to: id, result: ["outcome": ["outcome": "cancelled"]]) }
        pending.removeAll()
        rpc.notify("session/cancel", ["sessionId": session])
    }

    func respond(to request: PermissionRequest, with decision: PermissionDecision) {
        guard let id = pending.removeValue(forKey: request.id) else { return }
        let option: String? = switch decision {
        case .choice(let o): o
        case .allow: request.choices.first { $0.kind == .allowOnce }?.id
        case .deny: request.choices.first { $0.kind == .rejectOnce }?.id
        }
        if let option {
            rpc.respond(to: id, result: ["outcome": ["outcome": "selected", "optionId": option]])
        } else {
            rpc.respond(to: id, result: ["outcome": ["outcome": "cancelled"]])
        }
    }

    func setModel(_ model: String?) async throws {
        guard let model else { return }
        try await set("model", model)
    }

    func setEffort(_ effort: String?) async throws -> String? {
        if let effort { try await set("thought_level", effort) }
        return option("thought_level")?["currentValue"] as? String
    }

    func setPermissionMode(_ mode: String) async throws -> String? {
        if option("mode") != nil {
            try await set("mode", mode)
            return option("mode")?["currentValue"] as? String
        }
        guard let session = sessionID else { return nil }
        _ = try await rpc.request("session/set_mode", ["sessionId": session, "modeId": mode])
        return mode
    }

    func stopTask(_ id: String) async throws { throw AgentError.refused("\(provider.productName) can't stop one background task.") }

    func contextPercent() async throws -> Double? {
        guard let used, let size, size > 0 else { return nil }
        return min(100, used / size * 100)
    }

    func setRemoteControl(_ enabled: Bool, name: String?) async throws -> URL? {
        throw AgentError.refused("Remote Control isn't available for \(provider.productName) in Rap.")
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

    // MARK: Config options

    /// The thinking level a fresh session started with: the agent's default.
    private var defaultLevel: String?

    /// The option of a category (ACP's config options: model, thought_level, mode).
    private func option(_ category: String) -> JSONObject? {
        configOptions.first { $0["category"] as? String == category }
    }

    private func set(_ category: String, _ value: String) async throws {
        guard let session = sessionID, let id = option(category)?["id"] as? String else {
            throw AgentError.refused("\(provider.productName) has no \(category) to change.")
        }
        let r = try await rpc.request("session/set_config_option", ["sessionId": session, "configId": id, "value": value])
        if let all = r["configOptions"] as? [JSONObject] { configOptions = all }
    }

    /// The model option's choices, each with the thinking levels (one list for all).
    private func models() -> [AgentInfo.Model] {
        let levels = (option("thought_level")?["options"] as? [JSONObject] ?? []).compactMap { $0["value"] as? String }
        let current = option("model")?["currentValue"] as? String
        return (option("model")?["options"] as? [JSONObject] ?? []).compactMap { o in
            guard let value = o["value"] as? String else { return nil }
            return AgentInfo.Model(value: value, name: o["name"] as? String ?? value, detail: o["description"] as? String ?? "",
                                   efforts: levels, defaultEffort: defaultLevel, isDefault: value == current)
        }
    }

    // MARK: From the agent

    private func notification(_ method: String, _ params: JSONObject) {
        guard method == "session/update", let u = params["update"] as? JSONObject else { return }
        if u["sessionUpdate"] as? String == "usage_update" {
            used = (u["used"] as? NSNumber)?.doubleValue ?? used
            size = (u["size"] as? NSNumber)?.doubleValue ?? size
        }
        if u["sessionUpdate"] as? String == "config_option_update", let all = u["configOptions"] as? [JSONObject] {
            configOptions = all
        }
        for update in translator.translate(u) { onEvent?(.update(update)) }
    }

    private func agentRequest(_ method: String, _ params: JSONObject, id: Any) {
        guard method == "session/request_permission" else {
            // The client offers no files or terminals: the agent uses its own.
            rpc.respond(to: id, errorCode: -32601, message: "Rap doesn't offer \(method).")
            return
        }
        let call = params["toolCall"] as? JSONObject ?? [:]
        let key = "\(id)"
        pending[key] = id
        let kind = ACPTranslator.toolKind(call["kind"] as? String)
        let title = call["title"] as? String ?? ""
        let question: String = switch kind {
        case .execute: "Run this command?"
        case .edit: "Make this change?"
        case .delete: "Delete this?"
        case .fetch: "Fetch this?"
        default: "Allow this?"
        }
        let choices: [PermissionChoice] = (params["options"] as? [JSONObject] ?? []).compactMap { o in
            guard let optionID = o["optionId"] as? String else { return nil }
            let k: PermissionChoice.Kind = switch o["kind"] as? String {
            case "allow_always": .allowAlways
            case "reject_once", "reject_always": .rejectOnce
            default: .allowOnce
            }
            return PermissionChoice(id: optionID, label: o["name"] as? String ?? optionID, kind: k)
        }
        let diff = ACPTranslator.content(call)
        onEvent?(.permissionRequest(PermissionRequest(id: key, kind: kind, title: question, summary: title,
                                                      diff: kind == .edit && !diff.isEmpty ? diff : nil, choices: choices)))
    }

    private func exited(_ status: Int32, _ stderr: String) {
        isRunning = false
        let error: String? = stopping ? nil : (stderr.isEmpty ? "\(provider.productName) stopped (status \(status))." : stderr)
        onEvent?(.exited(status: status, error: error))
    }
}

/// An ACP agent as a provider: the command that starts its ACP server, its
/// names, modes and checks. Each one (Antigravity now; Gemini CLI and Grok
/// Build next) is a descriptor; the session is shared.
final class ACPProvider: Provider {
    let id: String
    let agentName: String
    let productName: String
    let arguments: [String]
    let capabilities: AgentCapabilities
    let modes: [AgentMode]
    let check: ProviderCheck
    let builtInMode: String

    init(id: String, agentName: String, productName: String, arguments: [String], capabilities: AgentCapabilities,
         modes: [AgentMode], builtInMode: String, check: ProviderCheck) {
        self.id = id
        self.agentName = agentName
        self.productName = productName
        self.arguments = arguments
        self.capabilities = capabilities
        self.modes = modes
        self.builtInMode = builtInMode
        self.check = check
    }

    func makeSession(cwd: String, launch: AgentLaunch) async throws -> AgentSession {
        let env = await withCheckedContinuation { c in ClaudeEnvironment.resolve { c.resume(returning: $0) } }
        guard let exe = ClaudeEnvironment.find(check.binary, in: env.variables) else {
            throw AgentError.refused("\(productName) isn’t installed (no `\(check.binary)` found).")
        }
        return ACPSession(transport: ProcessTransport(executable: exe, arguments: arguments, environment: env.variables, cwd: cwd),
                          provider: self, cwd: cwd, launch: launch)
    }

    func history(sessionID: String, upTo: String?) -> AgentHistory? { nil }

    func loadHistory(sessionID: String, upTo: String?, cwd: String) async -> AgentHistory? {
        await ACPHistory.read(self, session: sessionID, cwd: cwd)
    }

    /// Its own default (Rap doesn't change it: no settings file it documents).
    func defaultMode(cwd: String?) -> DefaultMode? { DefaultMode(mode: builtInMode, file: nil) }

    /// Antigravity's CLI (`agy`) as an ACP agent. Its modes as `session/new`
    /// lists them; models and thinking levels come from the session.
    static let antigravity = ACPProvider(
        id: "antigravity", agentName: "Antigravity", productName: "Antigravity", arguments: ["acp"],
        capabilities: [.modelSwitch, .modes, .effort, .images, .slashCommands, .contextUsage],
        modes: [
            AgentMode(id: "default", name: "Default", detail: "Asks before edits and commands"),
            AgentMode(id: "accept-edits", name: "Accept edits", detail: "Edits files in the workspace without asking", color: 0xA596F2),
            AgentMode(id: "auto", name: "Auto", detail: "Edits and safe commands; asks before irreversible ones", color: 0x0A84FF),
            AgentMode(id: "plan", name: "Plan", detail: "Plans before doing anything", color: 0x78B8B4),
        ],
        builtInMode: "default",
        check: ProviderCheck(binary: "agy", minimumVersion: "1.6.0", signInArguments: [], signedIn: { _ in nil },
                             signInCommand: "agy login", installPage: URL(string: "https://antigravity.google")))
}

/// Reading an ACP session's history: a short-lived process loads it
/// (`session/load` replays it as updates) and the same translator reads it.
enum ACPHistory {
    static func read(_ provider: ACPProvider, session: String, cwd: String) async -> AgentHistory? {
        let env = await withCheckedContinuation { c in ClaudeEnvironment.resolve { c.resume(returning: $0) } }
        guard let exe = ClaudeEnvironment.find(provider.check.binary, in: env.variables) else { return nil }
        let transport = ProcessTransport(executable: exe, arguments: provider.arguments, environment: env.variables, cwd: cwd)
        let rpc = JSONRPCClient(transport: transport, jsonrpcField: true)
        let translator = ACPTranslator(live: false)
        var history = AgentHistory()
        rpc.onNotification = { method, params in
            guard method == "session/update", let u = params["update"] as? JSONObject else { return }
            if u["sessionUpdate"] as? String == "session_info_update", let t = u["title"] as? String { history.title = t }
            let updates = translator.translate(u)
            if !updates.isEmpty { history.entries.append((updates, nil)) }
        }
        defer { transport.closeInput() }
        do {
            try transport.start()
            _ = try await rpc.request("initialize", ["protocolVersion": 1, "clientCapabilities": [:],
                                                     "clientInfo": ["name": "rap", "version": CodexSession.clientVersion]])
            _ = try await rpc.request("session/load", ["sessionId": session, "cwd": cwd, "mcpServers": []], timeout: 120)
        } catch {
            return nil
        }
        let last = translator.settle()
        if !last.isEmpty { history.entries.append((last, nil)) }
        return history
    }
}
