import Foundation
import Testing
@testable import RapSessionContract

@Suite struct ContractTests {
    static let input: JSONValue = .object(["command": .string("ls -la"), "timeout": .int(30), "ratio": .double(0.5),
                                           "background": .bool(false), "nothing": .null,
                                           "list": .array([.int(1), .string("two"), .object(["k": .bool(true)])])])

    /// One of every update, with and without its optional fields.
    static let updates: [WireUpdate] = [
        .session(id: "s-1", model: "claude-opus-5-5", mode: "default"),
        .session(id: "s-1", model: nil, mode: nil),
        .title("A title"),
        .status("Compacting conversation…"), .status(nil),
        .backgroundTasks([WireTask(id: "t1", description: "npm run dev")]), .backgroundTasks([]),
        .suggestion("run the tests"),
        .commands([WireCommand(name: "review", detail: "Review a change", argumentHint: "[pr]")]),
        .mode("acceptEdits"),
        .activity,
        .promptTakenUp(id: "p-1"),
        .userPrompt(text: "hello\nthere", imageCount: 0), .userPrompt(text: "look", imageCount: 2),
        .turnEnded(error: nil), .turnEnded(error: "Overloaded"),
        .messageStarted,
        .blockStarted(id: "0", kind: .text), .blockStarted(id: "1", kind: .thinking),
        .blockStarted(id: "2", kind: .tool(id: "toolu_1", name: "Bash")),
        .blockDelta(id: "0", text: "Hel"), .blockDelta(id: "0", text: ""),
        .inputDelta(characters: 12), .outputTokens(345), .messageStopped,
        .reply(text: "Hello.", block: "0", entry: "entry-1"), .reply(text: "Hello.", block: nil, entry: nil),
        .thinking(text: "hm", block: "1"), .thinking(text: "", block: nil),
        .tool(WireToolCall(id: "toolu_1", name: "Bash", input: input, parent: nil, kind: .execute, title: nil)),
        .tool(WireToolCall(id: "toolu_2", name: "", input: .object([:]), parent: "toolu_1", kind: .subagent, title: "Explore")),
        .toolResult(id: "toolu_1", text: "ok", isError: false, raw: nil, parent: nil),
        .toolResult(id: "toolu_1", text: "no", isError: true, raw: input, parent: "toolu_0"),
        .toolResult(id: "toolu_1", text: "", isError: false, raw: .string("plain"), parent: nil),
        .toolElapsed(id: "toolu_1", seconds: 1.5), .toolElapsed(id: "toolu_1", seconds: nil),
        .notice("n"), .warning("w"), .error("e"),
        .progressLine(key: "k", warning: false, text: "Retrying…"), .progressLine(key: "k", warning: true, text: "Slow"),
    ]

    static let permission = WirePermission(
        id: "req-1", toolName: "Bash", kind: .execute, title: "Run this command?", summary: "git push", diff: "@@ -1 +1 @@\n-a\n+b",
        reason: "outside the sandbox", input: input,
        choices: [WireChoice(id: "allow", label: "Allow once", kind: .allowOnce),
                  WireChoice(id: "always", label: "Always allow", kind: .allowAlways),
                  WireChoice(id: "deny", label: "Deny", kind: .rejectOnce),
                  WireChoice(id: "stop", label: "Deny and stop", kind: .rejectAndStop)])
    static let state = WireState(phase: .working, title: "Fix the build", model: "claude-opus-5-5", mode: "plan")
    static let summary = WireSummary(id: "ses_0123456789abcdef0123456789abcdef", project: "claudia › server", folder: "server",
                                     provider: "claude", agentName: "Claude", title: "Fix the build", phase: .starting, waiting: true)

    static let events: [WireEvent] = updates.map { WireEvent(.update($0)) } + [
        WireEvent(.update(.reply(text: "from history", block: nil, entry: "e")), date: 1_797_000_000.25),
        WireEvent(.permissionRequested(permission)),
        WireEvent(.permissionRequested(WirePermission(id: "r2", toolName: "", kind: .other, choices: []))),
        WireEvent(.permissionCancelled(id: "req-1")),
        WireEvent(.state(state)),
        WireEvent(.state(WireState(phase: .idle, title: "New Conversation", model: nil, mode: "default"))),
        WireEvent(.prompt(WirePrompt(id: "p-1", text: "do it", imageCount: 1, queued: true))),
        WireEvent(.promptsWithdrawn(ids: ["p-1", "p-2"])),
    ]

