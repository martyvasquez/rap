import AppKit

/// Applying what the agent reports (`AgentUpdate`, from any provider) to the
/// transcript and the turn. The same updates replay a saved session's
/// history (`live: false`), with no side effects beyond the transcript then.
extension Conversation {
    func apply(_ u: AgentUpdate, live: Bool) {
        switch u {
        case .session(let id, let model, let mode):
            sessionID = id
            // A fork's own session exists now: it resumes that from here on.
            if let f = forkSource, id != f.sessionID { forkSource = nil }
            if let model { self.model = model }
            if let mode { noteModeChange(mode) }
        case .title(let t):
            title = t
        case .status(let s):
            status = s
        case .backgroundTasks(let tasks):
            backgroundTasks = tasks.map { BackgroundTask(id: $0.id, description: $0.description) }
        case .commands(let list):
            commands = list
        case .mode(let m):
            noteModeChange(m)
        case .suggestion(let text):
            // Shown once it's idle; not if a prompt is already on its way.
            guard live, waitingPrompts.isEmpty, pendingPrompts.isEmpty else { return }
            suggestion = text

        case .activity:
            // A turn Rap didn't start (a prompt from Remote Control): show it
            // as working, like one typed here.
            guard live, !turnRunning else { return }
            beginTurn(prompt: nil)
            turnRunning = true
            phase = .working
        case .promptTakenUp(let id):
            tookUp(id)
        case .userPrompt(let text, let images):
            // A handoff's first prompt (Rap's own marker): the line, then the prompt as typed.
            var text = text
            if let h = Handoff.split(text) {
                append(.notice, Handoff.notice(h.source))
                text = h.typed
            }
            let item = ConversationItem(kind: .user, text: text)
            item.images = images
            items.append(item)
        case .turnEnded(let error):
            turnEnded(error: error)

        case .messageStarted:
            finishStreaming()
            activity.messageStarted()
        case .blockStarted(let id, let kind):
            let item: ConversationItem
            switch kind {
            case .text:
                activity.blockStarted("text")
                item = ConversationItem(kind: .assistant, finalized: false)
            case .thinking:
                activity.blockStarted("thinking")
                item = ConversationItem(kind: .thinking, finalized: false)
            case .tool(let toolID, let name):
                activity.blockStarted("tool_use")
                item = .tool(id: toolID, name: name, input: [:], finalized: false)
                tools[toolID] = item
            }
            streaming[id] = item
            items.append(item)
        case .blockDelta(let id, let text):
            guard let item = streaming[id] else { return }
            item.text += text
            activity.streamed(text.count)
        case .inputDelta(let n):
            activity.streamed(n)
        case .outputTokens(let n):
            activity.messageUsage(n)
        case .messageStopped:
            activity.messageStopped()

        case .reply(let text, let block, let entry):
            if let block, let item = streaming[block] {
                item.text = text
                item.entryUUID = entry
                item.finalized = true
            } else if !text.isEmpty {
                let item = ConversationItem(kind: .assistant, text: text)
                item.entryUUID = entry
                items.append(item)
            }
        case .thinking(let text, let block):
            if let block, let item = streaming[block] {
                if !text.isEmpty { item.text = text }
                item.finalized = true
            } else if !text.isEmpty {
                items.append(ConversationItem(kind: .thinking, text: text))
            }
        case .tool(let call):
            if let parent = call.parent {
                // A subagent's tool: nested under the call that started it.
                guard let parentItem = tools[parent], tools[call.id] == nil else { return }
                let item = ConversationItem.tool(id: call.id, name: call.name, input: call.input, finalized: false)
                item.toolKind = call.kind
                tools[call.id] = item
                parentItem.children.append(item)
            } else if let item = tools[call.id] {
                item.input = call.input
                item.toolKind = call.kind
                if item.toolName.isEmpty { item.toolName = call.name }
            } else {
                let item = ConversationItem.tool(id: call.id, name: call.name, input: call.input, finalized: false)
                item.toolKind = call.kind
                tools[call.id] = item
                items.append(item)
            }
        case .toolResult(let id, let text, let isError, let raw, let parent):
            guard let item = tools[id] else { return }
            item.result = text
            item.resultIsError = isError
            if parent == nil { item.toolUseResult = raw }
            item.finalized = true
        case .toolElapsed(let id, let seconds):
            tools[id]?.elapsed = seconds

        case .notice(let text): append(.notice, text)
        case .warning(let text): append(.warning, text)
        case .error(let text): append(.error, text)
        case .progressLine(let key, let warning, let text):
            let kind: ConversationItem.Kind = warning ? .warning : .notice
            if let item = informational[key], item.kind == kind { item.text = text; return }
            // (Not `append`: a device following along gets the update itself.)
            items.append(ConversationItem(kind: kind, text: text))
            informational[key] = items.last
        }
    }

    /// A turn's result. Prompts still waiting start the next turn.
    private func turnEnded(error: String?) {
        finishStreaming()
        status = nil
        if !interrupted, let error { append(.error, error) }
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
        if wasInterrupted { append(.notice, "Interrupted · What should \(provider.agentName) do instead?") }
        refreshContextUsage()
    }

    /// The agent took a prompt up: it's no longer waiting or queued.
    func tookUp(_ id: String) {
        waitingPrompts.remove(id)
        if let item = queuedItems.removeValue(forKey: id) { item.queued = false }
    }

    /// After a result with prompts still waiting: if the agent never starts
    /// the next one, don't show "working" for good.
    private func confirmNextTurn(after count: Int) {
        let waiting = waitingPrompts
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.turnRunning, self.resultCount == count, self.waitingPrompts == waiting,
                  self.requests.isEmpty else { return }
            self.waitingPrompts.removeAll()
            self.endTurn(at: Date(), duration: nil)
        }
    }

    // MARK: History

    /// A saved session's history, from the provider's store. `upTo`: a
    /// fork's, cut where it forks.
    func loadHistory(_ id: String, upTo: String? = nil, takeTitle: Bool = true) {
        if let history = provider.history(sessionID: id, upTo: upTo) {
            show(history, takeTitle: takeTitle)
            return
        }
        // Read from the agent: it arrives later, and goes before anything
        // already in the tab (a prompt sent meanwhile).
        historyLoading = true
        Task { [weak self] in
            guard let self else { return }
            let history = await self.provider.loadHistory(sessionID: id, upTo: upTo, cwd: self.cwd)
            self.historyLoading = false
            guard let history else { return }
            let since = self.items
            self.items = []
            self.show(history, takeTitle: takeTitle)
            self.items += since
        }
    }

    private func show(_ history: AgentHistory, takeTitle: Bool) {
        if title == nil, takeTitle { title = history.title }
        for entry in history.entries {
            let before = items.count
            for u in entry.updates { apply(u, live: false) }
            if items.count > before, let date = entry.date {
                for item in items[before...] { item.date = date }
            }
        }
        // Anything left unfinished (a tool call cut off by quitting).
        for item in items where !item.finalized { item.finalized = true }
        // Each turn's last reply gets its time.
        var start = 0
        for (i, item) in items.enumerated() where item.startsTurn {
            if i > start { markTurnEnd(in: items[start..<i], at: nil, duration: nil) }
            start = i + 1
        }
        if start < items.count { markTurnEnd(in: items[start...], at: nil, duration: nil) }
        // Live state from the replay doesn't carry over.
        tools.removeAll()
        streaming.removeAll()
        informational.removeAll()
    }
}
