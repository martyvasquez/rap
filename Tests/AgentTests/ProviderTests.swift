import Foundation
import Testing

/// What the views ask a conversation's provider (Provider.swift).
@MainActor
@Suite struct ProviderTests {
    func conversation() -> Conversation {
        Conversation(cwd: NSTemporaryDirectory(), makeSession: { _, _ in fatalError("not started") })
    }

    @Test func claudeIsTheDefaultAndKnownByID() {
        #expect(conversation().provider.id == "claude")
        #expect(Providers.provider(id: nil)?.id == "claude")
        #expect(Providers.provider(id: "claude")?.id == "claude")
        #expect(Providers.provider(id: "nobody") == nil)
    }

    // The starting mode comes from the user's Claude Code settings (which
    // may already be auto), so these don't assume it.

    @Test func theMenuHasAutoOnlyOnceOffered() {
        let c = conversation()
        if !c.autoModeAvailable {
            #expect(c.menuModes.map(\.id) == ["default", "acceptEdits", "plan", "bypassPermissions"])
        }
        c.noteModeChange("auto")
        #expect(c.menuModes.map(\.id) == ["default", "acceptEdits", "plan", "auto", "bypassPermissions"])
        #expect(c.autoModeAvailable)
    }

    @Test func shiftTabCyclesThroughTheCyclingModes() {
        let c = conversation()
        c.noteModeChange("default")
        let cycle = c.autoModeAvailable ? ["acceptEdits", "plan", "auto", "default"] : ["acceptEdits", "plan", "default", "acceptEdits"]
        var seen: [String] = []
        for _ in 0..<4 { c.cyclePermissionMode(); seen.append(c.permissionMode) }
        // Bypass isn't in the cycle, as in Claude Code's CLI.
        #expect(seen == cycle)
    }

    @Test func anUnknownModeIsNamedByItsID() {
        #expect(conversation().mode("someNewMode").name == "someNewMode")
        #expect(conversation().mode("plan").name == "Plan mode")
    }

    @Test func claudeCanDoWhatRapOffersToday() {
        let caps = Providers.claude.capabilities
        #expect(caps.contains([.modes, .slashCommands, .contextUsage, .remoteControl, .promptSuggestions, .images]))
        #expect(caps.canFork)
    }

    /// A tab saved by a newer Rap, with an agent this one doesn't know:
    /// not resumed in Claude Code, and saved back as it was.
    @Test func anUnknownProviderIsKeptNotRunAsClaude() async {
        let c = Conversation(cwd: NSTemporaryDirectory(), sessionID: "thread-9", provider: UnknownProvider(id: "gemini"))
        #expect(c.provider.id == "gemini")
        #expect(c.sessionID == "thread-9")
        #expect(c.items.first?.kind == .notice)
        c.post("hi")
        await settle()
        #expect(c.items.contains { $0.kind == .error && $0.text.contains("gemini") })
        #expect(c.phase == .idle)
    }
}
