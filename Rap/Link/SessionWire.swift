import Foundation
import RapSessionContract

/// Rap's own values in the session contract's wire form ("rap-session/1", the package in
/// Packages/RapSessionContract), and back. A trusted device on the other end of the link
/// (docs/LINK.md) follows a conversation as these.
///
/// What doesn't cross in version 1: a prompt's images (their count does), and a tool result's
/// `raw` when it isn't JSON (none is today: Claude Code's is, the others give none).

extension AgentUpdate {
    var wire: WireUpdate {
        switch self {
        case .session(let id, let model, let mode): .session(id: id, model: model, mode: mode)
        case .title(let t): .title(t)
        case .status(let s): .status(s)
        case .backgroundTasks(let tasks): .backgroundTasks(tasks.map { WireTask(id: $0.id, description: $0.description) })
        case .suggestion(let t): .suggestion(t)
        case .commands(let list):
            .commands(list.map { WireCommand(name: $0.name, detail: $0.detail, argumentHint: $0.argumentHint) })
        case .mode(let m): .mode(m)
        case .activity: .activity
        case .promptTakenUp(let id): .promptTakenUp(id: id)
        case .userPrompt(let text, let images): .userPrompt(text: text, imageCount: images.count)
        case .turnEnded(let error): .turnEnded(error: error)
        case .messageStarted: .messageStarted
        case .blockStarted(let id, let kind):
            .blockStarted(id: id, kind: {
                switch kind {
                case .text: .text
                case .thinking: .thinking
                case .tool(let toolID, let name): .tool(id: toolID, name: name)
                }
            }())
        case .blockDelta(let id, let text): .blockDelta(id: id, text: text)
        case .inputDelta(let n): .inputDelta(characters: n)
        case .outputTokens(let n): .outputTokens(n)
        case .messageStopped: .messageStopped
        case .reply(let text, let block, let entry): .reply(text: text, block: block, entry: entry)
        case .thinking(let text, let block): .thinking(text: text, block: block)
        case .tool(let call): .tool(call.wire)
        case .toolResult(let id, let text, let isError, let raw, let parent):
            .toolResult(id: id, text: text, isError: isError, raw: raw.flatMap(JSONValue.init(any:)), parent: parent)
        case .toolElapsed(let id, let seconds): .toolElapsed(id: id, seconds: seconds)
        case .notice(let t): .notice(t)
        case .warning(let t): .warning(t)
        case .error(let t): .error(t)
        case .progressLine(let key, let warning, let text): .progressLine(key: key, warning: warning, text: text)
        }
    }

    /// What a host sent, as the update it was (a prompt's images don't come).
    init(wire: WireUpdate) {
        self = switch wire {
        case .session(let id, let model, let mode): .session(id: id, model: model, mode: mode)
        case .title(let t): .title(t)
        case .status(let s): .status(s)
        case .backgroundTasks(let tasks): .backgroundTasks(tasks.map { AgentTask(id: $0.id, description: $0.description) })
        case .suggestion(let t): .suggestion(t)
        case .commands(let list):
            .commands(list.map { AgentInfo.Command(name: $0.name, detail: $0.detail, argumentHint: $0.argumentHint) })
        case .mode(let m): .mode(m)
        case .activity: .activity
        case .promptTakenUp(let id): .promptTakenUp(id: id)
        case .userPrompt(let text, _): .userPrompt(text: text, images: [])
        case .turnEnded(let error): .turnEnded(error: error)
        case .messageStarted: .messageStarted
        case .blockStarted(let id, let kind):
            .blockStarted(id: id, kind: {
                switch kind {
                case .text: .text
                case .thinking: .thinking
                case .tool(let toolID, let name): .tool(id: toolID, name: name)
                }
            }())
        case .blockDelta(let id, let text): .blockDelta(id: id, text: text)
        case .inputDelta(let n): .inputDelta(characters: n)
        case .outputTokens(let n): .outputTokens(n)
        case .messageStopped: .messageStopped
        case .reply(let text, let block, let entry): .reply(text: text, block: block, entry: entry)
        case .thinking(let text, let block): .thinking(text: text, block: block)
        case .tool(let call): .tool(ToolCall(wire: call))
        case .toolResult(let id, let text, let isError, let raw, let parent):
            .toolResult(id: id, text: text, isError: isError, raw: raw?.any, parent: parent)
        case .toolElapsed(let id, let seconds): .toolElapsed(id: id, seconds: seconds)
        case .notice(let t): .notice(t)
        case .warning(let t): .warning(t)
        case .error(let t): .error(t)
        case .progressLine(let key, let warning, let text): .progressLine(key: key, warning: warning, text: text)
        }
    }
}

extension ToolKind {
    var wire: WireToolKind { WireToolKind(rawValue: rawValue) ?? .other }
    init(wire: WireToolKind) { self = ToolKind(rawValue: wire.rawValue) ?? .other }
}

extension ToolCall {
    var wire: WireToolCall {
        WireToolCall(id: id, name: name, input: JSONValue(any: input) ?? .object([:]), parent: parent, kind: kind.wire, title: title)
    }

    init(wire: WireToolCall) {
        self.init(id: wire.id, name: wire.name, input: wire.input.any as? JSONObject ?? [:], parent: wire.parent,
                  kind: ToolKind(wire: wire.kind), title: wire.title)
    }
}

extension Conversation.Phase {
    var wire: WirePhase {
        switch self {
        case .idle: .idle
        case .starting: .starting
        case .working: .working
        }
    }
}

extension Conversation {
    /// How it stands, apart from its transcript.
    var wireState: WireState {
        WireState(phase: phase.wire, title: displayTitle, model: model, mode: permissionMode)
    }
}
