import Foundation

/// Claude Code's model list as it last said, kept between launches, so a
/// conversation's model menu is filled before its agent starts. (An agent
/// starts on the first prompt: starting one runs the user's SessionStart
/// hooks and MCP servers, which only looking at a tab shouldn't do.)
enum ModelCatalog {
    private static let key = "ClaudiaModels"

    static var models: [AgentInfo.Model] {
        (UserDefaults.standard.array(forKey: key) as? [[String: String]] ?? []).compactMap { m in
            guard let value = m["value"] else { return nil }
            return .init(value: value, name: m["name"] ?? value, detail: m["detail"] ?? "")
        }
    }

    static func remember(_ models: [AgentInfo.Model]) {
        guard !models.isEmpty else { return }
        UserDefaults.standard.set(models.map { ["value": $0.value, "name": $0.name, "detail": $0.detail] }, forKey: key)
    }
}
