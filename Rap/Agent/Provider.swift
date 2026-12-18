import Foundation

/// An agent program Rap drives in a conversation (docs/PROVIDERS.md):
/// what it is, what it can do, and how to start it. Everything that differs
/// between providers and isn't the protocol itself lives here, so adding one
/// is a descriptor and an adapter, and the views ask `capabilities` rather
/// than which provider it is. `Providers.all` lists them.
protocol Provider: AnyObject {
    /// Saved with each tab: "claude", "codex", "antigravity", "grok".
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
    /// A saved session's history (up to and including `upTo`, for a fork),
    /// when it can be read at once (a file); nil otherwise.
    func history(sessionID: String, upTo: String?) -> AgentHistory?
    /// The same, read from the agent (a process to ask, pages to fetch).
    func loadHistory(sessionID: String, upTo: String?, cwd: String) async -> AgentHistory?
    /// How to tell it's installed, recent enough and signed in.
    var check: ProviderCheck { get }
    /// The mode new conversations start in, from the agent's own settings
    /// (a project's if `cwd` has its own), and where that comes from.
    func defaultMode(cwd: String?) -> DefaultMode?
    /// Changes the agent's own default (its user-level settings, every
    /// project); nil: back to its built-in default.
    func setDefaultMode(_ mode: String?) throws
    /// The modes that make sense as a default for every project.
    var defaultModeChoices: [AgentMode] { get }
    /// Rap can write its default mode (its settings file is known).
    var canSetDefaultMode: Bool { get }
}

/// An agent's default permission mode and its source.
struct DefaultMode: Equatable {
    var mode: String
    /// The settings file it's from; nil: the agent's built-in default.
    var file: String?
    /// From the project's own settings rather than the user's.
    var fromProject = false
}

/// How to check a provider is there (part of its descriptor).
struct ProviderCheck: Sendable {
    var binary: String
    var extraDirectories: [String] = []
    /// The oldest version Rap was checked against (its gate).
    var minimumVersion: String
    var signInArguments: [String]
    /// The sign-in command's output: signed in, signed out, or nil (unknown).
    var signedIn: @Sendable (String) -> Bool?
    /// To fix what's wrong, in a terminal: install or update, then sign in.
    var installCommand: String? = nil
    var signInCommand: String? = nil
    /// Where to read how to install it, when there's no one-line install.
    var installPage: URL? = nil
}


extension Provider {
    func loadHistory(sessionID: String, upTo: String?, cwd: String) async -> AgentHistory? {
        history(sessionID: sessionID, upTo: upTo)
    }

    func setDefaultMode(_ mode: String?) throws {
        throw AgentError.refused("Rap can’t change \(productName)’s default.")
    }

    /// Every mode except those only shown when a session is in them.
    var defaultModeChoices: [AgentMode] { modes.filter { !$0.whenOffered || $0.id == "auto" } }

    var canSetDefaultMode: Bool { false }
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
    /// A reasoning effort to choose per model.
    static let effort = AgentCapabilities(rawValue: 1 << 14)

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
    static let codex = CodexProvider()
    static let antigravity = ACPProvider.antigravity
    static let grok = ACPProvider.grok
    static let all: [Provider] = [claude, codex, antigravity, grok]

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
                                           .stoppableTasks, .rename, .effort]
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

    /// `permissions.defaultMode` as Claude Code resolves it: the project's
    /// local settings, then the project's, then the user's; else its own
    /// default ("default": ask before edits).
    func defaultMode(cwd: String?) -> DefaultMode? {
        let configDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(".claude")
        var files: [(String, Bool)] = []
        if let cwd {
            files.append(((cwd as NSString).appendingPathComponent(".claude/settings.local.json"), true))
            files.append(((cwd as NSString).appendingPathComponent(".claude/settings.json"), true))
        }
        files.append(((configDir as NSString).appendingPathComponent("settings.json"), false))
        for (f, project) in files {
            guard let data = FileManager.default.contents(atPath: f),
                  let json = try? JSONSerialization.jsonObject(with: data) as? JSONObject,
                  let mode = (json["permissions"] as? JSONObject)?["defaultMode"] as? String else { continue }
            return DefaultMode(mode: mode, file: f, fromProject: project)
        }
        return DefaultMode(mode: "default", file: nil)
    }

    func setDefaultMode(_ mode: String?) throws {
        try AgentSettingsFile.setClaudeDefaultMode(mode, file: Self.userSettingsFile)
    }

    var canSetDefaultMode: Bool { true }

    /// Where the user's default lives (to open it from Settings).
    static var userSettingsFile: String {
        ((ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
          ?? (NSHomeDirectory() as NSString).appendingPathComponent(".claude")) as NSString).appendingPathComponent("settings.json")
    }

    let check = ProviderCheck(binary: "claude", extraDirectories: ["\(NSHomeDirectory())/.claude/local"],
                              minimumVersion: "2.1.348", signInArguments: ["auth", "status", "--json"],
                              signedIn: { text in
        // `claude auth status --json`: local, no network.
        guard let start = text.firstIndex(of: "{"),
              let json = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any] else { return nil }
        return json["loggedIn"] as? Bool
    }, installCommand: "curl -fsSL https://claude.ai/install.sh | bash", signInCommand: "claude auth login")
}

