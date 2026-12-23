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

    /// Saves the list and returns it, each model's default level kept from
    /// before when this time's list doesn't say (an ACP agent's default is
    /// only known from a fresh session; a resumed one's level may be the
    /// user's own choice).
    @discardableResult
    static func remember(_ fresh: [AgentInfo.Model], for provider: String) -> [AgentInfo.Model] {
        guard !fresh.isEmpty else { return fresh }
        #if DEBUG
        // A stand-in `claude` (DebugPerf.swift) lists one model, "fake". Kept, it was every
        // restored conversation's menu, and what a device was offered, until a real one started.
        if provider == "claude", UserDefaults.standard.string(forKey: "RapDebugClaudePath") != nil { return fresh }
        #endif
        let before = Dictionary(models(provider).map { ($0.value, $0.defaultEffort) }, uniquingKeysWith: { a, _ in a })
        let models = fresh.map { m in
            guard m.defaultEffort == nil, let kept = before[m.value] ?? nil, m.efforts.contains(kept) else { return m }
            var m = m; m.defaultEffort = kept; return m
        }
        UserDefaults.standard.set(models.map { m in
            var d = ["value": m.value, "name": m.name, "detail": m.detail, "efforts": m.efforts.joined(separator: ","),
                     "isDefault": m.isDefault ? "1" : "0"]
            if let e = m.defaultEffort { d["defaultEffort"] = e }
            if let r = m.resolved { d["resolved"] = r }
            return d
        }, forKey: key(provider))
        return models
    }

    /// A model's default level, learned from what's in force when none was
    /// chosen: for it and the models that are the same one under another
    /// name (Claude's "Default" is Opus). Saved; the list returned.
    static func learnDefaultEffort(_ effort: String, for model: AgentInfo.Model, provider: String,
                                   in list: [AgentInfo.Model]) -> [AgentInfo.Model] {
        let same = { (m: AgentInfo.Model) in m.value == model.value || (model.resolved != nil && m.resolved == model.resolved) }
        let updated = list.map { m -> AgentInfo.Model in
            guard same(m), m.defaultEffort == nil, m.efforts.contains(effort) else { return m }
            var m = m; m.defaultEffort = effort; return m
        }
        return remember(updated, for: provider)
    }
}
