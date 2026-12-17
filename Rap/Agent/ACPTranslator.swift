import Foundation

/// An ACP agent's `session/update` notifications as `AgentUpdate`s, live and
/// when `session/load` replays a session's history (`live: false`). ACP's
/// message chunks carry no start or end, so a reply is a run of chunks with
/// the same message id: it starts with its first chunk and settles when
/// something else arrives, or the turn ends (`settle()`). Shapes checked
/// against Antigravity 1.6.0 (docs/PROVIDERS.md ▸ P5).
final class ACPTranslator {
    let live: Bool

    /// The run of chunks open now: its kind, id and text so far.
    private var open: (kind: String, id: String, text: String)?
    private var count = 0

    init(live: Bool) { self.live = live }

    func translate(_ u: JSONObject) -> [AgentUpdate] {
        guard let kind = u["sessionUpdate"] as? String else { return [] }
        switch kind {
        case "agent_message_chunk", "agent_thought_chunk", "user_message_chunk":
            return chunk(kind, u)
        default:
            break
        }
        var out = settle()
        switch kind {
        case "tool_call":
            guard let id = u["toolCallId"] as? String else { break }
            out.append(.tool(Self.call(id, u)))
            // In history a call arrives already finished.
            if !live, let status = u["status"] as? String, status == "completed" || status == "failed" {
                out.append(.toolResult(id: id, text: Self.content(u), isError: status == "failed", raw: nil, parent: nil))
            }
        case "tool_call_update":
            guard let id = u["toolCallId"] as? String, let status = u["status"] as? String,
                  status == "completed" || status == "failed" else { break }
            out.append(.toolResult(id: id, text: Self.content(u), isError: status == "failed", raw: nil, parent: nil))
        case "available_commands_update":
            out.append(.commands((u["availableCommands"] as? [JSONObject] ?? []).compactMap { c in
                guard let name = c["name"] as? String else { return nil }
                let hint = (c["input"] as? JSONObject)?["hint"] as? String ?? ""
                return AgentInfo.Command(name: name, detail: c["description"] as? String ?? "", argumentHint: hint)
            }))
        case "current_mode_update":
            if let m = u["currentModeId"] as? String { out.append(.mode(m)) }
        case "session_info_update":
            if let t = u["title"] as? String, !t.isEmpty { out.append(.title(t)) }
        default:
            break   // usage (the session keeps it), plans, config changes
        }
        return out
    }

    /// The turn ended: whatever was streaming settles.
    func settle() -> [AgentUpdate] {
        guard let o = open else { return [] }
        open = nil
        switch o.kind {
        case "agent_message_chunk": return [.reply(text: o.text, block: live ? o.id : nil, entry: nil)]
        case "agent_thought_chunk": return [.thinking(text: o.text, block: live ? o.id : nil)]
        default: return o.text.isEmpty ? [] : [.userPrompt(text: o.text, images: [])]
        }
    }

    private func chunk(_ kind: String, _ u: JSONObject) -> [AgentUpdate] {
        let text = (u["content"] as? JSONObject)?["text"] as? String ?? ""
        let messageID = u["messageId"] as? String
        // Rap's own prompts aren't echoed back live; in history they're the prompts.
        if kind == "user_message_chunk" && live { return [] }
        var out: [AgentUpdate] = []
        if let o = open, o.kind == kind, messageID == nil || o.id.hasPrefix(messageID! + "#") {
            open?.text += text
        } else {
            out = settle()
            count += 1
            let id = "\(messageID ?? "m")#\(count)"
            open = (kind, id, text)
            if live, kind != "user_message_chunk" {
                out.append(.activity)
                out.append(.blockStarted(id: id, kind: kind == "agent_thought_chunk" ? .thinking : .text))
                if !text.isEmpty { out.append(.blockDelta(id: id, text: text)) }
            }
            return out
        }
        if live, kind != "user_message_chunk", let o = open, !text.isEmpty { out.append(.blockDelta(id: o.id, text: text)) }
        return out
    }

    /// A tool call: its kind, a short name, and its title as the argument
    /// the step's line shows (`Run(touch allowed.txt)`).
    static func call(_ id: String, _ u: JSONObject) -> ToolCall {
        var kind = toolKind(u["kind"] as? String)
        var title = u["title"] as? String ?? ""
        // Grok's calls start as "other", titled with the tool's name; the
        // command is in its raw input.
        if let command = command(u) {
            if kind == .other { kind = .execute }
            title = command
        }
        let name: String = switch kind {
        case .execute: "Run"
        case .edit: "Edit"
        case .read: "Read"
        case .search: "Search"
        case .fetch: "Fetch"
        case .delete: "Delete"
        case .move: "Move"
        case .think: "Think"
        default: (u["name"] as? String) ?? "Tool"
        }
        return ToolCall(id: id, name: name, input: ["description": title], kind: kind, title: title)
    }

    /// A shell command in a call's raw input (Grok's), if any.
    static func command(_ u: JSONObject) -> String? {
        guard let c = (u["rawInput"] as? JSONObject)?["command"] as? String, !c.isEmpty else { return nil }
        return c
    }

    static func toolKind(_ s: String?) -> ToolKind {
        guard let s, let k = ToolKind(rawValue: s) else { return .other }
        return k
    }

    /// A tool call's content as text: its text blocks and diffs.
    static func content(_ u: JSONObject) -> String {
        (u["content"] as? [JSONObject] ?? []).compactMap { c -> String? in
            switch c["type"] as? String {
            case "content": (c["content"] as? JSONObject)?["text"] as? String
            case "diff":
                "\(c["path"] as? String ?? "")\n" + (c["newText"] as? String ?? "")
            default: nil
            }
        }.joined(separator: "\n")
    }
}
