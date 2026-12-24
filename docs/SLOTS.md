# Build slots: not every lane building at once

Holding launches while the machine is busy ([RELAY.md](RELAY.md)) does not see what lanes already running do next. Four
lanes that each start a full build a minute later can use up the memory, and the system then stops programs. With
`BUILD_SLOTS` set, heavy builds and test runs take turns.

```bash
# ~/.config/cc-parallel/config
BUILD_SLOTS="2"      # at most two at once on this machine; "auto" works it out; empty (the default): off
```

A lane then runs its heavy commands as

```
cc-parallel slot cargo test --workspace
```

`slot` waits for its turn, runs the command and exits as it does. While it waits it says why, on stderr, when the reason
changes and once a minute:

```
cc-parallel slot: waiting for a free slot: 2 of 2 in use (lane C cargo test (cloudos, 12m); lane E make clippy (cloudos, 3m)) [0m so far]
```

## When a build may start

The oldest waiter goes first, and only when all of these hold:

- fewer than `BUILD_SLOTS` builds run. `auto` is one per 8 CPU threads and per 12 GB of RAM, whichever is less, at
  least one: 2 on a machine with 16 threads and 32 GB;
- at least `SLOT_MIN_FREE_MB` of RAM is available (`auto`: a third of the RAM; empty: not checked);
- while another build runs, `SLOT_GAP` (120) seconds have passed since the last start, so that build's memory shows in
  the reading first.

`SLOT_EXTRA_FREE_MB="18000"` allows one build more while that much is available. Memory is looked at only before a
start: a running build is never stopped. There is no time limit on the wait.

The slot is held by the command's own process. When that ends, crashes or is killed, the slot is free; nothing has to
give it back. A `slot` inside a build that has one runs at once.

## How lanes learn about it

- Every kickoff on this machine says how to run heavy commands.
- A Claude Code lane that starts one without a slot is refused, with the command to use instead. `SLOT_COMMANDS` is the
  list (an extended regular expression: cargo builds and tests, make, ninja, gradle, maven, go, npm, docker build and so
  on); `SLOT_ENFORCE="off"` leaves it at the kickoff. This is a reminder, not a wall: a build started by a script, or
  inside `bash -c '...'`, is not seen. Codex and Gemini lanes get the kickoff only.

The wait counts against the agent's own limit for one command, so lanes are told to run builds in the background or
with a long limit.

A commit whose git hook compiles is a build too. Add it with
`SLOT_COMMANDS="$SLOT_COMMANDS|git commit"`.

## Seeing it

`cc-parallel slots` (and `status`) shows what runs, what waits and for how long; `slots` adds how long the last day's
builds waited. `$SLOT_DIR/slots.log` has a line per build with the first words of its command, never its values.
`doctor` checks the settings.

## Several projects, and tools that limit builds themselves

All your sessions on this machine share one set of slots (`SLOT_DIR`), as they share the memory. Give each the same
`BUILD_SLOTS`; a session with it empty takes no slots and is not counted.

If a project already has its own script for this, there are two settings so nothing is limited twice:

- `SLOT_SKIP="heavy-run"` names programs that do their own waiting. `slot heavy-run make` runs at once.
- `SLOT_LOCKS="/path/heavy.lock /path/heavy2.lock"` names the files such a script takes with `flock`. A build in a slot
  then holds one of those files too, so each side counts the other's builds, and a `slot` inside the script's own slot
  runs at once. The two waiting lines stay separate: whoever looks first gets a free slot. Needs `flock` (Linux).

## Limits

- Lanes on other machines ([REMOTE.md](REMOTE.md)) build without slots.
- An emulator, a container or a dev server started outside a slot is not counted; only the memory check sees it.
- The merge queue's `MERGE_TEST` takes a slot only if you write it that way (`MERGE_TEST="cc-parallel slot make test"`),
  and the wait then counts against `MERGE_TIMEOUT`.
