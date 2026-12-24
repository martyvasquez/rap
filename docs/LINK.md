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
    `promptsWithdrawn`, and `part`. A `state` may also carry `models` and `modes` (below).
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
  pick from a list, so Rap offers one built from each card: Allow once, the card's "Always
  allow" when Claude Code suggests a rule, or Deny; a plan's ways to start; one question's
  options. Several questions (or several answers) have no choices: the device says to answer
  on the Mac.
- **A device gets the agent's own choices, the "don't ask again" ones included**, whichever
  agent it is, left out only when the agent doesn't offer them (Marty's decision,
  2026-12-22; before, Claude Code's "Always allow" was left out while Grok's and Codex's
  crossed as they were). Claude Code's is worded as the card words it, with what and where
  on the one line: "Always allow git push in rap", "… this session", "… everywhere", or
  "Allow all edits this session" (`Rap/Agent/AlwaysAllow.swift`, used by the card too). It
  answers as the card does, by allowing with the rules Claude Code suggested. The card's
  "Deny and tell Claude what to do instead" takes typed text and isn't offered. The label
  says all of what's allowed: it used to stop at 60 characters with no sign (seen on the
  device as "Always allow ls /private/tmp/claude-501/-Users-martyvasquez-Development-r in
  claudia", Rap's cut, not Claude Code's rule), on the Mac's card too. Past 300 characters
  it ends in "…". A rule's trailing `:*` (anything that starts so) isn't shown, as before.
- **A choice's kind is what the agent said it means**: `allowOnce`, `allowAlways`,
  `rejectOnce`, `rejectAlways`, `rejectAndStop`, or `other`. `rejectAlways` was added after
  the quick-answer check (2026-12-22): Rap filed ACP's `reject_always` under `rejectOnce`, so
  Grok's "No, and don't ask again for this command" reached a device as a one-time refusal,
  An ACP kind Rap doesn't know is `other` now (it was taken for `allowOnce`). The kind is
  what a device goes by to light the one-time approval on its card, never a lasting choice.
