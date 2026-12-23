# Providers: more than one agent in Rap

Written 2026-12-17 as a plan, before any code; since built. Rap's
conversations now run on Claude Code, Codex ([`CODEX.md`](CODEX.md) has
its protocol details), Antigravity and Grok Build (section 0 has the
current state). Decisions at the end. This document is:

1. **The inventory:** every conversation feature Rap has with Claude, as
   the pass criteria for any provider (or the list of what it can't do).
2. **The questions** about mixing providers, with proposed answers.
3. **The shape** that keeps adding a provider repeatable and cheap.

A "provider" here is an agent program Rap drives (Claude Code, Codex,
Antigravity's `agy`), not a model vendor: one provider can offer several
companies' models.

## 0. How it stands now (2026-12-17)

The rest of this document is the plan as written and the log of building
it. This section is the current state: what exists, where it lives, and
what to touch to add or remove a provider. Keep it current.

### The providers

| Provider | Id | Protocol | Its own code (`Rap/Agent/`) | Gate (`gate/`) | Tests (`Tests/AgentTests/`) |
|---|---|---|---|---|---|
| Claude Code | `claude` | stream-json + control requests | `ClaudeProvider` (in `Provider.swift`), `ClaudeCodeSession`, `ClaudeTranslator`, `ClaudeHistory`, `ClaudeEnvironment` | `gate.swift` | `ClaudeCodeSessionTests`, `ClaudeTranslatorTests`, `LiveClaudeTests`, replays |
| Codex | `codex` | app-server (JSON-RPC) | `CodexProvider` (in `Provider.swift`), `CodexSession`, `CodexTranslator`, `CodexHistory` | `codex-gate.swift` | `CodexTests` |
| Antigravity | `antigravity` | ACP | the descriptor `ACPProvider.antigravity` | `acp-gate.swift` | `ACPTests` |
| Grok Build | `grok` | ACP | the descriptor `ACPProvider.grok` | `acp-gate.swift` | `ACPTests` |

Every ACP provider shares `ACPProvider`, `ACPSession`, `ACPHistory` (all
in `ACPSession.swift`) and `ACPTranslator`; one more ACP agent is a
descriptor, a gate run and a logo. Codex and ACP share `JSONRPCClient`.

### The shared layer (`Rap/Agent/`)

- **`Provider.swift`:** the `Provider` protocol (the descriptor: id,
  names, `capabilities`, `modes`, `check`, `makeSession`, history, default
  mode), `AgentCapabilities`, `AgentMode`, `ProviderCheck`, and
  **`Providers`, the registry**: `Providers.all` is the only list of
  providers, and `Providers.provider(id:)` finds a saved tab's (no id:
  `claude`). `UnknownProvider` stands in for an id this build doesn't know.
- **`AgentSession.swift`:** the runtime interface every adapter implements
  (start, send, interrupt, respond, set model, effort or mode…), with
  `AgentEvent`, `AgentInfo`, and the permission types.
  `PermissionRequest` is neutral now (`kind`, `summary`, `diff`, and the
  provider's own `choices`, answered with `.choice(id)`); Claude's fields
  (tool name and input, rule suggestions) remain beside them for its card.
- **`AgentUpdate.swift`:** what an agent reports, in Rap's terms. Each
  adapter's translator turns its protocol into these; `Conversation`
  (`Rap/Conversation/ConversationUpdates.swift`) reads nothing else.
- **`AgentTransport.swift`** (the process and its pipes) and
  **`AgentSettingsFile.swift`** (writing an agent's default mode).

### Where the rest of Rap names a provider

The views ask `capabilities`, not which provider it is, except in these
places. Adding or removing a provider means visiting each:

| Where | What |
|---|---|
| `Rap/ConversationView/ModelPicker.swift` (the logo `switch`) | each provider's logo, by id; the images are `ClaudeLogo`, `OpenAILogo`, `GrokLogo`, `AntigravityLogo` in `Assets.xcassets` |
| `Rap/Window/NewTabView.swift` (`key`) | the new-tab key: the id's first letter, except Codex's `x` |
| `Rap/App/SettingsWindow.swift` (`builtIn`, settings file) | the built-in default mode (Claude `default`, others `auto`); which settings file to open (Codex's or Claude's) |
| `Rap/App/AppDelegate.swift` | `CodexHistory.shared.stop()` on quit; the debug launch falls back to Claude |

### What ties Rap to Claude Code

Claude is the fallback provider (`Providers.provider(id:)`,
`Conversation`, `Project`, `AgentStatus`) and its code is used outside
conversations:

- **`ClaudeEnvironment`** resolves the user's login-shell environment and
  finds binaries. Despite its name, every provider's check (`AgentStatus`)
  and git (`AppDelegate`, `GitChanges`) use it.
- **`CommitDrafter`** drafts commit messages with a one-off `claude -p`.
- **`ClaudeSetup`** checks Claude Code at every launch (installed, recent
  enough, signed in) and covers the window until it's fixed, unless
  Claude Code is turned off or another provider that's turned on is ready.

So removing Codex or an ACP provider is local (its files or descriptor,
its entry in `Providers.all`, the table above, its tests and gate);
removing Claude would also need a new default provider, a neutral
environment helper, and another way to draft commits.

## 1. The inventory: what a provider must pass

For each feature: what Rap does with Claude today, the test a provider
passes, and where Codex stands (from `CODEX.md` and its 0.178 schema).
**Pass** means it works, or Rap deliberately hides it and says why. A
control that does nothing, or does it wrong, fails.

Marks: ✅ works the same · ⚠️ works differently (adapted) · ❌ not available
(hidden) · ? not checked.

### Setup and lifecycle

| # | Feature | Claude today | Pass when | Codex |
|---|---|---|---|---|
| 1 | Setup check | At launch: installed, at least the tested version, signed in; a sheet with Fix in Terminal; Rap ▸ Check Claude Setup… | The provider's status is known (not installed, too old, signed out, ready) with a fix for each | ✅ `account/read`, `codex --version`, `codex login` |
| 2 | Start | A new conversation starts the agent at once (model menu ready before the first prompt); a restored one on its first prompt | Same | ✅ `thread/start` |
| 3 | Resume on relaunch | The tab saves its session id; reopens with its history read from the transcript | History shown, the next prompt continues the same session | ✅ `thread/resume`, `thread/read` |
| 4 | Clean shutdown | Close input, SIGTERM after 2 s, SIGKILL 5 s later; quitting stops all at once; no orphans | No process left after quit or tab close | ✅ closing stdin is enough; no daemon left (gate) |
| 5 | Exit and crash | An exit mid-turn shows as an error; an interrupted turn isn't one | Same | ✅ |
| 6 | Identity | Rap identifies to Claude Code as the Agent SDK (`sdk-ts`, `CLAUDE_AGENT_SDK_CLIENT_APP=rap`) | The provider's own client-identity convention, if it has one | ✅ `clientInfo` in `initialize` (in its user agent) |

### Prompting

| # | Feature | Claude today | Pass when | Codex |
|---|---|---|---|---|
| 7 | Prompt and streamed reply | Partial messages stream into Markdown | Text streams; Markdown renders | ✅ `item/agentMessage/delta` |
| 8 | Thinking | Thinking deltas show while it thinks | Shown, or a "thinking" status | ⚠️ a summary only |
| 9 | Prompts while working | Claude Code queues them; shown as queued; withdrawn back to the composer if stopped before the agent starts | Not lost; shown as queued or added | ⚠️ `turn/steer` adds to the running turn, taken up when the model next can; also `thread/queue/*` |
| 10 | Interrupt (esc) | `interrupt`; the turn ends quietly, "What should Claude do instead?" | Stops; no false error | ✅ `turn/interrupt` |
| 11 | Images | Attach, paste, drop; shown in the prompt; full size on click | Image reaches the model | ✅ `localImage` |
| 12 | Quotes | Select reply text, quote with comments, sent as Markdown; read back into cards | Provider-neutral (it's text) | ✅ nothing to do |
| 13 | Prompt suggestions | Ghosted in the empty composer, Tab takes it | Shown, or hidden | ❌ likely (check `thread/prediction/updated`) |
| 14 | Slash commands | A `/` menu over the composer (built in P1, 2026-12-17): the agent's commands matching what's typed, with arguments and descriptions; ↑↓, Tab fills in, ⏎ runs one with no arguments, Esc closes | A `/` menu from the provider's list | ✅ /compact and skills (docs/CODEX.md ▸ C3) |

### The transcript

| # | Feature | Claude today | Pass when | Codex |
|---|---|---|---|---|
| 15 | Tool steps | One line each, opens to show input and output | Each tool kind has a readable line | ⚠️ new kinds: command, file change, MCP, web search, image |
| 16 | Edits as diffs | Edit and Write show what changed | A diff for each file change | ✅ patches in `fileChange` |
| 17 | Subagents | Nested under their Task/Agent step | Nested, or flat | ? `collabAgentToolCall` |
| 18 | To-do list | TodoWrite shown as a step | Shown, or the plan item | ⚠️ `plan` item |
| 19 | File links | Paths in replies and tool steps open in Finder or their app | Provider-neutral | ✅ |
| 20 | Turn time | Time and duration under each turn | Same | ✅ `turn/completed` |
| 21 | Copy | Copy prompt, Copy Response | Provider-neutral | ✅ |
| 22 | Status line | Working, thinking, retrying, compacting; background tasks with Stop | Status shown; stoppable tasks stoppable, or no Stop | ⚠️ how to stop one process is open |
| 23 | Friendly errors | Signed out, billing, rate limit get plain words | Same for the provider's errors | ? map its error codes |
| 24 | Compaction | A notice where the conversation was compacted | Same | ✅ `contextCompaction` |
| 25 | Context usage | A ring and percentage in the composer's row (built in P1, 2026-12-17), orange from 80%; read after each turn (`get_context_usage`) | Shown | ✅ `thread/tokenUsage/updated` |

### Controls

| # | Feature | Claude today | Pass when | Codex |
|---|---|---|---|---|
| 26 | Model menu | From `initialize`, cached for before the first start; a pick persists per tab and applies before the first prompt | The provider's models; switching in place keeps history | ✅ `model/list`; `model` on `turn/start` |
| 27 | Effort / speed | A reasoning-effort choice beside the model (2026-12-17): the model's levels; set mid-session with `apply_flag_settings`, read back with `get_settings` (Claude Code answers "success" even to a level it doesn't take) | The provider's levels, if any | ✅ effort on each turn (no Fast tier yet) |
| 28 | Permission modes | Default, Accept edits, Plan, Auto (when available), Bypass, Don't ask; ⇧⇥ cycles; read from `initialize` and settings | The provider's own modes, named and coloured, cycling | ⚠️ approval policy + sandbox; no plan mode |
| 29 | Permission prompt | Allow, deny (with a message), "always allow" rules with where they're saved | Allow and deny work; extra choices shown as the provider offers them | ⚠️ accept / for the session / decline; no rules |
| 30 | Questions | AskUserQuestion as a card | A card | ✅ `item/tool/requestUserInput` |
| 31 | Plan approval | ExitPlanMode as a card | A card, or not offered | ❌ no plan mode |
| 32 | Rename | Hold the name; also sends `/rename` to the session; takes titles the agent sets | Local name always; the agent's too if it has names | ? thread names |
| 33 | Fork from here | Any turn's last reply; `--fork-session --resume-session-at`; fails before a compaction | A new tab up to that point | ⚠️ `thread/fork` at the end of a turn only |
| 34 | Remote Control | Phone button: on/off, open or copy the claude.ai link | Continue elsewhere if the provider offers it; else hidden | ⚠️ Codex's own (its apps, not claude.ai) |
| 35 | Rewind | Not in Rap | — | ➕ `thread/revert` |

### Outside the conversation

| # | Feature | Claude today | Pass when | Codex |
|---|---|---|---|---|
| 36 | Notifications | Spinner, dropdown (Attention, Error, Done, Working), sounds | Comes from the conversation model: free once 5, 7, 10 and 29 pass | ✅ |
| 37 | Agent in a terminal | `claude` in a Rap terminal reports OSC 7501 | Nothing per provider | ✅ seen (0.178) |
| 38 | Commit message drafting | `claude -p` on Haiku | Works when Claude isn't installed | ❌ see 2d |
| 39 | Tests | Scripted transport, recorded replays, live tests (`RAP_LIVE=1`) | The same scenarios recorded for the provider | — |

So with Codex, of 39: 20 ✅, 11 ⚠️ (Codex-specific UI), 3 ❌, 3 ? (plus
Rewind, which Codex adds, and the tests). The P2 gate checked rows 1–5, 7,
9–11, 26, 27 and 33 live (`docs/CODEX.md` ▸ C0 has the findings).
The ⚠️ rows are most of the work, and most of them are where a provider
differs in kind (modes, approvals, effort), not in degree.

## 2. The questions

### a. A Claude model, then a Codex model, in the same conversation?

Each provider keeps its own history (Claude Code's transcript file, Codex's
thread). There's no way to hand one a live session of the other. Moving
means **a handoff**: a new session on the other provider, given the
conversation so far as text (into Codex with `thread/inject_items`, into
Claude as the opening prompt). It's lossy: tool calls become text, not live
state; the whole context is processed again (time and cost); files the
first agent changed are on disk, but its plans and to-dos aren't.

Options:
- **A. A new tab** (proposed, as `CODEX.md` decided). The model menu lists
  every provider's models; another provider's is "Continue in a new tab with
  <model>". The new tab shows the carried-over turns greyed above a line
  ("Continued from Claude Opus 5.5 · carried over as text"), then its own.
  The original tab is untouched, so nothing is lost.
- **B. In the same tab.** The tab switches provider; the history stays
  visible above a line. Simpler to use, but one tab then holds two sessions
  to save, resume and fork, and "resume" has to know which.
- **C. Not offered.** Other providers' models are only in a new tab's menu.

A keeps the rule "one tab, one session" that resume, fork and
notifications rely on, and B can come later on top of it.

### b. Fork to a different provider?

Yes: it's the same handoff, cut at a reply. "Fork from Here" gets a
submenu: the same model (a native fork, exact), or another provider's
model (a handoff, carried over as text). Within Codex, the cut snaps to the
end of a turn.

### c. Turn providers or models off in Settings?

Proposed: **Settings ▸ Agents**, one row per provider: its status
(ready / signed out / too old / not installed) with a Fix button, a switch
to use it, and its default model. One provider is the default for new
conversations. A provider switched off isn't started, checked or listed.

Per-model hiding: later, if menus get long (Codex lists many models and
tiers). A provider's own settings stay in the provider (Claude Code's
`settings.json`, Codex's `config.toml`); Rap doesn't copy them.

### c2. Default models, and models that come and go

Providers add and retire models often. Rap ships **no model list**:

- **Lists are live.** Each provider says what the account can use when it
  starts (Claude Code's `initialize`, Codex's `model/list`, an ACP agent's
  `configOptions`). Rap caches the last list per provider so the menu has
  something before the first start. A new model shows up the next time
  that provider starts; nothing in Rap changes.
- **The default is the provider's own, unless you pin one.** Settings ▸
  Agents ▸ Default model: "Claude Code's default" (the default) or a
  specific model. Following the provider's default means a new flagship
  arrives without anyone touching Rap's settings. Where a provider offers
  aliases (Claude Code's `opus`), pinning the alias follows its latest.
- **A tab keeps the model you chose.** If that model is no longer offered
  (retired, or the account lost it), the tab falls back to the provider's
  default and says so in the transcript ("Opus 5.4 isn't offered any more;
  using Opus 5.5"). The same for a pinned default: Settings shows it as
  unavailable.
- **New models are shown.** Per-model hiding, when it comes, hides what you
  chose to hide; new arrivals are visible until you hide them.
- **Built (2026-12-17): Settings ▸ Agents ▸ "New conversations start
  with"**: the last one chosen in the picker (agent, model, reasoning), an
  agent's own default (which agent, chosen there; the default), or a model
  pinned there (agent, model, reasoning). A remembered or pinned model
  that's gone falls back to its agent's default; a level the model doesn't
  take, to the model's default; an agent turned off, to the default agent.

### d. Someone who only uses Codex?

- **Setup check:** passes when **at least one** enabled provider is ready.
  The sheet shows only when none is. A provider that was working and
  breaks (signed out, updated past what Rap knows) shows a note in Settings
  and its menu section, not a sheet at launch.
- **First launch:** detect what's installed; turn on what's ready; if none,
  the sheet offers each provider's install.
- **Defaults:** the new tab starts with the default provider; a Codex-only
  user never sees Claude.
- **Wording:** "Ask Claude…", "Claude is working", "What should Claude do
  instead?" become the provider's name, or neutral words.
- **Commit message drafting:** uses the default provider's cheapest model
  (`claude -p` with Haiku, or `codex exec` with a small model), or is
  hidden when none can.

### e. One or both?

At least one. Each is optional; none is required. This changes `PLAN.md`'s
goal "Requirements for a user: macOS and Claude Code" to "macOS and one
agent".

## 3. The shape: adding a provider should be routine

What makes this repeatable is splitting **what every provider shares**
(the conversation model, the views, notifications, tabs, saving) from
**what each must say about itself** (a small descriptor) and **how it
talks** (an adapter).

### The pieces

- **`Provider` (a descriptor):** id (`claude`, `codex`, `antigravity`),
  name, icon; how to find the binary and its version; the minimum tested
  version; how to check sign-in; the fix commands (install, update, sign
  in); its **capabilities**; how to make a session; how to list models;
  its modes (names, colours, order); how to restore a saved session's
  history.
- **Capabilities (what the UI asks, never `if provider == …`):** model
  switch in place, effort levels, modes, plan approval, "always allow"
  rules, questions, fork (any reply / end of turn / none), rewind, queue or
  steer, images, slash commands, prompt suggestions, Remote Control,
  context usage, stoppable background tasks, rename. A control shows only
  when its capability does; that's how the ❌ rows pass.
- **`AgentSession`** stays the runtime interface (start, send, interrupt,
  respond, set model, set mode, stop…), with neutral types.
- **Neutral events (move up from C5 to first).** Today `AgentEvent.message`
  carries Claude Code's raw JSON and `MessageReader` reads it.
  `CODEX.md` planned to have Codex fake Claude's JSON first; with more
  providers coming, that copies Claude's format everywhere. Instead: one
  event type Rap owns (turn started, text and thinking deltas, tool
  started/output/ended with a neutral tool kind, turn ended, notice,
  status, usage, title, suggestion, background tasks, request, exited).
  `MessageReader` becomes the Claude adapter's translator; `Conversation`
  reads only neutral events.
- **Model ids stay the provider's own.** A tab is one provider, so its
  saved model needs no prefix; `ModelCatalog` is keyed by provider, and the
  cross-provider menu (P4) groups by provider.
- **Saved tabs record the provider** (old saves: `claude`). A saved
  provider this build doesn't know (written by a newer Rap) opens as a
  notice and starts nothing (`UnknownProvider`), and saves back as it was,
  so a Rap that knows it can resume it (fixed 2026-12-17).

### Three kinds of adapter

| Protocol | Providers | Notes |
|---|---|---|
| Claude Code stream-json + control requests | Claude Code | Built |
| Codex app-server (JSON-RPC) | Codex | `CODEX.md`; marked experimental |
| **ACP, the Agent Client Protocol** (Zed's; JSON-RPC over stdio) | Antigravity (`agy acp`), Gemini CLI (`gemini --acp`), Grok Build (`grok agent stdio`), others | Write once, reuse |

A native protocol gives more than ACP where one exists (Claude's and
Codex's do), so those two get their own adapters and everyone else starts
on ACP (section 4: Gemini CLI, Antigravity and Grok Build all do).

### A provider's checklist (the repeatable part)

1. A gate program against the installed version (as `gate/` was for
   Claude): the scenario list from section 1 as checks.
2. Fill in its column of the inventory.
3. Descriptor and capabilities; adapter (or ACP plus a descriptor).
4. Record the gate's sessions as replays; run the shared conversation tests
   over them.
5. A drift check per release (Codex: regenerate the schema and diff).

## 4. Other providers (researched 2026-12-17)

**ACP is the common route.** Gemini CLI, Antigravity and Grok Build all
speak it, so one ACP adapter covers the three; only Claude Code and Codex
need their own.

| Provider | Command | How Rap would drive it | Sign-in | Installed here |
|---|---|---|---|---|
| Claude Code | `claude` | Its own stream-json + control requests (built) | Claude account | 2.1.351 |
| Codex | `codex` | `codex app-server` (JSON-RPC, experimental) | ChatGPT account or API key | 0.178.0 |
| Antigravity | `agy` | `agy acp`; also `-p --input-format/--output-format stream-json` | Google account (`agy login`) | 1.5.31 |
| Gemini CLI | `gemini` | `gemini --acp` (Google's reference ACP agent; older integrations use `--experimental-acp`) | Google account or API key | no |
| Grok Build | `grok` | `grok agent stdio` (ACP); also `grok -p … --output-format json` | grok.com sign-in (`grok login`, `--device-auth`) or `XAI_API_KEY`; SuperGrok subscription | no |

**What ACP (v1) gives the adapter**, from agentclientprotocol.com:
- Baseline: `initialize`, `session/new`, `session/prompt`, `session/cancel`
  (a notification; the prompt ends with stop reason `cancelled`), and
  `session/update` notifications: `agent_message_chunk`,
  `agent_thought_chunk`, `tool_call`, `tool_call_update`, `plan`,
  `available_commands_update` (slash commands), `current_mode_update`,
  `config_option_update`, `usage_update` (context used, size, cost),
  `session_info_update`, compaction and subagent updates (opt-in).
- Optional, by capability: `session/load` (replays history: restore),
  `session/resume`, `session/close`, `session/list`, `session/set_title`
  (rename), image and audio prompts.
- **Models, effort and modes as config options:** `configOptions` with
  categories `mode`, `model`, `model_config`, `speed`, `thought_level`,
  changed with `session/set_config_option` (the reply is the whole list,
  since one choice can change another). Older `session/set_mode` still
  exists; ACP is moving modes into config options. This maps well onto
  Rap's model and mode menus, plus an effort menu, for any ACP provider.
- Permissions: `session/request_permission` with options of kind
  `allow_once`, `allow_always`, `reject_once`, `reject_always` (the agent
  remembers "always", not Rap).
- Tool calls have a kind (`read`, `edit`, `delete`, `move`, `search`,
  `execute`, `think`, `fetch`, `switch_mode`, `other`), a status, file
  locations, and diffs (`path`, `oldText`, `newText`): the neutral tool
  kinds Rap needs anyway.
- **Fork is not stable yet** (`session/fork`, an RFD behind a capability);
  where an agent lacks it, "Fork from Here" falls back to the handoff.
- The protocol version is 1; a v2 is in preview.

**Grok Build** (xAI; `github.com/xai-org/grok-build`, Apache 2.0; launched
May 2026): its permission modes have the same names as Claude Code's
(`default`, `acceptEdits`, `plan`, `auto`, `dontAsk`, `bypassPermissions`),
it has plan mode with step comments, sessions with resume, fork, rename and
rewind, and can use other models (bring your own key, Ollama,
OpenAI-compatible). Its docs' ACP examples all pass `--always-approve`; Rap
must not, so permission prompts reach Rap. Unchecked: its version, its
headless output formats beyond JSON, and whether `grok agent stdio` without
that flag asks over ACP.

**Antigravity's CLI** (`agy`) also has an agent list, a model list
(`agy models`), modes (accept-edits, auto, plan), effort and its own Remote
Control. Which of those its ACP server exposes is for its gate to find.

**Later: Chinese labs' agents.** The first question for each is the same:
does it speak ACP? If so it's a descriptor and a gate, not an adapter.

## Proposed order

- **P0. This inventory** (done when agreed).
- **P1. Neutral layer, Claude only** (**done** 2026-12-17; what was built
  is below the list): `Provider`, capabilities, neutral
  events, namespaced models, the provider in saved tabs. Nothing visible
  changes; **pass: every Claude row still passes, all replays green.**
  Also build the two half-done Claude features (slash commands, context
  usage), so the inventory is honest.
- **P2. Codex gate** (`CODEX.md` C0): **PASS**, 20/20 on Codex 0.178.0
  (2026-12-17).
- **P3. Codex provider:** adapter, setup, descriptor; Settings ▸ Agents;
  model menu grouped by provider; Codex modes, approvals and cards.
  (In progress. Built: P3a the session, translator, modes and a
  choices-based permission card; P3c the new tab offering each agent that's
  on (⏎ the default; c Claude, x Codex), Settings ▸ Agents (each agent's
  state, a switch, the default), the setup sheet only when no agent that's
  on is ready, model lists cached per agent; P3d a restored Codex
  conversation's history, paged from a short-lived app-server shared by
  all restored Codex tabs (`CodexHistory`), through a JSON-RPC client the
  ACP adapter will reuse (`JSONRPCClient`).
  Then: the reasoning effort beside the model (each model's own levels,
  saved per tab, falling back to the model's default when it changes);
  "Yes, and don't ask again for <command>" (Codex's exec-policy
  amendment); Settings ▸ Agents fixes each agent (install or update, sign
  in) in a Rap terminal, and checks again when it's back.
  **Decided (2026-12-17): wait for Codex to make them stable.** Plan mode
  and questions need Codex's experimental API (`turn/start.collaborationMode
  requires experimentalApi capability`; `request_user_input` is marked
  experimental too), which can change between releases. Rap doesn't opt
  in; both stay hidden. The per-release drift check should note when
  they leave experimental.)
- **P4. Handoff:** "Continue in a new tab with…", fork to another provider.
  (**Built** 2026-12-17, `Handoff.swift`: the model menu lists other agents'
  models under "Continue in a new tab with <agent>", and the fork button
  is a menu: with the same agent (exact) or with another (carried over).
  The conversation goes as text inside a `<rap-handoff from="…">` marker
  ahead of the new tab's first prompt: prompts and replies, tool calls as
  one line each, images and thinking left out, the oldest part dropped past
  60,000 characters. The new tab shows the carried items greyed above
  "Continued from Claude Code (Opus 5.5) · the earlier conversation was
  carried over as text"; read back from the new agent's history, the
  marker shows as that line, not the text. A handoff not sent yet is
  saved with the tab. Checked in Rap Debug: Claude to Codex, and Codex
  answered with a code word only the Claude conversation had; and after a
  relaunch. Not tried: Codex to Claude, and the menus by hand.)
  **Then (2026-12-17), after a reference Marty showed:** one "Start a
  conversation" in a new tab (the default agent), and one picker on the
  composer's model button ("GPT-6.3-Astra · Low") for agent, model and
  reasoning: agents down the left, the agent's models in the middle
  (search, ⌘1–⌘9, "Show N more"), the highlighted model's reasoning
  levels on the right. Another agent before the first prompt switches the
  tab (its conversation replaced, nothing to carry); after, it continues in
  a new tab (the handoff), as the picker's footer says. Not built: the
  reference's favourites and "+", and its Standard/Fast speed switch
  (Claude Code and Codex both list a fast mode; how to turn it on isn't
  checked yet). Agent marks are Rap's own glyphs, not the companies' logos.
- **P5. ACP adapter**, with Antigravity as its first user (installed
  here), then Gemini CLI and Grok Build as descriptors and gates.
  **Gate: PASS** on Antigravity 1.6.0, 2026-12-17, 14/14
  (`gate/acp-gate.swift`, generic over any ACP agent by its command;
  output in `gate/acp-results-antigravity-1.6.0.txt`; the session as
  `Tests/AgentTests/Fixtures/acp-antigravity-1.6.0.jsonl`). Found:
  protocol 1; it can load, resume, list, close and fork sessions (fork:
  the whole session, no cut point); image and audio prompts; models,
  thinking level (Low to Extra) and mode (Default, Accept edits, Auto,
  Plan) as config options, each changed with `session/set_config_option`;
  permission requests offer allow once and reject once; `session/cancel`
  ends the turn with stop reason `cancelled`; `session/load` replays the
  history as updates (user and agent message chunks, tool calls, thought
  chunks); replies come in few, large chunks; closing stdin ends it
  cleanly. Its session info names the account's tier (free "Starter
  Quota" here) with an upgrade link carrying account ids: left out of the
  recording.
  **Adapter built** (2026-12-17): `ACPTranslator` (session updates as
  Rap's: message and thought chunks joined by message id, tool calls by
  their kind, plans, available commands, the current mode),
  `ACPSession` (one `agy acp` process per conversation over the shared
  JSON-RPC client; prompts queued, one turn at a time; model, level and
  mode through `session/set_config_option`; permission options as
  choices; cancel as a notification; fork; stdin closed to stop) and
  `ACPHistory` (a restored tab's history by `session/load` in a
  short-lived process). `ACPProvider` is generic: an agent is a
  descriptor (command, arguments, modes, check), so Gemini CLI and Grok
  Build are a descriptor and a gate run each. Antigravity is in
  Settings ▸ Agents and the picker; its default permissions aren't set
  from Rap (no file of its own to write yet), so it has no menu there.
  Checked: 142 tests (session over a scripted transport; the gate's
  loaded history replayed), and live in Rap Debug: a reply in 6s, with
  its model, level, mode, context use and its own title. Its mark is
  Antigravity's logo (antigravity.google's PNG, cropped). Not yet: images
  from the composer checked live.
  **Grok Build** (2026-12-17, on the same adapter): `grok agent
  --no-leader stdio`. **Gate: PASS**, 17/17, three runs on 1.0.112
  (`gate/acp-results-grok-1.0.112.txt`). Grok seeds a session's
  permission mode from Claude Code's `permissions.defaultMode` (its
  source: an `auto` there starts every ACP session in auto-review, whose
  reviewer approves without asking the client); neither
  `--permission-mode` nor `[ui] permission_mode` undoes it, and its docs
  don't say so. So Rap sets Grok's mode with its extension notification
  `_x.ai/yolo_mode_changed` (`yolo_mode`, `auto_mode`) every time a
  session starts or loads (a loaded session doesn't keep it): Ask (the
  default), Auto-review and Always approve. Ask asks for commands and
  edits, but Grok runs reads and a few commands it deems harmless
  (`touch`, `mkdir`) without asking, in every mode. In auto-review a
  client like Rap isn't asked: what the reviewer blocks is refused. The
  notification isn't documented: the gate's checks catch a change. No
  fork (Fork from Here is hidden; Continue in a new tab works); no
  context use (Grok reports it in its own notifications). Its calls start
  as "other", titled with the tool's name: Rap shows the command from the
  call's raw input. Its first permission choice is "always": the card
  pre-selects allow once. Found by its source (github.com/xai-org/
  grok-build), its logs, and other clients' notes (Perry, Milagre, kcap);
  T3 Code's old Grok adapter launched with `--permission-mode default`,
  which wouldn't have helped. Logo: Grok's mark, one colour, from T3
  Code's model picker.
  More of Grok's ways, found in the probes and its docs:
  - **A denial ends the turn.** Answering a permission request with a
    reject ends the turn (stop reason `cancelled`); Grok doesn't carry on
    and say so. Rap shows the turn as ended, with no error.
  - **"Don't ask again" outlives the tab.** Grok keeps an always-allow (or
    always-reject) answer for the project, in its own store: later
    sessions in that folder, Rap's or a terminal's, follow it. Grok lists
    its "always" choice first; the card pre-selects allow once.
  - **One process per conversation (`--no-leader`).** Grok can share a
    "leader" process between clients; a session there outlives its
    client, ignores launch flags, and comes back asking after the leader
    restarts. Its own process means closing stdin stops the turn and the
    mode Rap sets is the one in force.
  - **Grok's own messages are ignored.** Alongside ACP it sends many of
    its own (`_x.ai/session_notification` with usage and hooks,
    `_x.ai/queue/changed`, `_x.ai/sessions/changed`, …). Rap reads only
    ACP's, so context use isn't shown: it's in those.
  - **Claude Code's settings don't get past Rap's Ask** (probed
    2026-12-17, Grok 1.0.112, a stand-in home holding only a stand-in
    `~/.claude/settings.json`; Grok ignores `CLAUDE_CONFIG_DIR`). With
    Rap's Ask set, Grok asked, and a denial kept the file unwritten, for
    each of: `defaultMode` `auto`, `bypassPermissions` and `acceptEdits`,
    and an `allow` rule for the command (`Bash(echo:*)`, `Bash(echo *)`).
    Grok's source applies allow rules without asking only in auto mode.
    Without Rap's message the stand-in's mode decided (`default` asked),
    so choosing Bypass permissions for Claude in Settings doesn't change
    Grok in Rap. Not probed: allow rules in Grok's own config, or a
    trusted project's `.claude` files.

### P1 as built (2026-12-17)

- `Provider` (`Rap/Agent/Provider.swift`): id, names, capabilities,
  modes, `makeSession`, `history`. `ClaudeProvider` was the only one then
  (section 0 has them all).
- `AgentUpdate` (`Rap/Transcript/AgentUpdate.swift`): what an agent reports, in
  Rap's terms. `Conversation` reads only these
  (`ConversationUpdates.swift`), live and from history.
- `ClaudeTranslator`: Claude Code's messages as updates, with the
  Claude-only rules (its message types, tagged slash commands, placeholder
  replies, the echo of Rap's prompts, the silent `/rename`, now the
  session's `rename`). `ClaudeHistory` reads its transcript files.
  MessageReader.swift and Transcript.swift are gone.
- Tool steps carry a neutral `ToolKind` and title beside the provider's own
  name and input (which Claude's tool views still read).
- Sessions report context usage as a percentage.
- Checked: 97 tests (the recorded replays included), and in Rap Debug a
  live tool turn and the same conversation restored after relaunch.
- **Still Claude-shaped, for P3:** `PermissionRequest` and
  `PermissionDecision` (Claude's tool name and input, its "always allow"
  rule suggestions; ACP and Codex offer a list of choices instead), and
  `AgentInfo`'s Remote Control fields. Codex's adapter is the time to shape
  them, with two real protocols to fit.

## Decided (2026-12-17)

1. **Handoff opens a new tab** (A).
2. **Neutral events first**, before Codex (Rap's recommendation; Marty
   leaned on it).
3. **Settings ▸ Agents: per-provider switches now**, per-model hiding later.
   Models are live from each provider (2c2).
4. **The slash command menu and context usage are built in P1**, before any
   provider work.
5. **Grok and others researched now** (section 4). Chinese labs' agents
   later.
