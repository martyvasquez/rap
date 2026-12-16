# Claudia: plan

A slim, native macOS front end for Claude Code, built from the parts of
Toasty worth keeping. Toasty (`~/Development/toasty`) stays untouched as the
daily driver; nothing here may change it.

Working name only. If the app is ever shared or published, rename it first:
a Claude front end called "Claudia" could read as an Anthropic product.

## Goals

- **Lean, fast, refined.** Native Swift, macOS 26. Requirements for a user:
  macOS and Claude Code, nothing else. **No Node.js.**
- **Keep the native conversation view.** It is the reason the app exists;
  the terminal is for terminal work, not for running agents.
- **Few features, done well:** workspaces and groups, conversations,
  terminal tabs, git. Dictation is not part of Claudia; it becomes its own
  global app.

## Design

The look is the point as much as the features: simple, dark, modern, and it
should feel like building something. Reference:
[`docs/design/reference-rex.png`](docs/design/reference-rex.png) (the Rex
app). What to take from it:

- **Near-black, low-chrome window.** No visible panels or borders beyond
  what separates content; the content runs edge to edge.
- **Tabs in the title bar** as rounded pills with an icon per kind
  (conversation, terminal, other agent), one row, next to the traffic
  lights. The active tab is a slightly lighter pill.
- **Workspace switcher as a pill** at the left of the title bar, opening a
  popover: filter-or-create field, workspaces with ⌘1, ⌘2…, New Session
  ⌘N. Groups belong in this popover. Decide in milestone 1 whether Toasty's
  workspace sidebar survives at all or the popover replaces it.
- **Few, quiet controls** at the right of the title bar (icons only).
- **Restrained colour:** one accent (blue for links, code and the current
  selection) on greys; colour otherwise only for meaning (mode, errors).

The conversation stays the native view, not a terminal; the reference sets
the window, tabs and switcher, and the overall mood. Typography and layout
of the conversation itself start from Toasty's (`ClaudeTypography.swift`,
`ClaudeStyle.swift`, `App/Theme.swift`) and get restyled to match. Design
decisions go in this section as they are made.

## What carries over from Toasty

Copy, don't fork: start from an empty repo and bring files in as each
milestone needs them, trimming what they reference. Paths are in
`~/Development/toasty/Toasty/`.

| Keep | From Toasty | Notes |
|---|---|---|
| App shell | `App/` (6.2k lines) | Trim: no browser, widgets, TeeUp, JetBrains handoff unless wanted. Sparkle updater can wait. |
| Workspaces, groups, worktrees | `Workspaces/` (3.5k) | |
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

No Node, no Agent SDK at runtime. Claudia starts the installed `claude` the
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

The research was against Claude Code 2.1.322; recheck it against the
installed version before building on it.

Put the client behind a small session protocol (`AgentSession`: start,
send, interrupt, respond to a request, set model and mode, a stream of
events) so a second agent can be added later without touching the views.

## Milestones

1. **Skeleton.** `project.yml`, app shell, one window styled per Design
   (title bar tabs, workspace switcher), workspaces and groups, terminal
   tabs. Usable as a terminal app.
2. **Conversations.** The Swift `claude` client behind `AgentSession`;
   the conversation view ported onto it. Streaming, permission prompts,
   model and mode menus, interrupt, resume, images. No fork yet, but keep
   room for it: keep each transcript entry's uuid on its item, and leave a
   place in the item menu where "Fork from here" will go.
3. **Git.** Changes, diffs, git actions. Nothing else for now.
4. **Fork, later.** Wanted eventually, not scheduled. Decide the approach
   when it comes up (see Open questions).

## Testing

- **Recorded replays from milestone 2.** Record real `claude` sessions as
  JSON lines and replay them against the client and conversation model, as
  T3 Code does (`~/Development/t3/t3code/apps/server/replays/`). This is how
  a Claude Code update that changes the protocol gets caught.
- **Protocol drift check (development only).** Keep the Agent SDK out of the
  app but available to a dev script that lists its control subtypes and
  diffs them per release. Users never need Node; only this check does.

## Open questions

- **Fork (wanted later).** Toasty's "Fork from here" uses the SDK's `forkSession`. Options,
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
  Not before the Claude client is solid.
- **Name**, before sharing it with anyone.
