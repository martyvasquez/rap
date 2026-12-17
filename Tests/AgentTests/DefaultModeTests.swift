import Foundation
import Testing

/// Default permission modes from each agent's settings, and a tab's chosen
/// mode kept across a relaunch.
@MainActor
@Suite struct DefaultModeTests {
    @Test func aProjectsClaudeSettingsOverrideTheUsers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-mode-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try Data(#"{"permissions": {"defaultMode": "plan"}}"#.utf8).write(to: dir.appendingPathComponent(".claude/settings.json"))
        let d = try #require(Providers.claude.defaultMode(cwd: dir.path))
        #expect(d.mode == "plan" && d.fromProject)
        #expect(d.file?.hasSuffix(".claude/settings.json") == true)
    }

    @Test func codexsConfigTopLevelSetsTheMode() {
        #expect(CodexProvider.mode(fromConfig: "model = \"x\"\n[projects.\"/a\"]\ntrust_level = \"trusted\"\n") == nil)
        #expect(CodexProvider.mode(fromConfig: "approval_policy = \"never\"\nsandbox_mode = \"danger-full-access\"\n") == "full-access")
        #expect(CodexProvider.mode(fromConfig: "sandbox_mode = 'read-only' # safe\n") == "read-only")
        #expect(CodexProvider.mode(fromConfig: "approval_policy = \"untrusted\"\n") == "untrusted")
        // A key under a table isn't the top level's.
        #expect(CodexProvider.mode(fromConfig: "[profiles.x]\napproval_policy = \"never\"\n") == nil)
    }

    @Test func aCodexConversationNoLongerTakesClaudesDefault() {
        let c = Conversation(cwd: NSTemporaryDirectory(), provider: Providers.codex, makeSession: { _, _ in fatalError() })
        #expect(Providers.codex.modes.contains { $0.id == c.permissionMode })
    }

    @Test func aChosenModeComesBackAndIsAppliedOnStart() async {
        let transport = ScriptedTransport()
        transport.answers = ["initialize": ["current_permission_mode": "default"], "set_permission_mode": ["mode": "plan"]]
        let c = Conversation(cwd: NSTemporaryDirectory(), sessionID: nil, mode: "plan",
                             makeSession: { _, _ in ClaudeCodeSession(transport: transport) })
        #expect(c.permissionMode == "plan" && c.chosenMode == "plan")
        c.startIfNeeded()
        await settle()
        let sent = transport.written.compactMap { $0["request"] as? JSONObject }.filter { $0["subtype"] as? String == "set_permission_mode" }
        #expect(sent.last?["mode"] as? String == "plan")
        #expect(c.permissionMode == "plan")
    }

    @Test func theAgentsDefaultIsntSavedAsAChoice() {
        let c = Conversation(cwd: NSTemporaryDirectory(), makeSession: { _, _ in fatalError() })
        #expect(c.chosenMode == nil)
    }
}
