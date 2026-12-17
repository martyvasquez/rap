import Foundation

/// What a new conversation starts with (Settings ▸ Agents ▸ "New
/// conversations start with"): the last agent, model and reasoning chosen
/// in the picker; each agent's own default; or one pinned in Settings. A
/// pinned or remembered model that's gone (retired, or its agent turned
/// off) falls back to the agent's own default (or the default agent).
enum NewConversationDefaults {
    enum Start: String, CaseIterable { case last, agentDefault, pinned }

    struct Choice: Equatable {
        var providerID: String
        var model: String?
        var effort: String?
    }

    private static let d = UserDefaults.standard

    static var start: Start {
        get { d.string(forKey: "NewConversation.start").flatMap(Start.init) ?? .agentDefault }
        set { d.set(newValue.rawValue, forKey: "NewConversation.start") }
    }

    static var pinned: Choice? {
        get { read("NewConversation.pinned") }
        set { write(newValue, "NewConversation.pinned") }
    }

    static var last: Choice? {
        get { read("NewConversation.last") }
        set { write(newValue, "NewConversation.last") }
    }

    /// The picker was used: remembered for "the last one chosen".
    static func remember(providerID: String, model: String?, effort: String?) {
        last = Choice(providerID: providerID, model: model, effort: effort)
    }

    /// What to start with. `defaultProvider`: the agent Settings starts new
    /// conversations with; `usable`: on and installed; `models`: an agent's
    /// known models (empty: not known yet, so any is taken as offered).
    static func choice(start: Start, last: Choice?, pinned: Choice?, defaultProvider: Provider,
                       usable: (Provider) -> Bool, models: (String) -> [AgentInfo.Model]) -> (Provider, String?, String?) {
        let wanted: Choice? = switch start {
        case .last: last
        case .pinned: pinned
        case .agentDefault: nil
        }
        guard let wanted, let p = Providers.provider(id: wanted.providerID), usable(p) else { return (defaultProvider, nil, nil) }
        let known = models(p.id)
        guard let model = wanted.model else { return (p, nil, wanted.effort) }
        guard known.isEmpty || known.contains(where: { $0.value == model }) else { return (p, nil, nil) }
        // A level the model doesn't take is left to the model's default.
        let efforts = known.first { $0.value == model }?.efforts ?? []
        let effort = wanted.effort.flatMap { efforts.isEmpty || efforts.contains($0) ? $0 : nil }
        return (p, model, effort)
    }

    private static func read(_ key: String) -> Choice? {
        guard let id = d.string(forKey: key + ".provider") else { return nil }
        return Choice(providerID: id, model: d.string(forKey: key + ".model"), effort: d.string(forKey: key + ".effort"))
    }

    private static func write(_ c: Choice?, _ key: String) {
        d.set(c?.providerID, forKey: key + ".provider")
        d.set(c?.model, forKey: key + ".model")
        d.set(c?.effort, forKey: key + ".effort")
    }
}
