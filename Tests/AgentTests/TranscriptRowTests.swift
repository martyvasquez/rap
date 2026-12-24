import Combine
import Foundation
import Testing

/// The rows a transcript is drawn as (Rap/Transcript/TranscriptRows.swift), and that the
/// transcript's items change in place and say so (Rap/Transcript/Transcript.swift).
@MainActor
@Suite struct TranscriptRowTests {
    /// Turns of every shape: a prompt, sometimes a thought before the steps and one among
    /// them, a run of steps of varying length, a reply, sometimes a notice.
    private func items(turns: Int) -> [ConversationItem] {
        var out: [ConversationItem] = []
        for t in 0..<turns {
            out.append(ConversationItem(kind: .user, text: "prompt \(t)"))
            if t % 3 == 0 { out.append(ConversationItem(kind: .thinking, text: "thought")) }
            for s in 0..<(t % 7) {
                out.append(ConversationItem(kind: .tool, text: "step \(s)"))
                if s == 2 { out.append(ConversationItem(kind: .thinking, text: "thought among steps")) }
            }
            out.append(ConversationItem(kind: .assistant, text: "reply \(t)"))
            if t % 5 == 0 { out.append(ConversationItem(kind: .notice, text: "notice")) }
        }
        return out
    }

    @Test func theLastRowsAreTheEndOfAllTheRowsWhereverTheItemsAreCut() {
        let items = items(turns: 60)
        let all = TranscriptRow.rows(items)
        for count in [1, 2, 3, 7, 20, 53, all.count - 1, all.count, all.count + 5] {
            // Every length of transcript the count could meet, so every place to cut.
            for length in stride(from: 0, through: items.count, by: 3) {
                let some = Array(items.prefix(length))
                let whole = TranscriptRow.rows(some)
                let last = TranscriptRow.last(count, of: some)
                #expect(last.rows.map(\.id) == whole.suffix(count).map(\.id), "count \(count), \(length) items")
                #expect(last.earlier == (whole.count > count), "count \(count), \(length) items")
                // A run of steps is whole: the same steps in it, not only the same first.
                let steps: (TranscriptRow) -> Int = { if case .steps(let s) = $0 { s.count } else { 0 } }
                #expect(last.rows.map(steps) == whole.suffix(count).map(steps), "count \(count), \(length) items")
            }
        }
    }

    @Test func theTranscriptsItemsChangeInPlaceAndSaySoFirst() {
        let t = Transcript()
        var said = 0
        var heldWhenSaid: [Int] = []
        let watching = t.objectWillChange.sink {
            said += 1
            heldWhenSaid.append(t.items.count)
        }
        t.items.append(ConversationItem(kind: .user, text: "a"))
        t.items.append(ConversationItem(kind: .assistant, text: "b"))
        t.items = t.items + [ConversationItem(kind: .user, text: "c")]
        t.items.removeAll { $0.text == "a" }
        #expect(t.items.map(\.text) == ["b", "c"])
        // Told before each change, as a published property tells.
        #expect(said == 4 && heldWhenSaid == [0, 1, 2, 3])
        watching.cancel()

        // A conversation's items are its transcript's, changed through it.
        let c = Conversation(cwd: "/tmp/rows", makeSession: { _, _ in fatalError() })
        var told = 0
        let hearing = c.objectWillChange.sink { told += 1 }
        c.items.append(ConversationItem(kind: .user, text: "q"))
        #expect(c.transcript.items.map(\.text) == ["q"] && told >= 1)
        hearing.cancel()
    }

    @Test func aLongTranscriptIsBuiltInTimeThatDoesntGrowWithItsLength() {
        // 40,000 appends. Copying the array on each, as a published property does, took
        // about 4 s on this Mac (measured 2026-12-23); in place, about a quarter of a second.
        let t = Transcript()
        let start = ContinuousClock.now
        for i in 0..<40_000 { t.items.append(ConversationItem(kind: .notice, text: "\(i)")) }
        #expect(t.items.count == 40_000)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
