#if DEBUG
import Foundation
import RapLinkCore
import RapLinkHost
import RapSessionContract

/// A Mac inside the app, for looking at the screens in the simulator with no Mac, iCloud or
/// network: the link's own host engine over memory (`LoopbackLink`) around made-up
/// conversations. Debug builds only, and only when launched with `-RapSampleMac YES`
/// (`-RapOpenFirst YES` as well opens the first conversation, for a screenshot).
///
/// The first conversation can be followed: a written transcript of every kind of item, then
/// a turn every so often that streams as an agent's does. The others only list.
enum SampleMac {
    static var wanted: Bool { UserDefaults.standard.bool(forKey: "RapSampleMac") }
    static var openFirst: Bool { wanted && UserDefaults.standard.bool(forKey: "RapOpenFirst") }
    /// `-RapSampleLost YES`: a few seconds in, the sample Mac is shown as one that can't be
    /// reached, to look at a conversation left on screen when that happens.
    /// `-RapSampleLong 20000`: the first conversation is a finished transcript of about that
    /// many events (the most a Mac keeps for a device), to time its replay and its drawing.
    static var long: Int { wanted ? UserDefaults.standard.integer(forKey: "RapSampleLong") : 0 }
    static var switches: Bool { wanted && UserDefaults.standard.bool(forKey: "RapSampleSwitch") }
    static var lost: Bool { wanted && UserDefaults.standard.bool(forKey: "RapSampleLost") }

    private static var link: LoopbackLink?

    static func start() async -> PhoneMac {
        let link = LoopbackLink(sessions: Sessions(), hostName: "Sample Mac")
        self.link = link
        // A sample that can't start is a programming mistake, in a Debug build.
        let client = try! await link.connect(deviceName: "Sample iPhone", contract: SessionContract.id)
        return PhoneMac(sample: "Sample Mac", connection: client)
    }

    @MainActor final class Sessions: SessionService {
        nonisolated let contracts = [SessionContract.id]
        nonisolated let changes: AsyncStream<Void>
        private let changed: AsyncStream<Void>.Continuation
        private let launch = UUID().uuidString
        private let first = "ses_sample1"
        private let cwd = "/Users/sample/Development/rap"
        private var log: EventLog?
        private var working = false
        private var started: Date?
        private var turns = 0
        private var asked = 0
        private var model = "opus"
        private var mode = "default"
        private var stop = false
        /// The request the sample's turn waits on, and how it was answered.
        private var waiting: WirePermission?
        private var answer: WireChoice.Kind?

        /// `-RapSampleRequest bash|edit|plan|question|grok|mac`: the sample's own turn asks first.
        private var sampleRequest: WirePermission? {
            func c(_ id: String, _ label: String, _ kind: WireChoice.Kind) -> WireChoice { WireChoice(id: id, label: label, kind: kind) }
            let usual = [c("allow", "Allow once", .allowOnce), c("always", "Always allow git push in rap", .allowAlways), c("deny", "Deny", .rejectAndStop)]
            switch UserDefaults.standard.string(forKey: "RapSampleRequest") {
            case "bash":
                return WirePermission(id: "r1", toolName: "Bash", kind: .execute, summary: "git pull --rebase && git push",
                                      input: .object(["command": .string("git pull --rebase && git push"), "description": .string("Rebase and push main")]),
                                      choices: usual)
            case "edit":
                return WirePermission(id: "r1", toolName: "Edit", kind: .edit, summary: "Rap/Projects/Project.swift",
                                      input: .object(["file_path": .string(cwd + "/Rap/Projects/Project.swift"),
                                                      "old_string": .string("        tabs.removeAll { $0.id == id }\n        rebuild()"),
                                                      "new_string": .string("        select(after: id)\n        tabs.removeAll { $0.id == id }")]),
                                      choices: [usual[0], c("always", "Allow all edits this session", .allowAlways), usual[2]])
            case "plan":
                return WirePermission(id: "r1", toolName: "ExitPlanMode", kind: .plan,
                                      input: .object(["plan": .string("## Plan\n\n1. Rebase `main` onto the remote\n2. Run the tests\n3. Push, then tag **v0.1.114**\n\nNothing outside `Rap/Projects` changes.")]),
                                      choices: [c("plan-acceptEdits", "Yes, and accept edits", .allowOnce), c("plan-default", "Yes, and approve each edit", .allowOnce),
                                                c("keep-planning", "No, keep planning", .rejectAndStop)])
            case "question":
                return WirePermission(id: "r1", toolName: "AskUserQuestion", kind: .other,
                                      input: .object(["questions": .array([.object(["question": .string("The remote has two new commits. How should I bring them in?")])])]),
                                      choices: [c("option-0", "Rebase", .allowOnce), c("option-1", "Merge", .allowOnce), c("skip", "Skip", .rejectAndStop)])
            case "grok":
                // Another agent's order: its first choice is the lasting one.
                return WirePermission(id: "r1", toolName: "bash", kind: .execute, summary: "echo three > /tmp/rap-phone-3.txt",
                                      input: .object(["command": .string("echo three > /tmp/rap-phone-3.txt")]),
                                      choices: [c("always-allow", "Yes, and don't ask again for bash commands", .allowAlways), c("allow-once", "Yes, proceed", .allowOnce),
                                                c("reject-once", "No, and tell Grok what to do differently", .rejectOnce),
                                                c("reject-always", "No, and don't ask again for this command", .rejectAlways)])
            case "mac":
                return WirePermission(id: "r1", toolName: "AskUserQuestion", kind: .other,
                                      input: .object(["questions": .array([.object(["question": .string("Which remote?")]), .object(["question": .string("Which branch?")])])]),
                                      choices: [])
            default:
                return nil
            }
        }
        /// Prompts sent while a turn ran, as the Mac's agent would queue them.
        private var queue: [(id: String, text: String)] = []