- **Adding a kind, from now on.** `WireChoice.Kind` reads a kind it doesn't know as `other`
  (as `WireToolKind` does), so a client built from 2026-12-22 on keeps reading an event and
  a descriptor that carry a newer kind, and offers that choice by its label. That, or a new
  contract version, is the rule for anything added to an enum on the wire. **`rap-session/1`
  was not bumped for `rejectAlways`:** a bump would turn away every client on the old
  contract for everything, where not bumping breaks only a request that offers a
  "reject always" (an ACP agent's). A client built before 2026-12-22 can't read such a
  request's event, nor attach to a conversation while one waits. The one client there is,
  the MacLink test app, is rebuilt with the contract.
- **A field added to an existing update is optional**, and needs no new version: an older
  client ignores it and an older host's reads as absent. `turnEnded` gained `seconds` this
  way (2026-12-22): how long the turn took, as the Mac shows under its last reply.
  The state's `modelLabel` (2026-12-23) is the Mac's model menu as it reads, effort included
  ("Default · High" before the agent says which model it's on), for a device to show as is;
  `model` still says which of `models` is ticked.
  The descriptor's `cwd` and the state's `turnStarted` came the same way, for the phone's
  transcript screen.
- **JSON as JSON**, not bytes inside bytes: smaller, and readable in a log.
- **Large events.** The link refuses a frame over 64 KiB and an event rides in one as base64,
  so about 47 KB is the most one event can be. A Write's input is a whole file. An event over
  40 KB is sent as `part`s and put back together by `WireEventAssembler`; nothing is cut.
- **A launch id** in the descriptor and the list: event numbers start again when Rap does.
- **A prompt's images** cross as a count.

## Built: Rap as a host, Rap Debug only (branch `link-host`)

Off by default. Off, nothing here runs: no key is made, iCloud isn't asked, nothing listens.

- **Settings ▸ Devices** (Rap Debug only): one switch, "Use Rap from my other devices", a
  status line, and under "Connected now" a row for each device that is (its name, its kind
  from the platform it gave: iPhone, iPad or Mac, and whether its app is open or in the
  background). The rows are to read, not to manage. Nothing to pair, approve or manage (decided with Marty, 2026-12-21). The link
  finds devices through the owner's private iCloud database, which only devices signed in to
  that account can write to, so a device that asks to connect is the owner's: `LinkController`
  approves it at once. The link's revoke and forget aren't offered.
- **`Rap/Link/LinkController.swift`** owns `LinkHost` (rap-link 0.8.0, by URL): this Mac's key
  in the login Keychain (the Secure Enclave when there is one) under `<bundle id>.link`, the
  registry in iCloud container `iCloud.dev.maclink` (the test apps' own: no new container),
  its files in `Application Support/<bundle id>/Link`. Started at the end of launch if the
  switch is on; on quitting, devices are told before the agents stop (about half a second).
  Rap Debug calls itself "<Mac's name> (Rap Debug)", beside the test host on the same Mac.
- **`Rap/Link/LinkSessionService.swift`**: the link's `SessionService` and `AttentionSource`
  over the store's conversations. The session id is the conversation's id, kept in its tab
  in `state.json` (`conversationID`), so it's the same after Rap restarts. A conversation's
  log is made the first time a device asks: the transcript as it stands
  (`TranscriptEvents.swift`, from the items, not the agent's saved history), then each thing
  as it happens. 20,000 entries are kept.
- **The hook in `Conversation`**: `linkObserver`, nil unless a device follows it. It hears each
  update before it's applied, each line Rap writes, prompts posted and withdrawn. Requests
  and state are read from what the conversation already publishes.
- **What a device may do**: list, send a prompt (its own turn; the Mac's unsent draft stays),
  interrupt, answer a request with one of its choices, choose a model, and choose any
  permission mode in the conversation's own menu, the never-ask one included (Marty's call:
  it can matter when you're out).
- **Attention** (a notification on a device, through iCloud, for a request it can answer):
  `LinkSessionService` is the link's `AttentionSource`. Every waiting request a device can
  answer is its own notification, named by the request's id, and an answer goes to the
  request it names (rap-link 0.2.0; before, only a conversation's first). An answer that
  names none, from a device on an older link, goes to the first. Choices are labels, the
  same ones as in the app, and a request with no choices (several questions) isn't offered.
  A notification has no Approve or Deny (rap-link 0.4.0, the owner's decision of
  2026-12-23: "You always need to see what is asked of you"). It says the Mac needs its
  person; a tap opens the app at the conversation and the request's card, with what's asked
  and every choice. iCloud fixes a subscription's category, so buttons showed on every
  notification, including a question's and a plan's, where they could answer nothing. The
  attention's record says its conversation in the open (0.3.3), so the tap needs no lookup.
  Rap tells the link the moment a request starts or stops waiting (rap-link 0.7.0,
  `LinkHost.attentionChanged()`), so the notification goes out, or is withdrawn, without
  waiting for the link's next look; that look still does the same if a call is missed.
  A device connected to this Mac at that moment isn't notified, since it
  shows the request itself (0.1.3); if every device is connected the attention is held and
  sent once one has gone. So after leaving the app on the phone with a request waiting, the
  notification comes about 3 s after the app leaves the screen with a client on rap-link
  0.2.0 or later (it tells the Mac it's away, and the next 3 s poll sends it), and about
  30 s with an older one (iOS keeps an app alive about 10 s, then the link's 20 s idle
  timeout). A request that starts waiting while the phone is away is sent at once.
  Settings ▸ Devices lists a device that's away as connected: it is, and can be reached.
- **Tests that cross the link** (`Tests/AgentTests/LinkLoopbackTests.swift`): rap-link
  0.2.0's `LoopbackLink` runs the real host engine around `LinkSessionService` in memory,
  with a real client signed in to it. They cover the list, an attach's descriptor and
  replay then live events, a large event in parts, each call a device makes (and a
  refusal), and a connection lost mid-reply and resumed with nothing missing or twice. Not
  covered there: the iCloud registry, so attention (tested at the `AttentionSource` level),
  QUIC, and a restart of the host.
- **Signing**: Rap Debug has the iCloud entitlement (`Rap/RapDebug.entitlements`) and a
  development profile; the release has neither and `LinkController` won't start without it.
  `Info.plist` has the local-network sentence.

### After the first device session (2026-12-22)

An iPhone ran a whole session against Rap Debug, with the owner (the link's record:
`rap-poc/Docs/results/rap-device-session-2026-12-22.md`). What it found here, and what changed:

- **Ids survive a restart.** A restored tab got a new `Conversation.id`, so a device lost the
  conversation it was following. The id is saved with the tab now and given back on restore
  (a tab saved before this gets one at its first restore, written at once). Event numbers
  still start again with each `launch`.
- **What streams is joined before it's an entry** (`LinkSessionService.stream`). Rap logged
  one entry per streamed piece, and Claude Code's `activity` beside each: a 58 KB Write was
  ~11,570 entries, and 20,000 were two of those. Now consecutive `blockDelta`s for one block
  are one entry, sent after 250 ms or at 1 KB; a tool's `inputDelta` counts are added up and
  sent after a second (the settled `tool` has the input); `activity` is sent only when it
  begins a turn. Whatever else happens in the conversation sends what's waiting first, so
  the order is as it was. The contract didn't change: a client that concatenates deltas
  reads the same text. Measured in the tests, with the agent's messages fed as fast as they
  can be read: the same Write (a 58,650-character file, its input streamed in 11,570 pieces, then its
  call and result) is 10 entries where it was about 11,580, two of them the call's own two parts; a
  2,292-character reply in 600 pieces is 3 `blockDelta`s. At a real agent's pace the clock
  adds to that: at most 4 entries a second while text streams and 1 a second while a tool's
  input does, so a Write that takes a minute to stream is about 70. Not measured over the
  link: that's the device session's to repeat.
- **A tool's own result (`raw`) crosses only when it's small** (2 KB as JSON, `WireRaw`), live
  and in a transcript as it stands. Claude Code's repeats the tool's input: a Write's was the
  whole file a third time. The result's text always crosses.
- **Models and modes are told when they change.** `WireState` has optional `models` and
  `modes`. A log's first `state` has both; after that a `state` carries one only when that
  list changed (the agent started and said what it has, a mode became available), and it
  replaces the list from the descriptor or an earlier event. Absent means no change. A client
  that doesn't know the keys ignores them. `state.model`, before the agent says which it's
  on, is the one the tab will start with (chosen in it, else the list's default) and no
  longer nil when a list is known.
- **The list that offered one model, `fake`.** Not the tests: they aren't hosted in the app
  and their defaults are `xctest`'s own (`com.apple.dt.xctest.tool`), not Rap Debug's. `fake`
  is the one model `Tests/AgentTests/Fixtures/fake-claude.py` lists, and Rap Debug runs that
  only when launched with `-RapDebugClaudePath` (docs/PERFORMANCE.md); `ModelCatalog.remember`
  then kept its list as Claude Code's, and every tab not yet started offered it until a real
  agent started and replaced it. A stand-in's list isn't kept now. (Found by reading; the
  list in the defaults had been replaced by the time it was looked at.)

### Known limits

- The link needs IPv6 at both ends, has no relay, and can't reach a sleeping Mac.
- The list and the descriptor must each fit one 64 KiB frame: a very long list is cut, and a
  descriptor too large drops its requests' details (they come as events).
- Past 20,000 entries a device that was away gets a log that starts mid-stream (hours of
  work now, not two large writes).
- Carried-over (greyed) items from a handoff arrive as ordinary ones; images as a count.

## For whoever writes a client

The package is `Packages/RapSessionContract` in this repository (a local path for now; the
branch isn't on `main`). With a connection from `RapLinkClient`:

1. The host lists `rap-session/1` among its contracts at sign-in.
2. `call(WireRequest.list.data())` answers `WireReply.conversations(launch:list:)`. Each
   summary's `id` is the session id to attach to. Ask again on the link's `sessionsChanged`.
3. Attach. The answer's descriptor is a `WireDescriptor`: state, the requests waiting now,
   and the models and modes `setModel` / `setMode` accept. A later `state` event with
   `models` or `modes` replaces that list; without, the list stands.
4. Every event's payload goes through one `WireEventAssembler` per session, in order;
   `take` returns a `WireEvent` or nil (a part of a large one). Build the transcript from
   those alone: updates as Rap's reducer would (`Conversation.apply`), a `prompt` as a user
   line, and no line of your own. The first attach replays the transcript as it stood.
5. If `launch` differs from the one you remembered, or the attach says `truncated`, throw
   away what you built and attach from the start: `afterSeq: 0`. (With `RapLinkClient`,
   `afterSeq: nil` means "from where I was", not "from the start".) After the host restarts,
   the link attaches again by itself with the old point, so compare `launch` on every
   `attached`, not only the first, and attach from 0 when it differs. A conversation keeps
   its id across a restart; its event numbers don't carry over.
   From rap-link 0.1.2 the link starts over by itself when a session's log was made again
   (each log has an `epoch`, sent with every attach). That's whenever `launch` changes:
   Rap restarted, or the switch in Settings ▸ Devices was turned off and on (the service is
   made new, and its `launch` with it; seen on the device, 2026-12-22). A new log under the
   same `launch` happens only when a followed conversation leaves the list and is asked for
   again. Still compare `launch` on every `attached`: an app that doesn't use
   `RapLinkClient` gets no help from the link.
6. To answer a `permissionRequested`: `respond(session:request:choice:)` with one of its
   `choices`' ids. No choices: say it has to be answered on the Mac.

## The rule for new features

From 2026-12-22: a new feature of Rap for Mac isn't finished until it works over the
contract, or has a row in `docs/IPHONE-PARITY.md` saying why it's excluded. That document
lists every feature a person uses and where it stands for the iPhone (covered, to add,
excluded); `docs/IPHONE-MILESTONE-1.md` is the plan for the first app.

## Next

The device session again, to check these over the link; then the release path (Developer ID
profile with iCloud, its own container, the production schema), Rap for iPhone, and Mac to Mac.
