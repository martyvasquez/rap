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
            WireState(phase: working ? .working : .idle, title: list[0].title, model: "opus", mode: "default",
                      models: [WireModel(value: "opus", name: "Opus 5.5"), WireModel(value: "haiku", name: "Haiku 5.5")],
                      modes: [WireMode(id: "default", name: "Ask before edits", detail: ""), WireMode(id: "plan", name: "Plan", detail: "")],
                      turnStarted: started?.timeIntervalSince1970)
        }

        func sessionCount() async -> Int { 4 }

        func call(_ request: Data, from device: DeviceID) async throws -> Data {
            guard case .list? = try? WireRequest(data: request) else { throw ProtocolError(.unsupported, "the sample Mac only shows") }
            return try WireReply.conversations(launch: launch, list: list).data()
        }

        func descriptor(for session: SessionID) async throws -> Data {
            guard session.rawValue == first else { throw ProtocolError(.notFound, "this sample conversation can't be followed") }
            return try WireDescriptor(launch: launch, summary: list[0], state: state, requests: [], models: state.models ?? [],
                                      modes: state.modes ?? [], cwd: cwd).data()
        }

        func eventLog(for session: SessionID) async throws -> EventLog {
            guard session.rawValue == first else { throw ProtocolError(.notFound, "this sample conversation can't be followed") }
            if let log { return log }
            let log = EventLog(id: session)
            self.log = log
            for e in written { add(e) }
            add(WireEvent(.state(state)))
            Task { [weak self] in
                while let self {
                    try? await Task.sleep(for: .seconds(6))
                    await self.turn()
                }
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

        /// A turn as an agent's goes: a prompt, thinking, a step, a reply streaming in.
        private func turn() async {
            turns += 1
            let n = turns
            func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
            working = true
            started = Date()
            changed.yield()
            add(WireEvent(.prompt(WirePrompt(id: "p\(n)", text: n % 2 == 1 ? "Pull, then push again." : "And tag it v0.1.\(n)."))))
            add(WireEvent(.state(state)))
            add(.messageStarted)
            add(.blockStarted(id: "b\(n)a", kind: .thinking))
            await pause(1500)
            add(.thinking(text: "Rebase onto the remote's main, then push.", block: "b\(n)a"))
            add(.blockStarted(id: "b\(n)b", kind: .tool(id: "live\(n)", name: "Bash")))
            add(.tool(WireToolCall(id: "live\(n)", name: "Bash", input: .object(["command": .string("git pull --rebase && git push")]), kind: .execute)))
            await pause(2500)
            add(.toolResult(id: "live\(n)", text: "Successfully rebased and updated refs/heads/main.\nTo github.com:sample/rap.git\n   9fd7a2a..5d118ff  main -> main", isError: false, raw: nil, parent: nil))
            add(.messageStarted)
            add(.blockStarted(id: "b\(n)c", kind: .text))
            let reply = "Done. `main` is rebased onto the remote and **pushed**; nothing else changed."
            for word in reply.split(separator: " ", omittingEmptySubsequences: false) {
                add(.blockDelta(id: "b\(n)c", text: word + " "))
                await pause(120)
            }
            add(.reply(text: reply, block: "b\(n)c", entry: "live-e\(n)"))
            add(.turnEnded(error: nil, seconds: max(1, Int(Date().timeIntervalSince(started ?? Date())))), date: Date())
            working = false
            started = nil
            add(WireEvent(.state(state)))
            changed.yield()
            await pause(8000)
        }
    }
}
#endif
