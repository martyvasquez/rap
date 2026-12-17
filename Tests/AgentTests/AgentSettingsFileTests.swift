import Foundation
import Testing

/// Writing an agent's default permission mode into its own settings file
/// (AgentSettingsFile), on temporary files.
@Suite struct AgentSettingsFileTests {
    func temp(_ name: String, _ text: String?) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-settings-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name).path
        if let text { try text.write(toFile: file, atomically: true, encoding: .utf8) }
        return file
    }
    func read(_ f: String) throws -> String { try String(contentsOfFile: f, encoding: .utf8) }

    @Test func claudeChangesOnlyTheValueAndKeepsTheLayout() throws {
        let original = "{\n  \"model\": \"opus\",\n  \"permissions\": {\n    \"allow\": [\"Bash(ls)\"],\n    \"defaultMode\": \"auto\"\n  }\n}\n"
        let f = try temp("settings.json", original)
        try AgentSettingsFile.setClaudeDefaultMode("plan", file: f)
        #expect(try read(f) == original.replacingOccurrences(of: "\"defaultMode\": \"auto\"", with: "\"defaultMode\": \"plan\""))
        #expect(try read(f + ".rap-backup") == original)   // the backup
    }

    @Test func claudeAddsTheSettingKeepingTheRest() throws {
        let f = try temp("settings.json", "{\"model\": \"opus\", \"permissions\": {\"allow\": [\"Bash(ls)\"]}}")
        try AgentSettingsFile.setClaudeDefaultMode("acceptEdits", file: f)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(read(f).utf8)) as? [String: Any])
        #expect(json["model"] as? String == "opus")
        let p = try #require(json["permissions"] as? [String: Any])
        #expect(p["defaultMode"] as? String == "acceptEdits")
        #expect(p["allow"] as? [String] == ["Bash(ls)"])
    }

    @Test func claudeBackToTheBuiltInRemovesIt() throws {
        let f = try temp("settings.json", "{\"permissions\": {\"defaultMode\": \"auto\"}, \"theme\": \"dark\"}")
        try AgentSettingsFile.setClaudeDefaultMode(nil, file: f)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(read(f).utf8)) as? [String: Any])
        #expect(json["permissions"] == nil && json["theme"] as? String == "dark")
    }

    @Test func claudeCreatesTheFileWhenThereIsNone() throws {
        let f = try temp("settings.json", nil)
        try AgentSettingsFile.setClaudeDefaultMode("plan", file: f)
        #expect(try read(f).contains("\"defaultMode\" : \"plan\""))
    }

    @Test func invalidJSONIsLeftAlone() throws {
        let f = try temp("settings.json", "{ not json")
        #expect(throws: (any Error).self) { try AgentSettingsFile.setClaudeDefaultMode("plan", file: f) }
        #expect(try read(f) == "{ not json")
    }

    @Test func codexSetsTheTopLevelKeysAndLeavesTablesAlone() throws {
        let original = "model = \"gpt-6.3-astra\"\n\n[projects.\"/a\"]\ntrust_level = \"trusted\"\napproval_policy = \"never\"\n"
        let f = try temp("config.toml", original)
        try AgentSettingsFile.setCodexDefault(approval: "on-request", sandbox: "read-only", file: f)
        let text = try read(f)
        #expect(text.hasPrefix("model = \"gpt-6.3-astra\"\napproval_policy = \"on-request\"\nsandbox_mode = \"read-only\"\n"))
        #expect(text.hasSuffix("[projects.\"/a\"]\ntrust_level = \"trusted\"\napproval_policy = \"never\"\n"))
        #expect(CodexProvider.mode(fromConfig: text) == "read-only")
        // Again: replaced in place, not added twice.
        try AgentSettingsFile.setCodexDefault(approval: "never", sandbox: "danger-full-access", file: f)
        #expect(CodexProvider.mode(fromConfig: try read(f)) == "full-access")
        #expect(try read(f).components(separatedBy: "approval_policy").count == 3)   // top level + the table's own
    }

    @Test func codexBackToTheBuiltInRemovesThem() throws {
        let f = try temp("config.toml", "approval_policy = \"never\"\nsandbox_mode = \"danger-full-access\"\nmodel = \"x\"\n")
        try AgentSettingsFile.setCodexDefault(approval: nil, sandbox: nil, file: f)
        #expect(try read(f) == "model = \"x\"\n")
        #expect(CodexProvider.mode(fromConfig: try read(f)) == nil)
    }
}
