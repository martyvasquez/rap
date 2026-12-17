import AppKit

/// Claude Code's messages (stream-json, and the entries of a saved
/// transcript, which have the same shape) as `AgentUpdate`s. Claude-only
/// knowledge lives here: its message types, tag-wrapped slash commands,
/// placeholder replies, the echo of prompts Rap sent, Rap's silent
/// `/rename`. One per session (and one per history read: `live: false`).
/// Adapted from what was MessageReader.swift (and before it, Toasty's
/// ClaudeConversation.handleSDK).
final class ClaudeTranslator {
    let live: Bool

    /// Prompts sent from Rap, until Claude Code echoes them.
    private var sent: Set<String> = []
    /// The last prompt's text, sent or seen (a slash command's placeholder
    /// reply is shown; other placeholder replies aren't).
    private var lastPrompt = ""
    /// `/rename`s Rap sent: their echo, output and result aren't shown.
    private var silent = 0

    /// The blocks streaming in the current message, by Claude Code's index.
    private var streaming: [Int: (id: String, kind: AgentUpdate.BlockKind)] = [:]
    private var settled: Set<String> = []
    private var messageID: String?
    private var blockCount = 0

    init(live: Bool) { self.live = live }

    // MARK: From Rap

    /// A prompt Rap is sending: its echo is Rap's own.
    func sending(_ text: String, uuid: String) {
        sent.insert(uuid)
        lastPrompt = text
    }

    /// A `/rename` Rap is sending: nothing about it is shown.
    func renaming(uuid: String) {
        sent.insert(uuid)
        silent += 1
    }

    // MARK: From Claude Code

