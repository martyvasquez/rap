# Codex in the conversation view: plan

Written 2026-12-16, not started. **See [`PROVIDERS.md`](PROVIDERS.md)
(2026-12-17)** for the feature inventory every provider is checked against,
the questions about mixing providers, and the shape for more of them; it
proposes moving C5 (neutral events) first. The goal: choose any model from any agent
in Rap's conversation view, starting with OpenAI's Codex. Antigravity comes
later (see the end).

This changes a goal in `PLAN.md` ("Requirements for a user: macOS and Claude
Code"). Codex is optional: Rap still needs only Claude Code, and Codex shows
up when it is installed and signed in.

## What was checked

- Installed: `codex-cli 0.177.4` at `~/.local/bin/codex`, signed in.
- `codex app-server` speaks JSON-RPC over stdio from a native binary (no
  Node), the way Codex's IDE extensions drive it. It is marked
  `[experimental]`.
- Schema: `codex app-server generate-json-schema --out <dir>` (add
  `--experimental` for the experimental methods). For 0.177.4: 110 client
  requests, 10 server requests and 88 notifications.
- Models: `model/list` returns what the account can use, with reasoning
  levels and speed tiers (for example GPT-6.3-Astra: low, medium, high,
  xhigh, max, ultra, persistent; a "Fast" priority tier). Codex caches the
  list in `~/.codex/models_cache.json`. **Installed and signed in means
  Codex's models show up in the menu without any setup.**

## Where Rap stands

- `AgentSession` (`Rap/Agent/AgentSession.swift`) is the agent-neutral
  protocol and was written with a second agent in mind.
- `ProcessTransport` (newline-delimited JSON over pipes) works unchanged
  for app-server.
- **The coupling:** `AgentEvent.message` carries Claude Code's raw
  stream-json, and `MessageReader.swift` reads that exact shape. The views
  and `ConversationItem` are mostly neutral.
- `ModelCatalog` holds one flat list of Claude's models.
- `Conversation.swift:159` builds a `ClaudeCodeSession` directly;
  `AppDelegate` stops sessions through `claudeCodeSession`.

## How Rap's features map to Codex

| Rap feature | Codex app-server | Status |
|---|---|---|
| Start / resume | `thread/start`, `thread/resume` | ✅ |
| Prompt, streamed reply | `turn/start`, `item/agentMessage/delta` | ✅ |
| Thinking | `item/reasoning/summaryTextDelta` (a summary, not the full thinking) | ✅ |
| Tool cards | items: `commandExecution`, `fileChange` (with patch), `mcpToolCall`, `webSearch`, `imageView`, `imageGeneration`, `plan`, `contextCompaction`, … | ✅ new cards in `ToolInfo` |
| Subagents nested under their tool | `collabAgentToolCall`, `subAgentActivity` | ✅ to verify |
| Permission prompts | server requests `item/commandExecution/requestApproval`, `item/fileChange/requestApproval`, `item/permissions/requestApproval` | ✅ |
| "Always allow" | approve for the session or by policy; no Claude-style rules | ⚠️ different |
| Questions to the user | `item/tool/requestUserInput` | ✅ |
| Mode menu | approval policy + sandbox (`approvalPolicy`, `sandboxPolicy`); no plan mode like Claude's | ⚠️ Codex's own menu |
| Interrupt | `turn/interrupt` | ✅ |
| Prompts sent while working | `turn/steer` adds the prompt to the running turn (no queue) | ✅ better |
| Images in prompts | `UserInput`: `image`, `localImage` (also `audio`) | ✅ as `localImage` files in Rap's own folder, removed when their turn completes (Codex keeps the image in its session file: checked on 0.178) |
| Slash commands | Codex skills (`skills/list`, `UserInput` `skill`) and its built-ins | ✅ /compact and the skills (see C3) |
| Context usage | `thread/tokenUsage/updated`; compact with `thread/compact/start` | ✅ |
| Replay a saved conversation | `thread/read`, `thread/turns/list` | ✅ |
| Stop a background task | not obvious; Codex manages processes differently | ⚠️ to test |
| Remote Control | Codex's own (`remoteControl/status/changed`, `codex remote-control`); continues in Codex's apps, not claude.ai | ⚠️ different |
| Prompt suggestions | none found; check `thread/prediction/updated` | ❌ likely |
| Fork from here | `thread/fork` with `lastTurnId` (end of a turn only) | ✅ |
| Rewind | `thread/revert` (`beforeTurnId`) | ➕ new |
| Commit message drafting | separate; stays on Claude | n/a |

## Switching models, and forking

- **Same agent (Codex to Codex):** `turn/start` takes `model`, `effort`
  and `serviceTier`, which apply from that turn on. History and context are
  kept, as with Opus to Sonnet today.
- **Across agents (Claude to Codex, or back):** there's no native way.
  Each agent owns its history (Claude's JSONL, Codex's thread). A handoff:
  - Into Codex: start a thread and load the conversation so far with
    `thread/inject_items` (raw Responses API items). Tool calls carry over
    as text, not live state, and the whole context is processed again on
    the new model.
  - Into Claude: no inject API. Send the earlier turns as the opening
    prompt. Don't write a synthetic Claude transcript to resume: it fakes
    Claude Code's file format and breaks when that changes.
- **Fork (Codex):** `thread/fork` with `lastTurnId`. It cuts at the end of
  a turn only, so "Fork from here" snaps to the end of the turn on a Codex
  conversation. `thread/fork` takes `model`, so "fork with another model"
  comes almost free.
- **Fork across agents:** the same handoff as above.

**Decision:** one agent per conversation. The model menu lists every
agent's models. A model from the same agent switches in place; a model from
the other agent offers "Continue in a new tab with <model>", a fork with the
handoff, whose first item says what was carried over. Switching in place
across agents is not planned; revisit once handoffs feel good.

## Milestones

### C0. Codex gate (a small Swift program, like `gate/`)

Against the installed Codex, show:
- `initialize`, `model/list`, `account/read` (signed in?);
- `thread/start` in a folder, `turn/start`, streamed deltas, `turn/completed`;
- a command approval and a file-change approval, answered allow and deny;
- `turn/interrupt` mid-turn; `turn/steer` while working;
- a model and effort change on `turn/start`;
- `thread/resume` by id; `thread/fork` with `lastTurnId`; `thread/read`;
- an image prompt (`localImage`);
- clean shutdown with no orphaned processes (and check that app-server
  doesn't leave the `app-server daemon` running).

Record the sessions as JSON lines for replay tests. Write down which
launch arguments are needed (`codex app-server`, `--enable`/`--disable`)
and the minimum version.

**Result: PASS** on Codex 0.178.0, 2026-12-17, 20/20 checks
(`gate/codex-gate.swift`, output in `gate/codex-results-0.178.0.txt`; the
session recorded, scrubbed of paths and the user's setup, as
`Tests/AgentTests/Fixtures/codex-gate-0.178.0.jsonl`). Notes for P3:
- **Launch:** `codex app-server`, no flags. Handshake: `initialize` with
  `clientInfo` (it shows in Codex's user agent: Rap's identity), then the
  `initialized` notification. Messages are JSON-RPC without the
  `jsonrpc` field, one per line.
- **Approvals:** `approvalPolicy: "untrusted"` with `sandbox: "read-only"`
  makes commands and file changes both ask
  (`item/commandExecution/requestApproval`, `item/fileChange/requestApproval`);
  answered `{"decision": "accept" | "decline"}` (also `acceptForSession`,
  `cancel`, and an exec-policy amendment for commands). Declined, the turn
  goes on and the model says so.
- **Interrupt:** `turn/interrupt` (`threadId`, `turnId`); the turn
  completes with status `interrupted`, and the thread carries on.
- **Steer adds to the turn, it doesn't cut in:** the model finished counting
  to 300, then answered the steer. So a prompt sent while working shows as
  queued until the model takes it up. Codex also has its own queue
  (`thread/queue/add` and friends), closer to Claude Code's; worth trying
  in P3.
- **Rate limits retry on their own:** a 429 arrives as an `error`
  notification with `willRetry: true` ("Reconnecting... 1/5"). It's a
  status line ("Retrying…"), not an error in the transcript.
- **Full history is deprecated:** `thread/read` with `includeTurns`, and
  the history `thread/resume` and `thread/fork` return, send a
  `deprecationNotice`: page with `thread/turns/list` and
  `thread/items/list` (and `excludeTurns: true`). Restoring a conversation
  should page.
- **Fork** with `lastTurnId` keeps only the turns up to it (checked: the
  fork knew of one earlier message).
- **Model and effort** on `turn/start` apply from that turn; each model
  lists its `supportedReasoningEfforts`. 9 models on this account.
- **Shutdown:** closing stdin is enough (exit 0); no orphans, no
  app-server daemon left running.
- Slow turns: an image turn took 44 s, mostly before the first token.

**Found building P3 (2026-12-17):**
- **`thread/settings/update` needs Codex's experimental API** (it answered
  "requires experimentalApi capability"). Rap sends the mode (approval
  policy and sandbox policy) and the model with every `turn/start`
  instead, which applies from that turn on. Before this was found, a
  refused change left Rap's menu saying Read only while Codex wrote files;
  now a refused mode change keeps the real mode and says why, for any
  provider.
- Codex has a **plan mode** (`collaborationMode: plan`) and
  `thread/prepareApprovedPlan`: inventory row 31 isn't ❌ after all. Not
  built yet.
- Command approvals offer `acceptWithExecpolicyAmendment` ("don't ask
  again for this command"); Rap doesn't offer it yet, only accept, decline
  and cancel. `decline` isn't always in Codex's list, but it's taken.

### C1. Codex as its own agent

- `CodexSession: AgentSession`: a JSON-RPC client (request ids, responses,
  server requests, notifications) over `ProcessTransport`.
- **Translation (first version):** `CodexSession` turns Codex events into
  Claude-shaped `AgentEvent.message`s, so `MessageReader` and the views stay
  as they are. Map each Codex item to the nearest Claude block: agent
  message to text, reasoning to thinking, command to a Bash-like tool use
  and result, file change to an Edit-like tool use carrying the patch.
- Approvals become `PermissionRequest`s; the decision maps back to
  Codex's response (accept / acceptForSession / decline / cancel).
- `CodexSetup` like `ClaudeSetup`: installed, at least the gated version,
  signed in. Never blocks Rap; Codex just doesn't appear when missing.
- New conversation: pick the agent (Claude by default). Saved
  conversations record the agent and the thread id; a restored Codex
  conversation replays through `thread/read`.
- `AppDelegate`'s stop-all covers Codex sessions.

### C2. Model menu across agents

- `ModelCatalog` keyed by agent; the menu grouped (Claude ▸ …, Codex ▸ …).
- Codex's reasoning effort and Fast tier as a second choice beside the
  model.
- Same agent: switch in place. Other agent: "Continue in a new tab with
  <model>" (milestone C4).

### C3. Codex-specific controls and cards

- Mode menu per agent: Codex's approval policy and sandbox choices.
- Tool cards for command, file change (diff from the patch), MCP call, web
  search, image, plan; subagent nesting.
- `/` menu (built 2026-12-17, checked live on Codex 0.178): `/compact`,
  then the folder's enabled skills from `skills/list` (plugins' skills
  included, named `plugin:skill`), by their short description, with a
  `<task>` hint. `/skill …` is sent as typed plus a `skill` input (name and
  SKILL.md path), which gives the model the skill's instructions; history
  keeps the text as typed. `/compact` is `thread/compact/start`, which
  Codex runs as a turn of its own (turn started, a `contextCompaction`
  item, turn completed); sent mid-turn it waits for the turn to end.
  `skills/changed` reloads the menu (`forceReload`). Codex's other TUI
  commands are Rap's controls (model, mode, rename, fork). Live check:
  `LiveCodexSlashTests` (RAP_LIVE=1).
- "Fork from here" with `thread/fork` (snaps to the end of a turn);
  consider Rewind with `thread/revert`.
- Context usage from `thread/tokenUsage/updated`.
- Hide what Codex doesn't have (prompt suggestions), and Remote Control
  until it's designed for Codex.

### C4. Handoff between agents

- Claude to Codex: build `thread/inject_items` from the transcript.
- Codex to Claude: the earlier turns as the opening prompt.
- Opens as a new tab (a fork); the first item says what was carried over
  and that it isn't exact.

### C5. Neutral events (when a third agent comes)

Replace the Claude-shaped translation with an agent-neutral event type
between the sessions and `Conversation`. Both agents translate into it, and
`MessageReader` becomes the Claude translator.

## Testing

- Replays of recorded Codex sessions through `CodexSession` and
  `Conversation`, like the Claude replays.
- A drift check (development only): regenerate the JSON schema for each
  Codex release and diff the methods Rap uses. App-server is experimental,
  so expect changes.

## Antigravity (later)

Not researched yet. First question: does it have a headless or stdio
protocol, as Codex has app-server? If not, the Agent Client Protocol (ACP,
from Zed; Gemini CLI supports it) may be a common route for more agents. A
native protocol, where one exists, gives more than ACP does.

## Open questions

- Does `thread/prediction/updated` give anything like prompt suggestions?
- How does Codex stop a single background process, if it can?
- Is `thread/inject_items` stable enough to build the handoff on?
- Should the handoff send the whole transcript, or a summary when it's
  long?