/// OpenAI's Codex, driven through `codex app-server` (`CodexSession`).
/// Its modes are Rap's names for Codex's approval policy and sandbox pairs
/// (as its CLI's /approvals presets).
final class CodexProvider: Provider {
    let id = "codex"
    let agentName = "Codex"
    let productName = "Codex"
    let capabilities: AgentCapabilities = [.modelSwitch, .modes, .forkAtTurnEnd, .images, .contextUsage, .rename, .effort,
                                           .slashCommands]
    let modes: [AgentMode] = [
        AgentMode(id: "untrusted", name: "Ask first", detail: "Asks before anything but reading"),
        AgentMode(id: "auto", name: "Auto", detail: "Works in this folder; asks to go further", color: 0x0A84FF),
        AgentMode(id: "read-only", name: "Read only", detail: "Reads; asks before any change", color: 0x78B8B4),
        AgentMode(id: "full-access", name: "Full access", detail: "Never asks. Use with care", color: 0xFF6B60, cycles: false),
    ]

    struct ModeSettings {
        var approval: String
        var sandbox: JSONObject
    }

    static let modeSettings: [String: ModeSettings] = [
        "untrusted": ModeSettings(approval: "untrusted", sandbox: ["type": "workspaceWrite"]),
        "auto": ModeSettings(approval: "on-request", sandbox: ["type": "workspaceWrite"]),
        "read-only": ModeSettings(approval: "on-request", sandbox: ["type": "readOnly"]),
        "full-access": ModeSettings(approval: "never", sandbox: ["type": "dangerFullAccess"]),
    ]

    /// Rap's mode for what Codex reports (its config's, at the start).
    static func mode(approval: Any?, sandbox: Any?) -> String? {
        let a = approval as? String
        let s = (sandbox as? String) ?? ((sandbox as? JSONObject)?["type"] as? String)
        switch (a, s) {
        case ("never", "danger-full-access"), ("never", "dangerFullAccess"): return "full-access"
        case ("untrusted", _): return "untrusted"
        case (_, "read-only"), (_, "readOnly"): return "read-only"
        case ("on-request", _), ("on-failure", _): return "auto"
        default: return nil
        }
    }

    /// The answers to offer, from Codex's own list when it gives one, each
    /// with what it sends back (`decisions`, by choice id).
    static func choices(_ available: [Any]?, forCommand: Bool, command: String? = nil)
        -> (choices: [PermissionChoice], decisions: [String: Any]) {
        var list: [PermissionChoice] = []
        var decisions: [String: Any] = [:]
        for d in available ?? ["accept", "acceptForSession", "decline", "cancel"] {
            if let id = d as? String {
                let choice: PermissionChoice? = switch id {
                case "accept": PermissionChoice(id: id, label: "Yes", kind: .allowOnce)
                case "acceptForSession": PermissionChoice(id: id, label: forCommand ? "Yes, and don’t ask again this session" : "Yes, and don’t ask again for these files", kind: .allowAlways)
                case "decline": PermissionChoice(id: id, label: "No", kind: .rejectOnce)
                case "cancel": PermissionChoice(id: id, label: "No, and stop", kind: .rejectAndStop)
                default: nil
                }
                if let choice { list.append(choice); decisions[id] = id }
            } else if let o = d as? JSONObject, let amendment = o["acceptWithExecpolicyAmendment"] {
                // Allow this command from now on (Codex adds it to its exec policy).
                let words = ((amendment as? JSONObject)?["execpolicy_amendment"] as? [String])?.joined(separator: " ") ?? command ?? "this command"
                list.append(PermissionChoice(id: "amend", label: "Yes, and don’t ask again for “\(words)”", kind: .allowAlways))
                decisions["amend"] = o
            }
        }
        // Codex may leave decline out of its list (0.178 did); it still takes it.
        if !list.contains(where: { $0.kind == .rejectOnce }) {
            let at = list.firstIndex { $0.kind == .rejectAndStop } ?? list.count
            list.insert(PermissionChoice(id: "decline", label: "No", kind: .rejectOnce), at: at)
            decisions["decline"] = "decline"
        }
        return (list, decisions)
    }

