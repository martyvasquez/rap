import Foundation

/// What an agent reports, in Rap's own terms (docs/PROVIDERS.md ▸ neutral
/// events). Each provider's adapter translates its protocol into these
/// (`ClaudeTranslator` for Claude Code); `Conversation` reads nothing else.
/// The same updates replay a saved session's history.
enum AgentUpdate {
    // MARK: The session

    /// The session exists (or was resumed): its id, model and mode.
    case session(id: String, model: String?, mode: String?)
    /// The agent's own name for the session.
    case title(String)
    /// A transient status line ("Compacting conversation…"); nil clears it.
    case status(String?)
    case backgroundTasks([AgentTask])
    /// A guess at the next prompt (shown in the empty composer).
    case suggestion(String)
    /// The agent's slash commands, when it says them after starting (ACP).
    case commands([AgentInfo.Command])
    /// The agent switched its own permission mode (ACP's current_mode_update).
    case mode(String)

    // MARK: Turns

    /// The agent is producing output: a turn Rap didn't start (from Remote
    /// Control, say) shows as working.
    case activity
    /// A prompt Rap sent was taken up (it's no longer waiting or queued).
    case promptTakenUp(id: String)
    /// A prompt not sent from this tab (history, or another client), as typed.
    case userPrompt(text: String, images: [PlatformImage])
    /// The turn ended; `error` says why when it failed.
    case turnEnded(error: String?)

    // MARK: Output as it streams

    /// A new message (a model call) starts.
    case messageStarted
    /// A block of output starts; `id` names it for the deltas and its end.
    case blockStarted(id: String, kind: BlockKind)
    case blockDelta(id: String, text: String)
    /// Tool input streaming (counted for the working line, not shown).
    case inputDelta(characters: Int)
    case outputTokens(Int)
    case messageStopped

    // MARK: Output, settled

    /// A reply's text. With `block`, it settles that streamed block;
    /// otherwise it's new. `entry`: the agent's id for this point of the
    /// conversation (for forking from it).
    case reply(text: String, block: String?, entry: String?)
    case thinking(text: String, block: String?)
    /// A tool call (new, or its full input for one already streaming).
    case tool(ToolCall)
    case toolResult(id: String, text: String, isError: Bool, raw: Any?, parent: String?)
    case toolElapsed(id: String, seconds: Double?)

    // MARK: Lines in the transcript

    case notice(String)
    case warning(String)
    case error(String)
    /// A line updated in place while something runs (keyed, e.g. by tool call).
    case progressLine(key: String, warning: Bool, text: String)

    enum BlockKind: Equatable {
        case text
        case thinking
        case tool(id: String, name: String)
    }
}

/// A background task the agent runs (a server, a watcher).
struct AgentTask: Identifiable, Equatable {
    let id: String
    let description: String
}

/// A tool call. `name` and `input` are the provider's own (Claude's tool
/// views read them); `kind` and `title` are Rap's, for any provider.
struct ToolCall {
    var id: String
    var name: String
    var input: JSONObject
    /// The tool call that started it (a subagent's), if any.
    var parent: String?
    var kind: ToolKind
    /// A one-line description, when the provider gives one.
    var title: String?
}

/// What a tool does, for any provider (ACP's kinds, plus subagent and plan).
enum ToolKind: String {
    case read, edit, delete, move, search, execute, think, fetch, subagent, plan, other
}

typealias JSONObject = [String: Any]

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
