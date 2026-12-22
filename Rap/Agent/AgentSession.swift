import Foundation

/// A conversation's agent, as the views and the conversation model see it.
/// Claude Code is the one implementation (`ClaudeCodeSession`); a second
/// agent (Codex) would be another, without touching the views.
protocol AgentSession: AnyObject {
    /// Every event, on the main actor.
    var onEvent: ((AgentEvent) -> Void)? { get set }
    var isRunning: Bool { get }

    /// Starts the agent and waits until it takes messages.
    func start() async throws -> AgentInfo
    /// A prompt. `uuid` comes back on the echo, so the model can tell its
    /// own prompts from ones sent elsewhere.
    func send(text: String, images: [AgentImage], uuid: String)
    /// Names the session, if the agent keeps names (the `rename` capability).
    func rename(_ name: String)
    func interrupt() async throws
    func respond(to request: PermissionRequest, with decision: PermissionDecision)
    func setModel(_ model: String?) async throws
    /// Reasoning effort for the turns that follow; nil: the model's default.
    /// Returns the effort in effect afterwards, when the agent can say.
    func setEffort(_ effort: String?) async throws -> String?
    /// Returns the mode in effect, which isn't always the one asked for.
    func setPermissionMode(_ mode: String) async throws -> String?
    func stopTask(_ id: String) async throws
    /// How full the context window is, 0–100 (nil if the agent can't say).
    func contextPercent() async throws -> Double?
    /// Remote Control (as /remote-control in the CLI): the session can be
    /// continued from claude.ai or the Claude app. Turned on, returns the
    /// session's link on claude.ai.
    func setRemoteControl(_ enabled: Bool, name: String?) async throws -> URL?
    /// Ends the agent: closes its input, then SIGTERM after 2 s, SIGKILL 5 s later.
    func stop() async
    /// Quitting: close its input now (signals follow from `stopAll`); its
    /// exit isn't reported as an error.
    func prepareToQuit()
    var transport: AgentTransport { get }
}

extension AgentSession {
    func setEffort(_ effort: String?) async throws -> String? { effort }
}

enum AgentSessions {
    /// Quitting: every agent at once (close input, then signals), blocking
    /// the main thread at most about 3 s.
    static func stopAll(_ sessions: [AgentSession]) {
        let running = sessions.filter(\.transport.isRunning)
        guard !running.isEmpty else { return }
        for s in running { s.prepareToQuit() }
        func wait(_ seconds: Double) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, running.contains(where: \.transport.isRunning) { usleep(20_000) }
        }
        wait(2)
        for s in running { s.transport.signal(SIGTERM) }
        wait(1)
        for s in running { s.transport.signal(SIGKILL) }
    }
}

typealias JSONObject = [String: Any]

/// How an agent starts: a new session, a resumed one, or a fork of one.
struct AgentLaunch: Equatable {
    var resume: String?
    /// With `resume`: a new session holding the conversation up to and
    /// including this transcript entry ("Fork from here").
    var forkAt: String?
}

enum AgentEvent {
    /// What the agent reports, in Rap's terms (the adapter translated it).
    case update(AgentUpdate)
    case permissionRequest(PermissionRequest)
    /// Claude Code withdrew a request (answered elsewhere, or the turn ended).
    case permissionCancelled(id: String)
    /// The agent's process ended. `error` is nil when it was asked to stop.
    case exited(status: Int32, error: String?)
}

/// What the agent said when it started.
struct AgentInfo {
    var version: String?
    var models: [Model]
    var commands: [Command]
    var permissionMode: String?
    /// False when Remote Control can't work here (an organization's policy,
    /// a login that isn't a claude.ai account).
    var remoteControlAvailable = true
    /// The user's Claude Code settings start Remote Control with every session.
    var remoteControlAutoEnable = false
    /// The reasoning effort in effect at the start, when the agent says.
    var effort: String?

