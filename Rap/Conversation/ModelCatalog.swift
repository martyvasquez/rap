import Foundation

/// Claude Code's model list as it last said, kept between launches, so a
/// restored conversation's model menu is filled before its agent starts. (A
/// restored one starts on its first prompt: starting runs the user's
/// SessionStart hooks and MCP servers, which reopening Rap shouldn't do for
/// every tab. A new conversation starts at once.)
enum ModelCatalog {
    /// Each provider's list under its own key (Claude Code's kept its first name).
    private static func key(_ provider: String) -> String { provider == "claude" ? "RapModels" : "RapModels.\(provider)" }

    static func models(_ provider: String) -> [AgentInfo.Model] {
        (UserDefaults.standard.array(forKey: key(provider)) as? [[String: String]] ?? []).compactMap { m in
            guard let value = m["value"] else { return nil }
            return .init(value: value, name: m["name"] ?? value, detail: m["detail"] ?? "",
                         efforts: (m["efforts"] ?? "").split(separator: ",").map(String.init),
                         defaultEffort: m["defaultEffort"], isDefault: m["isDefault"] == "1", resolved: m["resolved"])
        }
    }

    static func remember(_ models: [AgentInfo.Model], for provider: String) {
        guard !models.isEmpty else { return }
        UserDefaults.standard.set(models.map { m in
            var d = ["value": m.value, "name": m.name, "detail": m.detail, "efforts": m.efforts.joined(separator: ","),
                     "isDefault": m.isDefault ? "1" : "0"]
            if let e = m.defaultEffort { d["defaultEffort"] = e }
            if let r = m.resolved { d["resolved"] = r }
            return d
        }, forKey: key(provider))
    }
}
