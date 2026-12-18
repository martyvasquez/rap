#!/usr/bin/env python3
"""A stand-in for `claude` that speaks Claude Code's stream-json protocol,
for Rap's performance tests (PerformanceTests.swift). It answers control
requests, and replies to each prompt with a streamed message.

Environment:
  FAKE_DELTAS      text deltas per reply (default 2000)
  FAKE_DELTA_SIZE  characters per delta (default 16)
  FAKE_RATE        deltas per second; 0 = as fast as possible (default 0)
  FAKE_TOOL_BYTES  if set, a tool result this many bytes long comes first
  FAKE_PARAGRAPH   deltas per paragraph (default 25, about 400 characters
                   at the default size, as replies are); 0 = one paragraph
  FAKE_MARKDOWN=1  reply with SAMPLE (every kind of block), streamed in
                   FAKE_DELTA_SIZE pieces, to look at how it's drawn
"""
import json, os, sys, time, uuid

DELTAS = int(os.environ.get("FAKE_DELTAS", "2000"))
SIZE = int(os.environ.get("FAKE_DELTA_SIZE", "16"))
RATE = float(os.environ.get("FAKE_RATE", "0"))
TOOL = int(os.environ.get("FAKE_TOOL_BYTES", "0"))
PARAGRAPH = int(os.environ.get("FAKE_PARAGRAPH", "25"))
SESSION = str(uuid.uuid4())
MARKDOWN = os.environ.get("FAKE_MARKDOWN") == "1"
SAMPLE = """## Summary

The **transcript** now draws a reply's text as one view. Paths like `Rap/ConversationView/Markdown.swift` stay links, and *emphasis* still works.

A second paragraph, long enough to wrap onto another line in the reply column, so the spacing between its wrapped lines shows.

1. First, the blocks are grouped into runs.
2. Then each run is composed into one text:
   - a nested item, also long enough to wrap onto another line so that its hanging indent shows clearly
   - another nested item
3. Last, the view replaces only what changed.

> A quote stays a view of its own.

```swift
let blocks = Markdown.blocks(text)
```

| Before | After |
|---|---|
| one view per block | one per run |

Done, with `inline code` at the end."""

def out(m):
    sys.stdout.write(json.dumps(m, separators=(",", ":")) + "\n")
    sys.stdout.flush()

def reply(prompt_uuid):
    out({"type": "user", "isReplay": True, "uuid": prompt_uuid, "session_id": SESSION,
         "message": {"role": "user", "content": "x"}})
    if TOOL:
        out({"type": "assistant", "uuid": str(uuid.uuid4()), "session_id": SESSION,
             "message": {"id": "msg_t", "model": "claude-fake", "content": [
                 {"type": "tool_use", "id": "toolu_1", "name": "Read", "input": {"file_path": "/tmp/big.txt"}}]}})
        out({"type": "user", "uuid": str(uuid.uuid4()), "session_id": SESSION,
             "message": {"role": "user", "content": [
                 {"type": "tool_result", "tool_use_id": "toolu_1", "content": "a" * TOOL}]}})
    mid = "msg_" + uuid.uuid4().hex[:8]
    out({"type": "stream_event", "session_id": SESSION, "event": {"type": "message_start", "message": {"id": mid}}})
    out({"type": "stream_event", "session_id": SESSION,
         "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text"}}})
    piece = ("word " * SIZE)[:SIZE]
    text = []
    if MARKDOWN:
        for i in range(0, len(SAMPLE), SIZE):
            d = SAMPLE[i:i + SIZE]
            text.append(d)
            out({"type": "stream_event", "session_id": SESSION,
                 "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": d}}})
            if RATE: time.sleep(1 / RATE)
        out({"type": "assistant", "uuid": str(uuid.uuid4()), "session_id": SESSION,
             "message": {"id": mid, "model": "claude-fake", "content": [{"type": "text", "text": SAMPLE}]}})
        out({"type": "result", "subtype": "success", "is_error": False, "result": "", "session_id": SESSION,
             "usage": {"input_tokens": 10, "output_tokens": 100}})
        return
    for i in range(DELTAS):
        # A paragraph break every PARAGRAPH deltas, as a reply has.
        d = ("\n\n" + piece) if PARAGRAPH and i and i % PARAGRAPH == 0 else piece
        text.append(d)
        out({"type": "stream_event", "session_id": SESSION,
             "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": d}}})
        if RATE: time.sleep(1 / RATE)
    out({"type": "assistant", "uuid": str(uuid.uuid4()), "session_id": SESSION,
         "message": {"id": mid, "model": "claude-fake", "content": [{"type": "text", "text": "".join(text)}]}})
    out({"type": "result", "subtype": "success", "is_error": False, "result": "", "session_id": SESSION,
         "usage": {"input_tokens": 10, "output_tokens": DELTAS}})

for line in sys.stdin:
    try:
        m = json.loads(line)
    except ValueError:
        continue
    if m.get("type") == "control_request":
        sub = m.get("request", {}).get("subtype")
        body = {}
        if sub == "initialize":
            body = {"claude_code_version": "0.0.0-fake", "current_permission_mode": "default",
                    "models": [{"value": "fake", "displayName": "Fake"}], "commands": []}
        out({"type": "control_response", "response": {"subtype": "success", "request_id": m["request_id"], "response": body}})
    elif m.get("type") == "user":
        reply(m.get("uuid"))
