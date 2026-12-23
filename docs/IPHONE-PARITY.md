# Rap for iPhone: what the Mac does, and what the phone can do

Written 2026-12-22, from the code on `link-host` (`324f2b2`). The goal is the owner's: full
remote control of Rap from the iPhone, conversations and terminals, every Mac action inside
the app, with exceptions only for a technical reason or an Apple refusal, each written down.

This is the list every later step is drawn from. Nothing here is built by being listed.

**The rule from now on** (also in `docs/LINK.md`): a new Mac feature isn't finished until it
works over the contract, or has a row here saying why it's excluded.

## How to read it

| Column | Meaning |
|---|---|
| Status | **covered**: the contract (`rap-session/1`) carries it today. **to add**: it needs something. **excluded**: not planned, with the reason. |
| What it needs | The contract calls or events to add, and what the phone shows. "UI only" means the contract is enough. |
| Why excluded | Only for excluded rows. |
| Size | small, medium or large: the whole of it, contract, Mac side and phone UI. An estimate. |

"Covered" means the bytes cross and Rap's tests or the device session have seen them. It
doesn't mean a screen exists: the only client so far is the MacLink test app, in plain text.

Accepted limits, not rows: the Mac must be awake and reachable; the phone is notified only
through iCloud while its app isn't connected; a notification may just open the app.

## Counts

| Status | Rows |
|---|---|
| covered | 26 |
| to add | 46 |
| excluded | 6 |
| all | 78 |

Of the 46 to add, 26 are small, 18 medium and 2 large (images in a prompt, and seeing a
terminal). The transcript's own screen is the one large row among the covered: the bytes
cross, the screen is still to build.

Four of the six exclusions are proposals that need the owner's yes (rows 15, 57, 75, 78):
they aren't impossible so much as actions that only mean something at the Mac's screen, or
that end the connection they'd be asked over. They're marked "(owner to confirm)".

## 1. Projects, worktrees, tabs and panes

The phone's list today is every open conversation with its project's name. It knows nothing
of projects with no conversation open, of groups, of terminals, or of which tab holds what.

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 1 | The conversations that are open, by project, with title, agent, working and waiting | covered | `list`, `sessionsChanged`. UI: a grouped list. | | small |
| 2 | Projects as such: every project, its group, order, branch, the ones with nothing open | to add | A `projects` call: id, name, group, order, branch, parent (for a worktree). The list's summaries name a project by id. | | medium |
| 3 | Switch project (⌘P, filter, ⌘1…⌘9) | to add | Row 2, then UI only: the phone's own navigation. | | small |
| 4 | New project (choose a folder) | to add | `createProject(path)`, and a way to choose a folder on the Mac from the phone: `listFolder(path)`, folders only. | | medium |
| 5 | Rename, reorder, group and remove projects; new, rename, recolour and delete groups | to add | One call each over row 2's ids. | | medium |
| 6 | Worktrees: listed under their project, kept in step with git | to add | Part of row 2 (parent id). | | small |
| 7 | New worktree (type a branch), with ignored files copied | to add | `createWorktree(project, branch)`; the reply is the new project. Errors as text. | | small |
| 8 | Remove a worktree (with its warning when work would be lost) | to add | `worktreeRemoval(project)` for the warning's text, then `removeWorktree`. | | small |
| 9 | Tabs of a project, in order, with what each holds (conversation, terminal, split) and its name | to add | A `tabs(project)` call, or tabs inside row 2. Terminals get session ids (section 7). | | medium |
| 10 | Close a tab or a pane (stops its agent or shell) | to add | `close(session)`. The phone confirms when something is running, as the Mac does. | | small |
| 11 | Rename a tab, a pane, a conversation | to add | `rename(session, name)`. Conversations already cross their title in `state`. | | small |
| 12 | New tab, new terminal tab | to add | Rows 13 and 62. | | small |
| 13 | New conversation: in a project, with an agent, model, reasoning and mode | to add | `create(project, provider, model, effort, mode)`; the reply is the new session id. The descriptor's lists (agents that are on, each one's models) must be askable before a conversation exists. | | medium |
| 14 | A restored conversation starts its agent on the first prompt | covered | `send` starts it. | | small |
| 15 | Split, float, maximise, minimise, resize and focus panes; several windows; full screen; full-width conversations | excluded | | They arrange the Mac's screen. The phone shows one pane at a time and reaches every pane through the list, so no work is out of reach. (owner to confirm) | |