    func makeSession(cwd: String, launch: AgentLaunch) async throws -> AgentSession {
        let env = await withCheckedContinuation { c in ClaudeEnvironment.resolve { c.resume(returning: $0) } }
        guard let codex = ClaudeEnvironment.find("codex", in: env.variables) else { throw AgentError.notInstalledCodex }
        return CodexSession(codex: codex, cwd: cwd, launch: launch, environment: env.variables)
    }

    /// `approval_policy` and `sandbox_mode` in `~/.codex/config.toml` (the
    /// top level; read simply, not as full TOML); else Codex's own default,
    /// on-request with workspace-write (Auto), as it reported in the gate.
    func defaultMode(cwd: String?) -> DefaultMode? {
        let file = Self.configFile
        guard let text = try? String(contentsOfFile: file, encoding: .utf8), let mode = Self.mode(fromConfig: text) else {
            return DefaultMode(mode: "auto", file: nil)
        }
        return DefaultMode(mode: mode, file: file)
    }

    /// The mode a config.toml sets at its top level; nil when it sets none.
    static func mode(fromConfig text: String) -> String? {
        var approval: String?, sandbox: String?
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") { break }   // only the top-level keys
            let parts = t.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let value = String(parts[1].split(separator: "#").first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if parts[0] == "approval_policy" { approval = value }
            if parts[0] == "sandbox_mode" { sandbox = value }
        }
        guard approval != nil || sandbox != nil else { return nil }
        return mode(approval: approval ?? "on-request", sandbox: sandbox ?? "workspace-write") ?? "auto"
    }

    var canSetDefaultMode: Bool { true }

    func setDefaultMode(_ mode: String?) throws {
        let c = mode.flatMap { Self.configValues[$0] }
        try AgentSettingsFile.setCodexDefault(approval: c?.approval, sandbox: c?.sandbox, file: Self.configFile)
    }

    /// Each mode as config.toml spells it.
    static let configValues: [String: (approval: String, sandbox: String)] = [
        "untrusted": ("untrusted", "workspace-write"),
        "auto": ("on-request", "workspace-write"),
        "read-only": ("on-request", "read-only"),
        "full-access": ("never", "danger-full-access"),
    ]

    static var configFile: String {
        ((ProcessInfo.processInfo.environment["CODEX_HOME"] ?? (NSHomeDirectory() as NSString).appendingPathComponent(".codex"))
            as NSString).appendingPathComponent("config.toml")
    }

    /// Codex's history is behind app-server: read with `loadHistory`.
    func history(sessionID: String, upTo: String?) -> AgentHistory? { nil }

    func loadHistory(sessionID: String, upTo: String?, cwd: String) async -> AgentHistory? {
        await CodexHistory.shared.read(thread: sessionID, upTo: upTo, cwd: cwd)
    }

    /// 0.178.0 passed the P2 gate. `codex login status` prints on stderr.
    let check = ProviderCheck(binary: "codex", minimumVersion: "0.178.0", signInArguments: ["login", "status"],
                              signedIn: { text in
        if text.contains("Not logged in") { return false }
        if text.contains("Logged in") { return true }
        return nil
    }, signInCommand: "codex login", installPage: URL(string: "https://github.com/openai/codex"))
}

/// A saved conversation's provider that this build of Rap doesn't know
/// (saved by a newer Rap). Keeps its id, so the tab saves back as it was
/// and a Rap that knows it can resume it; starts nothing.
final class UnknownProvider: Provider {
    let id: String
    var agentName: String { id }
    var productName: String { id }
    let capabilities: AgentCapabilities = []
    let modes: [AgentMode] = []
    let check = ProviderCheck(binary: "", minimumVersion: "0", signInArguments: []) { _ in nil }

    init(id: String) { self.id = id }

    func defaultMode(cwd: String?) -> DefaultMode? { nil }

    func makeSession(cwd: String, launch: AgentLaunch) async throws -> AgentSession {
        throw AgentError.refused("This conversation is with “\(id)”, which this version of Rap doesn’t know. Update Rap to continue it.")
    }

    func history(sessionID: String, upTo: String?) -> AgentHistory? { nil }
}
