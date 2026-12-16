import AppKit

/// Turning Claude Code's messages into transcript items. The same reader
/// replays a saved transcript (`live: false`), whose entries have the same
/// shape, so it has no side effects beyond the transcript then. Adapted
/// from Toasty's ClaudeConversation.handleSDK.
extension Conversation {
    func read(_ m: JSONObject, live: Bool) {
        let parent = m["parent_tool_use_id"] as? String

        // A turn Rap didn't start (a prompt from Remote Control): show it
        // as working, like one typed here.
        if live, !turnRunning, ["stream_event", "assistant"].contains(m["type"] as? String ?? ""),
           (m["message"] as? JSONObject)?["model"] as? String != "<synthetic>" {
            beginTurn(prompt: nil)
            turnRunning = true
            phase = .working
        }

        switch m["type"] as? String {
        case "system": readSystem(m, live: live)

        case "stream_event":
            guard live, parent == nil, let event = m["event"] as? JSONObject else { return }
            streamEvent(event)

        case "assistant":
            guard let message = m["message"] as? JSONObject else { return }
            // Claude Code's placeholder replies ("No response requested."
            // after an interrupt) aren't shown, as in the CLI; a slash
            // command's output (/context, /cost) is.
            if message["model"] as? String == "<synthetic>",
               items.last(where: { $0.kind == .user })?.text.hasPrefix("/") != true { return }
            let content = message["content"] as? [JSONObject] ?? []
            if let parent {
                subagentContent(content, parent: parent)
                return
            }
            for block in content {
                assistantBlock(block, messageID: message["id"] as? String, uuid: m["uuid"] as? String)
            }
            if let error = m["error"] as? String, live { append(.error, Self.describeAssistantError(error)) }

        case "user": readUser(m, parent: parent, live: live)

        case "command_lifecycle":
            // Claude Code took a prompt up (or dropped it).
            guard live, let id = m["command_uuid"] as? String, m["state"] as? String != "queued" else { return }
            tookUp(id)

        case "prompt_suggestion":
            // A guess at the next prompt, at the end of a turn (shown once
            // it's idle). Not if a prompt is already on its way.
            guard live, waitingPrompts.isEmpty, pendingPrompts.isEmpty, let text = m["suggestion"] as? String else { return }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            suggestion = t.isEmpty ? nil : t

        case "tool_progress":
            if let id = m["tool_use_id"] as? String { tools[id]?.elapsed = m["elapsed_time_seconds"] as? Double }

        case "result":
            guard live else { return }
            readResult(m)

        default:
            break
        }
    }

    private func readSystem(_ m: JSONObject, live: Bool) {
        switch m["subtype"] as? String {
        case "init":
            if let id = m["session_id"] as? String {
                sessionID = id
                // A fork's own session exists now: it resumes that from here on.
                if let f = forkSource, id != f.sessionID { forkSource = nil }
            }
            if let model = m["model"] as? String { self.model = model }
            if let mode = m["permissionMode"] as? String { noteModeChange(mode) }
        case "background_tasks_changed":
            guard live else { return }
            backgroundTasks = (m["tasks"] as? [JSONObject] ?? []).compactMap { t in
                guard let id = t["task_id"] as? String, t["ambient"] as? Bool != true else { return nil }
                return BackgroundTask(id: id, description: t["description"] as? String ?? "")
            }
        case "session_title_changed":
            if let t = m["title"] as? String, !t.isEmpty { title = t }
        case "compact_boundary":
            append(.notice, "Conversation compacted")
        case "status":
            status = (m["status"] as? String) == "compacting" ? "Compacting conversation…" : nil
        case "local_command_output":
            guard let text = m["content"] as? String, !text.isEmpty else { return }
            if silentCommands > 0, text.contains("Session renamed") { return }
            append(.notice, text)
        case "api_retry":
            status = "Retrying\((m["attempt"] as? Int).map { " (attempt \($0))" } ?? "")…"
        case "informational":
            // Claude Code's banner lines: hook feedback, warnings. `info`
            // only shows in the CLI's transcript mode.
            guard let text = m["content"] as? String, !text.isEmpty else { return }
            let kind: ConversationItem.Kind
            switch m["level"] as? String {
            case "warning": kind = .warning
            case "notice", "suggestion": kind = .notice
            default: return
            }
            // Progress for the same tool call updates one line.
            if let toolUseID = m["tool_use_id"] as? String {
                if let item = informational[toolUseID], item.kind == kind { item.text = text; return }
                append(kind, text)
                informational[toolUseID] = items.last
            } else {
                append(kind, text)
            }
        default:
            break
        }
    }

