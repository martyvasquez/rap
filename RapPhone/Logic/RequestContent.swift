import Foundation
import RapSessionContract

/// What a request card says on the phone, from the request as it crossed the link: worded as
/// the Mac's card is (Rap/ConversationView/RequestCard.swift). No screen, so it's tested.
struct RequestContent: Equatable {
    /// One line of a change: taken away, or added.
    struct DiffLine: Equatable {
        var text: String
        var added: Bool
    }

    enum Body: Equatable {
        /// A shell command.
        case command(String)
        /// A file and what would change in it, or (a new file) how it starts.
        case file(path: String, diff: [DiffLine], preview: String?)
        /// The agent's plan, as Markdown.
        case plan(String)
        /// What the agent asks.
        case question(String)
        case text(String)
        case none
    }

    var title: String
    /// The tool's name, shown beside the title when it adds something.
    var tool: String?
    var body: Body
    /// The provider's own description of what it's doing, and why it has to ask.
    var detail: String?
    var reason: String?
    /// False: it needs more than one pick from a list (several questions, typed text), and can
    /// only be answered on the Mac.
    var answerable: Bool

    /// The choice drawn as the usual one: the one-time approval, as on the Mac's card. Never
    /// one that lasts ("don't ask again"), wherever the agent lists it; nil when there's
    /// no one-time approval to light.
    static func usual(_ choices: [WireChoice]) -> Int? { choices.firstIndex { $0.kind == .allowOnce } }

    init(_ p: WirePermission, cwd: String, agent: String) {
        let input = p.input?.any as? JSONObject ?? [:]
        answerable = !p.choices.isEmpty
        reason = p.reason.flatMap { $0.isEmpty ? nil : $0 }
        tool = nil
        detail = nil
        switch p.toolName {
        case "AskUserQuestion":
            let questions = input["questions"] as? [JSONObject] ?? []
            title = questions.count > 1 ? "\(agent) has \(questions.count) questions" : "\(agent) has a question"
            body = .question(questions.compactMap { $0["question"] as? String }.joined(separator: "\n\n"))
        case "ExitPlanMode":
            title = "Ready to code? Here is \(agent)’s plan"
            body = .plan(input["plan"] as? String ?? "")
        default:
            let argument = ToolInfo.argument(p.toolName, input, cwd: cwd)
            if let t = p.title, !t.isEmpty {
                title = t
            } else {
                switch p.toolName {
                case "": title = "Allow this?"
                case "Bash": title = "Run this command?"
                case "Write": title = "Create this file?"
                case "Edit", "MultiEdit", "NotebookEdit": title = "Make this edit?"
                case "WebFetch": title = "Fetch this page?"
                default: title = "Allow \(ToolInfo.displayName(p.toolName))?"
                }
            }
            if !p.toolName.isEmpty { tool = ToolInfo.displayName(p.toolName) }
            if let diff = p.diff, !diff.isEmpty {
                // A provider's own diff (unified): its changed lines.
                let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { ($0.hasPrefix("+") || $0.hasPrefix("-")) && !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
                    .prefix(20).map { DiffLine(text: String($0), added: $0.hasPrefix("+")) }
                body = .file(path: argument.isEmpty ? (p.summary ?? "") : argument, diff: Array(lines), preview: nil)
            } else {
                switch p.toolName {
                case "Bash":
                    body = .command(input["command"] as? String ?? p.summary ?? "")
                case "Edit", "MultiEdit":
                    func lines(_ key: String, _ mark: String, added: Bool) -> [DiffLine] {
                        (input[key] as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).prefix(10)
                            .map { DiffLine(text: mark + $0, added: added) }
                    }
                    body = .file(path: argument, diff: lines("old_string", "- ", added: false) + lines("new_string", "+ ", added: true), preview: nil)
                case "Write":
                    body = .file(path: argument, diff: [], preview: ToolInfo.resultPreview(input["content"] as? String ?? "", lines: 12))
                default:
                    let words = argument.isEmpty ? (p.summary ?? "") : argument
                    body = words.isEmpty ? .none : .text(words)
                }
            }
            // (Claude Code may repeat the path or command as the description.)
            if let d = input["description"] as? String, !d.isEmpty, d != argument,
               d != input["file_path"] as? String, d != input["command"] as? String {
                detail = d
            }
        }
    }
}
