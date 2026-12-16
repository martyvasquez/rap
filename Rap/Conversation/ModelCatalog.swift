import Foundation

/// Claude Code's model list as it last said, kept between launches, so a
/// restored conversation's model menu is filled before its agent starts. (A
/// restored one starts on its first prompt: starting runs the user's
/// SessionStart hooks and MCP servers, which reopening Rap shouldn't do for
/// every tab. A new conversation starts at once.)
enum ModelCatalog {
    private static let key = "RapModels"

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
