# Performance

What Rap costs, measured (Phase 3, 2026-12-18, on an Apple-silicon Mac), what
was fixed, and how to measure again. The code's comments that cite this
file point at the section that explains them.

## How to measure

- **`PerformanceTests`** (`Tests/AgentTests/PerformanceTests.swift`), run with
  `RAP_PERF=1`: prints `PERF` lines rather than asserting.

  ```
  TEST_RUNNER_RAP_PERF=1 xcodebuild -project Rap.xcodeproj -scheme Rap \
    -destination 'platform=macOS' test -only-testing:RapTests/PerformanceTests
  ```

  The agent tests drive real processes through Rap's own transport, session
  and conversation, with `Tests/AgentTests/Fixtures/fake-claude.py` standing
  in for `claude`. SwiftUI's drawing isn't in them.
- **In the app, as drawn** (Rap Debug only, `Rap/App/DebugPerf.swift`):
  conversations with the stand-in, streaming into tabs of the front project,
  logging the main thread's stalls (a 5 ms timer, how late it fires) and
  memory, then closing their tabs.

  ```
  "Rap Debug.app/Contents/MacOS/Rap Debug" \
    -RapDebugClaudePath "$PWD/Tests/AgentTests/Fixtures/fake-claude.py" \
    -RapDebugAgentEnv "FAKE_RATE=400 FAKE_DELTAS=2000" \
    -RapDebugPerf 1 -RapDebugPerfTurns 40 -RapDebugPerfQuit YES
  ```

  The stand-in's settings (`FAKE_*`) are at the top of `fake-claude.py`;
  `FAKE_MARKDOWN=1` replies with a sample of every kind of block, to look at
  (`-RapDebugPerfKeep 10` leaves the tab open that long).
- Measure git **off the main thread**, as Rap runs it: `Process.waitUntilExit`
  on the main thread made every call ~85 ms in the test runner, and the
  runner's environment (Xcode's `DYLD_*`) slows the children it starts.

## The transcript (fixed)

A long conversation drawn while a reply streamed in got slow: every
paragraph, heading and list item was a text view of its own, the transcript
isn't lazy, and each piece of a reply laid text out again.

One visible conversation, replies of 2,000 pieces at 400 a second (32 KB,
in paragraphs of about 400 characters):

| Turn (items) | Main thread busy | 95th percentile stall | Worst stall | Memory |
|---|---|---|---|---|
| Before: 10 (20) | 78% | 31 ms | 86 ms | +149 MB |
| Before: 25 (50) | 91% | 76 ms | 161 ms | +292 MB |
| Before: 40 (80) | 97% | 858 ms | 1.4 s | +521 MB |
| After: 10 (20) | 16% | 3.7 ms | 59 ms | +85 MB |
| After: 25 (50) | 13% | 2.6 ms | 69 ms | +97 MB |
| After: 40 (80) | 17% | 3.6 ms | 82 ms | +118 MB |

What changed (`Rap/ConversationView/MarkdownBlocks.swift`):

- A run of paragraphs, headings and list items is **one text view**
  (`Markdown.segments`, `Markdown.compose`): spacing as the stack had it
  (paragraph spacing on a block's last line), a list item's lines lined up
  after its marker. Code, tables, quotes and rules stay views of their own.
  Drawn the same: a sample of every kind of block was pixel for pixel the
  same before and after, in 6 text views instead of 13.
- A text view's text is **replaced from the first line that changed**
  (`Markdown.replaceChanged`), not set whole, so a reply streaming in keeps
  the rest of its layout.
- A text view's container size is set **only when it changes**
  (`ReplyTextView.sizeThatFits`): setting it, even to the same size, threw
  the layout away, and every row is asked its size when any row changes.
- Inline styling is **cached** by text and style (`Markdown.nsInline`, about
  2 MB of text, 30 s, blocks over 8,000 characters not kept): styling ran,
  with a disk check for each word that might be a file path, every time a
  block was drawn.
- A selection across blocks still reads with an empty line between them
  (`.rapBlockBreak`, `Markdown.plainText`), for Quote and Copy.

## The Git poll (fixed)

Every 4 s while a window is in front. A refresh ran 7 to 9 git commands,
through `/usr/bin/git` (xcrun's launcher, which finds the real git each
time). Now, in steady state, it runs one `git status`, with the real git:
the root, HEAD and ahead/behind (from status's own headers), the remote,
the push counts and the line counts are reused while what they depend on is
unchanged (`GitChanges.read`).

| Per refresh | Before | After |
|---|---|---|
| This repository (~150 files) | 48 ms, 40 ms of CPU: ~36 s of CPU an hour | 12 ms, 5 ms of CPU: ~4 s an hour |
| 50,000 files | 140 ms, 454 ms of CPU: ~7 min an hour | 62 ms, 218 ms of CPU: ~3.3 min an hour |

"Before" is the commands timed one at a time, added up. What's left in a
large repository is `git status` itself; watching the folder for changes
(FSEvents) and skipping it when nothing changed is the next step, worth it
only for very large repositories.

## Agents (no change needed)

Measured in the tests (no drawing):

- At a model's pace (100 pieces a second each), 4 or 8 conversations at
  once: the main thread ~5% busy, worst stall 4 ms.
- Flat out (3,000 pieces as fast as the agent can write them), 8 at once: a
  164 ms stall, once.
- A huge tool result, parsed on the main thread: 1 MB, 1 ms; 5 MB, 8 ms;
  20 MB, 34 ms. Not worth moving off the main thread.
- A conversation's model: 150 turns of 32 KB replies, +5 MB.
