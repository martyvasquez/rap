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
    private let cwd: String
    private let launch: AgentLaunch
    private let translator: CodexTranslator
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<JSONBox, Error>] = [:]
    /// Approvals waiting on the user, by request id (Codex's JSON-RPC id).
    private var pendingApprovals: [String: Any] = [:]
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
    /// File changes as they start, by item id: their approval asks about them.
    private var fileChanges: [String: [JSONObject]] = [:]

    static let clientVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1"

    init(transport: AgentTransport, cwd: String, launch: AgentLaunch = AgentLaunch()) {
        self.transport = transport
        self.cwd = cwd
        self.launch = launch
        translator = CodexTranslator(live: true, cwd: cwd)
        transport.onLine = { [weak self] in self?.receive($0) }
        transport.onExit = { [weak self] status, stderr in self?.exited(status, stderr) }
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
        let current = CodexProvider.mode(approval: r["approvalPolicy"], sandbox: r["sandbox"])
        if let id = threadID {
            onEvent?(.update(.session(id: id, model: r["model"] as? String, mode: current)))
        }
        return AgentInfo(
            version: (hello["userAgent"] as? String).flatMap { $0.split(separator: "/").dropFirst().first.map { String($0.split(separator: " ").first ?? "") } },
            models: models.compactMap { m in
                guard let id = m["id"] as? String ?? m["model"] as? String else { return nil }
                return AgentInfo.Model(value: id, name: m["displayName"] as? String ?? id, detail: m["description"] as? String ?? "")
            },
            commands: [],
            permissionMode: current,
            remoteControlAvailable: false)
    }

    func send(text: String, images: [AgentImage], uuid: String) {
        guard let thread = threadID else { return }
        var input: [JSONObject] = images.compactMap { image in
            // Codex reads images from files (localImage, as the gate checked).
            let ext = image.mediaType == "image/jpeg" ? "jpg" : "png"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("rap-\(UUID().uuidString).\(ext)")
            guard let data = Data(base64Encoded: image.base64), (try? data.write(to: url)) != nil else { return nil }
            return ["type": "localImage", "path": url.path]
        }
        if !text.isEmpty { input.append(["type": "text", "text": text]) }
        Task { [weak self] in
            guard let self else { return }
            do {
                if let turn = self.turnID {
                    // Working: added to the running turn; Codex takes it up when it can.
                    _ = try await self.request("turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": input])
                } else {
                    self.turnStarting = true
                    var params: JSONObject = ["threadId": thread, "input": input]
                    if let model = self.model { params["model"] = model }
                    if let mode = self.mode, let m = CodexProvider.modeSettings[mode] {
                        params["approvalPolicy"] = m.approval
                        params["sandboxPolicy"] = m.sandbox
                    }
                    let r = try await self.request("turn/start", params)
                    self.turnStarting = false
                    if let id = (r["turn"] as? JSONObject)?["id"] as? String, self.turnID == nil { self.turnID = id }
                }
                self.onEvent?(.update(.promptTakenUp(id: uuid)))
            } catch {
                self.turnStarting = false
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
        let answer: Any
        switch decision {
        case .choice(let id): answer = CodexProvider.decision(id)
        case .allow: answer = "accept"
        case .deny(_, let interrupt): answer = interrupt ? "cancel" : "decline"
        }
        write(["id": rpcID, "result": ["decision": answer]])
    }

    /// Applies from the next turn.
    func setModel(_ model: String?) async throws {
        self.model = model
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

    private func write(_ m: JSONObject) {
        guard let data = try? JSONSerialization.data(withJSONObject: m) else { return }
        transport.write(data)
    }

    private func notify(_ method: String, _ params: JSONObject = [:]) { write(["method": method, "params": params]) }

    private func request(_ method: String, _ params: JSONObject, timeout: TimeInterval = 60) async throws -> JSONObject {
        guard transport.isRunning || !isRunning else { throw AgentError.notRunning }
        let id = nextID
        nextID += 1
        let box: JSONBox = try await withCheckedThrowingContinuation { c in
            waiting[id] = c
            write(["id": id, "method": method, "params": params])
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated {
                    self?.waiting.removeValue(forKey: id)?.resume(throwing: AgentError.timedOut(method))
                }
            }
        }
        return box.value
    }

    private func receive(_ line: Data) {
        guard let m = try? JSONSerialization.jsonObject(with: line) as? JSONObject else { return }
        onMessage?(m)
        let method = m["method"] as? String
        // A response to one of Rap's requests.
        if method == nil, let id = m["id"] as? Int {
            guard let c = waiting.removeValue(forKey: id) else { return }
            if let error = m["error"] as? JSONObject {
                c.resume(throwing: AgentError.refused(error["message"] as? String ?? "Codex refused the request."))
            } else {
                c.resume(returning: JSONBox(value: m["result"] as? JSONObject ?? [:]))
            }
            return
        }
        guard let method else { return }
        let params = m["params"] as? JSONObject ?? [:]
        // A request from Codex: approvals.
        if let rpcID = m["id"] {
            serverRequest(method, params, id: rpcID)
            return
        }
        switch method {
        case "turn/started":
            turnID = (params["turn"] as? JSONObject)?["id"] as? String ?? turnID
        case "turn/completed":
            turnID = nil
            fileChanges.removeAll()
        case "item/started":
            if let item = params["item"] as? JSONObject, item["type"] as? String == "fileChange", let id = item["id"] as? String {
                fileChanges[id] = item["changes"] as? [JSONObject] ?? []
            }
        case "thread/tokenUsage/updated":
            let usage = params["tokenUsage"] as? JSONObject ?? [:]
            contextWindow = usage["modelContextWindow"] as? Int ?? contextWindow
            lastTokens = ((usage["last"] as? JSONObject)?["totalTokens"] as? Int) ?? lastTokens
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
                choices: CodexProvider.choices(p["availableDecisions"] as? [Any], forCommand: true))))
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
                choices: CodexProvider.choices(nil, forCommand: false))))
        default:
            // Not handled yet (questions, MCP elicitations, …): say so rather than hang.
            write(["id": rpcID, "error": ["code": -32601, "message": "Rap doesn't handle \(method) yet."]])
        }
    }

    private func exited(_ status: Int32, _ stderr: String) {
        isRunning = false
        for (_, c) in waiting { c.resume(throwing: AgentError.exited("Codex stopped.")) }
        waiting.removeAll()
        let error: String? = stopping ? nil : (stderr.isEmpty ? "Codex stopped (status \(status))." : stderr)
        onEvent?(.exited(status: status, error: error))
    }
}
