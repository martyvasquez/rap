import Foundation
import RapSessionContract

/// A conversation's transcript as it stands, as the events that would have built it: what a
/// device's log starts with, so it shows what the Mac shows. From the items themselves, not
/// the agent's saved history: lines Rap wrote, a conversation carried over from another agent
/// and a turn in mid-stream are all in them.
extension Conversation {
    var wireTranscript: [WireEvent] {
        var out: [WireEvent] = []
        // What's streaming now keeps its block id, so the deltas that follow find it.
        var blocks: [ObjectIdentifier: String] = [:]
        for (id, item) in streaming { blocks[ObjectIdentifier(item)] = id }
        var progress: [ObjectIdentifier: String] = [:]
        for (key, item) in informational { progress[ObjectIdentifier(item)] = key }
        var queued: [ObjectIdentifier: String] = [:]
        for (id, item) in queuedItems { queued[ObjectIdentifier(item)] = id }

        func add(_ u: WireUpdate, _ item: ConversationItem) {
            out.append(WireEvent(.update(u), date: item.date?.timeIntervalSince1970))
        }
        func tool(_ item: ConversationItem, parent: String?) {
            add(.tool(ToolCall(id: item.id, name: item.toolName, input: item.input, parent: parent, kind: item.toolKind,
                               title: nil).wire), item)
            for child in item.children { tool(child, parent: item.id) }
            if let seconds = item.elapsed { add(.toolElapsed(id: item.id, seconds: seconds), item) }
            if let result = item.result {
                add(.toolResult(id: item.id, text: result, isError: item.resultIsError,
                                raw: parent == nil ? WireRaw.value(item.toolUseResult) : nil, parent: parent), item)
            }
        }

        /// The end of the turn whose items come before `index`, with the time its last reply shows.
        func turnEnd(before index: Int) -> WireEvent {
            let turn = items[..<index].reversed().prefix { !$0.startsTurn }
            let last = turn.first { $0.endsTurn }
            return WireEvent(.update(.turnEnded(error: nil, seconds: last?.turnDuration)), date: last?.finishedAt?.timeIntervalSince1970)
        }

        for (i, item) in items.enumerated() {
            let key = ObjectIdentifier(item)
            switch item.kind {
            case .user:
                // The turn before it ended (a prompt still queued is part of the running one).
                if i > 0, !item.queued { out.append(turnEnd(before: i)) }
                if let id = queued[key] {
                    out.append(WireEvent(.prompt(WirePrompt(id: id, text: item.text, imageCount: item.images.count, queued: true)),
                                         date: item.date?.timeIntervalSince1970))
                } else {
                    add(.userPrompt(text: item.text, imageCount: item.images.count), item)
                }
            case .assistant:
                if !item.finalized, let block = blocks[key] {
                    add(.blockStarted(id: block, kind: .text), item)
                    if !item.text.isEmpty { add(.blockDelta(id: block, text: item.text), item) }
                } else {
                    add(.reply(text: item.text, block: nil, entry: item.entryUUID), item)
                }
            case .thinking:
                if !item.finalized, let block = blocks[key] {
                    add(.blockStarted(id: block, kind: .thinking), item)
                    if !item.text.isEmpty { add(.blockDelta(id: block, text: item.text), item) }
                } else {
                    add(.thinking(text: item.text, block: nil), item)
                }
            case .tool:
                tool(item, parent: nil)
            case .notice, .warning:
                if let k = progress[key] {
                    add(.progressLine(key: k, warning: item.kind == .warning, text: item.text), item)
                } else {
                    add(item.kind == .warning ? .warning(item.text) : .notice(item.text), item)
                }
            case .error:
                add(.error(item.text), item)
            }
        }
        if !turnRunning, !items.isEmpty { out.append(turnEnd(before: items.count)) }
        if let status { out.append(WireEvent(.update(.status(status)))) }
        if !backgroundTasks.isEmpty {
            out.append(WireEvent(.update(.backgroundTasks(backgroundTasks.map { WireTask(id: $0.id, description: $0.description) }))))
        }
        return out
    }
}
