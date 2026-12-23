import Foundation
import RapSessionContract
import Testing

/// What the phone's request card says (RapPhone/Logic/RequestContent.swift), from requests as
/// the Mac puts them on the wire (`PermissionRequest.wire`).
@MainActor
@Suite struct PhoneRequestTests {
    private func wire(_ tool: String, _ input: JSONObject, suggestions: [JSONObject] = []) -> WirePermission {
        PermissionRequest(id: "r", request: ["tool_name": tool, "input": input, "tool_use_id": "t", "permission_suggestions": suggestions])
            .wire(cwd: "/tmp/project", autoModeOffered: false, projectName: "project")
    }
    private func content(_ p: WirePermission) -> RequestContent { RequestContent(p, cwd: "/tmp/project", agent: "Claude") }

    @Test func theChoiceLitIsTheOneTimeApprovalWhereverItIsListed() {
        func c(_ kind: WireChoice.Kind) -> WireChoice { WireChoice(id: kind.rawValue, label: kind.rawValue, kind: kind) }
        // Claude Code's order, then Grok's, whose first is "don't ask again".
        #expect(RequestContent.usual([c(.allowOnce), c(.allowAlways), c(.rejectAndStop)]) == 0)
        #expect(RequestContent.usual([c(.allowAlways), c(.allowOnce), c(.rejectOnce), c(.rejectAlways)]) == 1)
        // Nothing lit sooner than a lasting choice.
        #expect(RequestContent.usual([c(.allowAlways), c(.rejectOnce)]) == nil)
        #expect(RequestContent.usual([]) == nil)
    }

    @Test func aCommandIsShownAsTheMacShowsIt() {
        let c = content(wire("Bash", ["command": "git push origin main", "description": "Push main"]))
        #expect(c.title == "Run this command?" && c.tool == "Bash")
        #expect(c.body == .command("git push origin main"))
        #expect(c.detail == "Push main" && c.answerable)
    }

    @Test func anEditShowsItsFileAndWhatChanges() {
        let c = content(wire("Edit", ["file_path": "/tmp/project/Sources/App.swift", "old_string": "let a = 1\nlet b = 2", "new_string": "let a = 3"]))
        #expect(c.title == "Make this edit?")
        #expect(c.body == .file(path: "Sources/App.swift", diff: [
            .init(text: "- let a = 1", added: false), .init(text: "- let b = 2", added: false), .init(text: "+ let a = 3", added: true),
        ], preview: nil))
    }

    @Test func aNewFileShowsHowItStarts() {
        let text = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let c = content(wire("Write", ["file_path": "/tmp/project/notes.txt", "content": text]))
        guard case .file(let path, let diff, let preview?) = c.body else { Issue.record("not a file"); return }
        #expect(c.title == "Create this file?" && path == "notes.txt" && diff.isEmpty)
        #expect(preview.hasPrefix("line 1\nline 2") && preview.hasSuffix("… 8 more lines"))
    }

    @Test func aPlanAndAQuestionAreTheAgentsOwnWords() {
        let plan = content(wire("ExitPlanMode", ["plan": "## Plan\n\n1. Do it"]))
        #expect(plan.title == "Ready to code? Here is Claude’s plan" && plan.body == .plan("## Plan\n\n1. Do it") && plan.answerable)

        let one = content(wire("AskUserQuestion", ["questions": [["question": "Rebase or merge?", "options": [["label": "Rebase"], ["label": "Merge"]]]]]))
        #expect(one.title == "Claude has a question" && one.body == .question("Rebase or merge?") && one.answerable)

        // Several questions can't be a pick from one list: answered on the Mac.
        let two = content(wire("AskUserQuestion", ["questions": [
            ["question": "Which remote?", "options": [["label": "origin"]]], ["question": "Which branch?", "options": [["label": "main"]]]]]))
        #expect(two.title == "Claude has 2 questions" && !two.answerable)
        #expect(two.body == .question("Which remote?\n\nWhich branch?"))
    }

    @Test func anotherAgentsRequestIsItsTitleSummaryAndDiff() {
        let p = WirePermission(id: "r", toolName: "", kind: .edit, title: "Edit App.swift", summary: "Sources/App.swift",
                               diff: "--- a/App.swift\n+++ b/App.swift\n@@ -1 +1 @@\n-let a = 1\n+let a = 3", reason: "Outside the sandbox",
                               choices: [WireChoice(id: "allow-once", label: "Yes, proceed", kind: .allowOnce)])
        let c = content(p)
        #expect(c.title == "Edit App.swift" && c.tool == nil && c.reason == "Outside the sandbox")
        #expect(c.body == .file(path: "Sources/App.swift", diff: [.init(text: "-let a = 1", added: false), .init(text: "+let a = 3", added: true)], preview: nil))
    }

    @Test func aToolWithNothingSpecialIsItsNameAndMainArgument() {
        let c = content(wire("WebFetch", ["url": "https://example.com/docs"]))
        #expect(c.title == "Fetch this page?" && c.body == .text("https://example.com/docs"))
        let m = content(wire("mcp__github__create_issue", ["title": "Flicker"]))
        #expect(m.title == "Allow github: create_issue?")
    }
}
