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

## Built: Rap as a host, Rap Debug only (branch `link-host`)

Off by default. Off, nothing here runs: no key is made, iCloud isn't asked, nothing listens.

- **Settings ▸ Devices** (Rap Debug only): one switch, "Use Rap from my other devices", and a
  status line. Nothing to pair, approve or manage (decided with Marty, 2026-12-21). The link
  finds devices through the owner's private iCloud database, which only devices signed in to
  that account can write to, so a device that asks to connect is the owner's: `LinkController`
  approves it at once. The link's revoke and forget aren't offered.
- **`Rap/Link/LinkController.swift`** owns `LinkHost` (rap-link 0.1.0, by URL): this Mac's key
  in the login Keychain (the Secure Enclave when there is one) under `<bundle id>.link`, the
  registry in iCloud container `iCloud.dev.maclink` (the test apps' own: no new container),
  its files in `Application Support/<bundle id>/Link`. Started at the end of launch if the
  switch is on; on quitting, devices are told before the agents stop (about half a second).
  Rap Debug calls itself "<Mac's name> (Rap Debug)", beside the test host on the same Mac.
- **`Rap/Link/LinkSessionService.swift`**: the link's `SessionService` and `AttentionSource`
  over the store's conversations. The session id is the conversation's id. A conversation's
  log is made the first time a device asks: the transcript as it stands
  (`TranscriptEvents.swift`, from the items, not the agent's saved history), then each thing
  as it happens. 20,000 entries are kept (the link's default, 2,000, is one long reply).
- **The hook in `Conversation`**: `linkObserver`, nil unless a device follows it. It hears each
  update before it's applied, each line Rap writes, prompts posted and withdrawn. Requests
  and state are read from what the conversation already publishes.
- **What a device may do**: list, send a prompt (its own turn; the Mac's unsent draft stays),
  interrupt, answer a request with one of its choices, choose a model, and choose any
  permission mode in the conversation's own menu, the never-ask one included (Marty's call:
  it can matter when you're out).
- **Signing**: Rap Debug has the iCloud entitlement (`Rap/RapDebug.entitlements`) and a
  development profile; the release has neither and `LinkController` won't start without it.
  `Info.plist` has the local-network sentence.

### Known limits

- The link needs IPv6 at both ends, has no relay, and can't reach a sleeping Mac.
- The list and the descriptor must each fit one 64 KiB frame: a very long list is cut, and a
  descriptor too large drops its requests' details (they come as events).
- Past 20,000 entries a device that was away gets a log that starts mid-stream.
- Carried-over (greyed) items from a handoff arrive as ordinary ones; images as a count.
- Not run yet: a device session. That's with the link's own agent and the test iPhone app.

## For whoever writes a client

The package is `Packages/RapSessionContract` in this repository (a local path for now; the
branch isn't on `main`). With a connection from `RapLinkClient`:

1. The host lists `rap-session/1` among its contracts at sign-in.
2. `call(WireRequest.list.data())` answers `WireReply.conversations(launch:list:)`. Each
   summary's `id` is the session id to attach to. Ask again on the link's `sessionsChanged`.
3. Attach. The answer's descriptor is a `WireDescriptor`: state, the requests waiting now,
   and the models and modes `setModel` / `setMode` accept.
4. Every event's payload goes through one `WireEventAssembler` per session, in order;
   `take` returns a `WireEvent` or nil (a part of a large one). Build the transcript from
   those alone: updates as Rap's reducer would (`Conversation.apply`), a `prompt` as a user
   line, and no line of your own. The first attach replays the transcript as it stood.
5. If `launch` differs from the one you remembered, or the attach says `truncated`, throw
   away what you built and attach from the start (`afterSeq: nil`).
6. To answer a `permissionRequested`: `respond(session:request:choice:)` with one of its
   `choices`' ids. No choices: say it has to be answered on the Mac.

## Next

The device session; then the release path (Developer ID profile with iCloud, its own
container, the production schema), Rap for iPhone, and Mac to Mac.