        private static func echo(_ text: String) -> String {
            "The sample Mac has no agent. It heard: **\(text.prefix(80))**"
        }

        init() {
            (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        }

        private var list: [WireSummary] {
            func s(_ n: Int, _ project: String, _ folder: String, _ agent: String, _ title: String,
                   _ phase: WirePhase = .idle, waiting: Bool = false) -> WireSummary {
                WireSummary(id: "ses_sample\(n)", project: project, folder: folder, provider: agent.lowercased(),
                            agentName: agent, title: title, phase: phase, waiting: waiting)
            }
            return [s(1, "rap", "rap", "Claude", "Why does the sidebar flicker when a tab closes?", working ? .working : .idle),
                    s(2, "rap", "rap", "Claude", "Join streamed pieces before they become entries", .working, waiting: true),
                    s(3, "rap › server", "server", "Grok", "The iPhone app's first screen"),
                    s(4, "website", "website", "Codex", "New conversation")]
        }

        private var state: WireState {
            WireState(phase: working ? .working : .idle, title: list[0].title, model: model, mode: mode,
                      models: [WireModel(value: "opus", name: "Opus 5.5"), WireModel(value: "haiku", name: "Haiku 5.5")],
                      modes: [WireMode(id: "default", name: "Ask before edits", detail: ""), WireMode(id: "plan", name: "Plan", detail: "")],
                      turnStarted: started?.timeIntervalSince1970, modelLabel: (model == "opus" ? "Opus 5.5" : "Haiku 5.5") + " · High")
        }

        func sessionCount() async -> Int { 4 }

        func call(_ request: Data, from device: DeviceID) async throws -> Data {
            guard let r = try? WireRequest(data: request) else { throw ProtocolError(.invalid, "malformed request") }
            switch r {
            case .list:
                return try WireReply.conversations(launch: launch, list: list).data()
            case .send(_, let text):
                asked += 1
                let id = "asked\(asked)"
                add(WireEvent(.prompt(WirePrompt(id: id, text: text, queued: working))))
                if working { queue.append((id, text)) } else { Task { await self.turn(prompt: nil, reply: Self.echo(text)) } }
            case .interrupt:
                stop = true
            case .setModel(_, let m):
                guard ["opus", "haiku"].contains(m) else { throw ProtocolError(.invalid, "not one of its models") }
                model = m
                add(WireEvent(.state(state)))
            case .setMode(_, let m):
                guard ["default", "plan"].contains(m) else { throw ProtocolError(.invalid, "not one of its modes") }
                mode = m
                add(WireEvent(.state(state)))
            case .respond(_, let request, let choice):
                guard let w = waiting, w.id == request else { throw ProtocolError(.notFound, "that request is no longer waiting") }
                guard let c = w.choices.first(where: { $0.id == choice }) else { throw ProtocolError(.invalid, "not one of its choices") }
                waiting = nil
                answer = c.kind
                add(WireEvent(.permissionCancelled(id: request)))
            }
            return try WireReply.ok.data()
        }

        func descriptor(for session: SessionID) async throws -> Data {
            guard session.rawValue == first else { throw ProtocolError(.notFound, "this sample conversation can't be followed") }
            return try WireDescriptor(launch: launch, summary: list[0], state: state, requests: [], models: state.models ?? [],
                                      modes: state.modes ?? [], cwd: cwd).data()
        }

        func eventLog(for session: SessionID) async throws -> EventLog {
            guard session.rawValue == first else { throw ProtocolError(.notFound, "this sample conversation can't be followed") }
            if let log { return log }
            let log = EventLog(id: session, retention: 20_000)
            self.log = log
            let long = SampleMac.long
            for e in long > 0 ? Self.longTranscript(events: long, cwd: cwd) : written { add(e) }
            if long > 0 {
                add(WireEvent(.state(state)))
                PhoneLog.note("sample: a long transcript of \(log.lastSeq) entries")
                return log
            }
            add(WireEvent(.state(state)))
            // One turn of its own, to see a reply stream; after that, what the composer sends.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard let self, !self.working else { return }
                await self.turn(prompt: "Pull, then push again.",
                                reply: "Done. `main` is rebased onto the remote and **pushed**; nothing else changed.")
            }
            return log
        }

