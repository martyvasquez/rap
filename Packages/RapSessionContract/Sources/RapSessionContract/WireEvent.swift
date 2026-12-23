import Foundation

/// One entry of a conversation's event log.
///
/// A client builds the transcript from these alone and adds no lines of its own: a turn's
/// error, "Interrupted", a failed start and the like are sent by the host as `notice`,
/// `warning` or `error` updates, in the place they appear in the host's transcript.
public struct WireEvent: Codable, Sendable, Equatable {
    /// When it happened, in seconds since 1970, if that isn't when it was logged (history
    /// replayed into a new log). Nil: the link's own time for the event.
    public var date: Double?
    public var kind: Kind

    public init(_ kind: Kind, date: Double? = nil) { self.kind = kind; self.date = date }

    public enum Kind: Sendable, Equatable {
        /// What the agent reported, or a line the host wrote into the transcript itself.
        case update(WireUpdate)
        /// The agent asks whether something may happen.
        case permissionRequested(WirePermission)
        /// A request is no longer waiting: answered (here or on any device), or withdrawn.
        case permissionCancelled(id: String)
        /// Phase, title, model or mode changed, or the models or modes a device may choose.
        /// Phase, title, model and mode are whole, not a difference.
        case state(WireState)
        /// A prompt was posted on the host, from its own window or by a device.
        case prompt(WirePrompt)
        /// Prompts taken back before the agent started (stopped while starting): they leave
        /// the transcript.
        case promptsWithdrawn(ids: [String])
        /// A piece of an event too large for one entry (`WireEvent.payloads`).
        case part(WirePart)
    }
}

/// A prompt as posted. `id` is what `promptTakenUp` names later.
public struct WirePrompt: Codable, Sendable, Equatable {
    public var id: String
    public var text: String
    public var imageCount: Int
    /// Sent while a turn was running: waiting until the agent takes it up (`promptTakenUp`),
    /// or until the turn is interrupted.
    public var queued: Bool
    public init(id: String, text: String, imageCount: Int = 0, queued: Bool = false) {
        self.id = id; self.text = text; self.imageCount = imageCount; self.queued = queued
    }
}

public enum WirePhase: String, Codable, Sendable, Equatable {
    case idle, starting, working
}

/// How a conversation stands, apart from its transcript.
public struct WireState: Codable, Sendable, Equatable {
    public var phase: WirePhase
    /// As the host's tab names it.
    public var title: String
    /// The model's id as the agent knows it. Before the agent has started: the one it will
    /// start with, if the host knows. Nil: not known.
    public var model: String?
    public var mode: String
    /// What `setModel` and `setMode` accept now, in a `state` event only when the list
    /// changed (the agent started and said what it has, a mode became available). It replaces
    /// the list from the descriptor or an earlier event. Absent: no change. A log's first
    /// `state` has both. (Added after the first device session; a client that doesn't know
    /// the keys ignores them.)
    public var models: [WireModel]?
    public var modes: [WireMode]?
    /// When the running turn started, in seconds since 1970, for "working for 23s". Nil when
    /// no turn runs. (Added 2026-12-22; absent from older hosts.)
    public var turnStarted: Double?
    /// What the host's own model menu reads, for a client to show as it is: the model's name
    /// and, where the agent has one, its reasoning effort ("Opus 5.5 · High"), or "Default"
    /// before the agent has said which model it's on. `model` still says which of `models`
    /// is ticked. (Added 2026-12-23; absent from older hosts.)
    public var modelLabel: String?
    public init(phase: WirePhase, title: String, model: String?, mode: String,
                models: [WireModel]? = nil, modes: [WireMode]? = nil, turnStarted: Double? = nil,
                modelLabel: String? = nil) {
        self.phase = phase; self.title = title; self.model = model; self.mode = mode
        self.models = models; self.modes = modes; self.turnStarted = turnStarted
        self.modelLabel = modelLabel
    }
}

/// One answer to a permission request.
public struct WireChoice: Codable, Sendable, Equatable, Identifiable {
    /// What picking it means. A client offers every choice by its label whatever its kind;
    /// the kind is for what goes by meaning (which one a quick Approve or Deny sends, which
    /// are set apart as lasting).
    ///
    /// A kind this version doesn't know reads as `other`, which is never an approval or a
    /// refusal to go by: the event and the descriptor it's in still decode, and the choice
    /// can still be picked from the list. (From 2026-12-22. A client built before then fails
    /// to decode a kind it doesn't know, and with it the whole event or descriptor: see
    /// docs/LINK.md on adding kinds.)
    public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
        /// Allow this, this time.
        case allowOnce
        /// Allow this and what's like it from now on (a rule, a session, a mode).
        case allowAlways
        /// Refuse this, and the agent goes on.
        case rejectOnce
        /// Refuse this and what's like it from now on.
        case rejectAlways
        /// Refuse this and stop the turn.
        case rejectAndStop
        /// Something else, or a kind newer than this version.
        case other

        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }
    public var id: String
    public var label: String
    public var kind: Kind
    public init(id: String, label: String, kind: Kind) { self.id = id; self.label = label; self.kind = kind }
}

