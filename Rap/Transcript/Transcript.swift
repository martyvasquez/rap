import Combine
import Foundation

/// A conversation's transcript: its items, and what's needed to build them from what an agent
/// reports (the blocks streaming in, the tools by id, the lines updated in place, the prompts
/// not taken up yet). The same on the Mac, where `Conversation` owns one and feeds it the
/// agent's updates, and on the phone, which feeds it the same updates as they come over the
/// link (docs/IPHONE-MILESTONE-1.md, decision 2). Foundation and Combine only.
///
/// What a conversation is besides its transcript (the agent, the requests waiting, whether a
/// turn is running, model and mode) isn't here.
final class Transcript: ObservableObject {
    /// Published by hand, and changed in place: as a `@Published` property every append
    /// copied the whole array (its wrapper only gets and sets), so building a long transcript
    /// cost more with every item (seen on the phone, 2026-12-23: each batch of a 20,000-event
    /// replay held the main thread longer than the last).
    var items: [ConversationItem] {
        get { storage }
        set {
            objectWillChange.send()
            storage = newValue
        }
        _modify {
            objectWillChange.send()
            yield &storage
        }
    }
    private var storage: [ConversationItem] = []
    /// The running turn's numbers for the working line.
    let activity = TurnActivity()

    /// Prompts sent while a turn ran and not taken up yet, by the id the agent takes them up by.
    var queuedItems: [String: ConversationItem] = [:]
    /// Blocks streaming in, by the adapter's block id.
    var streaming: [String: ConversationItem] = [:]
    var tools: [String: ConversationItem] = [:]
    /// Lines updated in place while something runs, by their key.
    var informational: [String: ConversationItem] = [:]

    /// Applies an update that is the transcript's own (output streaming and settled, tools,
    /// progress lines). False for the others, which are the conversation's to handle: it
    /// decides what a prompt, a turn's end or a line of its own does to the transcript and
    /// calls the methods below.
    @discardableResult
    func apply(_ u: AgentUpdate) -> Bool {
        switch u {
        case .session, .title, .status, .backgroundTasks, .suggestion, .commands, .mode,
             .activity, .promptTakenUp, .userPrompt, .turnEnded, .notice, .warning, .error:
            return false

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
            guard let item = streaming[id] else { return true }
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
                guard let parentItem = tools[parent], tools[call.id] == nil else { return true }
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
            guard let item = tools[id] else { return true }
            item.result = text
            item.resultIsError = isError
            if parent == nil { item.toolUseResult = raw }
            item.finalized = true
        case .toolElapsed(let id, let seconds):
            tools[id]?.elapsed = seconds

        case .progressLine(let key, let warning, let text):
            let kind: ConversationItem.Kind = warning ? .warning : .notice
            if let item = informational[key], item.kind == kind { item.text = text; return true }
            items.append(ConversationItem(kind: kind, text: text))
            informational[key] = items.last
        }
        return true
    }

    // MARK: Prompts and lines

    /// A prompt, as typed. `queuedAs`: sent while a turn runs, under the id the agent will
    /// take it up by.
    @discardableResult
    func addPrompt(_ text: String, images: [PlatformImage] = [], queuedAs id: String? = nil) -> ConversationItem {
        let item = ConversationItem(kind: .user, text: text)
        item.images = images
        items.append(item)
        if let id {
            item.queued = true
            queuedItems[id] = item
        }
        return item
    }

    /// The agent took a prompt up: it's no longer queued.
    func tookUp(_ id: String) {
        if let item = queuedItems.removeValue(forKey: id) { item.queued = false }
    }

    /// Nothing is queued any more (an interrupt cancels prompts that were waiting).
    func unqueueAll() {
        for item in queuedItems.values { item.queued = false }
        queuedItems.removeAll()
    }

    /// A notice, warning or error line.
    func append(_ kind: ConversationItem.Kind, _ text: String) {
        items.append(ConversationItem(kind: kind, text: text))
    }

    // MARK: Turns

    /// Whatever was streaming is as finished as it will be.
    func finishStreaming() {
        for item in streaming.values where !item.finalized && item.kind != .tool { item.finalized = true }
        streaming.removeAll()
    }

    /// Where the running (or last) turn starts: after its prompt.
    var turnStart: Int { (items.lastIndex { $0.startsTurn } ?? -1) + 1 }

    /// The turn's last reply shows the turn's time.
    func markTurnEnd(at date: Date?, duration: Int?) {
        markTurnEnd(in: items[turnStart...], at: date, duration: duration)
    }

    func markTurnEnd(in turn: ArraySlice<ConversationItem>, at date: Date?, duration: Int?) {
        let replies = turn.filter { $0.kind == .assistant && !$0.text.isEmpty }
        guard let last = replies.last else { return }
        last.turnText = replies.map(\.text).joined(separator: "\n\n")
        last.turnDuration = duration
        last.finishedAt = date ?? last.date
        last.endsTurn = true
    }

    /// After a saved history was applied: nothing is left unfinished, each turn's last reply
    /// has its time, and nothing of the replay's live state carries over.
    func settleHistory() {
        // Anything left unfinished (a tool call cut off by quitting).
        for item in items where !item.finalized { item.finalized = true }
        // Each turn's last reply gets its time.
        var start = 0
        for (i, item) in items.enumerated() where item.startsTurn {
            if i > start { markTurnEnd(in: items[start..<i], at: nil, duration: nil) }
            start = i + 1
        }
        if start < items.count { markTurnEnd(in: items[start...], at: nil, duration: nil) }
        tools.removeAll()
        streaming.removeAll()
        informational.removeAll()
    }
}