        private func add(_ e: WireEvent) {
            guard let log, let payloads = try? e.payloads() else { return }
            for p in payloads { log.append(p) }
        }
        private func add(_ u: WireUpdate, date: Date? = nil) { add(WireEvent(.update(u), date: date?.timeIntervalSince1970)) }

        private func tool(_ id: String, _ name: String, _ kind: WireToolKind, _ input: [String: JSONValue], result: String, isError: Bool = false) -> [WireEvent] {
            [WireEvent(.update(.tool(WireToolCall(id: id, name: name, input: .object(input), kind: kind)))),
             WireEvent(.update(.toolResult(id: id, text: result, isError: isError, raw: nil, parent: nil)))]
        }

        /// The transcript as it stands when the conversation is opened.
        private var written: [WireEvent] {
            let earlier = Date().addingTimeInterval(-26 * 60)
            var out: [WireEvent] = [
                WireEvent(.update(.userPrompt(text: "Why does the sidebar flicker when a tab closes? Find it and fix it.", imageCount: 0))),
                WireEvent(.update(.thinking(text: "The flicker is probably the list being rebuilt. Look at where tabs are removed.", block: nil))),
            ]
            out += tool("t1", "Grep", .search, ["pattern": .string("func closeTab")], result: "Rap/Projects/Project.swift:212\nRap/Window/PaneViews.swift:88")
            out += tool("t2", "Read", .read, ["file_path": .string(cwd + "/Rap/Projects/Project.swift")], result: "    func closeTab(_ id: UUID) {\n        tabs.removeAll { $0.id == id }\n        rebuild()\n    }")
            out += tool("t3", "Edit", .edit, ["file_path": .string(cwd + "/Rap/Projects/Project.swift")], result: "The file was updated.")
            out += tool("t4", "Bash", .execute, ["command": .string("xcodebuild test -scheme Rap")], result: "Test run with 276 tests passed after 46.2 seconds.")
            out.append(WireEvent(.update(.reply(text: """
                ## What was wrong

                Closing a tab rebuilt the **whole** sidebar, so every row was drawn again. The fix keeps the rows and removes one:

                - `closeTab` no longer calls `rebuild()`
                - the selection moves to the *next* tab first
                  - or the previous one, at the end

                ```swift
                func closeTab(_ id: UUID) {
                    select(after: id)
                    tabs.removeAll { $0.id == id }
                }
                ```

                | Check | Result |
                |---|---|
                | Tests | 276 pass |
                | Flicker | gone |

                > Nothing else calls `rebuild()` on close.
                """, block: nil, entry: "e1"))))
            out.append(WireEvent(.update(.turnEnded(error: nil, seconds: 134)), date: earlier.timeIntervalSince1970))
            out.append(WireEvent(.update(.userPrompt(text: "Push it.", imageCount: 0))))
            out += tool("t5", "Bash", .execute, ["command": .string("git push origin main")], result: "error: failed to push some refs", isError: true)
            out.append(WireEvent(.update(.reply(text: "The push was rejected: `main` moved on the remote. Pull first?", block: nil, entry: "e2"))))
            out.append(WireEvent(.update(.turnEnded(error: nil, seconds: 9)), date: Date().addingTimeInterval(-20 * 60).timeIntervalSince1970))
            out.append(WireEvent(.update(.warning("Context is 82% full."))))
            return out
        }

