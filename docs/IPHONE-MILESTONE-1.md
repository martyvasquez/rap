# Rap for iPhone, milestone 1: a conversation, both ways

Written 2026-12-22. **A plan: nothing here is built.** The owner reviews it first.
`docs/IPHONE-PARITY.md` is the whole list; this is its first slice.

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

Proposed. It shares the contract by path, the transcript model by source (decision 2), and
one `project.yml`.

| | Proposed |
|---|---|
| Target | `RapPhone`, sources in `RapPhone/`, its own scheme. The `Rap` scheme, the release script and the Mac's build settings don't change. |
| Platform | iOS 18 (rap-link and the contract package need it). iPhone only for now. |
| Name on the phone | "Rap" (the owner's call) |
| Bundle id | `com.martyvasquez.rap.ios.debug`, beside the Mac's `com.martyvasquez.rap.debug` |
| Team | `G88C7HMHUJ` |
| Entitlements | As the MacLink test app's: iCloud container `iCloud.dev.maclink`, CloudKit, `aps-environment: development` |
| Device key | Keychain, service `<bundle id>.link`, as the Mac names its own |
| Links | `RapSessionContract` (path); from rap-link 0.2.3, exact: `RapLinkCore`, `RapLinkDiscovery`, `RapLinkQUIC`, `RapLinkClient` |
| Info.plist | The local-network sentence and remote notifications in the background, as the MacLink app has them |

**Needs the owner:** a new bundle id needs an App ID with iCloud (that container) and push,
and a development profile. Automatic signing should make them on the first build with the
owner signed in to Xcode; I can't do that part.

It will be a second device beside the MacLink test app on the same phone: each has its own
key, and both can follow the same Mac. The test app stays the link's instrument.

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

### 4. Nothing is needed from rap-link

Milestone 1 uses 0.2.3 as it is. For later, already in the inventory: a notification with no
choices, for "done" and "error" (rows 70–73).

### 5. `link-host` and `main`

Milestone 1 doesn't need a merge: the phone talks to Rap Debug built from this branch.

But decision 2 changes `Conversation`, which work on `main` also touches. `link-host` is 11
commits ahead of `main` and none behind today, so it merges cleanly now. The host is Rap
Debug only and off by default. **Recommended: merge `link-host` to `main` before step B, or
do step B on `main`.** The owner's call.

## The phone's own logic

Separate from the screens, and where the link's rules live. Everything the MacLink app's
`RapHost.swift` learned on the device goes here, rewritten for this app:

- one `WireEventAssembler` per conversation, events in order;
- start over (attach from 0, throw away what was built) when `launch` differs on any
  `attached`, or the attach says truncated;
- the link starts over by itself when a log was made again (rap-link 0.1.2); events from an
  attachment being replaced are dropped (0.2.3 does this in the client);
- the models and modes from the descriptor, replaced by a `state` that carries them;
- a request's choices offered by label whatever their kind; a quick answer only where the
  Mac names one;
- a kind or an update it doesn't know is skipped, not fatal.

It's Foundation only, so it's compiled into RapTests and tested on the Mac.

## The tests, and what's checked where

| Where | What |
|---|---|
| **RapTests on the Mac, no device** | The reducer, as now (no behaviour change is the test of decision 2). The phone's logic against the real `LinkSessionService` through `LoopbackLink`, with a scripted agent: the list; follow, replay equals the Mac's transcript; live turns; a request answered each way round; send, interrupt, mode, model; a large event; a dropped connection resumed; a log made to truncate; an `attached` under another `launch`. |
| **Not reachable there** | A restart of the host under the same session id (a new log, a new `launch`, the link's own start-over). `LoopbackLink` is one host for its life. The phone's rule for it is tested by handing it the `attached` such a restart produces; the real thing is seen on the device. |
| **The simulator** | The screens. A Debug-only "sample Mac" inside the app (a `LoopbackLink` around a scripted conversation; rap-link's host library builds for iOS) gives a list and a live transcript with no Mac, for looking at layout, Dynamic Type, dark and light, and for screenshots. |
| **Not tried in the simulator** | The iCloud registry, QUIC to the Mac, and push. The simulator may do the first two with an iCloud account signed in; I haven't tried and don't plan to rely on it. |
| **The device** | Everything real: discovery through iCloud, the connection over Wi-Fi and cellular, the notification with the app away. With the owner and the link's agent, as the device sessions so far. |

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
| G | Notifications: registered for push; a "needs you" notification, its quick Approve and Deny, and opening the app at that conversation. | small | With the app away, the phone asks; a tap lands in the conversation. |
| H | A device session with the link's agent, against the seven points at the top. | small | The written result. |

A comes first so there is something on the phone at once, and because it needs the signing
that only the owner can unblock. B and C don't depend on A. D is the bulk of the work.

**One thing D needs that nobody has made: a design for the phone.** The Mac has its designs
(`PLAN.md`, "The designs"). I'd start from the Mac's Monospace look, one column, and show it
in the simulator before going far. If the owner wants to design it first, D waits on that.

## For the owner to decide

1. **The transcript model:** (a) shared, as recommended, or (b) a second reducer.
2. **The app's name and bundle id**, and making the App ID and profile (first build in Xcode).
3. **`link-host` to `main`** before the refactor, or the refactor on `main`.
4. **The phone's look:** start from the Mac's, or a design first.
5. **The four exclusions marked "(owner to confirm)"** in the inventory (rows 15, 57, 75,
   78). Not needed for milestone 1.
6. **A terminal's size** (row 61). Not needed for milestone 1.
