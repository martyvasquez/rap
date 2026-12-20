# Rap: plan

A slim, native macOS front end for Claude Code, built from the parts of
Toasty worth keeping. Toasty (`~/Development/toasty`) stays untouched as the
daily driver; nothing here may change it.

Named **Rap** (2026-12-16). It began as "Claudia", a working name dropped
before sharing: a Claude front end called that could read as an Anthropic
product. Renamed throughout (app, bundle IDs `com.martyvasquez.rap…`, settings
keys, shell-integration variables, the GitHub repository); the milestone 0
gate output and the recorded test fixture keep the old name as records. The
local folder is still `~/Development/claudia`.

## Goals

- **Simple.** Fewer features and less code than Toasty, on purpose.
- **No Node, or no Rap.** Milestone 0 proves Swift can run `claude`
  without Node or the Agent SDK. If it can't, the project stops there.
- **Lean, fast, refined.** Native Swift, macOS 26. Requirements for a user:
  macOS and Claude Code, nothing else. **No Node.js.**
- **Keep the native conversation view.** It is the reason the app exists;
  the terminal is for terminal work, not for running agents.
- **Few features, done well:** projects and groups, conversations,
  terminal tabs, git. Dictation is not part of Rap; it becomes its own
  global app.

## Design

The look is the point as much as the features: simple, dark, modern, and it
should feel like building something. **Dark only**: one theme (Ink), no
light mode, no theme setting. Reference:
[`docs/design/reference-rex.png`](docs/design/reference-rex.png) (the Rex
app). What to take from it:

- **Near-black, low-chrome window.** No borders beyond what separates
  content; the content sits in one inset panel inside the chrome.
- **Two typefaces, split by role, as Rex does:** the system font for the
  app's own controls, monospace for content and anything code-like (see
  Typography below).
- **Tabs in the title bar**, one row next to the traffic lights; the
  active tab slightly lighter.
- **Project switcher as a pill** at the left of the title bar, opening a
  popover. Groups live in this popover.
- **Few, quiet controls** at the right of the title bar (icons only).
- **Restrained colour:** one accent (blue for links, code and the current
  selection) on greys; colour otherwise only for meaning (status, group,
  mode, errors).

### The designs

Canvas: https://claude.ai/code/artifact/d73dfb65-c7af-431a-a6e0-48e1018531ec
("Toasty without a sidebar", drawn for Toasty; read it with the artifact
tools). Two sets of three 1280×800 artboards:

- **The target: the "Monospace" set** (right-hand column):
  `Mono.dc.html` "Monospace, Rex-style", `MonoGroups.dc.html`,
  `MonoGit.dc.html`. Despite the name it now uses the two-typeface blend
  below.
- Since added to the canvas: `MonoPermission.dc.html` and
  `MonoQuestion.dc.html`, the permission prompt and Claude's questions in
  the monospace style. Read them before milestone 2.
- An earlier all-SF Pro set (`Main`, `Groups`, `GitPopover`) with the same
  structure, a 52 px bar, blue user bubbles and a rounder composer. Kept
  for reference only.

**Typography.** Rex itself works this way: its window draws with the
system font, and only its terminal panes are monospaced (checked in the
Rex app: no bundled text fonts, system and system-monospaced font calls).

| Role | Face | Examples |
|---|---|---|
| App controls | SF Pro, 13 px (12 for small labels) | project pill, conversation tab names, popover rows, group headers (600, 12 px), buttons, menus, the model menu, "1 commit to push" |
| Numbers in controls | SF Pro with tabular digits | `+3 ↑1`, ⌘1…⌘9, counts |
| Code-like text in controls | SF Mono, 11–12 px | branch names, file paths, A/M status, +/− counts, terminal tab names (`zsh`) |
| Content | SF Mono, 13/22 | the whole conversation panel: prompts, tool lines, replies, the composer and its hint row; commit message field |

**The window** (`Mono.dc.html`). **There is no sidebar.**

