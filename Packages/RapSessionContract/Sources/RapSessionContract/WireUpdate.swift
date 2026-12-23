import Foundation

/// What an agent reports, in Rap's own terms: the wire form of Rap's `AgentUpdate`, case for
/// case. Every provider produces these, live and from a saved session's history.
///
/// On the wire each is one flat JSON object, `{"type": "blockDelta", "id": "…", "text": "…"}`.
/// A type this version doesn't know fails to decode; a client skips that event.
public enum WireUpdate: Sendable, Equatable {
    // The session
    case session(id: String, model: String?, mode: String?)
    case title(String)
    /// A transient status line; nil clears it.
    case status(String?)
    case backgroundTasks([WireTask])
    case suggestion(String)
    case commands([WireCommand])
    case mode(String)

    // Turns
    case activity
    case promptTakenUp(id: String)
    /// A prompt not sent from the host's own window. Version 1 sends how many images it had,
    /// not the images.
    case userPrompt(text: String, imageCount: Int)
    /// `seconds`: how long the turn took, when the host timed it (a turn that ran in the app;
    /// not one read from history). Added after the first clients: absent from older hosts.
    case turnEnded(error: String?, seconds: Int? = nil)

    // Output as it streams
    case messageStarted
    case blockStarted(id: String, kind: WireBlockKind)
    case blockDelta(id: String, text: String)
    case inputDelta(characters: Int)
    case outputTokens(Int)
    case messageStopped

    // Output, settled
    case reply(text: String, block: String?, entry: String?)
    case thinking(text: String, block: String?)
    case tool(WireToolCall)
    case toolResult(id: String, text: String, isError: Bool, raw: JSONValue?, parent: String?)
    case toolElapsed(id: String, seconds: Double?)

    // Lines in the transcript
    case notice(String)
    case warning(String)
    case error(String)
    case progressLine(key: String, warning: Bool, text: String)
}

public struct WireTask: Codable, Sendable, Equatable {
    public var id: String
    public var description: String
    public init(id: String, description: String) { self.id = id; self.description = description }
}

public struct WireCommand: Codable, Sendable, Equatable {
    public var name: String
    public var detail: String
    public var argumentHint: String
    public init(name: String, detail: String, argumentHint: String) {
        self.name = name; self.detail = detail; self.argumentHint = argumentHint
    }
}

public enum WireBlockKind: Sendable, Equatable {
    case text
    case thinking
    case tool(id: String, name: String)
}

/// What a tool does, for any provider. One this version doesn't know reads as `other`.
public enum WireToolKind: String, Codable, Sendable, Equatable, CaseIterable {
    case read, edit, delete, move, search, execute, think, fetch, subagent, plan, other

    public init(from decoder: any Decoder) throws {
        self = WireToolKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

public struct WireToolCall: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    /// The provider's own input, a JSON object.
    public var input: JSONValue
    public var parent: String?
    public var kind: WireToolKind
    public var title: String?
    public init(id: String, name: String, input: JSONValue, parent: String? = nil, kind: WireToolKind, title: String? = nil) {
        self.id = id; self.name = name; self.input = input; self.parent = parent; self.kind = kind; self.title = title
    }
}

// MARK: - Coding

extension WireUpdate: Codable {
    /// Every case's fields, in one object; absent ones are left out.
    private struct Flat: Codable {
        var type: String
        var id: String?
        var text: String?
        var model: String?
        var mode: String?
        var tasks: [WireTask]?
        var commands: [WireCommand]?
        var count: Int?
        var error: String?
        var block: String?
        var toolID: String?
        var name: String?
        var entry: String?
        var tool: WireToolCall?
        var isError: Bool?
        var raw: JSONValue?
        var parent: String?
        var seconds: Double?
        var key: String?
        var warning: Bool?
    }

