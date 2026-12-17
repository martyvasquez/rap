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

    struct Model: Equatable {
        var value: String
        var name: String
        var detail: String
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

/// Claude Code asking whether a tool may run.
struct PermissionRequest: Identifiable {
    let id: String
    let toolName: String
    let input: JSONObject
    let toolUseID: String?
    /// "Always allow" rules Claude Code offers (`updatedPermissions`).
    let suggestions: [JSONObject]
    let decisionReason: String?
    let blockedPath: String?
    let title: String?
    let displayName: String?
    let description: String?
    let agentID: String?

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

enum PermissionDecision {
    /// `updatedInput` replaces the tool's input (as when answering a
    /// question); `updatedPermissions` adds rules (an "always allow").
    case allow(updatedInput: JSONObject? = nil, updatedPermissions: [JSONObject]? = nil)
    /// `interrupt` ends the turn, like Esc in the CLI.
    case deny(message: String, interrupt: Bool = false)
}

enum AgentError: LocalizedError {
    case notInstalled
    case notRunning
    case refused(String)
    case exited(String)
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: "Claude Code isn't installed. Install it from https://claude.com/claude-code, then try again."
        case .notRunning: "Claude Code isn't running."
        case .refused(let why): why
        case .exited(let why): why
        case .timedOut(let what): "Claude Code didn't answer \(what) in time."
        }
    }
}
