import Foundation

/// A Codex conversation: `codex app-server`, JSON-RPC over stdio (one
/// message per line, no `jsonrpc` field). Starts or resumes a thread, sends
/// prompts as turns (or steers the running one), answers approvals, and
/// reports what Codex does as `AgentUpdate`s (`CodexTranslator`). Checked
/// against Codex 0.178 by the P2 gate (docs/CODEX.md ▸ C0).
final class CodexSession: AgentSession {
    var onEvent: ((AgentEvent) -> Void)?
    /// Every message as Codex wrote it (for tests and recording).
    var onMessage: ((JSONObject) -> Void)?

    let transport: AgentTransport
    private let rpc: JSONRPCClient
    private let cwd: String
    private let launch: AgentLaunch
    private let translator: CodexTranslator
    /// Approvals waiting on the user, by request id (Codex's JSON-RPC id).
    private var pendingApprovals: [String: Any] = [:]
    /// What each offered choice sends back, by request then choice id.
    private var decisions: [String: [String: Any]] = [:]
    private var stopping = false
    private(set) var isRunning = false

    private(set) var threadID: String?
    /// The turn running now (steer goes to it; interrupt stops it).
    private var turnID: String?
    private var turnStarting = false
    private var contextWindow: Int?
    private var lastTokens: Int?
    /// The mode and model chosen in Rap: sent with every turn (turn/start
    /// takes them, and they apply from that turn on; thread/settings/update
    /// needs Codex's experimental API).
    private var mode: String?
    private var model: String?
    private var effort: String?
    /// File changes as they start, by item id: their approval asks about them.
    private var fileChanges: [String: [JSONObject]] = [:]
    /// Codex's skills for this folder, by name: their SKILL.md path, sent
    /// with a prompt that starts with `/name`.
    private var skills: [String: String] = [:]
    /// A `/compact` sent while a turn ran: runs when it ends (its prompt id).
    private var pendingCompact: String?
    /// Where this session's images go (AttachmentFiles.swift), and those
    /// sent, by the turn that took them: removed when it completes.
    let attachmentFolder = AttachmentFiles.sessionFolder()
    private var imagesByTurn: [String: [URL]] = [:]
    /// Turns that have completed (an answer can come after its turn ends).
    private var completedTurns: [String] = []

    static let clientVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1"

    init(transport: AgentTransport, cwd: String, launch: AgentLaunch = AgentLaunch()) {
        self.transport = transport
        self.cwd = cwd
        self.launch = launch
        translator = CodexTranslator(live: true, cwd: cwd)
        rpc = JSONRPCClient(transport: transport)
        rpc.agentName = "Codex"
        rpc.onMessage = { [weak self] in self?.onMessage?($0) }
        rpc.onNotification = { [weak self] in self?.notification($0, $1) }
        rpc.onRequest = { [weak self] in self?.serverRequest($0, $1, id: $2) }
        rpc.onExit = { [weak self] status, stderr in self?.exited(status, stderr) }
        rpc.onWriteFailed = { [weak self] in self?.onEvent?(.update(.error($0))) }
    }

    convenience init(codex: String, cwd: String, launch: AgentLaunch, environment: [String: String]) {
        self.init(transport: ProcessTransport(executable: codex, arguments: ["app-server"], environment: environment, cwd: cwd),
                  cwd: cwd, launch: launch)
    }

    // MARK: AgentSession

