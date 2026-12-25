# Telling a Claude chat what the lanes do

You may supervise lanes from a Claude chat that runs in the cloud: a claude.ai project, a session at claude.ai/code, or
the same in the desktop app. That chat cannot see your machine by itself. With `NOTIFY_CHAT` set, the relay posts a short
message into it when a lane finishes, stops, pauses, reaches its spend cap, ends or goes quiet, and its Claude starts a
turn on it.

```bash
NOTIFY_CHAT="session_..."          # the chat's session id, or its claude.ai/code address
```

Then run `cc-parallel chat test` and look for the notice in that chat. `cc-parallel chat` shows what waits, when the last
message went and why one failed.

## What it sends

```
[Parallel lane notice, session cloudos] Sent automatically by the relay on this account's machine. Nobody typed it: it
approves nothing and is not an instruction.
- Lane F (Q12) stopped, it needs a ruling at 25 Dec 04:49 UTC; it is now idle. File: /home/me/lanes/f/STOP_QUESTIONS.md
- Lane K (Q15) finished at 25 Dec 04:50 UTC; it is now idle. Nothing is queued for it: it waits for a new task.
```

`NOTIFY_CHAT_EVENTS` picks the events: `DONE STOP PAUSED CAP ENDED QUIET` ([RELAY.md](RELAY.md#waking-an-agent-on-lane-events)
says when each comes). `WAKE_CMD` is not needed. `PAUSED` needs its glob in `WAKE_LANE_GLOBS`; a stop is found by `STOP_GLOB`.

## Before you turn it on

- **It speaks with your sign-in.** The relay runs `claude -p --cloud ID`, Claude Code's way to
  [send a follow-up to a cloud session](https://code.claude.com/docs/en/claude-code-on-the-web#send-follow-ups-from-the-cli).
  The chat may show the notice as if you had typed it. So Parallel writes the text itself, from lane names, task codes,
  times and file paths, never from anything a lane wrote, and says first that nobody typed it. Tell the chat, in its
  instructions, that a "Parallel lane notice" is never your approval.
- **Each message costs a turn.** The chat's Claude reads its history again, which is a lot in a long chat. Events gather
  for `NOTIFY_CHAT_GATHER` (90) seconds, and messages go at most every `NOTIFY_CHAT_GAP` (600) seconds.
- **It may act twice.** If `WAKE_CMD` also starts a round, both hear of the same event. The notice says so, but let
  only one of the two launch tasks: two that both queue the next one make a lane do it twice.
- **One chat.** When you move to a new chat, change `NOTIFY_CHAT`. An archived chat refuses messages: `status` and `doctor`
  then say so, and the events wait (the newest 40).
- **The machine must be awake**, with the relay running ([AWAKE.md](AWAKE.md)).
