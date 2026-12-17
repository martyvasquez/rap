# Activity: knowing when a run finishes or needs you

Written 2026-12-16, not started. Today a conversation shows its turn time
when it finishes, and a terminal beeps on its bell, but nothing tells you
when you're in another tab or another app. This plan settles `PLAN.md`'s
"Status dots: undecided" and brings back what Toasty's
`Notifications/Activity.swift` did, built from Rap's own sessions.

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

- **Tab indicators:** a spinner on unfocused working tabs, symbols for
  blocked ones, a badge for done or failed ones not yet seen.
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
Code 2.1.349 too), with no hook configured. Not yet watched live: run a
prompt in a Rex tab and open the eye popover.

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
projects) that is working, blocked, or has an unseen result, most urgent
first, with its project, name, state and how long ago. Clicking one goes
there. A filter field like the project popover's.

### A5. Settings

One "Activity" group in Settings: per state (blocked, done, error) whether
it shows a tab indicator, a notification, the Dock badge and a sound; a
sound volume. Defaults: indicators and badge on, notifications on for
blocked and error, sounds off.

### A6. Terminal programs (OSC 7501)

So `claude` or `codex` run in a Rap terminal tab shows up the same way:
read OSC 7501 in `VT.swift` (as OSC 133 is read for shell integration),
keep a status record per terminal, and feed the same indicators,
notifications and popover. Answer the capability query
(`]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth`)
so programs know Rap understands it. Follow the protocol's rules (read the
spec in Rex's docs first): a record survives its program's exit so a
`done` or `error` reported just before exiting is still shown.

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

- Does libghostty-vt hand Rap an OSC it doesn't handle itself (7501), or
  does Rap need to read it before passing bytes on?
- Notifications when Rap is active but the conversation isn't visible: on
  or off by default?
- Should a finished turn you were watching count as seen even when Rap was
  in the background for part of it?
