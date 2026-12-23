import Foundation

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
            transcript.addPrompt(text, images: images)
        case .turnEnded(let error):
            turnEnded(error: error)

        // Output as it streams and settles, tools, lines updated in place: the transcript's.
        // (A progress line isn't an `append`: a device following along gets the update itself.)
        case .messageStarted, .blockStarted, .blockDelta, .inputDelta, .outputTokens, .messageStopped,
             .reply, .thinking, .tool, .toolResult, .toolElapsed, .progressLine:
            transcript.apply(u)

        case .notice(let text): append(.notice, text)
        case .warning(let text): append(.warning, text)
        case .error(let text): append(.error, text)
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
            transcript.unqueueAll()
        }
        if !waitingPrompts.isEmpty {
            // The next queued prompt is starting.
            markTurnEnd(at: Date(), duration: turnSeconds)
            beginTurn(prompt: nil)
            confirmNextTurn(after: resultCount)
            return
        }
        endTurn(at: Date(), duration: turnSeconds)
        if wasInterrupted { append(.notice, "Interrupted · What should \(provider.agentName) do instead?") }
        refreshContextUsage()
    }

    /// How long the running turn has taken, in whole seconds (at least one).
    var turnSeconds: Int? { turnStarted.map { max(1, Int(Date().timeIntervalSince($0))) } }

    /// The agent took a prompt up: it's no longer waiting or queued.
    func tookUp(_ id: String) {
        waitingPrompts.remove(id)
        transcript.tookUp(id)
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
        // Nothing left unfinished, each turn's last reply with its time, and no live state
        // from the replay carried over.
        transcript.settleHistory()
    }
}
