# Activity: knowing when a run finishes or needs you

Written 2026-12-16; first round built (below). Today a conversation shows its turn time
when it finishes, and a terminal beeps on its bell, but nothing tells you
when you're in another tab or another app. This plan settles `PLAN.md`'s
"Status dots: undecided" and brings back what Toasty's
`Notifications/Activity.swift` did, built from Rap's own sessions.

## Built: first round (2026-12-16, branch `activity`)

Decided with Marty: a notifications dropdown like Rex's, a spinner on
working tabs, a sound per kind. Nothing else yet.

- **Spinner** in place of the icon on a tab whose conversation (any of its
  panes) is working, and on the pane's header. On every tab, the one
  you're on too. Tabs aren't coloured for attention by this (the existing
  orange label while Claude waits on you is unchanged).
- **Notifications:** a conversation that finishes (Done), fails (Error) or
  asks for permission or a choice (Attention) while its pane isn't in front
  of you (the active pane of the selected tab, in the key window, Rap
  active) plays that kind's sound and is listed in the dropdown. One per
  pane, the latest. In front of you: its sound, no entry. A turn you stopped,
  or a tab closing, says nothing. Several at once: one sound.
- **Cleared** when its pane is focused, however you get there; clicking it
  (or ⏎) goes to its project, tab and pane. Closed panes drop out.
- **The dropdown:** the eye in the title bar, left of Git, with the count
  beside it; ⌘J (View ▸ Notifications…). Grouped Attention, Error, Done;
  each row the kind's badge, the conversation's name, its project, how
  long ago and its key; the highlighted row filled blue. No filter (2026-12-17:
  not needed). While it's open, ⌘1…⌘9 go straight to the nth row's pane, as
  in the project dropdown; ↑↓ and ⏎ too. "No notifications" when empty.
- **Working** (2026-12-17), last in the dropdown: every conversation
  running now, any project, longest running first, with how long it's been
  going and a spinner. No sound, not in the eye's count, not cleared by
  looking; it leaves when the turn ends (then Done, if you weren't looking).
  One asking you shows under Attention instead. A new turn clears the
  pane's old Done or Error. ⌘1…⌘9 number through it.
- **Settings window** (Rap ▸ Settings…, ⌘,), one page: a sound for each
  kind (any system sound, or None; picking one plays it; ▶ to hear it) and
  a volume. Defaults: Glass (Done), Basso (Error), Ping (Attention), 60%.
- Code: `Rap/Activity/` (`NotificationList` holds the rules, tested;
  `ActivityCenter` ties them to panes and plays sounds;
  `ActivityPopover`), `Conversation.alerts`, `Rap/App/SettingsWindow.swift`.
  12 tests: the rules, and which alert a conversation raises.
- Not in this round: OSC 7501 for programs in terminals (next phase), macOS
  notifications, the Dock badge, Rex's other settings.

## Built: terminals (2026-12-17, branch `terminal-activity`)

A6 and terminal notifications, on libghostty-vt's own callbacks (see Open
questions):