    struct Model: Equatable {
        var value: String
        var name: String
        var detail: String
        /// Reasoning effort levels it takes (Codex's), least first; empty: none to choose.
        var efforts: [String] = []
        var defaultEffort: String?
        /// The provider's default model.
        var isDefault = false
        /// The full id an alias stands for (Claude Code's `opus` is
        /// `claude-opus-5-5`), which is what the session reports in use.
        var resolved: String?
    }

    struct Command: Equatable {
        var name: String
        var detail: String
        var argumentHint: String
    }
}

struct AgentImage {
    var mediaType: String
    var base64: String
}

/// The agent asking whether something may happen. Claude Code's requests
/// fill in its tool name, input and "always allow" rules (its card reads
/// them); other providers fill in the neutral part (`kind`, `summary`,
/// `diff`) and the `choices` they offer, answered with `.choice(id)`.
struct PermissionRequest: Identifiable {
    let id: String
    var toolName: String
    var input: JSONObject
    var toolUseID: String?
    /// "Always allow" rules Claude Code offers (`updatedPermissions`).
    var suggestions: [JSONObject] = []
    var decisionReason: String?
    var blockedPath: String?
    var title: String?
    var displayName: String?
    var description: String?
    var agentID: String?

    // The neutral part.
    var kind: ToolKind = .other
    /// What it would do, on one or more lines (a command, the files).
    var summary: String?
    /// A unified diff, for file changes.
    var diff: String?
    /// The provider's own answers, in its order; empty: Claude Code's card.
    var choices: [PermissionChoice] = []

    /// A request from a provider that offers its own choices.
    init(id: String, kind: ToolKind, title: String, summary: String?, diff: String? = nil, reason: String? = nil,
         choices: [PermissionChoice]) {
        self.id = id
        toolName = ""
        input = [:]
        self.kind = kind
        self.title = title
        self.summary = summary
        self.diff = diff
        decisionReason = reason
        self.choices = choices
    }

    init(id: String, request r: JSONObject) {
        self.id = id
        toolName = r["tool_name"] as? String ?? "?"
        input = r["input"] as? JSONObject ?? [:]
        toolUseID = r["tool_use_id"] as? String
        suggestions = r["permission_suggestions"] as? [JSONObject] ?? []
        decisionReason = r["decision_reason"] as? String
        blockedPath = r["blocked_path"] as? String
        title = r["title"] as? String
        displayName = r["display_name"] as? String
        description = r["description"] as? String
        agentID = r["agent_id"] as? String
    }
}

/// One answer a provider offers to a request.
struct PermissionChoice: Equatable {
    /// `rejectAlways`: refuse this and what's like it from now on. `other`: a kind the agent
    /// gave that Rap doesn't know, offered by its label and never taken for an approval.
    enum Kind: Equatable { case allowOnce, allowAlways, rejectOnce, rejectAlways, rejectAndStop, other }
    var id: String
    var label: String
    var kind: Kind
}

enum PermissionDecision {
    /// One of the request's `choices`, by id.
    case choice(String)
    /// `updatedInput` replaces the tool's input (as when answering a
    /// question); `updatedPermissions` adds rules (an "always allow").
    case allow(updatedInput: JSONObject? = nil, updatedPermissions: [JSONObject]? = nil)
    /// `interrupt` ends the turn, like Esc in the CLI.
    case deny(message: String, interrupt: Bool = false)
}

enum AgentError: LocalizedError {
    case notInstalled
    case notInstalledCodex
    case notRunning
    case refused(String)
    case exited(String)
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: "Claude Code isn't installed. Install it from https://claude.com/claude-code, then try again."
        case .notInstalledCodex: "Codex isn’t installed. Install the Codex CLI, sign in with `codex login`, then try again."
        case .notRunning: "Claude Code isn't running."
        case .refused(let why): why
        case .exited(let why): why
        case .timedOut(let what): "Claude Code didn't answer \(what) in time."
        }
    }
}
