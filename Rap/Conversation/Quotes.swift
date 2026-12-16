import Foundation

/// A passage of the transcript quoted in the next message, with the user's
/// comment on it. Several can be gathered before sending, each with its own
/// comment, like comments on a review. (From Toasty's ClaudeQuotes.swift.)
struct Quote: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var note = ""
    /// The transcript item it was taken from (to bring it back into view).
    var source: String?
}

extension Conversation {
    /// Quote passages selected in the transcript (one per selected range).
    /// The same passage twice is quoted once. The last one's card opens,
    /// with its comment taking the keyboard: select, Return, comment, next.
    func addQuotes(_ texts: [String], source: String?) {
        let fresh = texts.map(QuoteFormat.clean).filter { t in !t.isEmpty && !quotes.contains { $0.text == t } }
        guard !fresh.isEmpty else { return }
        let added = fresh.map { Quote(text: $0, source: source) }
        quotes += added
        quoteToComment = added.last?.id
    }

    /// Brings a quoted passage's message into view: the item it was quoted
    /// from when known, else the latest reply (before `before`) holding it.
    func revealQuote(_ text: String, source: String? = nil, before: String? = nil) {
        if let source, items.contains(where: { $0.id == source }) {
            revealItemID = source
            return
        }
        let needle = QuoteFormat.searchKey(text)
        guard !needle.isEmpty else { return }
        var pool = items[...]
        if let before, let i = items.firstIndex(where: { $0.id == before }) { pool = items[..<i] }
        if let found = pool.last(where: { $0.kind != .user && $0.kind != .tool && QuoteFormat.searchKey($0.text).contains(needle) }) {
            revealItemID = found.id
        }
    }
}

/// How quotes are written into the prompt Claude receives, and read back for
/// showing a sent message (also when resumed from Claude Code's transcript):
/// Markdown quotes ahead of the typed text, each followed by its comment.
///
///     > the quoted passage
///     > its second line
///     The comment on it.
///
///     > another passage
///
///     What the user typed.
nonisolated enum QuoteFormat {
    static func prompt(_ quotes: [Quote], typed: String) -> String {
        let blocks = quotes.map { q in
            let lines = q.text.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
            let note = commentLines(q.note)
            return (lines + (note.isEmpty ? [] : [note])).joined(separator: "\n")
        }
        return (blocks + (typed.isEmpty ? [] : [typed])).joined(separator: "\n\n")
    }

    /// A sent prompt split into its leading quotes (with their comments) and
    /// the rest of the text.
    static func split(_ raw: String) -> (quotes: [(text: String, note: String)], text: String) {
        let lines = raw.components(separatedBy: "\n")
        var quotes: [(text: String, note: String)] = []
        var i = 0
        while i < lines.count, lines[i].hasPrefix(">") {
            var quoted: [String] = []
            while i < lines.count, lines[i].hasPrefix(">") {
                var l = lines[i].dropFirst()
                if l.hasPrefix(" ") { l = l.dropFirst() }
                quoted.append(String(l))
                i += 1
            }
            var note: [String] = []
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, !lines[i].hasPrefix(">") {
                note.append(lines[i])
                i += 1
            }
            while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).isEmpty { i += 1 }
            quotes.append((quoted.joined(separator: "\n"), note.joined(separator: "\n")))
        }
        guard !quotes.isEmpty else { return ([], raw) }
        let rest = lines[min(i, lines.count)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (quotes, rest)
    }

    /// Selected text as it reads: ordinary line breaks, no runs of blank
    /// lines or edge whitespace.
    static func clean(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\t", with: " ")
        while t.contains("\n\n\n") { t = t.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A comment as sent: its own line breaks, but no blank lines (a blank
    /// line ends the comment when the message is read back).
    static func commentLines(_ s: String) -> String {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Letters and digits only, lowercased, so a passage as shown matches the
    /// Markdown it came from (bold marks, bullets, links). Its first 60.
    static func searchKey(_ s: String, limit: Int = 60) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(limit).map(Character.init))
    }
}