- **OSC 7501:** each terminal keeps its program's records
  (`ProgramStatus`, by the header's rules: a report replaces its record,
  `clear` takes it and its children, working and blocked go at a new prompt
  or when the program exits, done and error stay until you look, at most
  256). Their most urgent state (blocked, error, done, working) feeds what
  conversations already have: the spinner on the tab and the pane header,
  the dropdown (Working; Attention, Error, Done with the kind's sound), and
  clearing when you look. The row reads the terminal's name, then the
  project and what the program says ("claude-code · Waiting for
  approval"), cleaned of invisible formatting characters. libghostty-vt
  answers programs asking whether Rap understands OSC 7501.
- **OSC 9 and OSC 777:** a macOS notification, when the terminal isn't in
  front of you, titled with the terminal's name and project (so a program
  can't pass for another), the program's title under it; clicking it goes
  to the terminal. At most one every 2 s per terminal. macOS asks for
  permission the first time. Settings ▸ Terminal notifications turns it
  off (on by default).
- Not done: OSC 9;4 progress (libghostty-vt reports it too), and a
  progress pie.
- Tests: the record rules, the alerts, the text cleaning (8). Checked in
  Rap Debug with `-RapDebugTerminalStatus` (working, then blocked, then
  done, then OSC 9, written into a background terminal). Seen working by
  hand with a real `claude` (Claude Code 2.1.351, app `claude-code`) and
  `codex` (0.178.0) in a Rap terminal (2026-12-17): Working while they run,
  then Done with its sound.

## The reference: Rex

Rex 1.0.1 (installed in `/Applications`, docs at
<https://www.superlogical.com/rex/docs/what-is-rex>) builds this on its
**Program Status Protocol** (`build/program-status.md` in its docs): a
program in a terminal writes OSC 7501 to say it is `idle`, `working`,
`done` (finished, not yet seen), `blocked` (waiting on the user, kind
`permission`, `question` or `auth`), `error`, or `clear`s its record. The
protocol leaves how to show it to the terminal, and says notifications and
sounds should be rate-limited.

What Rex shows, from its settings (each can be turned on or off, per
state):

- **Tab indicators:** working dots while a program runs, a progress pie
  when it reports progress, and a needs-attention dot and message when it
  is blocked or failed; a badge for done or failed ones not yet seen. A
  "Use color for tab icons" setting chooses when tab icons draw in color.
  (Read from Rex's settings text, not yet seen on screen.)
- **Animated blocked tabs:** the icon bounces and the message scrolls; off
  leaves only the badge.
- **Notifications** while Rex is in the background; clicking one opens the
  program's tab.
- **Dock badge:** how many tabs have a blocked, failed or finished program
  you haven't seen.
- **Sounds** for blocked, error and done, with a volume setting.
- **The eye popover** in the title bar: every program reporting a status
  ("No processes are reporting activity" when none), with a filter.

**Claude Code and Codex already report it.** Both binaries contain the
OSC 7501 sequence (Codex 0.177.4: `]7501;state=…`, `state=clear`; Claude
Code 2.1.349 too), with no hook configured. Seen live for Claude Code
(2026-12-16): a finished `claude` turn in a Rex tab showed under Done in
the eye popover. Codex not yet watched.

## Rap's states

A conversation already knows everything Rex's protocol carries, without
OSC 7501:

| Rex state | Rap conversation |
|---|---|
| working | `phase == .working` |
| blocked (permission / question) | `needsInput` (`requests` not empty); the request says which kind |
| done | the turn ended (`turnRunning` false, `endsTurn` on the last reply) |
| error | the turn ended with an error item, or the agent exited (`AgentEvent.exited` with an error) |
| idle | `phase == .idle`, and the last result was seen |

Add one thing: **unseen.** A conversation's done, blocked or error state is
unseen until its pane is shown in the key window. Seeing it clears the
badge; the state stays in the popover until the next turn.

The same states come from Codex once `docs/CODEX.md` C1 lands
(`turn/completed`, approval requests, `error`), so build on `Conversation`,
not on Claude Code's messages.

## What to build

### A1. Tab and project indicators

- On a conversation tab that isn't showing: a spinner while working; the
  attention colour (`#ff9f0a`, already in the theme) when blocked; a dot
  when done and unseen (accent blue), red when it failed.
- The project pill and the project popover's rows show the most urgent
  state of their tabs (blocked, then error, then done, then working).
- Panes in a split: the indicator goes on the pane's header too.

### A2. Notifications

- `UNUserNotificationCenter`, only while Rap isn't the active app (or the
  conversation isn't visible, as a setting).
- Title: the conversation's name; body: for blocked, what it asks ("Allow
  Bash: `git push`?"); for done, the first line of the reply; for error,
  the error.
- Clicking opens Rap at that project, tab and pane.
- Rate-limited, as the protocol asks: one per conversation per state
  change; group them by conversation.
- Ask for permission the first time one would be sent, not at launch.

### A3. Dock badge and sound

- `NSApp.dockTile.badgeLabel`: the number of conversations blocked, failed
  or finished and unseen. Blocked can also bounce the Dock icon once
  (`requestUserAttention(.informationalRequest)`).
- A short sound for blocked and for done (system sounds, quiet by
  default), off by default.

### A4. Activity popover

An eye button in the title bar, as in Rex: every conversation (all
projects) that is working, blocked, or has an unseen result. Clicking one
goes there.

For reference, Rex's (screenshots of Rex 1.0.1, 2026-12-16; a reference,
not a spec):
- A dropdown under the eye, in the project dropdown's style: rounded
  panel, the eye button highlighted while it's open.
- **Grouped by state**, each group under a small grey label ("Done");
  groups in order of urgency (Blocked, Error, Working, Done; only Done
  was seen).
- **A row per program:** the tab's icon in a small rounded square, its
  name on the first line ("Rex indicators and notifications", the
  conversation's name), a grey second line under it (`electric-glade` in
  Rex; in Rap, the project's name), and how long ago at the right
  ("10m"). The selected row is filled with the accent colour.
- **A Filter field at the bottom**, with a filter icon, like the
  project dropdown's.
- None reporting: "No processes are reporting activity".
- **The filter's menu** (clicking its icon): which hosts (All Hosts,
  Online Hosts, This Mac; Rex runs programs on remote hosts too), Show
  Idle Processes, and Group by Session or Group by Priority (by state,
  as above). Rap has no remote hosts; the idle and grouping choices
  could carry over, with Group by Project in place of Session.

For Rap, ↑↓ and ⏎ as in the project dropdown, and a shortcut for the
eye with its key in the tooltip.

### A5. Settings

For reference, Rex's Settings ▸ Notifications (screenshots of Rex 1.0.1,
2026-12-16; a reference, not a spec). Rap has no Settings window yet;
this would be its first page.

**The page:**
- Badge Dock icon, Play sounds, and a Sound volume slider: the switches
  over everything, above the per-state rows.
- One row per state, **Working, Blocked, Error, Done**, each with its
  icon (blue dots, orange no-entry sign, red warning triangle, green
  check) and, under its name, what is on for it ("Tabs, Notifications,
  Dock Badge, Sound"; "Tabs" alone for Working). The row opens the
  state's page, with a back button in the title.
- Include idle processes in activity (whether the eye popover lists
  idle ones).
- Animate blocked tabs: "Bounce the icon and scroll the message. The
  badge always shows."
- System Notifications: Terminal notifications, "Programs can send
  notifications with OSC 9 or OSC 777." For Rap, with A6.

**A state's page:**
- Enable status, with the state's icon and one line: "Shown when a
  program is busy or reports progress" (Working), "…needs you to
  respond" (Blocked), "…finishes a task" (Done), "…reports that
  something went wrong" (Error). Off turns the state off everywhere.
- Show activity in tabs, Show system notifications, Badge Dock icon.
- Play sound, and when it's on a Sound picker with a ▶ to hear it
  (Rex's defaults: Attention for Blocked, Success for Done, Error for
  Error). Working has no picker.

**Defaults** (Rap's, not necessarily Rex's: the screenshots show one
user's settings): Working shows in tabs only; Blocked, Error and Done
show in tabs and badge the Dock; notifications on for Blocked and
Error; sounds off; Animate blocked tabs on.

### A6. Terminal programs (OSC 7501)

So `claude` or `codex` run in a Rap terminal tab shows up the same way:
read OSC 7501 in `VT.swift` (as OSC 133 is read for shell integration),
keep a status record per terminal, and feed the same indicators,
notifications and popover. Answer the capability query
(`]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth`)
so programs know Rap understands it. Follow the protocol's rules (read the
spec in Rex's docs first): a record survives its program's exit so a
`done` or `error` reported just before exiting is still shown.

**Terminal notifications (OSC 9, OSC 777)**, a separate, simpler path, in
the same phase. Rex's docs list the setting "Terminal notifications: Let
programs send native notifications with OSC 9 or OSC 777" (confirmed
2026-12-17). These are the older conventions many programs already use:
`ESC ] 9 ; message BEL` (iTerm2's) and `ESC ] 777 ; notify ; title ; body
BEL` (rxvt's). Rap would show each as a macOS notification (title: the
terminal's name, or the one given), clicking it opens that terminal; on by
default, a switch in Settings. Unlike OSC 7501 they carry only a message,
no state, so they don't feed the spinner or the dropdown. They need the
macOS notifications permission, asked for the first time one arrives.

## Order

A1 and A3 first (small, all from `Conversation`), then A2, A4 and A5, then
A6. A6 is independent of the rest and can come any time.

## Testing

- Unit tests drive a `Conversation` with a scripted session through
  working, blocked, done and error and check the indicator state, the
  unseen flag and the badge count.
- Notifications through a small protocol so tests can check what would be
  sent and the rate limit, without `UNUserNotificationCenter`.
- A6: feed recorded OSC 7501 output (from `claude` and `codex` run in a
  terminal) through `VT`.

## Open questions

- ~~Does libghostty-vt hand Rap an OSC it doesn't handle itself (7501), or
  does Rap need to read it before passing bytes on?~~ **Neither (checked
  2026-12-17 in the vendored build, commit 298f8ec):** libghostty-vt parses
  them itself and calls back, as it does for OSC 133. `OPT_PROGRAM_STATUS`
  gets each valid OSC 7501 report already decoded (state, kind, progress,
  id, app, title, message; the base64 `msg` decoded, control characters
  gone) and answers the capability query when it's installed, since Rap
  sets `OPT_WRITE_PTY`. `OPT_DESKTOP_NOTIFICATION` gets OSC 9 and OSC 777
  (title, body). `OPT_PROGRESS_REPORT` gets OSC 9;4 progress. The terminal
  keeps no records: Rap keeps them, by the rules in the header (a report
  replaces its record; `clear` removes it and its children; working and
  blocked records go at a new prompt or when the program exits; done and
  error stay until seen; at most 256). Its advice for text shown outside
  the terminal: strip invisible formatting characters and say which
  terminal it came from.
- Notifications when Rap is active but the conversation isn't visible: on
  or off by default?
- Should a finished turn you were watching count as seen even when Rap was
  in the background for part of it?
