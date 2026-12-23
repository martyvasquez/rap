import Foundation

/// A conversation in the list.
public struct WireSummary: Codable, Sendable, Equatable, Identifiable {
    /// The session id to attach to and to name in calls.
    public var id: String
    /// The project it belongs to, as the host names it ("claudia › server" for a worktree).
    public var project: String
    /// The last component of its working directory.
    public var folder: String
    /// The provider's id ("claude", "codex", …) and the agent's name in sentences ("Claude").
    public var provider: String
    public var agentName: String
    public var title: String
    public var phase: WirePhase
    /// Waiting on a permission request or a question.
    public var waiting: Bool
    public init(id: String, project: String, folder: String, provider: String, agentName: String, title: String,
                phase: WirePhase, waiting: Bool) {
        self.id = id; self.project = project; self.folder = folder; self.provider = provider
        self.agentName = agentName; self.title = title; self.phase = phase; self.waiting = waiting
    }
}

public struct WireModel: Codable, Sendable, Equatable {
    public var value: String
    public var name: String
    public init(value: String, name: String) { self.value = value; self.name = name }
}

public struct WireMode: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var detail: String
    public init(id: String, name: String, detail: String) { self.id = id; self.name = name; self.detail = detail }
}

/// A conversation as it stands when a device attaches to it.
public struct WireDescriptor: Codable, Sendable, Equatable {
    /// Changes each time the host app starts. Event numbers start again at 1 with it: a client
    /// holding a number from another launch discards it and what it built, and attaches from
    /// the start.
    public var launch: String
    public var summary: WireSummary
    public var state: WireState
    /// Requests waiting now.
    public var requests: [WirePermission]
    /// What `setModel` and `setMode` accept from a device. Either may be empty. A later
    /// `state` event with `models` or `modes` replaces that list.
    public var models: [WireModel]
    public var modes: [WireMode]
    /// The conversation's working directory on the host, so a client can show a tool's files
    /// relative to it, as the host does. (Added 2026-12-22; absent from older hosts.)
    public var cwd: String?
    public init(launch: String, summary: WireSummary, state: WireState, requests: [WirePermission],
                models: [WireModel], modes: [WireMode], cwd: String? = nil) {
        self.launch = launch; self.summary = summary; self.state = state; self.requests = requests
        self.models = models; self.modes = modes; self.cwd = cwd
    }

    public init(data: Data) throws { self = try SessionContract.decode(WireDescriptor.self, from: data) }
    public func data() throws -> Data { try SessionContract.encode(self) }
}

/// What a device asks through the link's `call`. `session` is a `WireSummary.id`.
public enum WireRequest: Codable, Sendable, Equatable {
    case list
    /// A prompt, posted as its own turn (queued if one is running).
    case send(session: String, text: String)
    case interrupt(session: String)
    /// One of a waiting request's `choices`.
    case respond(session: String, request: String, choice: String)
    case setModel(session: String, model: String)
    case setMode(session: String, mode: String)

    public init(data: Data) throws { self = try SessionContract.decode(WireRequest.self, from: data) }
    public func data() throws -> Data { try SessionContract.encode(self) }
}

public enum WireReply: Codable, Sendable, Equatable {
    /// `launch` as in `WireDescriptor`.
    case conversations(launch: String, list: [WireSummary])
    case ok

    public init(data: Data) throws { self = try SessionContract.decode(WireReply.self, from: data) }
    public func data() throws -> Data { try SessionContract.encode(self) }
}