        /// A long finished transcript: turns of a prompt, a thought, six steps and a reply in
        /// Markdown (16 events), with a result of 60 KB every 50th turn so that events sent
        /// in parts are among them.
        private static func longTranscript(events: Int, cwd: String) -> [WireEvent] {
            var out: [WireEvent] = []
            let line = String(repeating: "Rap/Projects/Project.swift:212:    func closeTab(_ id: UUID) {\n", count: 6)
            var turn = 0
            while out.count < events {
                turn += 1
                out.append(WireEvent(.update(.userPrompt(text: "Turn \(turn): find where tabs are closed and say what happens to the selection.", imageCount: 0))))
                out.append(WireEvent(.update(.thinking(text: "Look at closeTab and at who calls rebuild().", block: nil))))
                for step in 1...6 {
                    let id = "t\(turn)-\(step)"
                    let big = step == 6 && turn % 50 == 0
                    out.append(WireEvent(.update(.tool(WireToolCall(id: id, name: step % 2 == 0 ? "Read" : "Grep",
                                                                    input: .object(step % 2 == 0 ? ["file_path": .string(cwd + "/Rap/Projects/Project.swift")] : ["pattern": .string("func closeTab")]),
                                                                    kind: step % 2 == 0 ? .read : .search)))))
                    out.append(WireEvent(.update(.toolResult(id: id, text: big ? String(repeating: line, count: 160) : line, isError: false, raw: nil, parent: nil))))
                }
                out.append(WireEvent(.update(.reply(text: """
                    ## Turn \(turn)

                    Closing a tab rebuilt the **whole** sidebar. The fix keeps the rows and removes one:

                    - `closeTab` no longer calls `rebuild()`
                    - the selection moves to the *next* tab first

                    ```swift
                    func closeTab(_ id: UUID) {
                        select(after: id)
                        tabs.removeAll { $0.id == id }
                    }
                    ```
                    """, block: nil, entry: "e\(turn)"))))
                out.append(WireEvent(.update(.turnEnded(error: nil, seconds: 40 + turn % 90)), date: Date().addingTimeInterval(Double(turn - 2000) * 60).timeIntervalSince1970))
            }
            return out
        }

        /// A turn as an agent's goes: thinking, a step, a reply streaming in. `prompt`: one
        /// of the sample's own, posted here (one the phone sent is already in the log).
        private func turn(prompt: String?, reply: String) async {
            turns += 1
            let n = turns
            /// False when the turn was stopped meanwhile.
            func pause(_ ms: Int) async -> Bool {
                try? await Task.sleep(for: .milliseconds(ms))
                return !stop
            }
            working = true
            stop = false
            started = Date()
            changed.yield()
            if let prompt { add(WireEvent(.prompt(WirePrompt(id: "p\(n)", text: prompt)))) }
            add(WireEvent(.state(state)))
            run: do {
                add(.messageStarted)
                add(.blockStarted(id: "b\(n)a", kind: .thinking))
                guard await pause(1500) else { break run }
                add(.thinking(text: "Rebase onto the remote's main, then push.", block: "b\(n)a"))
                add(.blockStarted(id: "b\(n)b", kind: .tool(id: "live\(n)", name: "Bash")))
                add(.tool(WireToolCall(id: "live\(n)", name: "Bash", input: .object(["command": .string("git pull --rebase && git push")]), kind: .execute)))
                if prompt != nil, let asked = sampleRequest {
                    // The agent asks, and waits for its person.
                    waiting = asked
                    answer = nil
                    add(WireEvent(.permissionRequested(asked)))
                    while waiting != nil, !stop { try? await Task.sleep(for: .milliseconds(100)) }
                    if let w = waiting { waiting = nil; add(WireEvent(.permissionCancelled(id: w.id))) }
                    if answer == .rejectAndStop || answer == .rejectOnce || answer == .rejectAlways {
                        add(.toolResult(id: "live\(n)", text: "The user rejected this.", isError: true, raw: nil, parent: nil))
                        if answer == .rejectAndStop { stop = true; break run }
                    }
                }
                guard await pause(2500) else { break run }
                add(.toolResult(id: "live\(n)", text: "Successfully rebased and updated refs/heads/main.", isError: false, raw: nil, parent: nil))
                add(.messageStarted)
                add(.blockStarted(id: "b\(n)c", kind: .text))
                for word in reply.split(separator: " ", omittingEmptySubsequences: false) {
                    add(.blockDelta(id: "b\(n)c", text: word + " "))
                    guard await pause(120) else { break run }
                }
                add(.reply(text: reply, block: "b\(n)c", entry: "live-e\(n)"))
            }
            add(.turnEnded(error: nil, seconds: max(1, Int(Date().timeIntervalSince(started ?? Date())))), date: Date())
            let stopped = stop
            stop = false
            if stopped {
                // As the Mac: an interrupt cancels what was queued.
                queue = []
                add(.notice("Interrupted · What should Claude do instead?"))
            }
            if let next = queue.first {
                queue.removeFirst()
                add(.promptTakenUp(id: next.id))
                await turn(prompt: nil, reply: Self.echo(next.text))
                return
            }
            working = false
            started = nil
            add(WireEvent(.state(state)))
            changed.yield()
        }
    }
}
#endif