    func translate(_ m: JSONObject) -> [AgentUpdate] {
        var out: [AgentUpdate] = []
        let parent = m["parent_tool_use_id"] as? String
        let type = m["type"] as? String ?? ""

        if live, ["stream_event", "assistant"].contains(type),
           (m["message"] as? JSONObject)?["model"] as? String != "<synthetic>" {
            out.append(.activity)
        }

        switch type {
        case "system": system(m, &out)

        case "stream_event":
            guard live, parent == nil, let event = m["event"] as? JSONObject else { break }
            stream(event, &out)

        case "assistant":
            guard let message = m["message"] as? JSONObject else { break }
            // Claude Code's placeholder replies ("No response requested."
            // after an interrupt) aren't shown, as in the CLI; a slash
            // command's output (/context, /cost) is.
            if message["model"] as? String == "<synthetic>", !lastPrompt.hasPrefix("/") { break }
            let content = message["content"] as? [JSONObject] ?? []
            if let parent {
                for block in content where block["type"] as? String == "tool_use" {
                    if let call = toolCall(block, parent: parent) { out.append(.tool(call)) }
                }
                break
            }
            for block in content { assistantBlock(block, messageID: message["id"] as? String, uuid: m["uuid"] as? String, &out) }
            if live, let error = m["error"] as? String { out.append(.error(Self.describeAssistantError(error))) }

        case "user": user(m, parent: parent, &out)

        case "command_lifecycle":
            // Claude Code took a prompt up (or dropped it).
            guard live, let id = m["command_uuid"] as? String, m["state"] as? String != "queued" else { break }
            out.append(.promptTakenUp(id: id))

        case "prompt_suggestion":
            guard live, let text = m["suggestion"] as? String else { break }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(.suggestion(t)) }

        case "tool_progress":
            if let id = m["tool_use_id"] as? String { out.append(.toolElapsed(id: id, seconds: m["elapsed_time_seconds"] as? Double)) }

        case "result":
            guard live else { break }
            // Rap's own /rename finished: not a turn of the conversation.
            if silent > 0, (m["result"] as? String)?.hasPrefix("Session renamed") == true {
                silent -= 1
                break
            }
            endStreaming()
            let subtype = m["subtype"] as? String ?? ""
            var error: String?
            if subtype != "success" || m["is_error"] as? Bool == true {
                let errors = (m["errors"] as? [String])?.joined(separator: "\n")
                let detail = (m["result"] as? String) ?? errors ?? subtype
                error = detail.isEmpty ? "Claude Code stopped with an error." : detail
            }
            out.append(.turnEnded(error: error))

        default:
            break
        }
        return out
    }

    private func system(_ m: JSONObject, _ out: inout [AgentUpdate]) {
        switch m["subtype"] as? String {
        case "init":
            if let id = m["session_id"] as? String {
                out.append(.session(id: id, model: m["model"] as? String, mode: m["permissionMode"] as? String))
            }
        case "background_tasks_changed":
            guard live else { return }
            out.append(.backgroundTasks((m["tasks"] as? [JSONObject] ?? []).compactMap { t in
                guard let id = t["task_id"] as? String, t["ambient"] as? Bool != true else { return nil }
                return AgentTask(id: id, description: t["description"] as? String ?? "")
            }))
        case "session_title_changed":
            if let t = m["title"] as? String, !t.isEmpty { out.append(.title(t)) }
        case "compact_boundary":
            out.append(.notice("Conversation compacted"))
        case "status":
            out.append(.status((m["status"] as? String) == "compacting" ? "Compacting conversation…" : nil))
        case "local_command_output":
            guard let text = m["content"] as? String, !text.isEmpty else { return }
            if silent > 0, text.contains("Session renamed") { return }
            out.append(.notice(text))
        case "api_retry":
            out.append(.status("Retrying\((m["attempt"] as? Int).map { " (attempt \($0))" } ?? "")…"))
        case "informational":
            // Claude Code's banner lines: hook feedback, warnings. `info`
            // only shows in the CLI's transcript mode.
            guard let text = m["content"] as? String, !text.isEmpty else { return }
            let warning: Bool
            switch m["level"] as? String {
            case "warning": warning = true
            case "notice", "suggestion": warning = false
            default: return
            }
            // Progress for the same tool call updates one line.
            if let key = m["tool_use_id"] as? String {
                out.append(.progressLine(key: key, warning: warning, text: text))
            } else {
                out.append(warning ? .warning(text) : .notice(text))
            }
        default:
            break
        }
    }

    private func user(_ m: JSONObject, parent: String?, _ out: inout [AgentUpdate]) {
        guard let message = m["message"] as? JSONObject else { return }
        let replay = m["isReplay"] as? Bool == true
        // The echo of a prompt sent from Rap: already shown.
        if live, replay, let id = m["uuid"] as? String, sent.remove(id) != nil {
            out.append(.promptTakenUp(id: id))
            return
        }
        // Context Claude Code adds (reminders, notices) isn't shown.
        if m["isMeta"] as? Bool == true { return }
        // Rap's own /rename, and what it printed.
        if live, silent > 0, let text = message["content"] as? String,
           text.contains("<command-name>/rename</command-name>") || text.contains("Session renamed") { return }
        if let text = message["content"] as? String {
            if !live || replay { userText(text, images: [], &out) }
            return
        }
        let showsPrompt = parent == nil && (!live || replay)
        var images: [NSImage] = []
        var texts: [String] = []
        let raw = m["tool_use_result"] ?? m["toolUseResult"]
        for block in message["content"] as? [JSONObject] ?? [] {
            switch block["type"] as? String {
            case "image":
                if showsPrompt, let source = block["source"] as? JSONObject, let b64 = source["data"] as? String,
                   let data = Data(base64Encoded: b64), let image = NSImage(data: data) {
                    images.append(image)
                }
            case "tool_result":
                guard let id = block["tool_use_id"] as? String else { continue }
                let text = Self.resultText(block["content"])
                // Claude Code's rejection notice is addressed to Claude; say
                // what happened instead (as the CLI does).
                let shown = text.hasPrefix("The user doesn't want to proceed with this tool use") ? "You rejected this." : text
                out.append(.toolResult(id: id, text: shown, isError: block["is_error"] as? Bool ?? false,
                                       raw: parent == nil ? raw : nil, parent: parent))
            case "text":
                if showsPrompt, let t = block["text"] as? String { texts.append(t) }
            default:
                break
            }
        }
        // Each text as typed; the images go with the last prompt (or alone).
        var prompts: [AgentUpdate] = []
        for t in texts { userText(t, images: [], &prompts) }
        if !images.isEmpty {
            if let i = prompts.lastIndex(where: { if case .userPrompt = $0 { true } else { false } }),
               case .userPrompt(let text, _) = prompts[i] {
                prompts[i] = .userPrompt(text: text, images: images)
            } else {
                prompts.append(.userPrompt(text: "", images: images))
            }
        }
        out += prompts
    }

    /// A prompt as saved, shown as it was typed.
    private func userText(_ raw: String, images: [NSImage], _ out: inout [AgentUpdate]) {
        // Slash commands are saved as tagged text; show them as typed.
        if let name = Self.tag("command-name", in: raw) {
            let args = Self.tag("command-args", in: raw) ?? ""
            prompt(args.isEmpty ? name : "\(name) \(args)", images, &out)
            return
        }
        if let stdout = Self.tag("local-command-stdout", in: raw) {
            if !stdout.isEmpty { out.append(.notice(stdout)) }
            return
        }
        // How a background task ended: its one-line summary.
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<task-notification>") {
            if let summary = Self.tag("summary", in: raw), !summary.isEmpty { out.append(.notice(summary)) }
            return
        }
        if raw.hasPrefix("<") && (raw.contains("<system-reminder>") || raw.hasPrefix("<local-command") || raw.hasPrefix("<command-message>")) {
            return
        }
        if raw.hasPrefix("[Request interrupted by user") {
            out.append(.notice("Interrupted"))
            return
        }
        prompt(raw, images, &out)
    }

    private func prompt(_ text: String, _ images: [NSImage], _ out: inout [AgentUpdate]) {
        lastPrompt = text
        out.append(.userPrompt(text: text, images: images))
    }

    // MARK: Streaming

    private func stream(_ e: JSONObject, _ out: inout [AgentUpdate]) {
        switch e["type"] as? String {
        case "message_start":
            endStreaming()
            messageID = (e["message"] as? JSONObject)?["id"] as? String
            out.append(.messageStarted)
        case "content_block_start":
            guard let index = e["index"] as? Int, let block = e["content_block"] as? JSONObject else { return }
            let kind: AgentUpdate.BlockKind
            switch block["type"] as? String {
            case "text": kind = .text
            case "thinking": kind = .thinking
            case "tool_use":
                guard let id = block["id"] as? String else { return }
                kind = .tool(id: id, name: block["name"] as? String ?? "Tool")
            default: return
            }
            blockCount += 1
            let id: String
            if case .tool(let toolID, _) = kind { id = toolID } else { id = "\(messageID ?? "m")#\(index)#\(blockCount)" }
            streaming[index] = (id, kind)
            out.append(.blockStarted(id: id, kind: kind))
        case "content_block_delta":
            guard let index = e["index"] as? Int, let delta = e["delta"] as? JSONObject, let block = streaming[index] else { return }
            switch delta["type"] as? String {
            case "text_delta": out.append(.blockDelta(id: block.id, text: delta["text"] as? String ?? ""))
            case "thinking_delta": out.append(.blockDelta(id: block.id, text: delta["thinking"] as? String ?? ""))
            case "input_json_delta": out.append(.inputDelta(characters: (delta["partial_json"] as? String ?? "").count))
            default: break
            }
        case "message_delta":
            if let tokens = (e["usage"] as? JSONObject)?["output_tokens"] as? Int { out.append(.outputTokens(tokens)) }
        case "message_stop":
            out.append(.messageStopped)
        default:
            break
        }
    }

    /// The streamed blocks are done with (a new message, or the result).
    private func endStreaming() {
        streaming.removeAll()
        settled.removeAll()
    }

    /// The streamed block of this kind in this message, not yet settled.
    private func unsettled(_ kind: AgentUpdate.BlockKind, messageID: String?) -> String? {
        guard messageID == self.messageID else { return nil }
        return streaming.sorted { $0.key < $1.key }.first { $0.value.kind == kind && !settled.contains($0.value.id) }?.value.id
    }

    private func assistantBlock(_ block: JSONObject, messageID: String?, uuid: String?, _ out: inout [AgentUpdate]) {
        switch block["type"] as? String {
        case "text":
            let text = block["text"] as? String ?? ""
            if let id = unsettled(.text, messageID: messageID) {
                settled.insert(id)
                out.append(.reply(text: text, block: id, entry: uuid))
            } else if !text.isEmpty {
                out.append(.reply(text: text, block: nil, entry: uuid))
            }
        case "thinking":
            let text = block["thinking"] as? String ?? ""
            if let id = unsettled(.thinking, messageID: messageID) {
                settled.insert(id)
                out.append(.thinking(text: text, block: id))
            } else if !text.isEmpty {
                out.append(.thinking(text: text, block: nil))
            }
        case "tool_use":
            if let call = toolCall(block, parent: nil) { out.append(.tool(call)) }
        default:
            break
        }
    }

    private func toolCall(_ block: JSONObject, parent: String?) -> ToolCall? {
        guard let id = block["id"] as? String else { return nil }
        let name = block["name"] as? String ?? "Tool"
        return ToolCall(id: id, name: name, input: block["input"] as? JSONObject ?? [:], parent: parent, kind: Self.kind(of: name))
    }

    /// Claude Code's tools, by what they do.
    static func kind(of tool: String) -> ToolKind {
        switch tool {
        case "Read", "NotebookRead": .read
        case "Edit", "MultiEdit", "Write", "NotebookEdit": .edit
        case "Grep", "Glob", "LS", "ToolSearch": .search
        case "Bash", "BashOutput", "KillShell", "KillBash": .execute
        case "WebFetch", "WebSearch": .fetch
        case "Task", "Agent": .subagent
        case "TodoWrite", "ExitPlanMode": .plan
        default: .other
        }
    }

    // MARK: Helpers

    static func resultText(_ content: Any?) -> String {
        if let s = content as? String { return s }
        if let blocks = content as? [JSONObject] {
            return blocks.compactMap { b -> String? in
                switch b["type"] as? String {
                case "text": b["text"] as? String
                case "image": "[image]"
                default: nil
                }
            }.joined(separator: "\n")
        }
        return ""
    }

    static func tag(_ name: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(name)>"),
              let end = text.range(of: "</\(name)>", range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An assistant message's `error` field, in words.
    static func describeAssistantError(_ code: String) -> String {
        switch code {
        case "authentication_failed": "Claude Code isn't signed in. Run `claude` in a terminal tab and sign in, then try again."
        case "billing_error": "There's a problem with your account's billing."
        case "rate_limit": "You've hit a usage limit. Try again later."
        case "invalid_request": "Claude Code sent a request the API refused."
        case "server_error": "The API had an error. Try again."
        case "max_output_tokens": "The reply hit its length limit."
        default: "Claude Code reported an error: \(code)"
        }
    }
}