## 2. Reading a conversation

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 16 | The transcript: prompts, replies in Markdown, thinking, tool steps with their inputs and results, a subagent's steps under its tool, notices, warnings, errors, progress lines | covered | The events, case for case. UI: the Mac's transcript redrawn for a phone. | | large |
| 17 | It streams as the agent writes | covered | `blockStarted`, `blockDelta` (joined, up to 250 ms late), `reply`. | | small |
| 18 | The working line: "Thinking… 12s · ↓ 1.2k tokens" | covered | `messageStarted`, `inputDelta`, `outputTokens`, `status`, and each event's time. | | small |
| 19 | A restored or long conversation's history, and a turn in mid-stream when you arrive | covered | The attach's replay is built from the Mac's own items. | | small |
| 20 | The time and how long the turn took, under its last reply | covered | `turnEnded` carries `seconds` (added 2026-12-22, optional), and its date is when the turn's last reply finished. | | small |
| 21 | Items carried over from another agent, shown greyed | to add | They arrive as ordinary items. An optional `carried` flag on the events that make them. | | small |
| 22 | Images in a prompt | to add | Only their count crosses. See row 37. | | medium |
| 23 | Tool steps collapsed to one line; open one for each step, an Edit as − and + lines | covered | The `tool` event has the whole input (in parts if large). UI only. | | medium |
| 24 | A tool's own structured result | covered | Crosses when under 2 KB; the result's text always does. The Mac's views read the input, not this, for what they draw. | | small |
| 25 | File paths in a reply are links (open the file, or its diff) | to add | Which words are paths is decided on the Mac's disk. A `links` list on `reply`, or `resolve(paths)`; opening one needs row 56 or 57. | | medium |
| 26 | Copy a reply, or a whole turn | covered | UI only. | | small |
| 27 | Select text and quote it into the composer, with a comment | covered | A quote is text in the prompt. UI only. | | medium |
| 28 | How full the context window is | to add | An optional `contextPercent` in `state`. | | small |
| 29 | Background tasks the agent started | covered | `backgroundTasks`. | | small |
| 30 | Stop a background task | to add | `stopTask(session, task)`. | | small |
| 31 | The title, and whether it's working or waiting | covered | `state`, and the list. | | small |

