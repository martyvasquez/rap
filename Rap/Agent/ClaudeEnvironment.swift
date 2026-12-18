import Foundation

/// The environment Claude Code runs with in a conversation tab: the user's
/// login-shell environment, as a terminal tab has it, so PATH (MCP servers,
/// hook commands, the tools Claude runs), API keys and the like match the
/// CLI. Looked up once per launch, off the main thread. (From Toasty's
/// ClaudeAgent.swift, without Node.)
nonisolated enum ClaudeEnvironment {
    struct Resolved: Sendable {
        let variables: [String: String]
        /// The `claude` executable, nil if it isn't installed.
        let claude: String?
    }

    @MainActor private static var cached: Resolved?
    @MainActor private static var waiters: [(Resolved) -> Void] = []

    /// Calls back on the main actor. A missing `claude` isn't cached, so
    /// installing it doesn't need a relaunch.
    /// `fresh` asks the login shell again (after installing Claude Code).
    @MainActor
    static func resolve(fresh: Bool = false, _ completion: @escaping (Resolved) -> Void) {
        if fresh, waiters.isEmpty { cached = nil }
        if let cached { completion(cached); return }
        waiters.append(completion)
        guard waiters.count == 1 else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var vars = loginShellEnvironment()
            var claude = findClaude(in: vars)
            #if DEBUG
            // Measuring with a stand-in `claude` (DebugPerf.swift).
            if let path = UserDefaults.standard.string(forKey: "RapDebugClaudePath") {
                claude = path
                for pair in (UserDefaults.standard.string(forKey: "RapDebugAgentEnv") ?? "").split(separator: " ") {
                    let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                    if kv.count == 2 { vars[kv[0]] = kv[1] }
                }
            }
            #endif
            let found = Resolved(variables: vars, claude: claude)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if found.claude != nil { cached = found }
                    let w = waiters
                    waiters = []
                    w.forEach { $0(found) }
                }
            }
        }
    }

    /// Variables that describe Rap's own process or terminal, not the
    /// user's environment.
    private static let dropped: Set<String> = [
        "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM", "COLORTERM", "TERMINFO",
        "SHLVL", "_", "OLDPWD", "PWD", "XPC_SERVICE_NAME", "XPC_FLAGS",
        "__CF_USER_TEXT_ENCODING", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT",
    ]

    static func loginShellEnvironment() -> [String: String] {
        var base = ProcessInfo.processInfo.environment
        let shell = base["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let marker = "__RAP_ENV_\(UUID().uuidString)__"

        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        // Interactive + login, like a terminal tab, so .zshrc is read. A
        // marker first: rc files may print too.
        p.arguments = ["-i", "-l", "-c", "printf '%s' '\(marker)'; /usr/bin/env -0"]
        p.environment = base.filter { !dropped.contains($0.key) && !$0.key.hasPrefix("GHOSTTY_") }
        // In the home folder, like a new terminal window (version managers
        // pick by folder).
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice

        var result: [String: String] = [:]
        do {
            try p.run()
            final class Box: @unchecked Sendable { var data = Data() }
            let box = Box()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global().async {
                box.data = out.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            if group.wait(timeout: .now() + 8) == .timedOut {
                p.terminate()
            } else if let s = String(data: box.data, encoding: .utf8), let r = s.range(of: marker) {
                for entry in s[r.upperBound...].split(separator: "\0") {
                    guard let eq = entry.firstIndex(of: "=") else { continue }
                    result[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
                }
            }
        } catch {}

        if result["PATH"] == nil {
            let extra = ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            base["PATH"] = (extra + [base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
            result = base
        }
        return result.filter { !dropped.contains($0.key) && !$0.key.hasPrefix("GHOSTTY_") }
    }

    /// The first `claude` on PATH, then in the usual install places.
    static func findClaude(in env: [String: String]) -> String? {
        find("claude", in: env, also: ["\(NSHomeDirectory())/.claude/local"])
    }

    /// The first `name` on PATH, then in the usual install places (an app
    /// started from the Dock has no shell PATH).
    static func find(_ name: String, in env: [String: String], also extra: [String] = []) -> String? {
        let fm = FileManager.default
        var dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["\(NSHomeDirectory())/.local/bin"] + extra + ["/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.map { ($0 as NSString).appendingPathComponent(name) }.first { fm.isExecutableFile(atPath: $0) }
    }
}
