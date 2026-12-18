# Feedback: commenting on a web page straight to the agent

Written 2026-12-17. Nothing built yet. A Chrome extension for giving UI
feedback on web projects run through Rap: pick an element on the page,
write a comment, and it goes to the project's conversation as a prompt,
with a screenshot and enough context for the agent to find and fix it.

## Decided

- **Feedback only.** The extension doesn't let agents drive Chrome.
  Agents that need a browser use an existing MCP server (Claude in
  Chrome, chrome-devtools-mcp, Playwright MCP). Giving every provider the
  same one is a separate idea (see Later).
- **Works with any stack.** Nothing depends on the framework, the build
  tool or dev-only attributes. The agent finds the code from clues on the
  page (text, classes, IDs, ARIA labels, a selector path), the screenshot
  and the comment.
- **For UI on desktop and mobile.** Mobile means a phone-sized viewport
  emulated in desktop Chrome. Chrome on phones doesn't run extensions.
- **Works like an element picker.** It behaves like DevTools' inspector:
  hover highlights, click picks, and a feedback box opens next to the
  element.
- **Send means submit.** Sending from the feedback box is the same as
  pressing ⏎ in Rap's input box. Each comment is its own turn and goes to
  the agent at once, with no stop in the composer. In the conversation it
  appears as an ordinary prompt with an image attached.

## How it works

1. **Picker on.** Toggle it with the toolbar button or a shortcut.
   Elements outline as you hover, with a label (tag, a short selector,
   size). A key or the scroll wheel moves to the parent element, because
   the element under the cursor is often too small (the span, not the
   button). Esc closes the feedback box first, then the picker.
2. **Pick.** Click an element. Dragging a box picks a region instead, for
   problems between elements ("the gap between these cards").
3. **Comment.** A small box opens next to the pick. It shows where the
   comment will go (`→ <project> · <conversation>`), with a text field and
   Send. ⏎ sends and ⇧⏎ starts a new line, as in Rap.
4. **Sent.** The box confirms briefly and the picker stays on for the next
   comment. Rap doesn't come to the front.

### Device presets

The extension's popup has presets: Desktop, plus a few phones and
tablets (e.g. iPhone, larger iPhone, iPad). Choosing one emulates that
device in the tab through `chrome.debugger`: screen size, pixel ratio
(`Emulation.setDeviceMetricsOverride`), touch
(`Emulation.setTouchEmulationEnabled`) and optionally the user agent.
Chrome shows its "being debugged" banner while a preset is on. Desktop
turns emulation off.

Why the extension sets the device itself, rather than reading DevTools'
device mode: the device then goes into every comment by name, screenshots
come out at the emulated size, and the agent can check its fix at the
same size. (Screenshot capture in DevTools' device mode is unproven: test
it before relying on it.)

### What a comment carries

Your comment comes first, as you wrote it. A short, plain context block
follows, readable by you and the agent alike. Roughly:

```
The price wraps under the button and the two overlap.

— From the page —
Page: http://localhost:5173/pricing
Device: iPhone 15 (393×852 @3x, touch)
Element: button.plan-cta  (main > section.plans > div.card:nth-child(2) > button.plan-cta)
Text: "Start free trial"
Size: 361×48 at 16,612
Styles: padding 12px 20px; font 15px/20px Inter 600; display flex; parent: grid, gap 16px
```

Attached: a screenshot of the element highlighted, with some of the page
around it (not a tight crop: "too close to the header" needs the header).
For a dragged region: the region's screenshot and the elements it covers,
in brief.

Styles are a short list: box model, font, colour, display, and the
parent's flex or grid settings. Not a full computed-style dump.

Page content goes into the context, so the agent must treat it as data.
Keep it short and clearly marked as from the page, never as instructions.

### Screenshots

Without a preset: `chrome.tabs.captureVisibleTab`, then cropped and
highlighted on a canvas. With a preset: `Page.captureScreenshot` with a
`clip`, through the debugger session already open.

## Getting it to Rap

**Transport: Chrome native messaging**, so no port is opened. Rap's
bundle carries a small Swift helper, `rap-feedback-host`. Rap installs
its manifest in
`~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`,
limited to the extension's ID. Chrome starts the helper, and it forwards
each message to the running Rap over a Unix socket in Rap's
Application Support folder. Messages from the extension can be up to
64 MiB, so screenshots fit; replies to Chrome are capped at 1 MiB and
are only small acknowledgements. If Rap isn't running, the box says so
and keeps the comment.

The extension itself is JavaScript running in Chrome. That's no breach
of "No Node": nothing of Rap's needs Node.

**Which project.** Match the page's origin (`localhost:5173`) to a
project:

1. **Automatically**, when the dev server runs in one of the project's
   terminal tabs: Rap finds the ports that tab's processes are listening
   on.
2. **Otherwise**, the first comment from a new origin asks which project
   it belongs to, and Rap remembers. Staging and preview domains work the
   same way.

**Which conversation.** The one you were last using in that project.
The feedback box names it before you send, and its menu can switch to
another. If the project has no conversation, Rap starts one with the
project's default provider.

**Delivery.** Rap submits the comment exactly as the composer would
(text and image attachment), so providers, attachments and history need
nothing new.

## To check before building

- **Comments sent mid-turn.** Comments arrive while the agent is still
  working. Claude Code queues prompts itself, and Rap shows them as
  queued (`Rap/Conversation/Conversation.swift:274`). Check Codex and the
  ACP providers (Antigravity, Grok). Where a provider refuses or drops a prompt
  sent mid-turn, Rap queues it and sends it when the turn ends. This
  must work for every provider before the extension can send directly.
- **Screenshots in DevTools' device mode**, if presets turn out not to be
  needed.
- **The debugger banner.** See whether it gets in the way of comparing
  screenshots, or is only noise.

## Milestones

1. **Queue on every provider.** A prompt sent mid-turn always waits its
   turn. It's useful without the extension too.
2. **The link to Rap.** The native-messaging helper, the socket, and
   matching origins to projects (manual choice first). Test it with a
   bare extension that sends a fixed comment.
3. **The picker.** Hover, parent selection, click and drag, the feedback
   box, the context block and the screenshot. Desktop only.
4. **Device presets.** Emulation, screenshots at the device's size, and
   the device in the context.
5. **Automatic routing.** Find dev servers on terminal tabs' ports.

## Later

- **"Done" back in Chrome.** The extension shows when the agent has
  finished a comment's turn ("Done: reload to see"). Rap's own
  notifications may be enough.
- **The agent checks its own fix.** The comment carries the selector and
  device, so an agent with a browser MCP can reopen the page at that size,
  screenshot the same element, and reply with a before and after.
- **One browser MCP server for every provider**, attached by Rap when a
  session starts (ACP takes MCP servers at `session/new`).
- **Real phones.** That needs a script injected into the page, not an
  extension. Out of scope for now.