    func start() async throws -> AgentInfo {
        try transport.start()
        isRunning = true
        let hello = try await request("initialize", ["clientInfo": ["name": "rap", "title": "Rap", "version": Self.clientVersion]])
        notify("initialized")
        let models = (try? await request("model/list", [:]))?["data"] as? [JSONObject] ?? []
        // A new thread, a resumed one, or a fork (cut at the end of a turn).
        let r: JSONObject
        if let resume = launch.resume, let turn = launch.forkAt {
            r = try await request("thread/fork", ["threadId": resume, "lastTurnId": turn, "cwd": cwd, "excludeTurns": true])
        } else if let resume = launch.resume {
            r = try await request("thread/resume", ["threadId": resume, "cwd": cwd, "excludeTurns": true])
        } else {
            r = try await request("thread/start", ["cwd": cwd])
        }
        let thread = r["thread"] as? JSONObject ?? [:]
        threadID = thread["id"] as? String
        let commands = await loadCommands()
        let current = CodexProvider.mode(approval: r["approvalPolicy"], sandbox: r["sandbox"])
        if let id = threadID {
            onEvent?(.update(.session(id: id, model: r["model"] as? String, mode: current)))
        }
        return AgentInfo(
            version: (hello["userAgent"] as? String).flatMap { $0.split(separator: "/").dropFirst().first.map { String($0.split(separator: " ").first ?? "") } },
            models: models.compactMap { m in
                guard let id = m["id"] as? String ?? m["model"] as? String else { return nil }
                return AgentInfo.Model(value: id, name: m["displayName"] as? String ?? id, detail: m["description"] as? String ?? "",
                                       efforts: (m["supportedReasoningEfforts"] as? [JSONObject] ?? []).compactMap { $0["reasoningEffort"] as? String },
                                       defaultEffort: m["defaultReasoningEffort"] as? String, isDefault: m["isDefault"] as? Bool == true)
            },
            commands: commands,
            permissionMode: current,
            remoteControlAvailable: false)
    }

    // MARK: Slash commands

    /// Codex's own commands that Rap runs through the app-server (the rest
    /// of its TUI's are Rap's controls: model, mode, rename, fork).
    static let builtInCommands = [
        AgentInfo.Command(name: "compact", detail: "Summarize the conversation now, to free up the context window", argumentHint: ""),
    ]

    /// The `/` menu: the built-ins, then the folder's enabled skills
    /// (`skills/list`). A Codex without `skills/list` has the built-ins only.
    private func loadCommands(forceReload: Bool = false) async -> [AgentInfo.Command] {
        var params: JSONObject = ["cwds": [cwd]]
        if forceReload { params["forceReload"] = true }
        // Not held up for long: the menu can do without skills, a session can't wait.
        let entries = (try? await request("skills/list", params, timeout: 10))?["data"] as? [JSONObject] ?? []
        let found = Self.skills(entries)
        skills = Dictionary(found.map { ($0.command.name, $0.path) }, uniquingKeysWith: { first, _ in first })
        return Self.builtInCommands + found.map(\.command)
    }

    /// Enabled skills from `skills/list` entries, each with its SKILL.md
    /// path; the description is the short one where there is one.
    static func skills(_ entries: [JSONObject]) -> [(command: AgentInfo.Command, path: String)] {
        var seen = Set<String>()
        return entries.flatMap { $0["skills"] as? [JSONObject] ?? [] }.compactMap { s in
            guard s["enabled"] as? Bool != false, let name = s["name"] as? String, let path = s["path"] as? String,
                  !builtInCommands.contains(where: { $0.name == name }), seen.insert(name).inserted else { return nil }
            let short = (s["interface"] as? JSONObject)?["shortDescription"] as? String ?? s["shortDescription"] as? String
            let detail = short ?? (s["description"] as? String ?? "")
            return (AgentInfo.Command(name: name, detail: detail, argumentHint: "<task>"), path)
        }
    }

    /// `/name rest` → (name, rest); nil if the text isn't a command.
    static func command(in text: String) -> (name: String, rest: String)? {
        guard text.hasPrefix("/") else { return nil }
        let body = text.dropFirst()
        let name = body.prefix { !$0.isWhitespace }
        guard !name.isEmpty else { return nil }
        return (String(name), body.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func send(text: String, images: [AgentImage], uuid: String) {
        guard let thread = threadID else { return }
        let command = Self.command(in: text)
        if command?.name == "compact", command?.rest.isEmpty == true, images.isEmpty {
            // Queued like a prompt while Codex works; run once the turn ends.
            if turnID != nil || turnStarting { pendingCompact = uuid } else { compact(thread: thread, uuid: uuid) }
            return
        }
        // Codex reads images from files (localImage, as the gate checked).
        let files: [URL] = images.compactMap { image in
            guard let data = Data(base64Encoded: image.base64) else { return nil }
            return AttachmentFiles.write(data, ext: image.mediaType == "image/jpeg" ? "jpg" : "png", in: attachmentFolder)
        }
        var input: [JSONObject] = files.map { ["type": "localImage", "path": $0.path] }
        if !text.isEmpty { input.append(["type": "text", "text": text]) }
        // `/skill …`: the text as typed (so history reads the same), and the
        // skill itself, whose SKILL.md Codex gives the model.
        if let name = command?.name, let path = skills[name] {
            input.append(["type": "skill", "name": name, "path": path])
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                if let turn = self.turnID {
                    // Working: added to the running turn; Codex takes it up when it can.
                    _ = try await self.request("turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": input])
                    self.keep(files, until: turn)
                } else {
                    self.turnStarting = true
                    var params: JSONObject = ["threadId": thread, "input": input]
                    if let model = self.model { params["model"] = model }
                    if let effort = self.effort { params["effort"] = effort }
                    if let mode = self.mode, let m = CodexProvider.modeSettings[mode] {
                        params["approvalPolicy"] = m.approval
                        params["sandboxPolicy"] = m.sandbox
                    }
                    let r = try await self.request("turn/start", params)
                    self.turnStarting = false
                    let id = (r["turn"] as? JSONObject)?["id"] as? String
                    if let id, self.turnID == nil { self.turnID = id }
                    if let id { self.keep(files, until: id) } else { AttachmentFiles.remove(files) }
                }
                self.onEvent?(.update(.promptTakenUp(id: uuid)))
            } catch {
                AttachmentFiles.remove(files)  // not sent: not needed
                self.turnStarting = false
                // Not sent: the prompt isn't waiting for a turn any more.
                self.onEvent?(.update(.promptTakenUp(id: uuid)))
                self.onEvent?(.update(.error(error.localizedDescription)))
                self.onEvent?(.update(.turnEnded(error: nil)))
            }
        }
    }

