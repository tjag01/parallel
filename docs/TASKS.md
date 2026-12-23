# The shared task queue

Normally you queue a task for one lane, so a lane can sit idle while another has three tasks waiting. With the shared
queue you add tasks without naming a lane, and any lane you put in `TASK_LANES` takes the next one it may start as soon
as it is free.

```sh
# in the config
TASK_LANES="E F G"        # these lanes take shared tasks; "all": every lane. Empty (the default): off
```

```sh
cc-parallel tasks add T41.md T42.md T43.md
cc-parallel tasks                 # what waits, in order, and why; what lanes are running
```

Restart the relay (only its window) after changing `TASK_LANES`. A lane it doesn't name works as before and is never
given a shared task, so lanes with a fixed role stay as they are.

## What a task file can say

All in its first 12 lines, next to `**Tags:**`; all optional:

```markdown
# T43 · Rate limits in the client
**Files:** src/client/*, docs/client.md
**After:** T41, T42
**Priority:** high
**Lanes:** E, F
```

| Line | Meaning |
|---|---|
| `Files` | What it will change, as for claims ([CONFLICTS.md](CONFLICTS.md)). The task waits while another lane's open task claims any of them, or another lane has changed one and that change is not on the base yet. This holds with `CLAIMS` off too. Without the line nothing keeps it off other lanes' files, and `add` says so. |
| `After` | Codes of tasks that must have landed first. `--after T41,T42` on `add` overrides it. |
| `Priority` | `high`, `normal` (the default) or `low`. Higher goes first; within one priority, the oldest. Without the line, `PRIORITY_TAGS` may give one ([PACING.md](PACING.md)). |
| `Lanes` | Only these lanes may take it (among `TASK_LANES`). `--lanes E,F` overrides it. |

`--model` and `--mode` name a model and mode; otherwise the model is picked as for `cc-parallel queue` (tags,
`MODEL_AUTO`, else `DEFAULT_MODEL`; `MODEL_FLOOR` holds), and a file whose `**Kind:**` is a read-only task runs as `ground`.

## Which lane takes what

On every poll, after reviews and before the inbox, the relay finds the free lanes and gives each the first task in line
that may start. A task that has to wait doesn't hold up those behind it.

A lane is free when its last task ran `cc-parallel done` and its turn is over, or it is at a shell with nothing
unfinished. It is left alone while it:

- has a launch or relay of its own in the inbox (work you assign to a lane always goes first);
- is paused, over its spend cap, reviewing, held by a hold, or waiting for its own work to be reviewed or landed;
- stopped with a question, or was left half way (its agent exited and its task never ran `done`). If that task is
  finished with, say so: `cc-parallel done <CODE> --lane <LANE>`.

`cc-parallel tasks lanes` says which of these it is, for each lane.

What the lane gets is an ordinary launch in the inbox (`--after-done` when its agent is running, so it gets a fresh
session), and the relay checks it as any other. Its kickoff also says to bring the branch up to date with the base
first, and names the tasks it builds on. If the lane is paused or capped before the launch begins, or it hasn't begun after five
minutes, the task goes back to its place in line.

## Keeping it filled

The queue only helps while there is something in it. When `TASK_LOW` (1) or fewer tasks wait, or a lane is free and none
of those waiting can start, the relay says so once, until that is over: `TASKS LOW` in `relay.log`, a `TASKS_LOW` event
for the wake, so a supervisor can add more, `ON_CHANGE` with `EVENT=tasks-low`, and a phone notification if `NTFY_EVENTS`
names `tasks`. `TASK_LOW=""` turns this off.

`add` takes any number of files, by name or by their path in `PROMPT_DIR`, so a day's tasks can go in at once:

```sh
cc-parallel tasks add ~/Downloads/T4*.md
```

Read-only (`ground`) tasks that prepare the next pieces of work make good low-priority filler.

## When a task it needs counts as finished

`done` alone isn't enough: the code has to be where the next lane can get it. A task counts as landed when it ran
`done`, no review or merge queue entry of it is still open or went wrong, and one of these holds:

- the merge queue landed it;
- its commits are on the base (the target branch here or on `MERGE_REMOTE`), as they were, rebased or squashed;
- it had nothing to land (a `ground` task, or no commits).

Until then, a lane whose own branch already has those commits may still take the task. So without a merge queue, a chain
of tasks runs on in one lane, and spreads to others once you merge.

A lane on another machine ([REMOTE.md](REMOTE.md)) can't be checked this way: its tasks count as landed when they run
`done`. The same goes for tasks that finished before the queue was turned on.

## Commands

```
cc-parallel tasks                      what waits, in order and why, and what lanes took
cc-parallel tasks add FILE... [--model M] [--mode MODE] [--after CODES] [--lanes LANES]
cc-parallel queue any FILE [MODEL] [MODE]   the same as tasks add
cc-parallel tasks cancel CODE          take a waiting task out of line
cc-parallel tasks let CODE             give it to the next free lane, whatever tasks, files or pacing it waits for
cc-parallel tasks lanes                which lanes could take a task now, and why the others can't
cc-parallel tasks waiting              "FILE MODE" of each task that lacks only a lane (for scripts)
```

Adding a file that already waits reads it again and keeps its place. Do that after editing one: a task whose file changed
since it was added is not run. A task that would end up waiting for itself is refused. One that needs a code nobody has
queued yet is taken, with a note, and waits.

`status` has a `tasks:` line, `doctor` checks `TASK_LANES`, and `relay.log` has a `TASK <code>` line each time one is
given out, goes back, is refused or waits for a new reason. A launch the relay refuses is a `TASK_REJECTED` wake event.

## With the other features

- **GitHub issues** ([ISSUES.md](ISSUES.md)) that may go to lanes in `TASK_LANES` join the same line instead of waiting
  for the next sync to find a free lane.
- **Plans** ([PLANS.md](PLANS.md)) name their lanes, and `plan go` needs them free. Keep plan lanes out of `TASK_LANES`,
  or pause them first.
- **Work queued straight to a lane** isn't held back by a shared task's files unless `CLAIMS=on`.

Tests: `tests/tasks-smoke.sh`.
