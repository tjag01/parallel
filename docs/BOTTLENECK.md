# What slows the lanes

```
cc-parallel bottleneck                    the last REPORT_DAYS (7) days
cc-parallel bottleneck --days 30 --lane C one lane over 30 days
cc-parallel bottleneck --md               Markdown tables; --json for another program
```

It shows where each lane's time went: working, testing, building, or waiting, and for what. It names the biggest wait
and what shortens it. It is read-only and needs python3. Nothing has to be switched on first: it reads what Parallel
and Claude Code already keep, so it can answer for the days before you updated.

## What it reads

- `status/sprints.log` and each lane's current task: when a task started and when it ran `cc-parallel done`.
- `relay/log/relay.log`: state changes, when a launch was queued and sent, why it was held, reviews and landings, and
  when the relay was off.
- The lanes' Claude Code transcripts: what ran between two messages, and what ended each pause.

## The kinds of time

| Kind (`--json` name) | What counts |
|---|---|
| `work` | Claude thinking, reading and editing, and commands that fit no other kind |
| `test`, `build` | A test or build command running in the foreground, a pause that ended when one in the background finished, or a wait for one (a sleep loop on its log, a `Poll` of its `REPL` call) |
| `land` | `git commit`, `push`, `fetch`, `pull`, `merge` and `rebase`, with the checks their hooks run, and `gh pr` or `gh run` |
| `job` | A timer, or a sleep loop or background job that names nothing below or above |
| `lock` | A sleep loop on a lock named in `LOCKS`, or `flock` |
| `machine` | A launch held by `HOLD_FILE`, by hand or by a memory, load, heat or disk limit; or a sleep loop on `HOLD_FILE` |
| `review` | A launch held by `LAND_GATE` until the lane's last task is reviewed or landed |
| `files` | A launch held because its files overlap another lane's |
| `held` | The lane is paused or capped, or its host cannot be reached |
| `start` | A launch on its way: the old session ending, the new one coming up |
| `answer` | Stopped before `done` until somebody (you or your supervisor) wrote to it, or a permission prompt |
| `note` | The same, after a relayed note whose file name says pause, hold or "then stop", until one says resume |
| `limit` | After Claude Code reported a usage limit, or a launch held to pace usage |
| `task` | After `done`, with no launch queued |
| `off` | Idle while the relay was off, or the machine asleep. Left out of every share |

Each minute of a lane is counted once. When several commands run together, the rarer kind wins (a test over a build).

## What it cannot tell

- It cannot tell you from your supervisor: `answer` is the wait for either.
- A command is known by its words, and a sleep loop by the words of the log or marker it waits for. A test behind a
  script with another name counts as `work`.
- A lane with no transcript on this machine (another agent, another host) is judged by its states alone: `work` or a wait.
- A lane that finished but never ran `done` counts as stopped mid-task (`answer` or `note`), not as free.
- In the main checkout, only sessions that a lane's launch began are counted.
- Time before the first task in `sprints.log` is not covered. The report says so when that shortens the window.
