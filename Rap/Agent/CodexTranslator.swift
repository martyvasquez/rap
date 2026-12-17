import Foundation

/// Codex app-server's notifications (and the items of a saved thread) as
/// `AgentUpdate`s. Codex-only knowledge lives here: its item types, how its
/// turns end, its retrying errors. One per session (and one per history
/// read: `live: false`). Shapes checked against Codex 0.178 (the P2 gate,
/// docs/CODEX.md ▸ C0).
final class CodexTranslator {
    let live: Bool
    /// The project's folder: paths in tool lines are shown relative to it.
    let cwd: String

    init(live: Bool, cwd: String) {
        self.live = live
        self.cwd = cwd
    }

    func translate(method: String, params p: JSONObject) -> [AgentUpdate] {
        switch method {
        case "thread/started":
            guard let id = (p["thread"] as? JSONObject)?["id"] as? String else { return [] }
            return [.session(id: id, model: nil, mode: nil)]
        case "turn/started":
            return live ? [.activity] : []
        case "item/started":
            guard live, let item = p["item"] as? JSONObject else { return [] }
            return started(item)
        case "item/agentMessage/delta", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            guard live, let id = p["itemId"] as? String, let delta = p["delta"] as? String else { return [] }
            return [.blockDelta(id: id, text: delta)]
        case "item/completed":
            guard let item = p["item"] as? JSONObject else { return [] }
            return completed(item, turn: p["turnId"] as? String)
        case "turn/completed":
            guard live else { return [] }
            let turn = p["turn"] as? JSONObject ?? [:]
            if turn["status"] as? String == "failed" {
                let message = (turn["error"] as? JSONObject)?["message"] as? String
                return [.turnEnded(error: message ?? "Codex stopped with an error.")]
            }
            return [.turnEnded(error: nil)]
        case "error":
            let error = p["error"] as? JSONObject ?? [:]
            let message = error["message"] as? String ?? "Codex reported an error."
            // A rate limit or dropped stream Codex retries itself: a status, not an error.
            if p["willRetry"] as? Bool == true { return [.status(message.hasPrefix("Reconnecting") ? "Retrying…" : message)] }
            return [.error(message)]
        case "thread/name/updated":
            if let name = p["name"] as? String ?? p["threadName"] as? String, !name.isEmpty { return [.title(name)] }
            return []
        case "thread/compacted":
            return [.notice("Conversation compacted")]
        case "model/rerouted":
            if let to = p["toModel"] as? String ?? p["model"] as? String { return [.notice("Codex switched to \(to) for this turn")] }
            return []
        case "warning", "configWarning", "guardianWarning":
            if let m = p["message"] as? String ?? p["summary"] as? String, !m.isEmpty { return [.warning(m)] }
            return []
        default:
            return []
        }
    }

    // MARK: Items

    private func started(_ item: JSONObject) -> [AgentUpdate] {
        guard let id = item["id"] as? String else { return [] }
        switch item["type"] as? String {
        case "agentMessage": return [.blockStarted(id: id, kind: .text)]
        case "reasoning": return [.blockStarted(id: id, kind: .thinking)]
        case "userMessage": return []   // Rap's own prompt (shown when sent)
        default:
            return tool(item).map { [.tool($0)] } ?? []
        }
    }