    @Test func everyEventRoundTrips() throws {
        var kinds = Set<String>()
        for e in Self.events {
            let payloads = try e.payloads()
            #expect(payloads.count == 1)
            #expect(try WireEvent(payload: payloads[0]) == e, "\(e)")
            if case .update(let u) = e.kind { kinds.insert(String(describing: u).prefix { $0 != "(" }.description) }
        }
        // Every case of WireUpdate is in the list (26 of them; Rap's conversion switches over all of them).
        #expect(kinds.count == 26, "\(kinds.sorted())")
    }

    @Test func anUpdateIsOneFlatObjectWithoutItsAbsentFields() throws {
        let data = try SessionContract.encode(WireEvent(.update(.blockDelta(id: "0", text: "Hi"))))
        #expect(String(decoding: data, as: UTF8.self) == #"{"kind":{"update":{"id":"0","text":"Hi","type":"blockDelta"}}}"#)
        let ended = try SessionContract.encode(WireUpdate.turnEnded(error: nil))
        #expect(String(decoding: ended, as: UTF8.self) == #"{"type":"turnEnded"}"#)
        // The turn's time, added later: an older host's has none, and reads as none.
        let timed = try SessionContract.encode(WireUpdate.turnEnded(error: nil, seconds: 134))
        #expect(try SessionContract.decode(WireUpdate.self, from: timed) == .turnEnded(error: nil, seconds: 134))
        #expect(try SessionContract.decode(WireUpdate.self, from: ended) == .turnEnded(error: nil, seconds: nil))
    }

    @Test func anUnknownEventOrUpdateIsRefusedNotMisread() {
        #expect(throws: (any Error).self) { try WireEvent(payload: Data(#"{"kind":{"update":{"type":"hologram"}}}"#.utf8)) }
        #expect(throws: (any Error).self) { try WireEvent(payload: Data(#"{"kind":{"teleport":{}}}"#.utf8)) }
        #expect(throws: (any Error).self) { try WireEvent(payload: Data(#"{"kind":{"update":{"type":"blockDelta","id":"0"}}}"#.utf8)) }
    }