    private func readUser(_ m: JSONObject, parent: String?, live: Bool) {
        guard let message = m["message"] as? JSONObject else { return }
        let replay = m["isReplay"] as? Bool == true
        // The echo of a prompt sent from here: already shown.
        if live, replay, let id = m["uuid"] as? String, sentPrompts.remove(id) != nil {
            tookUp(id)
            return
        }
        // Context Claude Code adds (reminders, notices) isn't shown.
        if m["isMeta"] as? Bool == true { return }
        // Rap's own /rename, and what it printed.
        if live, silentCommands > 0, let text = message["content"] as? String,
           text.contains("<command-name>/rename</command-name>") || text.contains("Session renamed") { return }
        if let text = message["content"] as? String {
            if !live || replay { userText(text) }
            return
        }
        let showsPrompt = parent == nil && (!live || replay)
        let before = items.count
        var images: [NSImage] = []
        let toolUseResult = m["tool_use_result"] ?? m["toolUseResult"]
        for block in message["content"] as? [JSONObject] ?? [] {
            switch block["type"] as? String {
            case "image":
                if showsPrompt, let source = block["source"] as? JSONObject, let b64 = source["data"] as? String,
                   let data = Data(base64Encoded: b64), let image = NSImage(data: data) {
                    images.append(image)
                }
            case "tool_result":
                guard let id = block["tool_use_id"] as? String, let item = tools[id] else { continue }
                let text = Self.resultText(block["content"])
                // Claude Code's rejection notice is addressed to Claude; say
                // what happened instead (as the CLI does).
                item.result = text.hasPrefix("The user doesn't want to proceed with this tool use") ? "You rejected this." : text
                item.resultIsError = block["is_error"] as? Bool ?? false
                if parent == nil { item.toolUseResult = toolUseResult }
                item.finalized = true
            case "text":
                if showsPrompt, let t = block["text"] as? String { userText(t) }
            default:
                break
            }
        }
        if !images.isEmpty {
            if items.count > before, let item = items[before...].last(where: { $0.kind == .user }) {
                item.images = images
            } else {
                let item = ConversationItem(kind: .user)
                item.images = images
                items.append(item)
            }
        }
    }

    private func readResult(_ m: JSONObject) {
        // Rap's own /rename finished: not a turn of the conversation.
        if silentCommands > 0, (m["result"] as? String)?.hasPrefix("Session renamed") == true {
            silentCommands -= 1
            return
        }
        finishStreaming()
        status = nil
        let subtype = m["subtype"] as? String ?? ""
        let isError = m["is_error"] as? Bool ?? false
        if !interrupted, subtype != "success" || isError {
            let errors = (m["errors"] as? [String])?.joined(separator: "\n")
            let detail = (m["result"] as? String) ?? errors ?? subtype
            append(.error, detail.isEmpty ? "Claude Code stopped with an error." : detail)
        }
        let wasInterrupted = interrupted
        resultCount += 1
        // An interrupt cancels prompts that were waiting.
        if wasInterrupted {
            waitingPrompts.removeAll()
            for item in queuedItems.values { item.queued = false }
            queuedItems.removeAll()
        }
        if !waitingPrompts.isEmpty {
            // The next queued prompt is starting.
            markTurnEnd(at: Date(), duration: turnStarted.map { max(1, Int(Date().timeIntervalSince($0))) })
            beginTurn(prompt: nil)
            confirmNextTurn(after: resultCount)
            return
        }
        endTurn(at: Date(), duration: turnStarted.map { max(1, Int(Date().timeIntervalSince($0))) })
        if wasInterrupted { append(.notice, "Interrupted · What should Claude do instead?") }
        refreshContextUsage()
    }

    /// Claude Code took a prompt up: it's no longer waiting or queued.
    private func tookUp(_ id: String) {
        waitingPrompts.remove(id)
        if let item = queuedItems.removeValue(forKey: id) { item.queued = false }
    }

