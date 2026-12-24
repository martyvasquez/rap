import Foundation

/// A transcript's rows as both apps draw them: consecutive tool calls (and the thinking
/// between them) are one step line.
enum TranscriptRow: Identifiable {
    case item(ConversationItem)
    case steps([ConversationItem])

    var id: String {
        switch self {
        case .item(let i): i.id
        case .steps(let items): "steps-" + (items.first?.id ?? "")
        }
    }

    static func rows(_ items: [ConversationItem]) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        var steps: [ConversationItem] = []
        func flush() { if !steps.isEmpty { rows.append(.steps(steps)); steps = [] } }
        for item in items {
            switch item.kind {
            case .tool: steps.append(item)
            case .thinking: if steps.isEmpty { rows.append(.item(item)) } else { steps.append(item) }
            default: flush(); rows.append(.item(item))
            }
        }
        flush()
        return rows
    }

    /// The last `count` rows, and whether there are earlier ones, without making a row of
    /// every item: for a screen that draws only the end of a long transcript. The same rows
    /// as the end of `rows(_:)`.
    static func last(_ count: Int, of items: [ConversationItem]) -> (rows: [TranscriptRow], earlier: Bool) {
        // A row holds at least one item, so `count` rows are within the last few times that
        // many items; more are taken until there are enough. Two rows to spare: where the
        // items are cut, the first run of steps may be only its end, or its thought apart.
        var taken = max(count, 1) * 4
        while true {
            let whole = taken >= items.count
            let rows = rows(whole ? items : Array(items.suffix(taken)))
            if whole { return (Array(rows.suffix(count)), rows.count > count) }
            if rows.count >= count + 2 { return (Array(rows.suffix(count)), true) }
            taken *= 2
        }
    }
}

/// The transcript's own words, the same on the Mac and the phone.
enum TranscriptWording {
    /// A run of tool calls on one line: the first, and how many more.
    static func stepSummary(_ tools: [ConversationItem], cwd: String) -> String {
        let lines = tools.map { ToolInfo.line($0.toolName, $0.input, cwd: cwd) }
        guard let first = lines.first else { return "Thinking" }
        if lines.count == 1 { return first }
        return first + ", " + (lines.count == 2 ? lines[1] : "+\(lines.count - 1) more")
    }

    /// What follows the summary, greyer: waiting, how many steps, whether any failed.
    static func stepDetail(_ tools: [ConversationItem], waiting: Bool) -> String {
        if waiting { return " · waiting for you" }
        var parts: [String] = []
        if tools.count > 1 { parts.append("\(tools.count) steps") }
        if tools.contains(where: \.resultIsError) { parts.append(tools.count > 1 ? "some failed" : "failed") }
        return parts.isEmpty ? "" : " · " + parts.joined(separator: " · ")
    }

    /// Under a turn's last reply: when it finished and how long it took ("2 minutes ago · 2m 14s").
    static func turnTime(_ item: ConversationItem, now: Date = Date()) -> String? {
        var parts: [String] = []
        if let d = item.finishedAt ?? item.date {
            parts.append(now.timeIntervalSince(d) < 60 ? "just now" : relative.localizedString(for: d, relativeTo: now))
        }
        if let s = item.turnDuration { parts.append(s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    /// What the agent is doing, for the working line.
    static func working(_ step: TurnActivity.Step) -> String {
        switch step {
        case .thinking: "Thinking…"
        case .writing: "Writing…"
        case .working: "Working…"
        }
    }

    static func tokens(_ t: Int) -> String {
        t < 1000 ? "\(t) tokens" : String(format: "%.1fk tokens", Double(t) / 1000)
    }
}
