import Foundation
import RapSessionContract

/// What a trusted device may answer to a permission request: a pick from a list, nothing
/// typed. Each answer is the choice as the device sees it and what Rap does when it's picked.
///
/// Codex and the ACP agents send their own choices with every request, and those are offered
/// as they are. Claude Code sends none (its cards build theirs: RequestCard.swift), so Rap
/// offers a device the part of each card that is a plain pick:
///
/// - a permission: Allow once, or Deny (which stops the turn, as esc does on the card).
///   "Always allow" isn't offered: it writes a rule, sometimes for every project, and the
///   card's wording for that isn't something to approve from a list on a phone.
/// - a plan: the card's three ways to start, or keep planning.
/// - one question with one answer: its options, or skip.
/// - several questions, or one that takes several answers: nothing. The device is told to
///   answer on the Mac (`WirePermission.choices` is empty).
struct RemoteAnswer {
    var choice: WireChoice
    var decision: PermissionDecision
    /// The mode the conversation is in afterwards (approving a plan sets one).
    var mode: String?

    static func answers(to p: PermissionRequest, autoModeOffered: Bool) -> [RemoteAnswer] {
        if !p.choices.isEmpty {
            return p.choices.map { c in
                let kind: WireChoice.Kind = switch c.kind {
                case .allowOnce: .allowOnce
                case .allowAlways: .allowAlways
                case .rejectOnce: .rejectOnce
                case .rejectAndStop: .rejectAndStop
                }
                return RemoteAnswer(choice: WireChoice(id: c.id, label: c.label, kind: kind), decision: .choice(c.id))
            }
        }
        switch p.toolName {
        case "AskUserQuestion":
            let questions = p.input["questions"] as? [JSONObject] ?? []
            guard questions.count == 1, questions[0]["multiSelect"] as? Bool != true,
                  let question = questions[0]["question"] as? String else { return [] }
            let labels = (questions[0]["options"] as? [JSONObject] ?? []).compactMap { $0["label"] as? String }
            guard !labels.isEmpty else { return [] }
            var list = labels.enumerated().map { i, label in
                var input = p.input
                input["answers"] = [question: label]
                return RemoteAnswer(choice: WireChoice(id: "option-\(i)", label: label, kind: .allowOnce),
                                    decision: .allow(updatedInput: input))
            }
            list.append(RemoteAnswer(choice: WireChoice(id: "skip", label: "Skip", kind: .rejectAndStop),
                                     decision: .deny(message: "The user declined to answer.", interrupt: true)))
            return list
        case "ExitPlanMode":
            func approve(_ id: String, _ label: String) -> RemoteAnswer {
                RemoteAnswer(choice: WireChoice(id: "plan-\(id)", label: label, kind: .allowOnce),
                             decision: .allow(updatedPermissions: [["type": "setMode", "mode": id, "destination": "session"]]),
                             mode: id)
            }
            var list = [approve("acceptEdits", "Yes, and accept edits")]
            if autoModeOffered { list.append(approve("auto", "Yes, in auto mode")) }
            list.append(approve("default", "Yes, and approve each edit"))
            list.append(RemoteAnswer(choice: WireChoice(id: "keep-planning", label: "No, keep planning", kind: .rejectAndStop),
                                     decision: .deny(message: "The user wants to keep planning.", interrupt: true)))
            return list
        default:
            return [
                RemoteAnswer(choice: WireChoice(id: "allow", label: "Allow once", kind: .allowOnce), decision: .allow()),
                RemoteAnswer(choice: WireChoice(id: "deny", label: "Deny", kind: .rejectAndStop),
                             decision: .deny(message: "The user rejected this.", interrupt: true)),
            ]
        }
    }
}

extension PermissionRequest {
    /// The request as a device sees it. `cwd` shortens paths in the summary.
    func wire(cwd: String, autoModeOffered: Bool) -> WirePermission {
        WirePermission(id: id, toolName: toolName, kind: kind.wire, title: title, summary: summary ?? claudeSummary(cwd: cwd),
                       diff: diff, reason: decisionReason, input: input.isEmpty ? nil : JSONValue(any: input),
                       choices: RemoteAnswer.answers(to: self, autoModeOffered: autoModeOffered).map(\.choice))
    }

    /// Claude Code's requests have no summary of their own: the command, or the tool's main argument.
    private func claudeSummary(cwd: String) -> String? {
        guard choices.isEmpty, !toolName.isEmpty else { return nil }
        if toolName == "Bash", let command = input["command"] as? String { return command }
        let arg = ToolInfo.argument(toolName, input, cwd: cwd)
        return arg.isEmpty ? nil : arg
    }
}