/// The agent asking whether something may happen.
public struct WirePermission: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// The provider's tool name ("Bash"); empty when it gives none.
    public var toolName: String
    public var kind: WireToolKind
    public var title: String?
    /// What it would do, on one or more lines (a command, the files).
    public var summary: String?
    /// A unified diff, for file changes.
    public var diff: String?
    public var reason: String?
    /// The tool's input as the provider sent it (a question's options, a plan's text).
    public var input: JSONValue?
    /// The answers a device may give, in order, each answered with `respond`.
    /// **Empty: this request can only be answered on the Mac** (it needs more than a pick
    /// from a list: several questions, or typed text).
    public var choices: [WireChoice]

    public init(id: String, toolName: String, kind: WireToolKind, title: String? = nil, summary: String? = nil,
                diff: String? = nil, reason: String? = nil, input: JSONValue? = nil, choices: [WireChoice]) {
        self.id = id; self.toolName = toolName; self.kind = kind; self.title = title; self.summary = summary
        self.diff = diff; self.reason = reason; self.input = input; self.choices = choices
    }
}

// MARK: - Bytes

extension WireEvent {
    public init(payload: Data) throws { self = try SessionContract.decode(WireEvent.self, from: payload) }

    /// The event as one or more log entries: itself if it fits in one, else `part`s to put
    /// back together (`WireEventAssembler`). Nothing is cut: a tool call's input can be a
    /// whole file.
    public func payloads(limit: Int = SessionContract.maxPayloadBytes) throws -> [Data] {
        let whole = try SessionContract.encode(self)
        guard whole.count > limit else { return [whole] }
        // Base64 inside JSON: three bytes become four characters.
        let chunk = max(1, (limit - 256) / 4 * 3)
        let group = UUID().uuidString
        let count = (whole.count + chunk - 1) / chunk
        return try (0..<count).map { i in
            let piece = whole.subdata(in: (i * chunk)..<min(whole.count, (i + 1) * chunk))
            return try SessionContract.encode(WireEvent(.part(WirePart(group: group, index: i, count: count, data: piece))))
        }
    }
}

public struct WirePart: Codable, Sendable, Equatable {
    public var group: String
    public var index: Int
    public var count: Int
    public var data: Data
    public init(group: String, index: Int, count: Int, data: Data) {
        self.group = group; self.index = index; self.count = count; self.data = data
    }
}

/// Puts `part`s back together on the receiving side. Events arrive in order, so the parts of
/// one event are consecutive; a group met part-way (its start no longer kept) is dropped.
public struct WireEventAssembler: Sendable {
    private var group: String?
    private var next = 0
    private var buffer = Data()

    public init() {}

    /// The event this entry completes: itself for an ordinary one, nil while more parts are due.
    public mutating func take(_ payload: Data) throws -> WireEvent? {
        let event = try WireEvent(payload: payload)
        guard case .part(let p) = event.kind else {
            group = nil
            return event
        }
        if p.index == 0 {
            group = p.group; next = 0; buffer = Data()
        }
        guard p.group == group, p.index == next else {
            group = nil
            return nil
        }
        buffer.append(p.data)
        next += 1
        guard next == p.count else { return nil }
        defer { group = nil; buffer = Data() }
        return try WireEvent(payload: buffer)
    }
}

// MARK: - Coding

extension WireEvent.Kind: Codable {
    private enum Keys: String, CodingKey {
        case update, permissionRequested, permissionCancelled, state, prompt, promptsWithdrawn, part
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let v = try c.decodeIfPresent(WireUpdate.self, forKey: .update) { self = .update(v) }
        else if let v = try c.decodeIfPresent(WirePermission.self, forKey: .permissionRequested) { self = .permissionRequested(v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .permissionCancelled) { self = .permissionCancelled(id: v) }
        else if let v = try c.decodeIfPresent(WireState.self, forKey: .state) { self = .state(v) }
        else if let v = try c.decodeIfPresent(WirePrompt.self, forKey: .prompt) { self = .prompt(v) }
        else if let v = try c.decodeIfPresent([String].self, forKey: .promptsWithdrawn) { self = .promptsWithdrawn(ids: v) }
        else if let v = try c.decodeIfPresent(WirePart.self, forKey: .part) { self = .part(v) }
        else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown event"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .update(let v): try c.encode(v, forKey: .update)
        case .permissionRequested(let v): try c.encode(v, forKey: .permissionRequested)
        case .permissionCancelled(let id): try c.encode(id, forKey: .permissionCancelled)
        case .state(let v): try c.encode(v, forKey: .state)
        case .prompt(let v): try c.encode(v, forKey: .prompt)
        case .promptsWithdrawn(let ids): try c.encode(ids, forKey: .promptsWithdrawn)
        case .part(let v): try c.encode(v, forKey: .part)
        }
    }
}
