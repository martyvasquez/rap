import Combine
import Foundation
#if os(macOS)
import AppKit
/// A prompt's image, as each platform holds one.
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// One item in a conversation's transcript. (From Toasty's ClaudeItem.)
final class ConversationItem: ObservableObject, Identifiable {
    enum Kind: Equatable {
        case user
        case assistant
        case thinking
        case tool
        case notice
        /// Claude Code's own warning (an informational message at level `warning`).
        case warning
        case error
    }

    let id: String
    let kind: Kind
    /// Markdown (assistant, thinking, notice) or plain text (user, error).
    @Published var text: String
    /// Images attached to a prompt.
    var images: [PlatformImage] = []
    /// When it was written (from the transcript, for a resumed session).
    var date: Date?
    /// The last reply of a turn: it shows the turn's time.
    @Published var endsTurn = false
    var finishedAt: Date?
    /// How long the turn took, when it ran in this app.
    var turnDuration: Int?
    /// The turn's whole response, for Copy.
    var turnText = ""

    /// The API message this came from, while it streams.
    var messageID: String?
    /// Claude Code's transcript entry for this reply: where "Fork from
    /// here" will cut (milestone 4).
    var entryUUID: String?
    /// False while text is still streaming in.
    @Published var finalized: Bool
    /// A prompt sent while Claude was working, not taken up yet.
    @Published var queued = false

    // Tool calls
    var toolName = ""
    /// What the tool does, for any provider (the views still read Claude's
    /// `toolName` and `input`).
    var toolKind: ToolKind = .other
    @Published var input: JSONObject = [:]
    @Published var result: String?
    @Published var resultIsError = false
    /// Claude Code's structured result (an Edit's patch, say).
    var toolUseResult: Any?
    @Published var elapsed: Double?
    /// Tool calls made by a subagent this tool started (Task / Agent).
    @Published var children: [ConversationItem] = []

    init(id: String = UUID().uuidString, kind: Kind, text: String = "", finalized: Bool = true) {
        self.id = id
        self.kind = kind
        self.text = text
        self.finalized = finalized
    }

    var startsTurn: Bool { kind == .user }

    /// Carried over from another agent's conversation (a handoff): shown
    /// greyed, above the line; not part of this agent's session.
    var carried = false

    /// A copy to carry over (only what's shown).
    func carriedCopy() -> ConversationItem {
        let c = ConversationItem(kind: kind, text: text)
        c.images = images
        c.toolName = toolName
        c.input = input
        c.result = result
        c.resultIsError = resultIsError
        c.toolKind = toolKind
        c.date = date
        c.carried = true
        return c
    }

    static func tool(id: String, name: String, input: JSONObject, finalized: Bool) -> ConversationItem {
        let item = ConversationItem(id: id, kind: .tool, finalized: finalized)
        item.toolName = name
        item.input = input
        return item
    }
}

/// The running turn's live numbers for the status line, like the CLI's
/// "✻ Thinking… (23s · ↓ 1.4k tokens)". Its own object, so a token update
/// redraws the status line, not the transcript. (From Toasty.)
final class TurnActivity: ObservableObject {
    enum Step: Equatable { case working, thinking, writing }

    @Published private(set) var step: Step = .working
    /// Output tokens this turn: the API's counts for finished messages, plus
    /// an estimate (characters / 4) for the one streaming now.
    @Published private(set) var outputTokens = 0

    private var finishedTokens = 0
    private var streamedChars = 0
    private var messageTokens: Int?

    func reset() {
        finishedTokens = 0
        streamedChars = 0
        messageTokens = nil
        step = .working
        publish()
    }

    func messageStarted() {
        finishedTokens += messageTokens ?? streamedChars / 4
        streamedChars = 0
        messageTokens = nil
        step = .working
        publish()
    }

    func blockStarted(_ type: String) {
        let s: Step = type == "thinking" ? .thinking : type == "text" ? .writing : .working
        if step != s { step = s }
    }

    func streamed(_ count: Int) {
        streamedChars += count
        let estimate = finishedTokens + (messageTokens ?? streamedChars / 4)
        if estimate - outputTokens >= 8 { outputTokens = estimate }
    }

    func messageUsage(_ tokens: Int) {
        messageTokens = tokens
        publish()
    }

    func messageStopped() {
        if step != .working { step = .working }
    }

    private func publish() {
        let total = finishedTokens + (messageTokens ?? streamedChars / 4)
        if total != outputTokens { outputTokens = total }
    }
}