## 3. The composer

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 32 | Send a prompt; one sent while a turn runs waits its turn | covered | `send`, `prompt` (queued), `promptTakenUp`. | | small |
| 33 | A prompt typed on the Mac shows on the phone | covered | `prompt`. | | small |
| 34 | Interrupt (esc) | covered | `interrupt`. "Interrupted" arrives as a line. | | small |
| 35 | Prompts taken back when stopped before the agent started | covered | `promptsWithdrawn`. | | small |
| 36 | The Mac's unsent draft, attachments and quotes | excluded | | Decided 2026-12-21: a device's prompt is its own turn and what's typed on the Mac stays there. Sharing a half-typed draft between two keyboards has no good rule. | |
| 37 | Attach images (paste, drop) | to add | A prompt with images is larger than one frame (64 KiB). `beginPrompt` / `promptPart` / `sendPrompt`, and the images back in `prompt` and `userPrompt` events, or fetched by id. Only for agents with the `images` capability. | | large |
| 38 | Slash commands: the agent's list, and running one | to add | The list crosses (`commands`). Not checked: that a command sent as text through `send` does what it does typed on the Mac (`post` and the Mac's `submit` differ). | | small |
| 39 | The agent's suggested next prompt, taken with Tab | covered | `suggestion`. UI only. | | small |
| 40 | Choose the model | covered | `setModel`, the lists in the descriptor and `state`. | | small |
| 41 | Choose the reasoning level | to add | `setEffort`; each model's levels and default in `WireModel`; the level in force in `state`. | | small |
| 42 | Choose the permission mode, and step through them (⇧⇥) | covered | `setMode`. | | small |
| 43 | Another agent before anything is sent (the tab becomes that agent's) | to add | `switchAgent(session, provider, model, effort)`. The session id changes: the reply names the new one. | | small |
| 44 | Claude Code's own Remote Control, on and off | to add | `setRemoteControl`; its state in `state`. | | small |

## 4. Requests: what the agent waits on

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 45 | A permission card: what it would do, the diff, the reason | covered | `permissionRequested`. | | small |
| 46 | Allow once, "Always allow …", Deny; another agent's own choices | covered | `respond`, by a choice's id. | | small |
| 47 | Answered on the Mac, it goes away on the phone, and the other way | covered | `permissionCancelled`. | | small |
| 48 | "Deny and tell Claude what to do instead" (typed) | to add | Optional `text` on `respond`, and a choice kind or flag saying it takes text. | | small |
| 49 | Approve a plan, in each way it can start, or keep planning | covered | The plan's text is in the request's input. | | small |
| 50 | One question with one answer | covered | Its options are the choices. | | small |
| 51 | Several questions, several answers to one, or an answer typed | to add | `respond` with `answers` (question to labels or text). The device says "answer on the Mac" today. | | medium |

## 5. Fork and handoff

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 52 | Fork from a reply (a new tab, the conversation up to there) | to add | `fork(session, entry)`; `reply` already carries the entry. The reply is the new session id. Only where the agent can. | | small |
| 53 | Continue in a new tab with another agent or model, from a reply or the whole of it | to add | `handOff(session, entry?, provider, model)`. | | small |

## 6. Git

Nothing of git crosses today. It belongs to a project, not a conversation, so it needs
calls of its own (and row 2's project ids).

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 54 | The Git button: branch, changed files, commits to push | to add | `gitStatus(project)`: branch, ahead and behind, each changed file with its counts, unpushed commits. A way to hear it changed. | | medium |
| 55 | Commit (all, or what's staged), with the message drafted by Claude; push; pull; check the remote | to add | `gitDraft`, `gitCommit(message, staged, push)`, `gitPush`, `gitPull`, `gitFetch`; progress and failure as text. | | medium |
| 56 | A changed file's diff | to add | `gitDiff(project, file)`. A diff can pass one frame: in parts, as events are. | | medium |
| 57 | Open a file in its app; show it in the Finder | excluded | | It opens a window on the Mac, where nobody is. Reading a file on the phone is a different feature (not one the Mac has); it isn't planned here. (owner to confirm) | |
| 58 | Copy the branch name | to add | Nothing of its own: UI only, once row 54 exists. | | small |

## 7. Terminals

Core, not optional: the owner has to see what's being produced. None of it crosses today.

What's known:
- **The transport is proven.** rap-link's first test contract carried terminal-like sessions
  (output bytes, input, resize, status) over the same event log and calls.
- **The phone can draw with the Mac's engine.** `Vendor/GhosttyVt.xcframework` has `ios-arm64`
  and `ios-arm64-simulator` slices beside the Mac's. The Mac's renderer (`TerminalRenderer`,
  `TerminalView`) is AppKit and would be rewritten for UIKit; the emulation wouldn't.
- **How the framework is tracked.** It is deliberately not in git: `scripts/build-ghostty-vt.sh`
  builds it from the Ghostty commit pinned in `Vendor/GHOSTTY_VT_VERSION` (which is tracked),
  and `scripts/release.sh` runs that when the framework is missing. In this checkout it's a
  link to the main checkout's copy, which the ignore rule (written for a folder) didn't
  match, hence the `??`; the rule matches a link too now. So it builds anywhere the script
  has been run (it needs zig), and stays out of git. The iOS slices are there because
  Ghostty's own build makes them; the script doesn't ask for them by name. When the phone
  starts using them, the script should check they're present.

One decision shapes it (row 61): a terminal has one size.

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 59 | See a terminal: its screen, live, as the program draws it | to add | A second kind of session beside conversations: the list names terminals; its events are output bytes (joined, as deltas are) and a first event that is the screen as it stands. Drawn by libghostty-vt on the phone. | | large |
| 60 | Type into it: keys, control keys, paste | to add | `terminalInput(session, bytes)`. A key row over the iOS keyboard (esc, tab, ctrl, arrows). | | medium |
| 61 | Its size | to add | Either the phone views it at the Mac's size (scaled, or panned), or the phone resizes it and the Mac's window follows. `terminalResize` if the second. The owner's call: it changes how a full-screen program looks on both. | | medium |
| 62 | New terminal, in a project's folder | to add | `createTerminal(project, directory?)`. | | small |
| 63 | Scroll back | to add | The log's retained output replays into the phone's own scrollback; how much is kept is a limit to set. | | medium |
| 64 | What's running in it: the program's title, the folder, working, blocked, done (OSC 7501) | to add | In the terminal's summary and a `state` event. | | small |
| 65 | Select and copy text | to add | UI only, on the phone's own screen. | | medium |
| 66 | Its name | to add | Row 11. | | small |
| 67 | An image or a file dropped onto it (its path typed) | excluded | | A path on the phone means nothing to the Mac's shell. Sending the file across is a feature the Mac doesn't have. | |
| 68 | Shell integration, the cursor setting, the theme | to add | Row 75 (settings). The theme is the phone's own. | | small |

## 8. Notifications and knowing what needs you

Rap has three kinds for a conversation and for a program in a terminal (Attention, Error,
Done), a Working list, and macOS notifications a terminal's program asks for. On the Mac
they are sounds and the dropdown; a conversation's are not macOS notifications.

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 69 | Attention: a conversation asks for permission or a choice | covered | The link's attention: one per waiting request, about 3 s after the app leaves the screen. No answer from the notification: a tap opens the card. | | small |
| 70 | Done: a conversation finished while you weren't looking | to add | **Needs rap-link:** an attention is a request with choices. A notice with none (a title, a line, the session to open) is new there. Then Rap publishes one where it raises `.done` today. | | medium |
| 71 | Error: a conversation failed | to add | As row 70, where Rap raises `.error`. | | small |
| 72 | A terminal's program: blocked, error, done (OSC 7501) | to add | Rows 59 and 70. Blocked has no choices to offer: it opens the terminal. | | small |
| 73 | A notification a terminal's program asks for (OSC 9, OSC 777) | to add | Row 70's notice, titled as the Mac titles it (the terminal and project, so a program can't pass for another), at most one every 2 s. | | small |
| 74 | The dropdown: Attention, Error, Done and Working, across every project; looking clears it | to add | Working and Attention are in the list today (phase, waiting). Done and Error not yet looked at need a field in the summaries, and `seen(session)` so looking on the phone clears it on the Mac. | | medium |
| 75 | A sound for each kind, and the volume | excluded | | They set the Mac's speakers. The phone's sounds are iOS's notification settings. (owner to confirm) | |

## 9. Settings, agents and the app itself

| # | Feature on the Mac | Status | What it needs | Why excluded | Size |
|---|---|---|---|---|---|
| 76 | Agents: which are on, the default one, what new conversations start with, each one's default mode; terminal notifications; shell integration | to add | `settings` and `setSetting`, for the ones that change what a remote action does. Needed by row 13. | | medium |
| 77 | Agent setup: is each installed, new enough, signed in; fix it (runs in a terminal) | to add | `agentStatus` to read it. Fixing it is typing in a terminal (rows 59, 60). | | small |
| 78 | "Use Rap from my other devices"; Check for Updates; Move to Applications; Quit | excluded | | Each ends the connection it would be asked over, or needs someone at the Mac: turning the link off cuts the phone off and can't be undone from it; an update restarts Rap behind Sparkle's own window; quitting can't be reversed from the phone. (owner to confirm, for updates and quit) | |
| 78a | A list of devices on the Mac, with Forget or Revoke for each | excluded | | Decided 2026-12-23, for version one: the switch is the control. On, every device on the owner's iCloud account sees this Mac; off, none do. No pairing, approving, revoking or forgetting. (`LinkHost.forget` and `revoke` exist if that changes. A forgotten device would be approved again at once, since Rap approves the account's devices by itself.) | |

The other two exclusions (rows 36 and 67) aren't marked for confirmation: row 36 was
decided on 2026-12-21, and row 67 has no meaning across two machines. Row 78 is one row for
four actions with the same reason.

## What the contract is missing, in one place

The rows above, gathered by what has to be added to `rap-session`:

- **Things that aren't a conversation:** projects and tabs (2, 9), git (54–56), terminals
  (59–64), settings (76, 77). The contract today is "a session is a conversation".
- **Making and removing:** create a conversation, a terminal, a project, a worktree; close;
  fork; hand off; switch agent (4, 7, 8, 10, 13, 43, 52, 53, 62).
- **More than a pick from a list:** typed answers and several questions (48, 51).
- **More than text in a prompt:** images, both ways (22, 37).
- **Small fields:** a turn's duration, carried items, context usage, effort, Remote Control
  (20, 21, 28, 41, 44).
- **From rap-link:** a notification with no choices (70–73). Calls and their replies must fit
  one 64 KiB frame, so anything large (an image, a diff) goes in parts by the contract's own
  means, as events do.

A kind added to an enum on the wire needs clients that already read unknown ones, or a new
contract version (`docs/LINK.md`, "Adding a kind"). Most of the above are new calls and
optional fields, which an older client never sends and ignores.