    public init(from decoder: any Decoder) throws {
        let f = try Flat(from: decoder)
        func need<T>(_ v: T?, _ field: String) throws -> T {
            guard let v else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "\(f.type) without \(field)"))
            }
            return v
        }
        switch f.type {
        case "session": self = .session(id: try need(f.id, "id"), model: f.model, mode: f.mode)
        case "title": self = .title(try need(f.text, "text"))
        case "status": self = .status(f.text)
        case "backgroundTasks": self = .backgroundTasks(try need(f.tasks, "tasks"))
        case "suggestion": self = .suggestion(try need(f.text, "text"))
        case "commands": self = .commands(try need(f.commands, "commands"))
        case "mode": self = .mode(try need(f.mode, "mode"))
        case "activity": self = .activity
        case "promptTakenUp": self = .promptTakenUp(id: try need(f.id, "id"))
        case "userPrompt": self = .userPrompt(text: try need(f.text, "text"), imageCount: f.count ?? 0)
        case "turnEnded": self = .turnEnded(error: f.error, seconds: f.seconds.map { Int($0) })
        case "messageStarted": self = .messageStarted
        case "blockStarted":
            let kind: WireBlockKind = switch try need(f.block, "block") {
            case "text": .text
            case "thinking": .thinking
            case "tool": .tool(id: try need(f.toolID, "toolID"), name: try need(f.name, "name"))
            default: throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown block kind"))
            }
            self = .blockStarted(id: try need(f.id, "id"), kind: kind)
        case "blockDelta": self = .blockDelta(id: try need(f.id, "id"), text: try need(f.text, "text"))
        case "inputDelta": self = .inputDelta(characters: try need(f.count, "count"))
        case "outputTokens": self = .outputTokens(try need(f.count, "count"))
        case "messageStopped": self = .messageStopped
        case "reply": self = .reply(text: try need(f.text, "text"), block: f.block, entry: f.entry)
        case "thinking": self = .thinking(text: try need(f.text, "text"), block: f.block)
        case "tool": self = .tool(try need(f.tool, "tool"))
        case "toolResult":
            self = .toolResult(id: try need(f.id, "id"), text: try need(f.text, "text"), isError: f.isError ?? false,
                               raw: f.raw, parent: f.parent)
        case "toolElapsed": self = .toolElapsed(id: try need(f.id, "id"), seconds: f.seconds)
        case "notice": self = .notice(try need(f.text, "text"))
        case "warning": self = .warning(try need(f.text, "text"))
        case "error": self = .error(try need(f.text, "text"))
        case "progressLine":
            self = .progressLine(key: try need(f.key, "key"), warning: f.warning ?? false, text: try need(f.text, "text"))
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "unknown update type \(f.type)"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var f: Flat
        switch self {
        case .session(let id, let model, let mode):
            f = Flat(type: "session", id: id, model: model, mode: mode)
        case .title(let t): f = Flat(type: "title", text: t)
        case .status(let s): f = Flat(type: "status", text: s)
        case .backgroundTasks(let t): f = Flat(type: "backgroundTasks", tasks: t)
        case .suggestion(let t): f = Flat(type: "suggestion", text: t)
        case .commands(let c): f = Flat(type: "commands", commands: c)
        case .mode(let m): f = Flat(type: "mode", mode: m)
        case .activity: f = Flat(type: "activity")
        case .promptTakenUp(let id): f = Flat(type: "promptTakenUp", id: id)
        case .userPrompt(let text, let n): f = Flat(type: "userPrompt", text: text, count: n == 0 ? nil : n)
        case .turnEnded(let error, let seconds): f = Flat(type: "turnEnded", error: error, seconds: seconds.map(Double.init))
        case .messageStarted: f = Flat(type: "messageStarted")
        case .blockStarted(let id, let kind):
            f = Flat(type: "blockStarted", id: id)
            switch kind {
            case .text: f.block = "text"
            case .thinking: f.block = "thinking"
            case .tool(let toolID, let name): f.block = "tool"; f.toolID = toolID; f.name = name
            }
        case .blockDelta(let id, let text): f = Flat(type: "blockDelta", id: id, text: text)
        case .inputDelta(let n): f = Flat(type: "inputDelta", count: n)
        case .outputTokens(let n): f = Flat(type: "outputTokens", count: n)
        case .messageStopped: f = Flat(type: "messageStopped")
        case .reply(let text, let block, let entry): f = Flat(type: "reply", text: text, block: block, entry: entry)
        case .thinking(let text, let block): f = Flat(type: "thinking", text: text, block: block)
        case .tool(let call): f = Flat(type: "tool", tool: call)
        case .toolResult(let id, let text, let isError, let raw, let parent):
            f = Flat(type: "toolResult", id: id, text: text, isError: isError ? true : nil, raw: raw, parent: parent)
        case .toolElapsed(let id, let seconds): f = Flat(type: "toolElapsed", id: id, seconds: seconds)
        case .notice(let t): f = Flat(type: "notice", text: t)
        case .warning(let t): f = Flat(type: "warning", text: t)
        case .error(let t): f = Flat(type: "error", text: t)
        case .progressLine(let key, let warning, let text):
            f = Flat(type: "progressLine", text: text, key: key, warning: warning ? true : nil)
        }
        try f.encode(to: encoder)
    }
}
