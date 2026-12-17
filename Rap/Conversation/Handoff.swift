import Foundation

/// Carrying a conversation over to another agent (docs/PROVIDERS.md ▸ 2a,
/// P4). Agents can't take each other's sessions, so the conversation so far
/// goes as text, ahead of the first prompt in the new tab, wrapped in a
/// marker Rap knows: the new tab shows it as one line, live and when the
/// new agent's history is read back. Lossy by nature: tool calls are listed,
/// not replayed; files the first agent changed are on disk as it left them.
struct Handoff: Equatable {
    /// Where it came from: "Claude Code (Opus 5.5)".
    var source: String
    /// The text sent ahead of the first prompt.
    var context: String

    static let open = "<rap-handoff"
    static let close = "</rap-handoff>"
    /// Past this, the oldest turns are left out (and the text says so).
    static let limit = 60_000

    /// The conversation's `items` as text for `agent`, from `source`.
    init(items: [ConversationItem], source: String, sourceAgent: String) {
        self.source = source
        var parts: [String] = []
        for item in items {
            switch item.kind {
            case .user:
                let images = item.images.isEmpty ? "" : " [\(item.images.count) image\(item.images.count == 1 ? "" : "s") not carried over]"
                parts.append("## You\n\(item.text)\(images)")
            case .assistant:
                guard !item.text.isEmpty else { continue }
                parts.append("## \(sourceAgent)\n\(item.text)")
            case .tool:
                parts.append("(\(sourceAgent) used \(Self.describe(item)))")
            case .error:
                parts.append("(Error: \(item.text))")
            case .thinking, .notice, .warning:
                continue
            }
        }
        var body = parts.joined(separator: "\n\n")
        if body.count > Self.limit {
            body = "(The earliest part of the conversation is left out.)\n\n" + String(body.suffix(Self.limit))
        }
        context = """
        \(Self.open) from="\(source)">
        This conversation began with \(source) and continues here with you. \
        Below is what was said, carried over as text: tool calls are listed, not repeated, \
        and files changed earlier are on disk as they were left. Pick up from the end.

        \(body)
        \(Self.close)
        """
    }

    init(source: String, context: String) {
        self.source = source
        self.context = context
    }

    /// The first prompt as sent: the carried-over conversation, then what was typed.
    func prompt(_ typed: String) -> String { context + "\n\n" + typed }

    /// A prompt as read back (history): the source it came from and the
    /// prompt as typed, if it begins with a handoff.
    static func split(_ text: String) -> (source: String, typed: String)? {
        guard text.hasPrefix(open), let end = text.range(of: close) else { return nil }
        let head = text[..<end.lowerBound]
        let source = head.range(of: #"from="([^"]*)""#, options: .regularExpression).map {
            String(head[$0].dropFirst(6).dropLast())
        } ?? "another agent"
        let typed = text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (source, typed)
    }

    /// The divider line between what was carried over and what follows.
    static func notice(_ source: String) -> String {
        "Continued from \(source) · the earlier conversation was carried over as text"
    }

    /// A tool call in one line: its name and main argument.
    private static func describe(_ item: ConversationItem) -> String {
        let input = item.input
        let arg = ["command", "file_path", "path", "pattern", "url", "query", "description"]
            .lazy.compactMap { input[$0] as? String }.first
            .map { $0.split(separator: "\n").first.map(String.init) ?? $0 } ?? ""
        let short = arg.count > 160 ? String(arg.prefix(160)) + "…" : arg
        return short.isEmpty ? item.toolName : "\(item.toolName): \(short)"
    }
}
