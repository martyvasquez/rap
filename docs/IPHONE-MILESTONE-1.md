# Rap for iPhone, milestone 1: a conversation, both ways

Written 2026-12-22. **A plan: nothing here is built.** The owner reviews it first.
`docs/IPHONE-PARITY.md` is the whole list; this is its first slice.

**Decided by the owner since (2026-12-22):** the transcript model is shared (decision 2, as
recommended); the app lives in this repository; its bundle id is the Mac's,
`com.martyvasquez.rap` (decision 1); `link-host` is merged to `main` (decision 5; published
as Rap 0.1.113). Still open: the phone's look, which the owner has ideas for.

## What the owner has at the end

An app on the iPhone that:

1. finds Rap Debug on the Mac and connects, with nothing to approve;
2. lists the open conversations, by project, and keeps the list current;
3. opens one and shows the transcript as Rap shows it, live while the Mac works;
4. sends a prompt that runs on the Mac, and shows a prompt typed on the Mac;
5. answers a waiting request, and drops one that was answered on the Mac;
6. interrupts, and changes the mode and the model;
7. when it isn't open, gets a "needs you" notification that opens that conversation.

Not in it: terminals, creating conversations, images, typed answers, effort, git, release
signing, Face ID. Each is a row in the inventory.

Parity rows this milestone turns into screens: 1, 14, 16–19, 23, 24, 26, 29, 31–35, 40, 42,
45–47, 49, 50, 69. One row moves from "to add" to covered on the way (20, a turn's duration).

## Decisions

### 1. Where the app lives: a target in this repository

Decided. It shares the contract by path, the transcript model by source (decision 2), and
one `project.yml`.

| | Proposed |
|---|---|
| Target | `RapPhone`, sources in `RapPhone/`, its own scheme. The `Rap` scheme, the release script and the Mac's build settings don't change. |
| Platform | iOS 18 (rap-link and the contract package need it). iPhone only for now. |
| Name on the phone | "Rap" (the owner's call) |
| Bundle id | `com.martyvasquez.rap`, the same as the Mac release's. One id may cover an app's Mac and iPhone versions, and must if they're ever one App Store listing; each device keeps its own Keychain, settings and files, so nothing is shared by it. It can't be changed once shipped. (First proposed with an `.ios.debug` suffix, for no good reason.) |
| Team | `G88C7HMHUJ` |
| Entitlements | As the MacLink test app's: iCloud container `iCloud.dev.maclink`, CloudKit, `aps-environment: development` |
| Device key | Keychain, service `<bundle id>.link`, as the Mac names its own |
| Links | `RapSessionContract` (path); from rap-link, exact: `RapLinkCore`, `RapLinkDiscovery`, `RapLinkQUIC`, `RapLinkClient`. **0.3.2 or later** (the link's agent, after its review): from 0.3.2 an app that falls behind no longer loses events without a gap being reported (the connection kept only the newest 4,096 waiting for it), and `LoopbackLink.restart(sessions:)` lets a test restart the host. One pin for both targets: the Mac moved to 0.3.2 with step A, with no change to its code. |
| Info.plist | The local-network sentence and remote notifications in the background, as the MacLink app has them |

**Needs the owner:** the App ID `com.martyvasquez.rap` needs iCloud (that container) and
push for iOS, and a development profile. Automatic signing should make them on the first
build with the owner signed in to Xcode; I can't do that part, and can't see what the
account has registered today.

It will be a second device beside the MacLink test app on the same phone: each has its own
key and device record, Rap Debug approves both, and both can follow the same Mac (the link's
agent, in its review). Both name their device after the phone, so Settings ▸ Devices will
list the same name twice. The test app stays the link's instrument. Their notifications may
collide: see 3a.

Nothing in the link depends on the bundle id (the link's agent): the Keychain service, the
TLS identity tag, the registry's cache path and the container are all passed in by the app,
and device keys never sync through iCloud Keychain, so the Mac and the phone can't end up
sharing one. For later: if the Mac release is ever also a client (Mac to Mac), its client
key needs a different Keychain service from its host key.

### 2. The transcript model: one model on both screens (recommended)

The brief's choice: **(a)** lift the items and the reducer out of `Conversation` so both
apps use them, or **(b)** write an iOS reducer from the events.

**Recommended: (a), as shared source files, done first on the Mac with no change in
behaviour.**

**Why not (b).** It's the quick start: the MacLink app's `RapConversation` does it in about
300 lines, for plain text. But "as Rap shows it" then depends on a second reducer kept in
step with the first by hand. The Mac's has 26 cases and rules that took real sessions to get
right (a queued prompt taken up, a block that streams and then settles, a subagent's steps,
progress lines replaced in place, where a turn ends). Every later Mac change would need its
twin, and the first sign of a miss is a transcript that reads differently on the phone.

**Why (a) is affordable now, where on 2026-12-21 it wasn't worth it.** Then there was no
client, and the worry was splitting `ConversationItem` and touching every view. Two things
are known now:

- **The Mac's reducer already runs over the wire.** Rap's tests build a transcript from what
  a device received by calling `Conversation.apply` on each event (`mirror`, in
  `LinkSessionServiceTests` and `LinkLoopbackTests`) and compare it with the Mac's, line for
  line. So the reducer is already the client's reducer; it just can't be compiled for iOS.
- **What stops it compiling is narrow.** `ConversationItem` and the reducer use AppKit for
  one thing, a prompt's images (`NSImage`). What can't go to iOS is the rest of
  `Conversation`: the agent's process, the providers, the saved model list.

**What (a) is, concretely.**

- A new class, `Transcript`, holds what the reducer reads and writes about the transcript:
  the items, the blocks streaming in, the tools by id, the progress lines, queued prompts,
  whether a turn is running, where it ends. `Conversation` owns one and keeps everything
  else (the agent, requests, model, mode, title, alerts, timers).
- `apply` splits along that line. The cases that change the transcript move to `Transcript`
  (about 18 of the 26: blocks, replies, thinking, tools and their results, lines, prompts, a
  turn's end). The cases that change the conversation's own state stay (session, title, mode,
  status, tasks, commands, suggestion).
- `ConversationItem` stays the class the views hold. Its images become a type that is
  `NSImage` on the Mac and `UIImage` on the phone. The Mac's views aren't rewritten; they
  read `conversation.items` as now.
- The files live in one folder (say `Rap/Transcript/`), Foundation and Combine only, compiled
  into three targets: Rap, RapTests and RapPhone. That is how RapTests already gets the
  Mac's sources. No package, so no `public` on every line; it can become one when something
  outside this repository needs it.
- With them go the value types they use (`AgentUpdate`, `ToolCall`, `ToolKind`,
  `JSONObject`, the turn's activity counter), `ToolInfo`, and `SessionWire.swift`'s
  wire-to-update half, which the phone needs and the Mac's tests already exercise.

**Cost: medium.** It touches the centre of the Mac app, so the risk is there, not on the
phone. What guards it: the 260 tests (the conversation, replay and link suites read the
transcript line by line), and the rule that Rap Debug's window is the same before and after.
Not known until it's tried: how many places outside `Conversation` reach into the turn's
bookkeeping directly. `TranscriptEvents.swift` does; it would move with it.

**What it doesn't give:** shared views. The Mac's transcript views use AppKit text views for
selection; the phone's are new SwiftUI either way. The Markdown parser is shared in part
(its block splitting is plain; its attributed-string half is AppKit).

**If the owner prefers (b):** the phone's reducer should still live in this repository and
be compiled into RapTests, with a test that runs it and `Conversation` over the same events
and compares. That keeps the drift visible. It is the fallback, and step B below shrinks to
small.

### 3. What the Mac app needs to change

Little, apart from decision 2.

| Item | Change on the Mac |
|---|---|
| 1 Connect | None. |
| 2 List | None. |
| 3 Transcript as Rap shows it | One small addition: `turnEnded` carries no duration, so the phone can't show "2m 14s" under a turn. An optional `seconds`. Greyed carried-over items (row 21) are left for later: on the phone they'd read as ordinary items. |
| 4 Prompts both ways | None. A prompt posted on the Mac arrives as a `prompt` event; tested, and seen on the device. |
| 5 Requests | None. |
| 6 Interrupt, mode, model | None. |
| 7 Notification | None. The attention names the session; the app opens it. |

For the tests (below), `LinkSessionService`'s retention of 20,000 entries becomes settable,
so a test can make a log truncate.

### 3a. iCloud: what the phone app has to get right

From rap-link's `docs/ICLOUD-SCHEMA.md` (the registry's schema and its Production
checklist), the parts milestone 1 touches:

- **The same container and the same environment as the Mac, or they never see each other,
  and nothing says why.** Rap Debug uses `iCloud.dev.maclink` in Development. So the phone
  app is a Debug, development-signed build naming that container, with
  `aps-environment: development`. A TestFlight build would be in Production and find no Mac.
- **The notification subscription is the app's own job** (step G), once per container and
  environment: a `CKQuerySubscription` on `RLAttention` in zone `raplink-v2`, firing on
  creation, its alert worded from the record's `hostName` by a string the app ships. The
  link gives the names (`CloudKitRegistryStore.attentionType`, `registryZoneID`).
- **Remember "already subscribed" by the subscription's id.** The MacLink app kept it under
  an old key, skipped making the new subscription, and pushes stopped with no error.
- **Only the Mac's name is readable in an alert.** What's asked stays sealed and is read in
  the app, so the notification says a Mac needs you and the app shows what for.

Added from the link's agent's review:

- **The App ID must have that container assigned** (part of the owner's first build).
- **Nothing to deploy in Development:** the test apps already made the schema there.
- **Give `CloudKitRegistryStore` a `cacheURL`.** Without one, each launch reads the zone's
  whole history: 7 to 9 s on the device.
- **On `CKAccountChanged`, call `LinkClient.accountChanged()`.**
- **Two apps, one phone, and push: not verified, to be checked in step G.** Subscriptions
  belong to the account's database, not to an app. So the subscription gets an id of Rap's
  own (the MacLink app's is `maclink-attention-v2`; the same id would overwrite it). Even
  so, one attention may raise a notification in both apps, or in the one it isn't for (an
  alert can't be filtered before it's shown). If so, the simplest cure is for the MacLink
  app not to subscribe on that phone; the link's agent will add a switch if asked.

Not milestone 1, and written down there: Rap's own container and the move to Production
(schema deployed, a Developer ID profile with iCloud for the Mac release, both apps on
Production together, every device starting fresh). The bundle id chosen above is the one
that work will use.

### 4. Nothing is needed from rap-link

Milestone 1 uses the link as it is (0.3.2). The link's agent has read this plan and the
inventory (its review, 2026-12-22) and agrees for later:

- **A notification with no choices** (rows 70–73): an informational attention, with a title,
  a line and the session to open, sent only to devices that are away and withdrawn by the
  Mac when it no longer applies. It will propose the API when those rows are reached.
- **Anything larger than one frame** is split in the contract, as events are. The 64 KiB
  limit holds for what a client sends too: a call too large throws `tooLarge`.
- **A terminal can be a session.** The link doesn't care what a session is. An id is `ses_`
  and up to 60 ASCII letters, digits or underscores. Each has its own log, so a terminal's
  output is joined into chunks before it's an entry, as deltas are.
- **Nothing from 0.3.0 to 0.3.2 changes a host.**

### 5. `link-host` and `main`

Milestone 1 doesn't need a merge: the phone talks to Rap Debug built from this branch.

But decision 2 changes `Conversation`, which work on `main` also touches. **Done
2026-12-22:** `link-host` was merged to `main` (`ba5c448`). A push to `main` publishes a
release, so the work goes on a branch and is merged when a step is whole; step B in
particular reaches every user's transcript and should be merged only when Rap Debug has been
used on it.

## The phone's own logic

Separate from the screens, and where the link's rules live. Everything the MacLink app's
`RapHost.swift` learned on the device goes here, rewritten for this app:

- one `WireEventAssembler` per conversation, events in order;
- start over (attach from 0, throw away what was built) when `launch` differs on any
  `attached`, or the attach says truncated;
- the link starts over by itself when a log was made again (rap-link 0.1.2); events from an
  attachment being replaced are dropped (0.2.3 does this in the client);
- the models and modes from the descriptor, replaced by a `state` that carries them;
- a request's choices offered by label whatever their kind; no answer from a notification;
- a kind or an update it doesn't know is skipped, not fatal. (`WireChoice.Kind` reads an
  unknown value as `other`; `WireUpdate` doesn't, so that event is skipped whole.)

From the link's agent's review, what the device taught (2026-12-22). The first three are the
ones that bit:

- **After the app relaunches, the link reattaches by itself** every conversation followed in
  the last run, before the app asks: resume points are kept by the link (`LinkedHost`). So
  the app must take an `attached` for a conversation it hasn't opened (make its model, or
  detach), and **holding nothing counts as a different launch: start over from 0.** The
  transcript is in memory, so a saved resume point is no use to it. This is how the MacLink
  app found a conversation empty.
- **An attach that replays from the log's first event, over events the app already holds,
  is a new log**, whatever the `launch`: throw away what was built. The link drops the stale
  events; the app still has to reset its model.
- **The "subscribed" flag is kept by the subscription's id** (3a).
- **Sign in only to Rap's Macs:** `LinkClient` configured with `contract: SessionContract.id`.
  The owner's MacBook Pro runs the MacLink host in the same container, so it appears as a
  Mac. With the contract set, the link signs in only to Macs that speak `rap-session/1` and
  tries the others once every 15 minutes. Hide those in the list by `LinkedHost.contracts`.
- **Tell the link when the app comes and goes:** `didEnterForeground` and
  `didEnterBackground` on every `scenePhase` change. That is how the Mac learns the phone is
  away (so a "needs you" comes in about 3 s), and how a connection gone stale in the
  background is replaced.
- **Attach only what's opened.** The list needs no attach: summaries carry phase and waiting.
- **Drop conversations no longer listed.** The link forgets their resume points when the
  Mac answers "not found".
- **A `.gap` can't be filled: start over.**
- **The app may fall behind in a big replay.** From 0.3.2 the link keeps every update until
  the app reads it, so nothing is lost, but memory grows meanwhile: heavy drawing stays off
  the path that takes updates.
- **A notification has no buttons** (from rap-link 0.4.0; the plan had quick Approve and
  Deny). The category is registered at launch; the record's name and its conversation come
  from the `CKQueryNotification`.
- **Info.plist:** `NSLocalNetworkUsageDescription` (declined, only global IPv6 paths work)
  and `UIBackgroundModes: remote-notification`.

It's Foundation only, so it's compiled into RapTests and tested on the Mac.

## The tests, and what's checked where

| Where | What |
|---|---|
| **RapTests on the Mac, no device** | The reducer, as now (no behaviour change is the test of decision 2). The phone's logic against the real `LinkSessionService` through `LoopbackLink`, with a scripted agent: the list; follow, replay equals the Mac's transcript; live turns; a request answered each way round; send, interrupt, mode, model; a large event; a dropped connection resumed; a log made to truncate; an `attached` under another `launch`. |
| **A restart of the Mac, also there** | With rap-link 0.3.2, `LoopbackLink.restart(sessions:)`: goodbye to every client, then the same host key and trusted devices around a new `LinkSessionService`, and the clients redial. So a restart under the same conversation ids (a new log, a new `launch`, the link starting the conversation over) is tested on the Mac too, both in Rap's own link tests and for the phone's logic. (Written before 0.3.2 as not reachable.) |
| **The simulator** | The screens. A Debug-only "sample Mac" inside the app (a `LoopbackLink` around a scripted conversation; rap-link's host library builds for iOS) gives a list and a live transcript with no Mac, for looking at layout, Dynamic Type, dark and light, and for screenshots. |
| **Not tried in the simulator** | The iCloud registry, QUIC to the Mac, and push. The simulator may do the first two with an iCloud account signed in; I haven't tried and don't plan to rely on it. |
| **The device** | Everything real: discovery through iCloud, the connection over Wi-Fi and cellular, the notification with the app away. With the owner and the link's agent, as the device sessions so far. |

## Where it stands

**Step A, 2026-12-22: written and built, not yet on a phone.**

- **The pin** was rap-link 0.3.2 for both apps (0.3.3 since 2026-12-23). Nothing in the Mac's code changed for it.
- **The target** `RapPhone` (sources in `RapPhone/`, scheme `RapPhone`) builds for the
  simulator and, unsigned, for a device, in Debug and Release. It links `RapLinkHost` too,
  only for the sample Mac in Debug builds.
- **The list's logic** is `RapPhone/Logic/MacSessions.swift`, compiled into RapTests and
  tested there against the Mac's `LinkSessionService` through `LoopbackLink`
  (`PhoneListTests`): listed by project; working, waiting, renamed, opened and closed
  followed; a lost connection; a Mac restarted under a new `launch`; an answer it can't read.
- **The Mac's side of a restart** has its test (`LinkLoopbackTests`,
  `afterTheMacRestartsAFollowedConversationStartsOverByItself`).
- **The screen** is one list in plain system controls, seen in the simulator with the sample
  Mac (launch argument `-RapSampleMac YES`). Rows don't open anything yet (step D). No icon.
- **Not done, and needing the owner:** a signed build on the phone. Nothing has gone through
  iCloud, QUIC or the Keychain from this app, so finding the Mac and connecting to it are
  untried.

**Step B, 2026-12-22: done on the Mac; Rap Debug not yet used on it by the owner.**

- **`Rap/Transcript/`** holds the shared sources, compiled into Rap, RapTests and RapPhone:
  `Transcript` (new), `ConversationItem` with the turn's activity counter, `AgentUpdate`
  with `ToolCall`, `ToolKind`, `AgentInfo` and `JSONObject`, `ToolInfo`, and `UpdateWire`
  (updates to the contract's form and back, out of `SessionWire.swift`). A prompt's image
  is `PlatformImage`: `NSImage` on the Mac, `UIImage` on the phone.
- **The split is narrower than first written.** `Transcript` has the items and what builds
  them: 12 of the 26 updates (output streaming and settled, tools and results, lines
  updated in place), plus prompts added and taken up, lines, where a turn's last reply is
  marked, and settling a replayed history. Whether a turn is running, what it's waiting
  on and when it ends stay in `Conversation`, because they're tied to the agent's process;
  the phone gets those from `state` events and the turn's end, not by running them.
- **`Conversation` owns a `Transcript`** and still publishes `items` as its own, so no view
  changed. `TranscriptEvents.swift` stayed where it was: it reads through `Conversation`.
- **`turnEnded` carries `seconds`** on the wire (optional; an older host's reads as none):
  as a turn ends, and for each turn of the transcript a device starts with, with the time
  its last reply finished as the event's date.
- **No test was changed to make it pass**, except three that matched `turnEnded(error: nil)`
  exactly and now find the seconds there.

**Step C, 2026-12-22: done, with no screen.**

- **`RapPhone/Logic/PhoneConversation.swift`** follows one conversation: the Mac's events
  into the Mac's own `Transcript`, how it stands (phase, title, model, mode, the lists to
  choose from), the requests waiting, and what the phone asks (send, interrupt, respond,
  model, mode), with a refusal kept in words. `MacSessions` opens and closes them, routes
  the connection's updates, detaches what nobody opened and marks one the Mac closed.
- **Tested against the Mac's `LinkSessionService` over `LoopbackLink`**
  (`PhoneConversationTests`, 10 tests), the phone's items compared with the Mac's own,
  item for item (text, tool, result, settled, the turn's time, queued): opened mid-way and
  then live; a prompt, a queued one, requests answered each way round, model, mode, a
  refusal, an interrupt; a 230 KB tool call; a lost connection (no start-over); the Mac
  restarted (read again, once); a log without its beginning; a gap; an attach nobody
  asked for; a conversation closed on the Mac; an event from a newer Mac.
- **Learned from the link on the way:** asked from the first event, a log that has lost its
  beginning answers with a `gap` for the missing part *before* the attach's answer (which
  says `truncated`). Starting over on that gap would loop, so a gap is ignored while the
  start is already being asked for; the transcript then begins partway and says so.
- **The Mac now dates a turn's end as it happens** (the event's `date`), so the phone shows
  the time the Mac shows.
- **Known differences from the Mac's window, none in the tests' way:**
  - a prompt's images don't cross (their count does); the phone shows the text;
  - while a log replays, requests and phase pass through their old values before settling;
  - a turn that ended while another prompt waited in the queue shows no time on the Mac
    live, but does after a replay on the phone (without a duration).

**Step D, 2026-12-22: the transcript screen, seen in the simulator only.**

- **Begun from the Mac's Monospace look** (the owner's call): the Mac's "Ink" colours, dark
  only, SF Mono for the conversation and the system's type for the app's own controls. Sizes
  follow the phone's text size setting; content is one step above the Mac's 13 pt. Pictures:
  `docs/design/iphone-transcript.png` and `iphone-transcript-working.png`.
- **`RapPhone/Views/`**: `ConversationScreen` (follows the conversation while it's up, stays
  at the end as it grows, says when the Mac can't be reached or closed it),
  `PhoneTranscriptView` (the prompt row with its blue ❯, queued prompts dashed, steps
  collapsed to one line and opened by a tap, thinking, replies, lines, the turn's time),
  `PhoneMarkdownView` (headings, lists, inline code, bold, links, code in a well, tables
  as columns, quotes, rules) and the working line ("✻ Writing… · 4s · ↓ 1.4k tokens").
  The list opens a conversation by a tap and has the same colours.
- **Shared with the Mac, so the two read the same:** the Markdown block parser
  (`MarkdownParser.swift`), how items become rows (`TranscriptRow`), and the words (a step
  line, a turn's time, the working line: `TranscriptWording`). The Mac's views now call
  these; they draw as before.
- **Two optional fields on the wire, for this screen:** the descriptor's `cwd` (a tool's
  files are shown relative to it, as on the Mac) and the state's `turnStarted` (for the
  seconds on the working line).
- **The sample Mac** (Debug, `-RapSampleMac YES`, with `-RapOpenFirst YES` to open the first
  conversation) now has one conversation to follow: a written transcript with every kind
  of item, then a turn every few seconds that streams.
- **Not there yet, or different from the Mac:**
  - a step line doesn't say "waiting for you" (the request doesn't name its tool call on
    the wire); the working line does;
  - a prompt's quoted passages show as typed, not as cards; its images don't show;
  - text is selected a block at a time (the system's), not across blocks;
  - a step's file can't be opened; tapping a step only opens and closes it;
  - no app icon, and nothing for the iPad.
- **Not measured:** a very long transcript. Every row is built, as on the Mac; on a phone
  that may need to change.

**Step E, 2026-12-22: the composer, seen in the simulator only.**

- **`RapPhone/Views/PhoneComposer.swift`**, under the transcript: a field that grows to six
  lines, a round button that sends (or, while a turn runs and nothing is typed, stops it),
  and under it the mode and the model as menus, showing what the Mac says is in force.
- **What's typed is the Mac's turn.** It appears in the transcript when the Mac says it was
  posted, and is kept in the field if the Mac didn't take it. Sent while a turn runs, it
  waits in the Mac's queue and shows dashed, as on the Mac. A refusal is said in red above
  the field.
- **Nothing can be typed** while the Mac can't be reached or after it closed the
  conversation; the field says which.
- **The logic was step C's** and is tested there against the Mac's own service. The screen
  was exercised in the simulator against the sample Mac, which now takes a prompt, a stop,
  a model and a mode: a prompt sent by the composer's own code came back as the transcript's
  and its reply streamed (`docs/design/iphone-composer.png`). **Nobody has tapped it**: the
  simulator was driven by launch arguments, so the keyboard, the menus and the stop button
  under a finger are untried.
- **Not there:** slash commands, quotes, images, the reasoning effort, the prompt suggestion,
  Remote Control and the context ring (rows of the inventory, later).

**Step F, 2026-12-22: the request card, written and compiled but never seen.**

- **`RapPhone/Views/PhoneRequestCard.swift`** takes the composer's place while the agent
  waits: an orange-edged card with what's asked (a command, a file and what changes in it,
  a new file's start, a plan in Markdown, a question, or the provider's own title, summary
  and diff), then the Mac's choices as rows to tap, numbered, the first one lit. A request
  with no choices says it has to be answered on the Mac. Behind it: "2 more are waiting".
- **It goes when the Mac says the request is no longer waiting**, whether answered on the
  phone or on the Mac; a refusal is said on the card.
- **What the card says is `RapPhone/Logic/RequestContent.swift`**, worded as the Mac's card,
  and tested from requests as the Mac puts them on the wire (`PhoneRequestTests`, 6 tests).
  Answering both ways round is step C's and tested there.
- **Not seen, in the simulator or anywhere.** At 22:16 the Mac's Xcode was replaced by an
  update (27.3), and its simulator tools stopped ("CoreSimulator is out of date"): they
  need Xcode opened once to install its components, which asks for an administrator. The
  app builds for a device, unsigned. The sample Mac can ask each kind of request
  (`-RapSampleRequest bash`, `edit`, `plan`, `question` or `mac`) for when it can be run.
- **Different from the Mac's card:** no "Deny and tell Claude what to do instead" (typed
  text isn't a pick from a list; the device gets "Deny"), and a file's change is the first
  ten lines each way, as on the Mac, with no way to see the rest.

**Step G, 2026-12-23: notifications, written and compiled; none has arrived anywhere.**

- **Asked for at launch** (`RapPhone/App/PhoneNotifications.swift`): permission for alerts and
  sounds, and registration for push. The category `RAP_ATTENTION` has Approve and Deny, each
  needing the phone unlocked.
- **The subscription is Rap's own, `rap-attention-v1`** (`PhoneModel.subscribe`): a push
  when a Mac makes an attention record in the registry's zone, worded "<Mac> needs you"
  from the record's plain `hostName` (`RapPhone/Localizable.strings`). It is saved once per
  account, remembered under a key that carries the subscription's id, forgotten when the
  iCloud account changes, and tried again at each refresh until it is saved. The link's
  test app keeps `maclink-attention-v2`, so neither replaces the other's.
- **Approve and Deny** send the choice the Mac named for each
  (`LinkClient.answerFromNotification`). When there is none, or the request is gone, a
  second notification says "This one has to be answered in Rap."
- **A tap opens the app at that conversation** while its request waits, and at the list
  when it no longer does. Which Mac is read from the record's name
  (`AttentionNotice`, in `RapPhone/Logic`, with `PhoneNotificationTests`, 5 tests).
- **Coming back to the app takes down** the notifications whose requests no longer wait.
- **When notifications can't arrive** (declined, registration failed, the subscription not
  saved), a line at the foot of the list says so.
- **Found on the way:** `UIBackgroundModes` was never in the built Info.plist. A build
  setting can't write an array, so step A's `INFOPLIST_KEY_UIBackgroundModes` did nothing.
  It now comes from `RapPhone/Info.plist`, merged with the generated one; the built app's
  plist has it.
- **Not checked, and only a phone can:** that a push arrives at all (the App ID needs push
  and the container, from the first signed build), the alert's wording, the buttons, the
  tap, and what two apps subscribed to the same records do on one phone (two notifications,
  or one per app). That is step H's.
- **Left out:** the notification names the Mac and not the conversation or what's asked.
  Those are sealed in the record; showing them needs a notification service extension that
  shares the app's key, which is its own piece of work. Rows 70 to 73 (done, failed,
  terminals) still wait on a notice with no choices from rap-link.

**Step H, 2026-12-23: the first device session, and what it found.**

The link's agent ran it with the owner on an iPhone 15 Pro over Wi-Fi. Every check passed:
finding the Mac, replay and live, prompts both ways, stop, mode and model, the request card,
notifications, a Mac restart and an app restart. Not covered: cellular, a long transcript,
queuing a prompt while a turn runs. Its nine findings, and what was done about each:

1. **The card lit an "always" choice** (Grok lists it first). The lit one is now the
   one-time approval wherever it's listed, as on the Mac, and none when there isn't one
   (`RequestContent.usual`, tested). Seen in the simulator with Grok's four choices.
2. **Push wasn't registered in the first run, and the line said notifications were off
   when they were on.** Registration is asked at every launch and again on each return to
   the front until it succeeds; whether notifications are allowed is read from the system
   each time, not remembered from launch. Not reproduced here: a phone has to show it.
3. **The first launch didn't join the Mac until the prompts were answered.** The link now
   starts from the app's launch, not from the first screen (which isn't drawn until the
   prompts are gone), a first look in iCloud that fails is tried again every 5 s for a
   minute instead of waiting for the link's next look, and the question about
   notifications is put after the Macs have been looked for. The cause is a deduction, not
   something seen: a phone has to show it.
4. **Macs that will never connect said "Connecting…" forever.** A Mac that has given this
   phone no ticket isn't listed; one line under the list names such Macs and says what to
   do if one runs Rap.
5. **No sign when the Mac went away.** The state was shown (a grey line under the title,
   the composer off), too quietly to be seen. Now: an orange line "Not connected to
   <Mac>. What's here may be out of date. Trying again…", the transcript dimmed, the
   composer off. Seen in the simulator (`-RapSampleLost YES`).
6. **A few seconds from a notification's tap to the card.** Done: (b). The last three
   conversations left are kept as built, and opening one again asks only for what was
   missed; anything but a plain continuation (a Mac restart, a log cut short) reads it
   again (two tests over loopback). Not done: (a), drawing the card from the attention
   record before the Mac is reached. It is a second way to answer the same request, and
   worth measuring (b) first.
7. **A notification for a request already answered opened the list.** It opens the
   conversation when this phone saw the request waiting (remembered, the newest 40). When
   it never did (the app wasn't running), the record is gone and only the Mac is known:
   that needs the conversation's id in the open on the attention record, which is
   rap-link's.
8. **Step summaries were cut.** The closed line has two lines for the summary, and what
   follows it ("· 2 steps", "· failed") is never what's cut.
9. **"Grok 4.7" where the Mac said "Default · High".** The Mac now sends its menu's own
   words (`WireState.modelLabel`, optional, no new version) and the phone shows them, the
   effort included.

**After the re-check, 2026-12-23: rap-link 0.3.3.** The link's agent ran the nine findings
again on the phone at `f13cf9a`: all fixed. Then, for 0.3.3:

- **The pin** is 0.3.3 for both apps. In it: no gap for an attach from 0, a launch in the
  background connects as away (a lock-screen answer no longer held the next notification),
  and the attention record says its conversation in the open.
- **The subscription is `rap-attention-v2`**: it asks for that conversation id in the push
  (`desiredKeys`), and `rap-attention-v1` is deleted as it's saved. A tap then knows its
  conversation from the notification alone, even for a request the app never saw
  (finding 7, the rest of it). From an older Mac the push doesn't say, and the tap goes
  as before.
- **A log for timings**, Debug builds only: `Documents/rap-phone.log` on the phone
  (`RapPhone/App/PhoneLog.swift`), with each Mac's connection states, the list, opens,
  attaches (from which event), requests arriving, taps, front and away. Ids and counts,
  never a conversation's words.

**No answers from a notification, 2026-12-23: rap-link 0.4.0.** The owner's decision, after
the buttons showed on questions and plans they couldn't answer: "You always need to see what
is asked of you." A notification says the Mac needs you, and a tap opens the conversation at
its card. Gone: the phone's Approve and Deny and its "has to be answered in Rap" notice;
on the Mac, naming a quick approve and deny for each request (`RemoteAnswer.quick`) and its
tests. The step G and H records above say what was true then.

From the device at `b6e9114`: `rap-attention-v2` saved once Rap Debug had published a
request on 0.3.3 (a subscription can't ask for a field the schema hasn't seen, so the first
save failed and the retry at the next refresh did it; for Production the field goes with
the schema). A tap for a request the app never saw opened its conversation. Tap to card:
0.6 s with the app in the background, 5.8 s from closed, 3.9 s of that the link connecting
through iCloud.

**A tap while another conversation is open, 2026-12-23: fixed; rap-link 0.4.1.** On the
device at `96f84de` a notification for conversation B, tapped with A on screen, left A
showing: the path was replaced, but SwiftUI kept the screen, which chooses its conversation
only as it appears. Going back then closed B's id, and A stayed attached unseen. The
destination now has the route's identity, so B is a new screen. Seen in the simulator
(`-RapSampleSwitch YES`). 0.4.1 judges a connection on return to the front before telling
the Mac the phone is back (2.2 s saved after a suspension); nothing but the pin here.

**rap-link 0.5.0, 2026-12-23.** The `.id(route)` fix passed on the phone at `c93c76a`. With
0.5.0 the link no longer reattaches, by itself at launch, the conversations that were open
when the app last ran: the Mac was replaying transcripts to a phone that wasn't showing
them, and it was the redundant first attach after a relaunch. Only the pin changed here:
the phone always attaches with an explicit position. `MacSessions` still detaches an
attach nobody here opened, which an older link can make.

**rap-link 0.6.0, 2026-12-23.** On the Mac's network a cold connect no longer goes through
iCloud: the Mac keeps a listener for each approved device and says where in that device's
sealed ticket. The link's agent measured 1.9 s from app start to connected, against 6.4 s.
Only the pin changed here, and the phone's Debug log now says how each connect was made
(`route=local` is the standing listener). Rap Debug opens one more UDP listener per
approved device.

**rap-link 0.7.0, 2026-12-23.** 0.6.0 passed on the phone at `bbb5e37`: 1.4 to 2.4 s from
a cold start to connected on Wi-Fi, 1.8 s from a tap to the card with the app closed.
With 0.7.0 the Mac tells the link the moment a hosted conversation's request starts or
stops waiting (`Conversation.requestsChanged` → `LinkSessionService.attentionChanged` →
`LinkHost.attentionChanged()`), so the notification is published or withdrawn at once and
not at the link's next look, up to 3 s later; one test. On the phone, a Mac that has said it
doesn't run Rap is disconnected as well as hidden: the link was trying it at every launch.

**rap-link 0.8.0, and notifications taken down when answered on the Mac, 2026-12-23.** On
the phone at `a1b6d9b` the push came about 4 s after the Mac's chime (about 7 before), but
a request answered on the Mac left its notification up: the Mac deletes the record, and a
subscription for creations never says so. Now a second subscription,
`rap-attention-withdrawn-v1`, silent, fires on a record's deletion; its push wakes the app
in the background, which takes down that record's notification and nothing else, without
reading iCloud or touching the link (`PhoneNotifications`, `PhoneModel.withdrawn`). Silent
pushes are best-effort, so coming back to the app still clears what's stale. With 0.8.0 a
Mac names its contracts in each ticket, and the link never dials one that doesn't speak
Rap's; the app's own hide-and-disconnect stays as a guard.

**`2ab3231` passed on the phone, 2026-12-23**: the non-Rap Mac stays idle, and a request
answered on the Mac takes its notification down within a second, even with the app swiped
away. One thing from its log: both subscriptions were saved again 10 s into a launch,
because iOS says the iCloud account changed at most launches and the app forgot them each
time. They're now forgotten only when the account's id is a different one.

**A long transcript, 2026-12-23: measured, slow, fixed.** The link's agent measured the
link's part of replaying the most a Mac keeps (20,000 entries, 11.4 MB): 0.8 s on Wi-Fi,
about 2 s on cellular. The phone's own part was the unknown, and it was the problem. In the
simulator, against the sample Mac with a 20,000-event transcript of 1,250 turns
(`-RapSampleLong 20000`, some events in parts):

| | First 2,000 events | All 20,000 |
|---|---|---|
| Before | 43 s | not waited for |
| After | 0.08 s | **1.5 s**, twice |

- **Why:** each event was applied as it came, and each was a redraw of a transcript drawn
  whole. Now events are taken in batches 30 ms apart (`PhoneConversation.took` and
  `flush`; whatever else arrives, an attach's answer or a gap, takes what's waiting
  first), so a replay is a handful of changes to draw.
- **And the transcript draws its last 120 rows**, with "Show earlier · n more" above them
  adding 240 at a time. All 11,000 items at once is more than the phone should lay out,
  and the end is what's wanted. This is new behaviour for the owner to see.
- **The main thread** was never held longer than 0.29 s during the replay (a beat every
  20 ms, in the Debug log).
- **Not measured:** on a phone, which is slower than the simulator's Mac; memory; and
  "Show earlier" under a finger, including where the scroll lands after it.

**Earlier rows by themselves, 2026-12-23.** On the phone at `86dd018` the 20,000-event
replay took 1.32 s and scrolling was smooth, but "Show earlier" put its rows below the
button and left the view on the button. The owner's decision: earlier rows load by
themselves as you scroll up, with no button, and the view stays on the row being read.

- **How:** within three screens of the top of what's drawn, while scrolling up, 120 more
  rows are drawn above; the transcript grows by their height and the view is moved down by
  exactly that (`ConversationScreen.scrolled`). Seen in the simulator, scrolled from code a
  screen at a time for 60 screens (`-RapSampleScrollUp YES`): the distance from the end
  grew by the same 2,800 points every four screens, across each of three loads, and a load
  held the main thread 0.14 to 0.19 s.
- **A lazy list was tried for the earlier rows and thrown out:** it guesses the heights of
  rows it hasn't built and corrects them as it builds them. The transcript's height changed
  by tens of thousands of points while scrolling up, and the view was thrown back to the
  end.
- **A load costs more the more rows are drawn** (about 0.05 s more per 120 rows, in the
  simulator), since the rows aren't lazy. Far back in a very long conversation that will be
  felt. The window starts again at 120 rows each time the conversation is opened.
- **The holds that grew with the transcript** (138 to 249 ms on the phone, each longer than
  the last): every item added to the transcript copied the whole list, because a published
  property is only got and set. The transcript's items are now changed in place and
  published by hand, on the Mac too (40,000 appends: about 4 s before, a quarter of a
  second now). In the simulator the holds during the replay no longer grow.
- **Not checked:** under a finger. Moving the view while it's coasting may stop the
  coast at each load.

## Order of work

Each step ends with something the owner can see or run. Sizes are estimates.

| Step | What | Size | The owner sees |
|---|---|---|---|
| A | The app's shell: the target, signing, the device key, the link client. It finds Macs that speak `rap-session/1`, connects, lists conversations and keeps the list current. The phone's logic for the list, tested over loopback. | medium | "Rap" on the phone, listing the Mac's conversations by project, with working and waiting marks that change as the Mac does. |
| B | Decision 2 on the Mac: `Transcript` out of `Conversation`, shared sources, `seconds` on `turnEnded`. No change in behaviour. | medium | Nothing new. Rap Debug as it was; the tests pass. |
| C | The phone's logic for a conversation: follow, replay, live, the start-over rules. Tested over loopback against the Mac's own transcript. No screen. | medium | Test results. |
| D | The transcript screen, read-only: prompts, replies in Markdown, thinking, tool steps collapsed and opened, lines, the working line, the turn's time. | large | A conversation on the phone as Rap shows it, moving as the Mac works. A prompt typed on the Mac appears. |
| E | The composer: send, interrupt; the model and the mode. | small | A prompt typed on the phone runs on the Mac. |
| F | Requests: the card with what's asked and its choices; gone when answered on the Mac. One the phone can't answer says so. | small | Allow once, Always allow, Deny and a plan's choices work from the phone. |
| G | Notifications: registered for push; a "needs you" notification, and opening the app at that conversation. (Quick Approve and Deny were built, then removed: 2026-12-23.) | small | With the app away, the phone asks; a tap lands in the conversation. |
| H | A device session with the link's agent, against the seven points at the top. | small | The written result. |

A comes first so there is something on the phone at once, and because it needs the signing
that only the owner can unblock. B and C don't depend on A. D is the bulk of the work.

**One thing D needs that nobody has made: a design for the phone.** The Mac has its designs
(`PLAN.md`, "The designs"). I'd start from the Mac's Monospace look, one column, and show it
in the simulator before going far. If the owner wants to design it first, D waits on that.

## For the owner to decide

1. ~~The transcript model~~: shared (decided).
2. ~~The bundle id~~: `com.martyvasquez.rap` (decided). Still the owner's: the first build
   in Xcode, which makes the App ID's iCloud and push and the profile.
3. ~~`link-host` to `main`~~: merged (done).
4. **The phone's look:** the owner has ideas; they go in `docs/design/` or are told to
   Rap's agent before step D.
5. **The four exclusions marked "(owner to confirm)"** in the inventory (rows 15, 57, 75,
   78). Not needed for milestone 1.
6. **A terminal's size** (row 61). Not needed for milestone 1.