- **Title bar, 44 px**, in the chrome colour with no line under it:
  traffic lights; the project pill (folder icon, name, chevron; the
  canvas's orange dot waits on the status-dot decision below); the tabs; a +; then, alone on
  the right, the Git button.
- **Tabs** act like a browser's (MonoGroups, 2026-12-16): each 180 px
  until the bar runs out of room, then all shrink equally to 96 px, then
  the strip scrolls; names end in "…"; the + follows the last tab.
- **Tabs** are plain text, 13 px SF Pro, short names (`heading-rename`). The
  active tab gets a faint fill (white 8%), no border or shadow. A terminal
  tab has a `>_` icon and shows the shell (`zsh`) in SF Mono 12 px, in
  secondary grey.
- **Content** sits in an inset panel: 8 px from the window edges, radius
  10, a hairline border (white 9%), in the page colour, so the chrome
  frames it.
- **Conversation**, a centred column up to 760 px, 13/22 text:
  - the prompt as a row with a blue `❯` on a faint fill (white 5%),
    radius 8, not a bubble;
  - collapsed tool steps as one grey line: `⏺ Ran the release script… · 2
    steps`;
  - the reply indented 22 px under it; bold in white; list bullets as blue
    en dashes; inline code in light blue (`#60afff`) with no background;
  - the time under the turn, 12 px, white 40%.
- **Composer**: radius 10, a blue `❯` before the field; under it a hint
  row (`⏎ send  / commands  @ files`), then the model menu, attach
  (paperclip) and a square-ish send button (26 px, radius 7).

**Project groups** (`MonoGroups.dc.html`, reworked 2026-12-16 to be
minimal). The pill opens a 240 px dropdown in the field colour: "Filter or
create…"; groups as small grey headers, collapsible (Archive collapsed, with
a count); each project row is its name and ⌘1…⌘9, a check and a blue tint on
the current one. No branches and no group colours (the pill's folder is
grey). Then New Project… ⇧⌘N and New Group…. A project's context menu:
Open in New Window, Rename…, Move to Group ▸ (groups with colour swatches,
New Group…, No Group), Remove.

**Git** (`MonoGit.dc.html`). The title-bar button reads `main +3 ↑1`
(branch, changed files, commits to push) and fills when open. Its 420 px
popover, pinned to the right edge: branch and "1 commit to push"; the
changed files (A/M, path, +/− counts); a commit message field; Commit &
Push (blue), Commit, and a ⋯ menu. As `git commit` does, a commit takes
only what's staged when anything is ("Commit Staged": a partly staged
file keeps its unstaged changes, and files with nothing staged are
dimmed), else every listed change ("Commit All"). The status is read
again first, and nothing is committed if what would go in has changed
since it was listed (an agent's new file).

**Worktrees, as in Toasty** (`Rap/Projects/Worktrees.swift`). A project's
git worktree is a project of its own, shown in the switcher under it,
indented with the folder-git glyph (Lucide's folder-git-2; and a ⌘ number);
the pill shows that glyph in place of the folder, with the project's name: the Git
button names the worktree's branch, so the header doesn't say it twice
("project › branch" on hover). A pill's
name is at most 200 points wide, cut short with "…". Right-click a project: New Worktree…, a branch name
typed in place, then a "Creating…" row; it's made in
`~/Rap Worktrees/<repo>/<branch>` (a new branch from HEAD, or an existing
one), with the ignored files copied (not ignored folders; a
`.worktreeinclude` adds more), and opened. Right-click a worktree: Remove
Worktree… says what would be lost, then deletes its folder and branch
(never the main branch). Worktrees made elsewhere (git, Claude Code) show
up; those inside the project's own folder (a release script's checkout)
don't. Kept simple: no reordering, no merge, no setup commands.

**Tabs hold conversations and terminals.** A new tab (+, or ⌘T) is where
you choose: start a conversation or open a terminal in it. That empty new
tab isn't drawn yet.

**⌘1…⌘9, as in Rex.** With the project popover open, ⌘1…⌘9 jumps to a
project. Otherwise ⌘1…⌘9 switches tabs in the current project.

Palette, from the canvas (theme "Ink"; the canvas's "Graphite" alternative
is not used):

| Token | Ink | Use |
|---|---|---|
| chrome | `#0b0c0f` | window and title bar |
| page | `#111318` | content panel |
| field | `#1a1d23` | composer |
| floating | `#262a31` | popovers, menus |
| accent | `#0a84ff` | prompt marks, bullets, selection, primary button |
| link/code | `#60afff` | inline code |
| attention | `#ff9f0a` | needs input |
| text | white 85% / secondary 55% / faint 40% | |

### Differences from the canvas for Rap

The canvas was drawn for Toasty, so some of it doesn't apply:

- **Leave out** the Dictate button in the composer. "Remove from Toasty"
  becomes "Remove from Rap…" (2026-12-17: "Remove" alone read as if it
  might delete the folder; the folder is never touched).
- **Status dots: decided (2026-12-17), not as the canvas drew them.** No
  dots on project rows or the pill. Instead, after Rex: a spinner on a tab
  (and pane header) while Claude works, and a notifications dropdown under
  the eye in the title bar (⌘J) listing Attention, Error, Done (each with
  its own sound, chosen in Settings) and Working; ⌘1…⌘9 go to one. Built
  from Rap's own sessions, not Toasty's transcript-reading activity code.
  Details and what's next (OSC 7501 for terminals, macOS notifications, the
  Dock badge) in [`docs/ACTIVITY.md`](docs/ACTIVITY.md).
