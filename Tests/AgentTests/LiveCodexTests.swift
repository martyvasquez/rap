import Foundation
import Testing

/// Codex's `/` menu against the installed `codex` (RAP_LIVE=1): its skills
/// are offered, a skill's instructions reach the model, and /compact
/// compacts. Two short turns.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RAP_LIVE"] == "1"))
struct LiveCodexSlashTests {
    @Test func skillsAndCompactWork() async throws {
        let env = ClaudeEnvironment.loginShellEnvironment()
        let codex = try #require(ClaudeEnvironment.find("codex", in: env))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-codex-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let c = Conversation(cwd: dir.path, provider: Providers.codex, makeSession: { cwd, launch in
            CodexSession(codex: codex, cwd: cwd, launch: launch, environment: env)
        })
        func until(_ seconds: Double, _ condition: () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
        }

        c.startIfNeeded()
        await until(30) { c.commands.count > 1 }
        print("Codex's / menu: \(c.commands.map(\.name))")
        #expect(c.commands.first?.name == "compact")
        // skill-creator ships with Codex (a system skill).
        try #require(c.commands.contains { $0.name == "skill-creator" })

        c.post("/skill-creator Without using any tools, reply with only the first markdown heading of the skill instructions you were given, or NONE.")
        await until(1) { c.phase == .working }
        await until(150) { c.phase == .idle }
        let reply = c.items.last { $0.kind == .assistant }?.text ?? ""
        print("Reply: \(reply)")
        #expect(reply.contains("Skill Creator"))

        c.post("/compact")
        await until(1) { c.phase == .working }
        await until(150) { c.phase == .idle }
        #expect(c.items.contains { $0.text == "Conversation compacted" })
        #expect(!c.items.contains { $0.kind == .error })
        c.session?.prepareToQuit()
    }
}
