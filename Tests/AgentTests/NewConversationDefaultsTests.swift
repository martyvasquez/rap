import Foundation
import Testing

/// What a new conversation starts with (NewConversationDefaults).
@MainActor
@Suite struct NewConversationDefaultsTests {
    typealias C = NewConversationDefaults.Choice
    let codexModels = [AgentInfo.Model(value: "gpt-6.3-astra", name: "GPT-6.3-Astra", detail: "", efforts: ["low", "ultra"]),
                       AgentInfo.Model(value: "gpt-6-luna", name: "GPT-6-Luna", detail: "", efforts: ["low", "medium"])]

    func choose(_ start: NewConversationDefaults.Start, last: C? = nil, pinned: C? = nil,
                usable: @escaping (Provider) -> Bool = { _ in true }) -> (String, String?, String?) {
        let (p, m, e) = NewConversationDefaults.choice(start: start, last: last, pinned: pinned, defaultProvider: Providers.claude,
                                                       usable: usable, models: { $0 == "codex" ? codexModels : [] })
        return (p.id, m, e)
    }

    @Test func eachAgentsOwnDefault() {
        #expect(choose(.agentDefault, last: C(providerID: "codex", model: "gpt-6-luna", effort: "low")) == ("claude", nil, nil))
    }

    @Test func theLastOneChosen() {
        #expect(choose(.last, last: C(providerID: "codex", model: "gpt-6-luna", effort: "medium")) == ("codex", "gpt-6-luna", "medium"))
        #expect(choose(.last) == ("claude", nil, nil))   // none chosen yet
    }

    @Test func aPinnedOne() {
        #expect(choose(.pinned, pinned: C(providerID: "codex", model: "gpt-6.3-astra", effort: "ultra")) == ("codex", "gpt-6.3-astra", "ultra"))
    }

    @Test func aModelThatsGoneFallsBackToTheAgentsDefault() {
        #expect(choose(.pinned, pinned: C(providerID: "codex", model: "gpt-5-retired", effort: "low")) == ("codex", nil, nil))
    }

    @Test func aLevelTheModelDoesntTakeIsLeftToItsDefault() {
        #expect(choose(.pinned, pinned: C(providerID: "codex", model: "gpt-6-luna", effort: "ultra")) == ("codex", "gpt-6-luna", nil))
    }

    @Test func anAgentTurnedOffFallsBackToTheDefaultAgent() {
        #expect(choose(.pinned, pinned: C(providerID: "codex", model: "gpt-6-luna", effort: nil),
                       usable: { $0.id != "codex" }) == ("claude", nil, nil))
    }

    @Test func modelsNotKnownYetAreTakenAsOffered() {
        // Claude's list isn't cached here: the pinned model is kept.
        #expect(choose(.pinned, pinned: C(providerID: "claude", model: "opus", effort: "high")) == ("claude", "opus", "high"))
    }
}