    private func completed(_ item: JSONObject, turn: String?) -> [AgentUpdate] {
        guard let id = item["id"] as? String else { return [] }
        switch item["type"] as? String {
        case "userMessage":
            // Live, it's Rap's own prompt; in history, it's shown as typed.
            guard !live else { return [] }
            let text = (item["content"] as? [JSONObject] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            return text.isEmpty ? [] : [.userPrompt(text: text, images: [])]
        case "agentMessage":
            let text = item["text"] as? String ?? ""
            return [.reply(text: text, block: live ? id : nil, entry: turn)]
        case "reasoning":
            let summary = (item["summary"] as? [Any] ?? []).compactMap { ($0 as? String) ?? ($0 as? JSONObject)?["text"] as? String }
            let text = summary.joined(separator: "\n\n")
            if live { return [.thinking(text: text, block: id)] }
            return text.isEmpty ? [] : [.thinking(text: text, block: nil)]
        case "contextCompaction":
            return [.notice("Conversation compacted")]
        default:
            guard let call = tool(item) else { return [] }
            let status = item["status"] as? String ?? "completed"
            let exit = item["exitCode"] as? Int
            let failed = status != "completed" || (exit != nil && exit != 0)
            let result = resultText(item, status: status)
            // In history the call hasn't been seen: it comes first.
            return (live ? [] : [.tool(call)]) + [.toolResult(id: id, text: result, isError: failed, raw: nil, parent: nil)]
        }
    }

    /// A tool-like item as a call: its kind, a short name and the input
    /// the step's line reads (`Run(touch allowed.txt)`).
    private func tool(_ item: JSONObject) -> ToolCall? {
        guard let id = item["id"] as? String, let type = item["type"] as? String else { return nil }
        switch type {
        case "commandExecution":
            let command = Self.command(item)
            return ToolCall(id: id, name: "Run", input: ["command": command], kind: Self.kind(ofCommand: item), title: command)
        case "fileChange":
            let paths = (item["changes"] as? [JSONObject] ?? []).compactMap { $0["path"] as? String }.map(relative)
            let shown = paths.count > 1 ? "\(paths[0]) and \(paths.count - 1) more" : paths.first ?? ""
            return ToolCall(id: id, name: "Edit", input: ["path": shown, "changes": item["changes"] ?? []], kind: .edit, title: shown)
        case "mcpToolCall":
            let server = item["server"] as? String ?? "MCP"
            let name = item["tool"] as? String ?? "tool"
            return ToolCall(id: id, name: "\(server): \(name)", input: item["arguments"] as? JSONObject ?? [:], kind: .other)
        case "webSearch":
            let query = item["query"] as? String ?? ""
            return ToolCall(id: id, name: "Search", input: ["query": query], kind: .fetch, title: query)
        case "imageView":
            let path = relative(item["path"] as? String ?? "")
            return ToolCall(id: id, name: "View", input: ["path": path], kind: .read, title: path)
        case "plan":
            return ToolCall(id: id, name: "Plan", input: [:], kind: .plan)
        case "collabAgentToolCall", "subAgentActivity":
            return ToolCall(id: id, name: "Agent", input: ["description": item["prompt"] as? String ?? ""], kind: .subagent)
        case "agentMessage", "reasoning", "userMessage", "contextCompaction":
            return nil
        default:
            return ToolCall(id: id, name: type, input: [:], kind: .other)
        }
    }

    private func resultText(_ item: JSONObject, status: String) -> String {
        switch item["type"] as? String {
        case "commandExecution":
            if status == "declined" { return "You declined this." }
            return item["aggregatedOutput"] as? String ?? ""
        case "fileChange":
            if status == "declined" { return "You declined this." }
            return (item["changes"] as? [JSONObject] ?? []).map { c in
                "\(relative(c["path"] as? String ?? ""))\n\(c["diff"] as? String ?? "")"
            }.joined(separator: "\n")
        case "mcpToolCall":
            return (item["result"] as? JSONObject).flatMap { r in
                (r["content"] as? [JSONObject])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
            } ?? ""
        default:
            return ""
        }
    }

    /// The command as typed: Codex wraps it (`/bin/zsh -lc '…'`) and also
    /// lists what it does (`commandActions`).
    static func command(_ item: JSONObject) -> String {
        let actions = (item["commandActions"] as? [JSONObject] ?? []).compactMap { $0["command"] as? String }
        if !actions.isEmpty { return actions.joined(separator: " && ") }
        let raw = item["command"] as? String ?? ""
        if let r = raw.range(of: " -lc '"), raw.hasSuffix("'") {
            return String(raw[r.upperBound..<raw.index(before: raw.endIndex)])
        }
        return raw
    }

    /// What a command does, from Codex's reading of it.
    static func kind(ofCommand item: JSONObject) -> ToolKind {
        let types = Set((item["commandActions"] as? [JSONObject] ?? []).compactMap { $0["type"] as? String })
        if types == ["read"] { return .read }
        if !types.isEmpty, types.isSubset(of: ["read", "search", "listFiles"]) { return .search }
        return .execute
    }

    private func relative(_ path: String) -> String {
        if path.hasPrefix(cwd + "/") { return String(path.dropFirst(cwd.count + 1)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }
}
