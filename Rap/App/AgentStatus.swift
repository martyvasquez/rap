import Foundation

/// Which providers are installed, recent enough and signed in, and which
/// the user has turned on (Settings ▸ Agents). Rap needs at least one; none
/// is required (docs/PROVIDERS.md ▸ 2d, 2e).
final class AgentStatus: ObservableObject {
    static let shared = AgentStatus()

    enum State: Equatable {
        case checking
        case missing
        case tooOld(version: String)
        case signedOut(version: String?)
        case ready(version: String?)

        var isReady: Bool { if case .ready = self { true } else { false } }

        var words: String {
            switch self {
            case .checking: "Checking…"
            case .missing: "Not installed"
            case .tooOld(let v): "Version \(v) is too old"
            case .signedOut: "Not signed in"
            case .ready(let v): v.map { "Ready · \($0)" } ?? "Ready"
            }
        }
    }

    @Published private(set) var states: [String: State] = [:]

    func state(_ p: Provider) -> State { states[p.id] ?? .checking }

    // MARK: Choices (UserDefaults)

    static func isEnabled(_ p: Provider) -> Bool {
        UserDefaults.standard.object(forKey: "Provider.\(p.id).enabled") as? Bool ?? true
    }

    func setEnabled(_ p: Provider, _ on: Bool) {
        objectWillChange.send()
        UserDefaults.standard.set(on, forKey: "Provider.\(p.id).enabled")
    }

    /// The provider new conversations start with: the chosen one if it's
    /// on and ready, else the first that is, else Claude Code.
    var defaultProvider: Provider {
        let chosen = UserDefaults.standard.string(forKey: "DefaultProvider").flatMap { Providers.provider(id: $0) }
        if let chosen, usable(chosen) { return chosen }
        return Providers.all.first(where: usable) ?? chosen ?? Providers.claude
    }

    func setDefault(_ p: Provider) {
        objectWillChange.send()
        UserDefaults.standard.set(p.id, forKey: "DefaultProvider")
    }

    /// On, and not known to be missing (while checking, assumed there).
    func usable(_ p: Provider) -> Bool {
        guard Self.isEnabled(p) else { return false }
        switch state(p) {
        case .missing, .tooOld: return false
        default: return true
        }
    }

    /// The providers to offer for a new conversation, the default first.
    var offered: [Provider] {
        let d = defaultProvider
        return [d] + Providers.all.filter { $0.id != d.id && usable($0) }
    }

    // MARK: Checking

    /// Looks for each provider's program, its version and sign-in.
    func refresh(fresh: Bool = false) {
        ClaudeEnvironment.resolve(fresh: fresh) { [weak self] env in
            for p in Providers.all {
                let check = p.check
                let id = p.id
                let vars = env.variables
                DispatchQueue.global(qos: .utility).async {
                    let s = Self.check(check, env: vars)
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.states[id] = s } }
                }
            }
        }
    }

    nonisolated private static func check(_ c: ProviderCheck, env: [String: String]) -> State {
        guard let path = ClaudeEnvironment.find(c.binary, in: env, also: c.extraDirectories) else { return .missing }
        let out = run(path, ["--version"], env: env)
        let version = out.flatMap { $0.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression).map { String(out![$0]) } }
        if let version, version.compare(c.minimumVersion, options: .numeric) == .orderedAscending {
            return .tooOld(version: version)
        }
        // No sign-in command to ask (an ACP agent says when a session starts).
        let signIn = c.signInArguments.isEmpty ? nil : run(path, c.signInArguments, env: env).flatMap(c.signedIn)
        return signIn == false ? .signedOut(version: version) : .ready(version: version)
    }

    /// stdout and stderr together (Codex prints its login status on stderr).
    nonisolated private static func run(_ tool: String, _ arguments: [String], env: [String: String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        return String(decoding: data, as: UTF8.self)
    }
}
