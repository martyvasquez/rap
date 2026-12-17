import Foundation

/// Reading a saved Codex thread, so a restored conversation shows its
/// history. Codex keeps it behind app-server, not in a file Rap should
/// parse: one short-lived app-server, shared by every restored Codex tab,
/// pages the thread's turns (`thread/turns/list` with full items, as Codex
/// asks instead of full-history reads) and stops when idle. The items go
/// through the same translator as live ones.
final class CodexHistory {
    static let shared = CodexHistory()

    /// How much a restored conversation shows: its last turns.
    static let turns = 120
    private static let pageSize = 30

    private var rpc: JSONRPCClient?
    private var starting: Task<JSONRPCClient, Error>?
    private var idle: DispatchWorkItem?

    /// `upTo`: a fork's history, cut at the end of that turn.
    func read(thread: String, upTo: String?, cwd: String) async -> AgentHistory? {
        idle?.cancel()
        defer { stopWhenIdle() }
        guard let rpc = try? await client() else { return nil }
        var turns: [JSONObject] = []
        var cursor: Any?
        // Newest first, back to the limit (or, for a fork, oldest first up to its turn).
        let forward = upTo != nil
        for _ in 0..<(forward ? 400 / Self.pageSize : Self.turns / Self.pageSize) {
            var params: JSONObject = ["threadId": thread, "limit": Self.pageSize, "itemsView": "full",
                                      "sortDirection": forward ? "asc" : "desc"]
            if let cursor { params["cursor"] = cursor }
            guard let page = try? await rpc.request("thread/turns/list", params) else { return turns.isEmpty ? nil : history(turns, cwd) }
            let data = page["data"] as? [JSONObject] ?? []
            turns += data
            if let upTo, let i = turns.firstIndex(where: { $0["id"] as? String == upTo }) {
                turns = Array(turns[...i])
                break
            }
            cursor = page["nextCursor"]
            if data.isEmpty || cursor == nil || cursor is NSNull { break }
        }
        if !forward { turns.reverse() }
        var h = history(turns, cwd)
        if let read = try? await rpc.request("thread/read", ["threadId": thread]),
           let name = (read["thread"] as? JSONObject)?["name"] as? String, !name.isEmpty {
            h.title = name
        }
        return h
    }

    func history(_ turns: [JSONObject], _ cwd: String) -> AgentHistory {
        let translator = CodexTranslator(live: false, cwd: cwd)
        var h = AgentHistory()
        for turn in turns {
            let id = turn["id"] as? String
            let date = (turn["startedAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
            var updates: [AgentUpdate] = []
            for item in turn["items"] as? [JSONObject] ?? [] {
                var params: JSONObject = ["item": item]
                if let id { params["turnId"] = id }
                updates += translator.translate(method: "item/completed", params: params)
            }
            h.entries.append((updates, date))
        }
        return h
    }

    // MARK: The reader process

    private func client() async throws -> JSONRPCClient {
        if let rpc, rpc.transport.isRunning { return rpc }
        if let starting { return try await starting.value }
        let task = Task { () throws -> JSONRPCClient in
            let env = await withCheckedContinuation { c in ClaudeEnvironment.resolve { c.resume(returning: $0) } }
            guard let codex = ClaudeEnvironment.find("codex", in: env.variables) else { throw AgentError.notInstalledCodex }
            let transport = ProcessTransport(executable: codex, arguments: ["app-server"], environment: env.variables,
                                             cwd: NSHomeDirectory())
            let rpc = JSONRPCClient(transport: transport)
            rpc.agentName = "Codex"
            try transport.start()
            _ = try await rpc.request("initialize", ["clientInfo": ["name": "rap", "title": "Rap", "version": CodexSession.clientVersion]])
            rpc.notify("initialized")
            return rpc
        }
        starting = task
        defer { starting = nil }
        let rpc = try await task.value
        self.rpc = rpc
        return rpc
    }

    private func stopWhenIdle() {
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.stop() } }
        idle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    /// Closes the reader (idle, or Rap quitting).
    func stop() {
        idle?.cancel()
        rpc?.transport.closeInput()
        rpc = nil
    }
}