- **"Message drafted by Claude"** in the Git popover (wanted after all,
  2026-12-16): drafted when the popover opens with changes and no message,
  by a one-off `claude -p` on Haiku with no tools, hooks, MCP servers or
  saved session, from the diff and the recent commit subjects (so it
  matches the repo's style). Redrafted only when the changes differ;
  "Draft Again" forces it. About 2 s.

The conversation view's code starts from Toasty's (`ClaudeTypography.swift`,
`ClaudeStyle.swift`, `App/Theme.swift`) and is restyled to the monospace
set. Design decisions go in this section as they are made.

## What carries over from Toasty

Copy, don't fork: start from an empty repo and bring files in as each
milestone needs them, trimming what they reference. Paths are in
`~/Development/toasty/Toasty/`.

| Keep | From Toasty | Notes |
|---|---|---|
| App shell | `App/` (6.2k lines) | Trim: no browser, widgets, TeeUp, JetBrains handoff unless wanted. Sparkle updater can wait. |
| Projects, groups, worktrees | `Workspaces/` (3.5k) | Toasty calls them workspaces; Rap calls them projects, in the UI and in code. |
| Terminal tabs | `Terminal/` (2.5k), `Vendor/GhosttyVt.xcframework`, `Resources/ShellIntegration` | `scripts/build-ghostty-vt.sh` |
| Git | `Inspector/GitChanges.swift`, `GitActions.swift`, `DiffDocument.swift`, `DiffPage.swift`, `FilePage.swift`, `InspectorKit.swift` | |
| Process tracking | `Processes/` (0.7k) | `ProcessReaper` tags a conversation's processes. |
| Conversation view | `Claude/` (9.5k) minus `ClaudeAgent.swift`, `ClaudeSDK.swift` | The agent layer is rewritten (below). `ClaudeConversation.swift` (2k lines) parses SDK message shapes; the wire format is the same, so most of it survives. |

**Left behind:** `Widgets/` (9.9k), `Preview/` browser (4k, and with it
Claude's preview browser MCP tools; Claude in Chrome covers that), `TeeUp/`,
`Dictation/` (moves to its own global app), `Screenshot/`, most of `Debug/`,
`Resources/Bridge/` (the Node bridge and vendored SDK), `ClaudeSDK.swift`.
For now also `Notifications/Activity.swift` and `Inspector/ActivityTab.swift`
(activity and notifications); they may come back later.

Same tooling as Toasty: XcodeGen (`project.yml`), Swift 6, macOS 26.

## Architecture: Swift talks to `claude` directly

No Node, no Agent SDK at runtime. Rap starts the installed `claude` the
way the SDK does and exchanges newline-delimited JSON over stdin/stdout:

```
claude --output-format stream-json --verbose --input-format stream-json \
       --permission-prompt-tool=stdio --tools=default \
       --setting-sources=user,project,local \
       --include-partial-messages --replay-user-messages [--resume <id>]
```

Requests (`initialize`, `set_model`, `set_permission_mode`, `interrupt`,
`stop_task`, `get_context_usage`, `remote_control`) are `control_request`s;
permission prompts arrive as `can_use_tool` requests the other way.

The research is already done in Toasty; read these before writing the client:

- `toasty/docs/NO_NODE.md` §4 and §9.2: the protocol, the launch flags and
  environment, and POC 1, which proved everything except fork works from
  Swift (`toasty/docs/no-node-poc/1-direct-protocol/`).
- `toasty/docs/NO_NODE_REVIEW.md`, "Swift speaking the protocol directly":
  the rules the SDK follows that a Swift client must copy. Requests it leaves
  unanswered, `control_cancel_request`, `toolUseID` on every permission
  reply, redelivery of pending prompts from the `initialize` response, the
  duplicate `request_id` guard, environment variables, shutdown order
  (close stdin, SIGTERM after 2 s, SIGKILL 5 s later), error text.

The research was against Claude Code 2.1.322; milestone 0 rechecks it
against the installed version (2.1.348 as of 2026-12-15).

Put the client behind a small session protocol (`AgentSession`: start,
send, interrupt, respond to a request, set model and mode, a stream of
events) so a second agent can be added later without touching the views.

## Milestones

0. **Prove no Node. A go/no-go gate; nothing else starts until it passes.**
   A small Swift command-line program, not the app, that launches the
   installed `claude` directly and has no Node or Agent SDK anywhere.
   Toasty's POC 1 (`toasty/docs/no-node-poc/1-direct-protocol/`) did most of
   this against Claude Code 2.1.322; 2.1.348 is installed now, so rerun
   and extend it rather than trust it. It must show, against the installed
   version:
   - start a session, send a prompt, stream the reply (partial messages);
   - a permission prompt (`can_use_tool`) answered allow and deny, with
     `toolUseID`;
   - interrupt mid-turn;
   - set model and permission mode;
   - resume a session by id;
   - send an image;
   - shut down cleanly (close stdin, SIGTERM after 2 s, SIGKILL 5 s later),
     leaving no orphaned processes.

   **Pass:** all of these work. **Fail:** any of them needs Node or the SDK
   with no Swift workaround: stop the project and keep using Toasty. Fork
   is not part of the gate (it is wanted later, and its options don't need
   Node either). Write the result into this plan, with the version tested.

   **Result: PASS** on Claude Code 2.1.348, 2026-12-15, 14/14 checks on
   two runs (`gate/gate.swift`, output in `gate/results-2.1.348.txt`).
   Each check tests the effect (file written or not, reply content), not
   only the "success" reply. Notes for milestone 2:
   - With a background task running, closing stdin is not enough: `claude`
     needed the SIGTERM (exit 143), then cleaned up its own children. With
     none, it exits 0 when stdin closes. Keep the SDK's shutdown order.
   - The interrupted turn exits with `error_during_execution`, and the
     session keeps working afterwards: don't show that as an error.
   - The long turn waited 11–21 s before its first text; likely thinking,
     which the gate doesn't count. Check thinking deltas reach the view.
   - The gate still identifies as the SDK (`CLAUDE_CODE_ENTRYPOINT=sdk-ts`,
     `CLAUDE_AGENT_SDK_VERSION=0.3.319`). Decide whether Rap keeps that.
   - `claude` sent no other control requests and no cancels in these runs.
1. **Skeleton.** `project.yml`, app shell, one window styled per Design
   (title bar tabs, project switcher), projects and groups, terminal
   tabs. Usable as a terminal app.

   **Built** (2026-12-16; needs hands-on testing). Decisions made on the way:
   - **Window model.** A project's tabs belong to the project, not the
     window, and keep running while another project is shown. A project
     shows in one window at a time: opening it elsewhere brings its window
     forward (a terminal's view can only be in one place).
   - **Projects are Rap's own code** (`Rap/Projects/`), not a trim
     of Toasty's `Workspaces/`, which reaches into nearly every Toasty
     feature. The terminal (`Rap/Terminal/`) is Toasty's, copied with
     three references changed: cursor setting, page colour, preview links.
   - **The new tab** (not on the canvas): "Start a conversation" greyed out
     until milestone 2, "Open a terminal" on ⏎. Closing the last tab
     leaves a new tab, so a project always shows something.
   - **Shortcuts:** ⌘T new tab, ⌥⌘T new terminal tab, ⌘W close tab
     (asks if a program is running), ⌘P the project switcher, ⇧⌘N new
     project, ⌘N new window, ⇧⌘] / ⇧⌘[ and ⌃Tab to move between tabs.
   - **Restore on relaunch** works for terminals: each reopens as a fresh
     shell in the folder it was last in; windows come back with their
     project and frame. State is one JSON file in Application Support
     (the Debug build keeps its own).
   - **Title bar: content from 44 pt.** macOS offers a 40 pt (compact) or
     52 pt bar, and keeps the window buttons on its middle. The controls
     share the buttons' line (20 pt down); the content starts at 44, for room
     under the bar. Moving the buttons down to a 44 pt middle was tried and
     dropped: AppKit lays each out again on its own, and they ended up at
     different heights. `Theme.titleBarHeight` sets where content starts.
   - The Git button waits for milestone 3; status dots wait (see above).
2. **Conversations.** The Swift `claude` client behind `AgentSession`;
   the conversation view ported onto it. Streaming, permission prompts,
   model and mode menus, interrupt, resume, images. Restore open tabs and
   their conversations on relaunch (nice to have: terminals reopen as
   fresh shells in the same folder; conversations resume by session id).
   **In three steps:** (1) the client, (2) Rap's own conversation
   model, reusing Toasty's parsing of Claude Code's messages and
   transcripts but not its 2k-line model (TeeUp, widgets, preview tools,
   SDK fallback, Remote Control, quotes), (3) the views, per Mono,
   MonoPermission and MonoQuestion.

   **Step 1, the client: done** (`Rap/Agent/`). `ClaudeCodeSession`
   behind `AgentSession`, with the transport separate so tests can script
   it. 18 tests cover the SDK's rules (`Tests/AgentTests`), and a live test
   (`RAP_LIVE=1`) runs the real `claude` through it: prompt, streaming,
   stop, resume. Found on the way: the user's settings can start sessions
   in `auto` mode, so the model must read the mode from `initialize`
   (`current_permission_mode`), not assume `default`. Debug builds can
   record what `claude` writes, for replay tests (`RapRecordDir`).

   **Step 2, the model: done** (`Rap/Conversation/`, about 900 lines
   against Toasty's 2k). `Conversation` holds the transcript, the turn
   (queued prompts, interrupt, prompts withdrawn if stopped before the
   agent starts), permission requests, model and mode; `MessageReader`
   is Toasty's parsing of Claude Code's messages, `Transcript` reads a
   saved session for resume. Tested through the real client over the
   scripted transport (12 tests), plus the plan's **recorded replays**:
   `LiveConversationTests` records a real turn (`RAP_LIVE=1
   RAP_RECORD_FIXTURE=…`) with account details and the user's setup
   (skills, commands, hook output, paths) stripped, and `ReplayTests`
   replays it on every run. Re-record after a Claude Code update.

   **Step 3, the views: built** (`Rap/ConversationView/`). The
   transcript per Mono (prompt rows, tool steps collapsed to one line that
   opens, replies with the design's Markdown, time under each turn), the
   request card per MonoPermission and MonoQuestion (and plan approval in
   the same frame), the composer with mode and model menus, attach, paste
   and drop for images, stop. Tabs: a new tab starts a conversation on ⏎
   (t for a terminal); conversation tabs save their session id and resume
   with their history; quitting stops every `claude` at once. Seen working
   in the app against the real `claude`: a permission prompt, an edit, the
   reply, quit, relaunch, resume. Decisions:
   - **Full-width conversations** (View menu, an experiment, 2026-12-16):
     the transcript spans the window with the terminal's 20 pt margins, and
     the composer (or a request card) is a box across the panel, set in 8 pt
     from its edges as the panel is from the window. Off by default: the
     760 pt column.
   - **No key hints under the composer** (removed 2026-12-16 as clutter):
     the tooltips name the keys (send ⏎, stop esc, mode ⇧⇥).
   - **The mode** shows as a word left of the model menu, coloured by mode.
   - **Tab labels:** orange while Claude waits on you, brighter with a
     spinner for its icon while it works; no dots (see Status dots above).
   - **The agent starts on the first prompt**, not when a tab is shown:
     starting `claude` runs the user's SessionStart hooks and MCP servers,
     which looking at a tab shouldn't do (T3 Code avoids it the same way).
     The model menu uses the list saved from the last session that started
     (`ModelCatalog`); before any ever has, it says models appear after
     the first prompt.
   - **Rap identifies as the Agent SDK** (`sdk-ts`, the SDK version it
     copies), as T3 Code does by using the real SDK, plus
     `CLAUDE_AGENT_SDK_CLIENT_APP=rap`. Not a decision: update
     `ClaudeCodeSession.sdkVersion` when the rules are re-read from a newer SDK.
   - Not yet tried by hand: the question and plan cards, images in the app,
     the keyboard on the cards.

   No fork yet, but keep
   room for it: keep each transcript entry's uuid on its item, and leave a
   place in the item menu where "Fork from here" will go.
3. **Git.** Changes, diffs, git actions. Nothing else for now.

   **Built** (2026-12-16). `Rap/Git/` is Toasty's `GitChanges` (status
   reads take no index lock and never prompt), its diff parser, and
   actions: commit (everything listed: staged, unstaged, new), commit and
   push, push, pull, check remote. Nothing discards. `Rap/GitView/` is
   the title-bar button (`main +3 ↑1`, hidden outside a repository), the
   popover per MonoGit, and **diffs as tabs**: a file in the popover opens
   its diff in a tab (`± name`), with ↑↓ to step through the changed files;
   diff tabs aren't saved. Toasty's diff view kept its gutter, full-width
   tints and changed-word marks, without syntax colours (colour means
   added or removed here). Status refreshes every 4 s while the window is
   in front, and checks the remote when it comes forward. Git runs with
   the login shell's environment, so commit hooks find their tools. ⌘G
   opens the popover. Restyled (2026-12-16) to the project dropdown's look:
   field-coloured panel, small grey labels (branch and remote state; Changes
   and a count), 28 pt rows, a filter-like message box, and the actions as
   rows with their keys (⏎ on the default); Check Remote and Copy Branch
   Name on the branch label's right-click. 6 tests against throwaway repositories, including a
   pre-commit hook that refuses (its message shows, nothing is committed
   or pushed). Seen in the app on this repo; committing from the app not
   yet tried by hand.
4. **Toasty features wanted** (2026-12-16). Built:
   - **Copy and Fork on hover**: Copy on a prompt; Copy Response and Fork
     from Here beside a turn's time. A fork is a new tab with the
     conversation up to that reply; its first prompt starts `claude
     --resume <source> --fork-session --resume-session-at <entry>` (option B
     below: no JavaScript). The flag is hidden from `--help` but accepted on
     2.1.348. A cut before a compaction fails, and says so. A fork not yet
     started is saved and comes back on relaunch. Live test: a fork
     remembers what came before its cut and nothing after.
   - **Quoting, as Toasty does it** (`Conversation/Quotes.swift`,
     `ConversationView/QuoteViews.swift`): select reply text, then Return,
     ⌘', the Quote pill over the selection, or the menu's Quote in Reply.
     The quote's card opens over the composer with its comment field
     focused; Return goes back to the message, so you quote, comment, quote
     the next, and send them all. Closed cards show passage and comment on
     one line; click to reopen, × to remove. Sent as Markdown quotes with
     each comment under its quote, read back into cards in the sent
     prompt (resumed sessions too); clicking one scrolls to its source.
     Reply text is drawn by text views (SwiftUI's selectable text can't
     report its selection); one selection at a time across replies.
   - **Shortcuts**: ⌘P the project dropdown, ⌘G Git (Toasty had a sidebar,
     ⇧⌘S, not a dropdown). Tooltips name each control's key: the pill, Git,
     every tab (⌘1…⌘8, ⌘9 the last), new and close tab, send, stop, mode.
   - **Show in Finder** in the project dropdown's right-click menu.
   - **Open in the default app and Show in Finder** on a diff tab's bar and
     a changed file's right-click menu in the Git popover.
   - **Remote Control** (as /remote-control in the CLI): a phone in the
     composer's row, grey off, blue on, orange if it couldn't start. Its
     menu turns it on or off, and opens or copies the session's claude.ai
     link. The `remote_control` control request; `initialize` says whether
     it's available (hidden if not) and whether the user's settings start
     it with every session. Turning it on in a restored tab starts Claude
     Code. The tab's choice outlasts Claude Code restarting, not
     relaunching Rap. A prompt sent from the phone already shows, and its
     turn as working (MessageReader). 7 tests on a scripted transport; not
     yet tried against claude.ai by hand.
   - **Prompt suggestions**, as in Toasty: `initialize` asks for them
     (`promptSuggestions: true`); Claude Code's `prompt_suggestion` after a
     turn shows ghosted in the empty composer, in place of the placeholder,
     with "⇥ tab"; Tab fills the composer with it. Not with quotes waiting
     or a request showing; cleared when a prompt is sent, a turn starts
     (Remote Control's too) or Claude Code stops; a late one is dropped
     while a prompt waits. 4 tests on a scripted transport.

## Panes (merged 2026-12-16)

Each tab holds panes, as in Rex. Built so far (step 1):
- **Split right ⌘D, split down ⇧⌘D**: the new pane opens the chooser
  (⏎ conversation, t terminal). A tab's layout is a tree of splits
  (`PaneLayout`, tested), each pane its own rounded box 8 pt apart, the
  gaps draggable.
- **A header on every pane**: icon and title (`zsh ~/path`, the
  conversation's name); on the active pane, split right, split down,
  maximise (split tabs) and close, each tooltip with its key.
- **Maximise ⇧⌘↩**: the active pane fills the tab; again to restore.
- **⌘W** closes the active pane, then the tab. **⌥⌘ arrows** move between
  panes; a click makes a pane active.
- A conversation in a narrow pane takes the full-width layout.
- Split tabs are saved and come back on relaunch; old saved tabs load as
  one pane.

Step 2, float (built): ⌥⌘F or the header's float button turns a pane into
a card over the split (shadowed), moved by its header, resized by its
bottom-right corner, kept inside the tab; a click brings it to the front.
Its header: dock (back into the split, right of its last pane), minimise,
close. Minimised, it's a capsule in the tab's bottom-right corner; click to
restore. The split's last pane can't float; if it closes, the frontmost
floating pane takes its place. Floats are saved with the tab. Not built
(Rex's polish): morph animations, corner snapping, docking by drag.

## Claude Code setup check (2026-12-16)

At every launch, as in Toasty (without Node): Claude Code installed, at least
2.1.348 (what the protocol was checked against), and signed in. Silent when
all is well; otherwise a sheet with Fix in Terminal (install, update, sign in)
that closes itself once everything passes. Rap ▸ Check Agent Setup… (2026-12-17: was Check Claude Setup…) opens Settings ▸ Agents, every agent's state and its fix; the sheet stays for launch, when no agent that's on is ready.

New conversations start Claude Code at once, so the model menu and commands
are there before the first prompt; restored ones still start on their first
prompt. Full-width conversations are the default.

## Updates (2026-12-16)

Sparkle, as in Toasty. The released Rap checks
`github.com/martyvasquez/rap/releases/latest/download/appcast.xml` hourly; an
update downloads quietly and installs when Rap quits; Rap ▸ Check for Updates…
installs one now. The feed is signed with the "rap" EdDSA key in the login
keychain (public half: SUPublicEDKey in project.yml). Rap Debug never updates
itself (unless RapUpdateFeedURL names a test feed). Outside Applications, Rap
asks to move there first, since it can't update itself otherwise.

Releasing: `scripts/release.sh --publish` (signs, notarizes, writes the feed,
makes a GitHub release with Rap.zip, Rap.dmg and deltas). To publish on every
push to main, as Toasty does: `git config core.hooksPath scripts/hooks`.

## File paths in conversations (2026-12-16)

A path in Claude's replies (in backticks or not: `Rap/App/x.swift`,
`~/.claude.json`, `/abs/file:42`) is a link when the file exists (relative
ones from the project's folder; `:line` ignored), keeping its colour, with a
pointing hand. Click: shown in the Finder. Right-click: Show in Finder, Open
in its app, Copy Path. Tool steps on a file (Read, Edit, Write…) do the same
when expanded. `FileLinks` finds them (tested). Toasty never did this.

## Terminal names

Terminals are "Terminal 1", "Terminal 2"… in tabs, pane headers, capsules
and the window title: each takes the lowest number free in its project.
The header shows its folder beside the name; renaming overrides it.

## Renaming in place (2026-12-16)

Hold a name for half a second (without moving): it becomes a text field.
Return or clicking away saves; Esc cancels; an empty name goes back to the
automatic one. Projects and groups (in the dropdown), tabs, and pane
headers; Rename… is also in their right-click menus. A tab renamed keeps
its name whichever pane is active. Renaming a conversation also renames its
Claude Code session (`/rename`, sent when Claude is idle; its echo and
output aren't shown, and transcripts skip them). Names are saved.

## App icon

`Rap/Resources/Assets.xcassets/AppIcon.appiconset`: a white `>_` prompt on
a violet, pink and blue gradient, every macOS size made from the 1024 px
original. (It replaced the first icon, a four-point star, which was too close
to Gemini's.)

## Testing

- **Recorded replays from milestone 2.** Record real `claude` sessions as
  JSON lines and replay them against the client and conversation model, as
  T3 Code does (`~/Development/t3/t3code/apps/server/replays/`). This is how
  a Claude Code update that changes the protocol gets caught.
- **Protocol drift check (development only).** Keep the Agent SDK out of the
  app but available to a dev script that lists its control subtypes and
  diffs them per release. Users never need Node; only this check does.

## Open questions

- **Fork: option B is built** (above). Revisit if forking before a
  compaction matters. Toasty's "Fork from here" uses the SDK's `forkSession`. Options,
  from `NO_NODE_REVIEW.md`: `claude --resume --fork-session
  --resume-session-at` (no JavaScript, but fails for cut points before a
  compaction and loads a different context); the SDK's `forkSession` in a
  JavaScriptCore helper process (keeps fork exact, most work); or drop fork.
  First check whether `claude` now answers the `fork_conversation` control
  request locally (it returned "unsupported" in 2.1.322).
- **Transcript reading.** Toasty parses `~/.claude/projects/*.jsonl`
  itself. Claude Code may move to another store (`CLAUDE_CODE_HOVER_REST`
  in the review). T3 Code reads history through the SDK instead; without
  the SDK, keep the parser in one place so it is easy to replace.
- **Codex later.** `codex app-server` is JSON-RPC over stdio from a native
  binary, so it fits the same shape. The schema can be generated with
  `codex app-server generate-json-schema --experimental --out <dir>`.
  Plan mode, user questions and dynamic tools are experimental there.
  Not before the Claude client is solid. Planned in
  [`docs/CODEX.md`](docs/CODEX.md) (2026-12-16, not started).
- **Name**: settled as Rap (2026-12-16).
