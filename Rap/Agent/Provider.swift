import Foundation

/// An agent program Rap drives in a conversation (docs/PROVIDERS.md):
/// what it is, what it can do, and how to start it. Everything that differs
/// between providers and isn't the protocol itself lives here, so adding one
/// is a descriptor and an adapter, and the views ask `capabilities` rather
/// than which provider it is. Claude Code is the only one so far.
protocol Provider: AnyObject {
    /// Saved with each tab: "claude", later "codex", "antigravity"…
    var id: String { get }
    /// The agent, in sentences: "Ask Claude to make changes".
    var agentName: String { get }
    /// The program: "Starting Claude Code…".
    var productName: String { get }
    var capabilities: AgentCapabilities { get }
    /// Its permission modes, in menu order.
    var modes: [AgentMode] { get }
    /// A new session (resumed or forked per `launch`).
    func makeSession(cwd: String, launch: AgentLaunch) async throws -> AgentSession
    /// A saved session's history (up to and including `upTo`, for a fork).
    func history(sessionID: String, upTo: String?) -> AgentHistory?
}

/// What a provider can do; a control shows only when its capability does.
struct AgentCapabilities: OptionSet {
    let rawValue: Int
    /// Switch model mid-conversation, keeping history.
    static let modelSwitch = AgentCapabilities(rawValue: 1 << 0)
    static let modes = AgentCapabilities(rawValue: 1 << 1)
    /// "Always allow" choices on a permission prompt.
    static let alwaysAllow = AgentCapabilities(rawValue: 1 << 2)
    static let questions = AgentCapabilities(rawValue: 1 << 3)
    static let planApproval = AgentCapabilities(rawValue: 1 << 4)
    /// Fork at any reply (Claude), or only at the end of a turn (Codex).
    static let forkAtReply = AgentCapabilities(rawValue: 1 << 5)
    static let forkAtTurnEnd = AgentCapabilities(rawValue: 1 << 6)
    static let images = AgentCapabilities(rawValue: 1 << 7)
    static let slashCommands = AgentCapabilities(rawValue: 1 << 8)
    static let promptSuggestions = AgentCapabilities(rawValue: 1 << 9)
    static let remoteControl = AgentCapabilities(rawValue: 1 << 10)
    static let contextUsage = AgentCapabilities(rawValue: 1 << 11)
    static let stoppableTasks = AgentCapabilities(rawValue: 1 << 12)
    /// The agent keeps a name for the session (renaming tells it).
    static let rename = AgentCapabilities(rawValue: 1 << 13)

    var canFork: Bool { !isDisjoint(with: [.forkAtReply, .forkAtTurnEnd]) }
}

/// A permission mode as the menu shows it.
struct AgentMode: Equatable {
    var id: String
    var name: String
    var detail: String
    /// Its colour in the composer (sRGB hex); nil: the secondary text colour.
    var color: UInt32?
    /// Only offered once the session says it's available (Claude's auto mode).
    var whenOffered = false
    /// In the ⇧⇥ cycle (Claude leaves bypass out, as its CLI does).
    var cycles = true
}

/// The providers Rap knows, by id.
enum Providers {
    static let claude = ClaudeProvider()
    static let all: [Provider] = [claude]

    static func provider(id: String?) -> Provider? {
        all.first { $0.id == (id ?? claude.id) }
    }
}

/// Claude Code, driven through its stream-json protocol (`ClaudeCodeSession`).
final class ClaudeProvider: Provider {
    let id = "claude"
    let agentName = "Claude"
    let productName = "Claude Code"
    let capabilities: AgentCapabilities = [.modelSwitch, .modes, .alwaysAllow, .questions, .planApproval, .forkAtReply,
                                           .images, .slashCommands, .promptSuggestions, .remoteControl, .contextUsage,
                                           .stoppableTasks, .rename]
    let modes: [AgentMode] = [
        AgentMode(id: "default", name: "Ask before edits", detail: "Asks before each edit and command"),
        AgentMode(id: "acceptEdits", name: "Accept edits", detail: "Edits files without asking", color: 0xA596F2),
        AgentMode(id: "plan", name: "Plan mode", detail: "Plans first; changes nothing", color: 0x78B8B4),
        AgentMode(id: "auto", name: "Auto mode", detail: "Runs what’s safe, asks for the rest", color: 0x0A84FF, whenOffered: true),
        AgentMode(id: "bypassPermissions", name: "Bypass permissions", detail: "Never asks. Use with care", color: 0xFF6B60,
                  cycles: false),
        // Not offered in the menu; named if a session is in it.
        AgentMode(id: "dontAsk", name: "Don’t ask", detail: "Denies what isn’t already allowed", whenOffered: true, cycles: false),
    ]

    func makeSession(cwd: String, launch: AgentLaunch) async throws -> AgentSession {
        let env = await withCheckedContinuation { c in ClaudeEnvironment.resolve { c.resume(returning: $0) } }
        guard let claude = env.claude else { throw AgentError.notInstalled }
        return ClaudeCodeSession(claude: claude, cwd: cwd, launch: launch, environment: env.variables)
    }

    func history(sessionID: String, upTo: String?) -> AgentHistory? { ClaudeHistory.read(sessionID, upTo: upTo) }
}
