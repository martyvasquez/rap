import Foundation
import RapSessionContract

/// What a trusted device may answer to a permission request: a pick from a list, nothing
/// typed. Each answer is the choice as the device sees it and what Rap does when it's picked.
///
/// A device gets the agent's own choices, the "don't ask again" ones included, whichever
/// agent it is (Marty's decision, 2026-12-22): left out only when the agent doesn't offer
/// them. Codex and the ACP agents send their choices with every request, and those are
/// offered as they are. Claude Code sends none (its cards build theirs: RequestCard.swift),
/// so Rap offers a device the part of each card that is a plain pick:
///
/// - a permission: Allow once; the card's "Always allow", when Claude Code suggests a rule,
///   worded as the card words it with what and where on the one line ("Always allow git push
///   in rap", "… this session", "… everywhere", or "Allow all edits this session"), and
///   answered as the card answers it, by allowing with the suggested rules; or Deny (which
///   stops the turn, as esc does on the card). The card's "Deny and tell Claude what to do
///   instead" takes typed text, so it isn't one.
/// - a plan: the card's three ways to start, or keep planning.
/// - one question with one answer: its options, or skip.
/// - several questions, or one that takes several answers: nothing. The device is told to
///   answer on the Mac (`WirePermission.choices` is empty).
///
/// A notification's quick Approve and Deny (`quick`) go by what a choice means, never by its
/// place in the list: Grok lists "Yes, and don't ask again" first and "Yes, proceed" second.
struct RemoteAnswer {
    var choice: WireChoice
    var decision: PermissionDecision
    /// The mode the conversation is in afterwards (approving a plan sets one).
    var mode: String?

    /// Which of a request's answers a notification's quick Approve and Deny give, as places
    /// in `answers`; nil: that button answers nothing, and the device says to open the app.
    ///
    /// - Approve: the one answer that allows this once. None when there are several (a plan's
    ///   ways to start) or none. Never one that allows from now on.
    /// - Deny: the answer that refuses this once and lets the agent go on, else the one that
    ///   refuses and stops the turn. None when there are several of those. Never one that
    ///   refuses from now on (Grok's "No, and don't ask again for this command").
    /// - A question has neither: an option isn't an approval, and "Skip" refuses nothing.
    static func quick(_ answers: [RemoteAnswer], to p: PermissionRequest) -> (approve: Int?, deny: Int?) {
        func only(_ kind: WireChoice.Kind) -> Int? {
            let places = answers.indices.filter { answers[$0].choice.kind == kind }
            return places.count == 1 ? places[0] : nil
        }
        if p.choices.isEmpty, p.toolName == "AskUserQuestion" { return (nil, nil) }
        let refusesOnce = answers.contains { $0.choice.kind == .rejectOnce }
        return (only(.allowOnce), refusesOnce ? only(.rejectOnce) : only(.rejectAndStop))
    }

    /// `projectName` is the project as the card names it ("Always allow … in rap").
    static func answers(to p: PermissionRequest, autoModeOffered: Bool, projectName: String) -> [RemoteAnswer] {
        if !p.choices.isEmpty {
            return p.choices.map { c in
                let kind: WireChoice.Kind = switch c.kind {
                case .allowOnce: .allowOnce
                case .allowAlways: .allowAlways
                case .rejectOnce: .rejectOnce
                case .rejectAlways: .rejectAlways
                case .rejectAndStop: .rejectAndStop
                case .other: .other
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
            var list = [RemoteAnswer(choice: WireChoice(id: "allow", label: "Allow once", kind: .allowOnce), decision: .allow())]
            if let always = p.alwaysAllow(projectName: projectName) {
                list.append(RemoteAnswer(choice: WireChoice(id: "always", label: always.label, kind: .allowAlways),
                                         decision: .allow(updatedPermissions: p.suggestions)))
            }
            list.append(RemoteAnswer(choice: WireChoice(id: "deny", label: "Deny", kind: .rejectAndStop),
                                     decision: .deny(message: "The user rejected this.", interrupt: true)))
            return list
        }
    }
}

extension PermissionRequest {
    /// The request as a device sees it. `cwd` shortens paths in the summary.
    func wire(cwd: String, autoModeOffered: Bool, projectName: String) -> WirePermission {
        WirePermission(id: id, toolName: toolName, kind: kind.wire, title: title, summary: summary ?? claudeSummary(cwd: cwd),
                       diff: diff, reason: decisionReason, input: input.isEmpty ? nil : JSONValue(any: input),
                       choices: RemoteAnswer.answers(to: self, autoModeOffered: autoModeOffered, projectName: projectName).map(\.choice))
    }

    /// Claude Code's requests have no summary of their own: the command, or the tool's main argument.
    private func claudeSummary(cwd: String) -> String? {
        guard choices.isEmpty, !toolName.isEmpty else { return nil }
        if toolName == "Bash", let command = input["command"] as? String { return command }
        let arg = ToolInfo.argument(toolName, input, cwd: cwd)
        return arg.isEmpty ? nil : arg
    }
}