    /// Keeps a turn's images until it completes (at once, if it already has).
    private func keep(_ files: [URL], until turn: String) {
        guard !files.isEmpty else { return }
        if completedTurns.contains(turn) { AttachmentFiles.remove(files) } else { imagesByTurn[turn, default: []] += files }
    }

    /// `/compact`: Codex runs it as a turn of its own (turn started, a
    /// contextCompaction item, turn completed), shown as any turn is.
    private func compact(thread: String, uuid: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.request("thread/compact/start", ["threadId": thread])
                self.onEvent?(.update(.promptTakenUp(id: uuid)))
            } catch {
                self.onEvent?(.update(.promptTakenUp(id: uuid)))
                self.onEvent?(.update(.error(error.localizedDescription)))
                self.onEvent?(.update(.turnEnded(error: nil)))
            }
        }
    }

    func rename(_ name: String) {
        guard let thread = threadID else { return }
        Task { _ = try? await request("thread/name/set", ["threadId": thread, "name": name]) }
    }

    func interrupt() async throws {
        guard let thread = threadID, let turn = turnID else { return }
        _ = try await request("turn/interrupt", ["threadId": thread, "turnId": turn])
    }

    func respond(to request: PermissionRequest, with decision: PermissionDecision) {
        guard let rpcID = pendingApprovals.removeValue(forKey: request.id) else { return }
        let offered = decisions.removeValue(forKey: request.id) ?? [:]
        let answer: Any
        switch decision {
        case .choice(let id): answer = offered[id] ?? id
        case .allow: answer = "accept"
        case .deny(_, let interrupt): answer = interrupt ? "cancel" : "decline"
        }
        rpc.respond(to: rpcID, result: ["decision": answer])
    }

    /// Applies from the next turn.
    func setModel(_ model: String?) async throws {
        self.model = model
    }

    /// Applies from the next turn.
    func setEffort(_ effort: String?) async throws -> String? {
        self.effort = effort
        return effort
    }

    /// Applies from the next turn (a turn running keeps the mode it started with).
    func setPermissionMode(_ mode: String) async throws -> String? {
        guard CodexProvider.modeSettings[mode] != nil else { throw AgentError.refused("Codex has no mode “\(mode)”.") }
        self.mode = mode
        return mode
    }

    func stopTask(_ id: String) async throws { throw AgentError.refused("Codex can't stop one background task.") }

    func contextPercent() async throws -> Double? {
        guard let window = contextWindow, window > 0, let used = lastTokens else { return nil }
        return min(100, Double(used) / Double(window) * 100)
    }

    func setRemoteControl(_ enabled: Bool, name: String?) async throws -> URL? {
        throw AgentError.refused("Remote Control isn't available for Codex in Rap yet.")
    }

    func stop() async {
        guard isRunning else { return }
        stopping = true
        // The gate found closing input enough; signals if not.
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

    // MARK: JSON-RPC

    private func notify(_ method: String, _ params: JSONObject = [:]) { rpc.notify(method, params) }

    private func request(_ method: String, _ params: JSONObject, timeout: TimeInterval = 60) async throws -> JSONObject {
        try await rpc.request(method, params, timeout: timeout)
    }

    private func notification(_ method: String, _ params: JSONObject) {
        switch method {
        case "turn/started":
            turnID = (params["turn"] as? JSONObject)?["id"] as? String ?? turnID
        case "turn/completed":
            turnID = nil
            fileChanges.removeAll()
            // Codex has the turn's images in its own session file now.
            if let id = (params["turn"] as? JSONObject)?["id"] as? String {
                AttachmentFiles.remove(imagesByTurn.removeValue(forKey: id) ?? [])
                completedTurns = Array((completedTurns + [id]).suffix(20))
            }
            if let uuid = pendingCompact, let thread = threadID {
                pendingCompact = nil
                compact(thread: thread, uuid: uuid)
            }
        case "item/started":
            if let item = params["item"] as? JSONObject, item["type"] as? String == "fileChange", let id = item["id"] as? String {
                fileChanges[id] = item["changes"] as? [JSONObject] ?? []
            }
        case "thread/tokenUsage/updated":
            let usage = params["tokenUsage"] as? JSONObject ?? [:]
            contextWindow = usage["modelContextWindow"] as? Int ?? contextWindow
            lastTokens = ((usage["last"] as? JSONObject)?["totalTokens"] as? Int) ?? lastTokens
        case "skills/changed":
            // A skill was added, changed or removed: the menu is read again.
            Task { [weak self] in
                guard let self else { return }
                let commands = await self.loadCommands(forceReload: true)
                self.onEvent?(.update(.commands(commands)))
            }
        case "serverRequest/resolved":
            // Answered elsewhere, or the turn ended: no longer waiting on the user.
            if let id = params["requestId"].map({ "\($0)" }), pendingApprovals.removeValue(forKey: id) != nil {
                onEvent?(.permissionCancelled(id: id))
            }
        default:
            break
        }
        for update in translator.translate(method: method, params: params) { onEvent?(.update(update)) }
    }

    private func serverRequest(_ method: String, _ p: JSONObject, id rpcID: Any) {
        let key = "\(rpcID)"
        switch method {
        case "item/commandExecution/requestApproval":
            pendingApprovals[key] = rpcID
            let command = CodexTranslator.command(p)
            onEvent?(.permissionRequest(PermissionRequest(
                id: key, kind: .execute, title: "Run this command?", summary: command, reason: p["reason"] as? String,
                choices: offer(key, CodexProvider.choices(p["availableDecisions"] as? [Any], forCommand: true, command: command)))))
        case "item/fileChange/requestApproval":
            pendingApprovals[key] = rpcID
            let changes = (p["itemId"] as? String).flatMap { fileChanges[$0] } ?? []
            let paths = changes.compactMap { $0["path"] as? String }.map { p -> String in
                p.hasPrefix(cwd + "/") ? String(p.dropFirst(cwd.count + 1)) : (p as NSString).abbreviatingWithTildeInPath
            }
            let diff = changes.compactMap { $0["diff"] as? String }.joined(separator: "\n")
            onEvent?(.permissionRequest(PermissionRequest(
                id: key, kind: .edit, title: paths.count == 1 ? "Make this change?" : "Make these changes?",
                summary: paths.joined(separator: "\n"), diff: diff.isEmpty ? nil : diff, reason: p["reason"] as? String,
                choices: offer(key, CodexProvider.choices(nil, forCommand: false)))))
        default:
            // Not handled yet (questions, MCP elicitations, …): say so rather than hang.
            rpc.respond(to: rpcID, errorCode: -32601, message: "Rap doesn't handle \(method) yet.")
        }
    }

    /// Remembers what a request's choices send back; returns the choices.
    private func offer(_ key: String, _ c: (choices: [PermissionChoice], decisions: [String: Any])) -> [PermissionChoice] {
        decisions[key] = c.decisions
        return c.choices
    }

    private func exited(_ status: Int32, _ stderr: String) {
        isRunning = false
        imagesByTurn.removeAll()
        try? FileManager.default.removeItem(at: attachmentFolder)
        let error: String? = stopping ? nil : (stderr.isEmpty ? "Codex stopped (status \(status))." : stderr)
        onEvent?(.exited(status: status, error: error))
    }
}