    @Test func aChoiceKindFromANewerHostReadsAsOtherAndWhatItIsInStillDecodes() throws {
        // A request with a kind this version has never heard of, in an event and in a descriptor.
        let request = #"{"id":"r1","toolName":"","kind":"execute","choices":[{"id":"a","label":"Yes","kind":"allowOnce"},"#
            + #"{"id":"b","label":"Yes, for an hour","kind":"allowForAWhile"},{"id":"c","label":"Never","kind":"rejectAlways"}]}"#
        let event = try WireEvent(payload: Data(#"{"kind":{"permissionRequested":\#(request)}}"#.utf8))
        guard case .permissionRequested(let p) = event.kind else { Issue.record("not a request"); return }
        #expect(p.choices.map(\.kind) == [.allowOnce, .other, .rejectAlways])
        #expect(p.choices.map(\.label) == ["Yes", "Yes, for an hour", "Never"])
        let summary = #"{"id":"ses_1","project":"p","folder":"f","provider":"grok","agentName":"Grok","title":"t","phase":"working","waiting":true}"#
        let descriptor = try WireDescriptor(data: Data((#"{"launch":"l","summary":\#(summary),"#
            + #""state":{"phase":"working","title":"t","mode":"default"},"requests":[\#(request)],"models":[],"modes":[]}"#).utf8))
        #expect(descriptor.requests.first?.choices.map(\.kind) == [.allowOnce, .other, .rejectAlways])
        // Every kind this version has crosses as itself.
        for kind in WireChoice.Kind.allCases {
            let c = WireChoice(id: "x", label: "X", kind: kind)
            #expect(try SessionContract.decode(WireChoice.self, from: try SessionContract.encode(c)) == c)
        }
    }

    @Test func aToolKindFromANewerHostReadsAsOther() throws {
        let call = try SessionContract.decode(WireToolCall.self, from: Data(#"{"id":"1","name":"x","input":{},"kind":"levitate"}"#.utf8))
        #expect(call.kind == .other)
    }

    @Test func everyCallAndReplyRoundTrips() throws {
        let s = Self.summary.id
        let requests: [WireRequest] = [
            .list, .send(session: s, text: "hello"), .interrupt(session: s),
            .respond(session: s, request: "req-1", choice: "allow"),
            .setModel(session: s, model: "opus"), .setMode(session: s, mode: "plan"),
        ]
        for r in requests { #expect(try WireRequest(data: try r.data()) == r) }
        let replies: [WireReply] = [.ok, .conversations(launch: "L", list: []), .conversations(launch: "L", list: [Self.summary])]
        for r in replies { #expect(try WireReply(data: try r.data()) == r) }
        #expect(throws: (any Error).self) { try WireRequest(data: Data(#"{"format":{}}"#.utf8)) }
    }

    @Test func theDescriptorRoundTrips() throws {
        let d = WireDescriptor(launch: UUID().uuidString, summary: Self.summary, state: Self.state, requests: [Self.permission],
                               models: [WireModel(value: "opus", name: "Opus 5.5")],
                               modes: [WireMode(id: "default", name: "Ask before edits", detail: "Asks before each edit and command")])
        #expect(try WireDescriptor(data: try d.data()) == d)
    }

    // MARK: JSON

    @Test func jsonKeepsBooleansIntegersAndFractionsApart() throws {
        let text = #"{"a":true,"b":1,"c":1.5,"d":"x","e":null,"f":[0,false],"g":{"h":-7}}"#
        let any = try JSONSerialization.jsonObject(with: Data(text.utf8))
        let value = try #require(JSONValue(any: any))
        #expect(value == .object(["a": .bool(true), "b": .int(1), "c": .double(1.5), "d": .string("x"), "e": .null,
                                  "f": .array([.int(0), .bool(false)]), "g": .object(["h": .int(-7)])]))
        // Through the wire and back to what JSONSerialization gives.
        let back = try SessionContract.decode(JSONValue.self, from: try SessionContract.encode(value))
        #expect(back == value)
        #expect((back.any as? NSDictionary)?.isEqual(any) == true)
        let o = try #require(back.any as? [String: Any])
        #expect(o["a"] as? Bool == true && o["b"] as? Int == 1 && o["c"] as? Double == 1.5)
    }

    @Test func whatIsNotJSONIsRefused() {
        #expect(JSONValue(any: Date()) == nil)
        #expect(JSONValue(any: ["k": Date()]) == nil)
        #expect(JSONValue(any: Double.nan) == nil)
    }

    // MARK: Large events

    @Test func anEventTooLargeForOneEntryTravelsInPartsAndComesBackWhole() throws {
        let big = String(repeating: "línea de un archivo grande\n", count: 12_000)   // about 330 KB
        let event = WireEvent(.update(.tool(WireToolCall(id: "t", name: "Write", input: .object(["content": .string(big)]), kind: .edit))))
        let payloads = try event.payloads()
        #expect(payloads.count > 1)
        #expect(payloads.allSatisfy { $0.count <= SessionContract.maxPayloadBytes })
        var assembler = WireEventAssembler()
        var out: [WireEvent] = []
        let small = WireEvent(.update(.activity))
        for p in try small.payloads() + payloads + small.payloads() {
            if let e = try assembler.take(p) { out.append(e) }
        }
        #expect(out == [small, event, small])
    }

    @Test func aGroupMetPartWayIsDropped() throws {
        let big = String(repeating: "x", count: 100_000)
        let payloads = try WireEvent(.update(.reply(text: big, block: nil, entry: nil))).payloads()
        var assembler = WireEventAssembler()
        var out: [WireEvent] = []
        // The first part was no longer kept.
        for p in payloads.dropFirst() { if let e = try assembler.take(p) { out.append(e) } }
        #expect(out.isEmpty)
        // The next whole event is unaffected.
        #expect(try assembler.take(try WireEvent(.update(.activity)).payloads()[0]) == WireEvent(.update(.activity)))
        // And a complete group after that still assembles.
        for p in payloads { if let e = try assembler.take(p) { out.append(e) } }
        #expect(out.count == 1)
    }

    /// The link holds an event's bytes as base64 inside a JSON frame of at most 64 KiB.
    @Test func aFullEntryFitsTheLinksFrame() {
        let inFrame = (SessionContract.maxPayloadBytes + 2) / 3 * 4
        #expect(inFrame + 1024 <= 64 * 1024)
    }

    // MARK: Ids

    @Test func aConversationsIdIsALinkSessionIdAndBack() throws {
        let id = try #require(UUID(uuidString: "0A1B2C3D-4E5F-6789-ABCD-EF0123456789"))
        let s = SessionContract.sessionID(for: id)
        #expect(s == "ses_0a1b2c3d4e5f6789abcdef0123456789")
        #expect(SessionContract.conversationID(from: s) == id)
        #expect(SessionContract.conversationID(from: "ses_zz") == nil)
        #expect(SessionContract.conversationID(from: "dev_0a1b2c3d4e5f6789abcdef0123456789") == nil)
    }
}