    /// After a result with prompts still waiting: if Claude Code never
    /// starts the next one, don't show "working" for good.
    private func confirmNextTurn(after count: Int) {
        let waiting = waitingPrompts
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.turnRunning, self.resultCount == count, self.waitingPrompts == waiting,
                  self.requests.isEmpty else { return }
            self.waitingPrompts.removeAll()
            self.endTurn(at: Date(), duration: nil)
        }
    }

    // MARK: Streaming

    private func streamEvent(_ e: JSONObject) {
        switch e["type"] as? String {
        case "message_start":
            finishStreaming()
            streamingMessageID = (e["message"] as? JSONObject)?["id"] as? String
            activity.messageStarted()
        case "content_block_start":
            guard let index = e["index"] as? Int, let block = e["content_block"] as? JSONObject else { return }
            activity.blockStarted(block["type"] as? String ?? "")
            let item: ConversationItem
            switch block["type"] as? String {
            case "text": item = ConversationItem(kind: .assistant, finalized: false)
            case "thinking": item = ConversationItem(kind: .thinking, finalized: false)
            case "tool_use":
                guard let id = block["id"] as? String else { return }
                item = .tool(id: id, name: block["name"] as? String ?? "Tool", input: [:], finalized: false)
                tools[id] = item
            default: return
            }
            item.messageID = streamingMessageID
            streaming[index] = item
            items.append(item)
        case "content_block_delta":
            guard let index = e["index"] as? Int, let delta = e["delta"] as? JSONObject, let item = streaming[index] else { return }
            switch delta["type"] as? String {
            case "text_delta":
                let t = delta["text"] as? String ?? ""
                item.text += t
                activity.streamed(t.count)
            case "thinking_delta":
                let t = delta["thinking"] as? String ?? ""
                item.text += t
                activity.streamed(t.count)
            case "input_json_delta":
                activity.streamed((delta["partial_json"] as? String ?? "").count)
            default: break
            }
        case "message_delta":
            if let tokens = (e["usage"] as? JSONObject)?["output_tokens"] as? Int { activity.messageUsage(tokens) }
        case "message_stop":
            activity.messageStopped()
        default:
            break
        }
    }

    private func assistantBlock(_ block: JSONObject, messageID: String?, uuid: String?) {
        switch block["type"] as? String {
        case "text":
            let text = block["text"] as? String ?? ""
            if let item = streaming.values.first(where: { $0.kind == .assistant && !$0.finalized && $0.messageID == messageID }) {
                item.text = text
                item.entryUUID = uuid
                item.finalized = true
            } else if !text.isEmpty {
                let item = ConversationItem(kind: .assistant, text: text)
                item.entryUUID = uuid
                items.append(item)
            }
        case "thinking":
            let text = block["thinking"] as? String ?? ""
            if let item = streaming.values.first(where: { $0.kind == .thinking && !$0.finalized && $0.messageID == messageID }) {
                if !text.isEmpty { item.text = text }
                item.finalized = true
            } else if !text.isEmpty {
                items.append(ConversationItem(kind: .thinking, text: text))
            }
        case "tool_use":
            guard let id = block["id"] as? String else { return }
            let name = block["name"] as? String ?? "Tool"
            let input = block["input"] as? JSONObject ?? [:]
            if let item = tools[id] {
                item.input = input
                if item.toolName.isEmpty { item.toolName = name }
            } else {
                let item = ConversationItem.tool(id: id, name: name, input: input, finalized: false)
                tools[id] = item
                items.append(item)
            }
        default:
            break
        }
    }

    private func subagentContent(_ content: [JSONObject], parent: String) {
        guard let parentItem = tools[parent] else { return }
        for block in content where block["type"] as? String == "tool_use" {
            guard let id = block["id"] as? String, tools[id] == nil else { continue }
            let item = ConversationItem.tool(id: id, name: block["name"] as? String ?? "Tool",
                                             input: block["input"] as? JSONObject ?? [:], finalized: false)
            tools[id] = item
            parentItem.children.append(item)
        }
    }

    // MARK: Prompts as saved

    private func userText(_ raw: String) {
        // Slash commands are saved as tagged text; show them as typed.
        if let name = Self.tag("command-name", in: raw) {
            let args = Self.tag("command-args", in: raw) ?? ""
            items.append(ConversationItem(kind: .user, text: args.isEmpty ? name : "\(name) \(args)"))
            return
        }
        if let out = Self.tag("local-command-stdout", in: raw) {
            if !out.isEmpty { append(.notice, out) }
            return
        }
        // How a background task ended: its one-line summary.
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<task-notification>") {
            if let summary = Self.tag("summary", in: raw), !summary.isEmpty { append(.notice, summary) }
            return
        }
        if raw.hasPrefix("<") && (raw.contains("<system-reminder>") || raw.hasPrefix("<local-command") || raw.hasPrefix("<command-message>")) {
            return
        }
        if raw.hasPrefix("[Request interrupted by user") {
            append(.notice, "Interrupted")
            return
        }
        items.append(ConversationItem(kind: .user, text: raw))
    }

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
