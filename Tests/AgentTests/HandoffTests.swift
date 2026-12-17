import Foundation
import Testing

/// Carrying a conversation over to another agent (P4, Handoff.swift).
@MainActor
@Suite struct HandoffTests {
    func items() -> [ConversationItem] {
        let tool = ConversationItem.tool(id: "t1", name: "Bash", input: ["command": "ls docs\nmore"], finalized: true)
        tool.result = "a.md"
        return [ConversationItem(kind: .user, text: "What's in docs?"), ConversationItem(kind: .thinking, text: "hmm"),
                tool, ConversationItem(kind: .assistant, text: "One file, a.md."),
                ConversationItem(kind: .notice, text: "Conversation compacted")]
    }

    @Test func theConversationGoesAsTextInsideTheMarker() {
        let h = Handoff(items: items(), source: "Claude Code (Opus 5.5)", sourceAgent: "Claude")
        #expect(h.context.hasPrefix(#"<rap-handoff from="Claude Code (Opus 5.5)">"#))
        #expect(h.context.contains("## You\nWhat's in docs?"))
        #expect(h.context.contains("(Claude used Bash: ls docs)"))
        #expect(h.context.contains("## Claude\nOne file, a.md."))
        #expect(!h.context.contains("hmm") && !h.context.contains("compacted"))
        #expect(h.context.hasSuffix("</rap-handoff>"))
    }

    @Test func aPromptReadBackSplitsIntoTheLineAndWhatWasTyped() {
        let h = Handoff(items: items(), source: "Claude Code (Opus 5.5)", sourceAgent: "Claude")
        let back = Handoff.split(h.prompt("Now add a README."))
        #expect(back?.source == "Claude Code (Opus 5.5)")
        #expect(back?.typed == "Now add a README.")
        #expect(Handoff.split("An ordinary prompt") == nil)
    }

    @Test func aLongConversationKeepsItsEnd() {
        let long = (0..<2000).map { ConversationItem(kind: .assistant, text: "reply \($0) " + String(repeating: "x", count: 60)) }
        let h = Handoff(items: long, source: "Codex", sourceAgent: "Codex")
        #expect(h.context.count < Handoff.limit + 1000)
        #expect(h.context.contains("reply 1999"))
        #expect(!h.context.contains("reply 0 "))
        #expect(h.context.contains("left out"))
    }

    @Test func theFirstPromptCarriesItAndShowsOnlyWhatWasTyped() async {
        let transport = ScriptedTransport()
        transport.answers = ["initialize": [:]]
        let h = Handoff(items: items(), source: "Claude Code (Opus 5.5)", sourceAgent: "Claude")
        let c = Conversation(cwd: NSTemporaryDirectory(), handoff: h, carried: items(),
                             makeSession: { _, _ in ClaudeCodeSession(transport: transport) })
        // The carried conversation, greyed, then the line.
        #expect(c.items.filter(\.carried).count == 5)
        #expect(c.items.last?.text == Handoff.notice("Claude Code (Opus 5.5)"))
        c.post("Now add a README.")
        await settle()
        let users = transport.written.filter { $0["type"] as? String == "user" }
        let sent = (users.first?["message"] as? JSONObject)?["content"] as? String ?? ""
        #expect(sent.hasPrefix("<rap-handoff") && sent.hasSuffix("Now add a README."))
        #expect(c.items.last?.text == "Now add a README.")
        // Only the first prompt carries it.
        c.post("And a licence.")
        await settle()
        let second = (transport.written.filter { $0["type"] as? String == "user" }.last?["message"] as? JSONObject)?["content"] as? String
        #expect(second == "And a licence.")
    }

    @Test func historyShowsTheLineNotTheCarriedText() {
        let c = Conversation(cwd: NSTemporaryDirectory(), makeSession: { _, _ in fatalError() })
        let h = Handoff(items: items(), source: "Codex (GPT-6.3-Astra)", sourceAgent: "Codex")
        c.apply(.userPrompt(text: h.prompt("Carry on."), images: []), live: false)
        #expect(c.items.map(\.text) == [Handoff.notice("Codex (GPT-6.3-Astra)"), "Carry on."])
    }
}
