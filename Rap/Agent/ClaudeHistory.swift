import Foundation

/// A saved session's history, as updates (each entry's, with its time), and
/// its saved name. A provider reads its own store (`Provider.history`).
struct AgentHistory {
    var title: String?
    var entries: [(updates: [AgentUpdate], date: Date?)] = []
}

/// Reading a saved Claude Code session, so a resumed conversation shows its
/// history. Claude Code keeps it in `~/.claude/projects/<project>/<session>.jsonl`;
/// entries have the same shape as its stream messages, so the same
/// translator reads them. Kept in one place, since Claude Code may move to
/// another store (PLAN.md ▸ Open questions).
enum ClaudeHistory {
    /// `upTo`: stop after this entry (a fork's history, cut where it forks).
    static func read(_ id: String, upTo: String? = nil) -> AgentHistory? {
        guard let url = transcriptURL(for: id), let data = try? Data(contentsOf: url) else { return nil }
        var lines = Self.lines(data)
        if let upTo, let cut = lines.firstIndex(where: { $0.range(of: Data("\"uuid\":\"\(upTo)\"".utf8)) != nil }) {
            lines = Array(lines[...cut])
        }
        // The newest custom title (/rename), else Claude Code's own.
        var history = AgentHistory(title: savedTitle(lines))
        let translator = ClaudeTranslator(live: false)
        // Only the tail: long sessions take a while to lay out.
        for line in lines.suffix(1500) {
            guard let entry = try? JSONSerialization.jsonObject(with: line) as? JSONObject else { continue }
            if entry["isSidechain"] as? Bool == true || entry["isCompactSummary"] as? Bool == true { continue }
            if entry["isMeta"] as? Bool == true { continue }
            // Renames (/rename) name the tab; they aren't part of the conversation.
            if line.range(of: Data("<command-name>/rename</command-name>".utf8)) != nil
                || line.range(of: Data("Session renamed to:".utf8)) != nil { continue }
            let date = (entry["timestamp"] as? String).flatMap { isoDate.date(from: $0) }
            switch entry["type"] as? String {
            case "user", "assistant":
                history.entries.append((translator.translate(entry), date))
            case "system":
                switch entry["subtype"] as? String {
                case "compact_boundary":
                    history.entries.append(([.notice("Conversation compacted")], date))
                case "local_command":
                    // A slash command's output, as the CLI shows it.
                    let text = (entry["content"] as? String ?? "")
                        .replacingOccurrences(of: #"</?local-command-std(out|err)>"#, with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { history.entries.append(([.reply(text: text, block: nil, entry: nil)], date)) }
                default:
                    break
                }
            default:
                break
            }
        }
        return history
    }

    nonisolated static func transcriptURL(for id: String) -> URL? {
        let fm = FileManager.default
        let config = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        let projects = config.appendingPathComponent("projects")
        guard let dirs = try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return nil }
        return dirs.map { $0.appendingPathComponent("\(id).jsonl") }.first { fm.fileExists(atPath: $0.path) }
    }

    /// A transcript's non-empty lines. `memchr`, not `Data.split`: much
    /// faster on a large transcript, and this runs for each restored tab.
    nonisolated static func lines(_ data: Data) -> [Data.SubSequence] {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Data.SubSequence] in
            guard let base = bytes.baseAddress else { return [] }
            var lines: [Data.SubSequence] = []
            var i = 0
            while i < bytes.count {
                let end = memchr(base + i, 0x0A, bytes.count - i).map { base.distance(to: $0) } ?? bytes.count
                if end > i { lines.append(data[(data.startIndex + i)..<(data.startIndex + end)]) }
                i = end + 1
            }
            return lines
        }
    }

    /// The session's name as saved: the last custom title, else the last AI title.
    nonisolated static func savedTitle(_ lines: [Data.SubSequence]) -> String? {
        var custom: String?, ai: String?
        for line in lines.reversed() {
            let c = custom == nil && line.range(of: Data(#""customTitle""#.utf8)) != nil
            let a = ai == nil && line.range(of: Data(#""aiTitle""#.utf8)) != nil
            guard c || a, let entry = try? JSONSerialization.jsonObject(with: line) as? JSONObject else { continue }
            if c, let t = entry["customTitle"] as? String, !t.isEmpty { custom = t }
            if a, let t = entry["aiTitle"] as? String, !t.isEmpty { ai = t }
            if custom != nil && ai != nil { break }
        }
        return custom ?? ai
    }

    static let isoDate: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
