# The link: conversations reachable from the owner's other devices

Started 2026-12-21. The link itself is the `rap-link` package (its own repository): a trusted
device finds this Mac through a private iCloud registry and talks to it over a direct QUIC
connection. It carries a session's contents as opaque bytes. What the bytes mean is Rap's
**session contract**, which lives here.

## Built: the contract (branch `session-contract`)

No behaviour changes: nothing in the app calls this yet.

- **`Packages/RapSessionContract`**, a local Swift package: Foundation only, macOS 15 and
  iOS 18, no dependency on the link. The contract is `rap-session/1`.
  - `WireEvent`: one entry of a conversation's event log. An `update` (`WireUpdate`, Rap's
    `AgentUpdate` case for case), `permissionRequested` / `permissionCancelled`, `state`
    (phase, title, model, mode, whole), `prompt` (posted on the Mac or by a device),
    `promptsWithdrawn`, and `part`.
  - `WireDescriptor`: the answer to an attach. A launch id, the conversation's summary and
    state, the requests waiting, and the models and modes a device may choose.
  - `WireRequest` / `WireReply`: list, send, interrupt, respond, setModel, setMode.
  - `JSONValue`: tool inputs and results travel as the JSON they are.
- **`Rap/Link/SessionWire.swift`**: Rap's values to the wire form and back.
- **`Rap/Link/RemoteAnswers.swift`**: what a device may answer to a permission request.

### Decisions, and why

- **The reducer stays in `Conversation`.** `apply(_:live:)` isn't a function of the transcript:
  it reads and writes the turn's bookkeeping (queued prompts, the interrupt flag, timers,
  alerts), and about half of what changes a transcript isn't in it at all (`post`,
  `interrupt`, `endTurn`, the agent exiting, a failed start). Its items are the observable
  objects the views hold. Moving it means splitting `ConversationItem` and touching every
  view, for a client that doesn't exist yet. Another Mac can run `Conversation` itself over
  these events (an `AgentSession` whose events come from the link); what an iPhone app needs
  is for that project to say.
- **So the host sends every line.** A client adds none of its own: "Interrupted", a turn's
  error, a failed start are sent as `notice` / `warning` / `error` updates.
- **Claude Code's requests carry no choices** (Codex's and ACP's always do). A device can only
  pick from a list, so Rap offers one built from each card: Allow once or Deny; a plan's ways
  to start; one question's options. "Always allow" is left out, and several questions (or
  several answers) have no choices: the device says to answer on the Mac.
- **JSON as JSON**, not bytes inside bytes: smaller, and readable in a log.
- **Large events.** The link refuses a frame over 64 KiB and an event rides in one as base64,
  so about 47 KB is the most one event can be. A Write's input is a whole file. An event over
  40 KB is sent as `part`s and put back together by `WireEventAssembler`; nothing is cut.
- **A launch id** in the descriptor and the list: event numbers start again when Rap does.
- **A prompt's images** cross as a count.

## Next: Rap as a host (Debug only)

Not started. `rap-link` at 0.1.0, a `SessionService` over `ProjectStore`'s conversations, the
tap in `Conversation`, attention from `ActivityCenter`, the Devices page. Open before it:
the iCloud container, the iCloud capability on the Debug app, what a device may do to the
permission mode, the wording, and keeping the Mac awake.
