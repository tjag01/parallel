# The relay

The relay (`cc-parallel relay`) lets anything that can write a small file drive your lanes. That could be you from a
phone over a synced folder, a script, or a supervising agent. It does this without that writer ever getting a shell.
It runs in the `relay` window of the session (`cc-parallel up` starts it).

## The inbox

Its directory is `~/.local/state/cc-parallel/relay/`:

```
inbox/      one-line files to deliver
sent/       delivered files (moved here, never deleted)
rejected/   refused files (moved here; the reason is in log/relay.log)
withdrawn/  files taken back before they were sent (cc-parallel withdraw)
panes/      <lane>.txt: the last 200 lines of each lane's screen, refreshed about every minute
log/        relay.log, heartbeat (written every poll), relay.pid
```

You rarely write inbox files by hand. `cc-parallel send` and `cc-parallel queue` write them for you.

Each name is `<LANE>-<YYYYMMDDTHHMMSS>-<NN>-<kind>.txt`, the time in UTC. `NN` (00 to 99) counts up within the second,
across both kinds, so several sends or queues in one second each get their own file and the relay takes them in the
order they were made. The file is written whole before it appears under that name. A hand-written name may leave out
`-<NN>`, as before 0.2.10. If a name is already taken in `sent/` or `rejected/`, the relay files it there with a suffix
rather than leave it in the inbox.

### Taking one back

```
cc-parallel withdraw K "rewriting the task"     # the one launch waiting for lane K
cc-parallel withdraw K-20261221T101500-00-launch.txt     # or any inbox file, by its name in status
```

The file moves to `withdrawn/`, `relay.log` gets a `WITHDRAW` line with your reason, and the command prints how to queue
it again. With several launches waiting for the lane it lists them and takes none. It can't cross a launch that is going
out: either it is taken back whole, or you are told it was sent.

- If the launch had already used the lane's `done`, that marker is put back. If it had already sent `/exit`, the session
  still ends, and the command says so.
- One that the shared queue gave out is cancelled there too, so no other lane gets it. A lane's review goes to a headless
  round instead.
- `status` and the dash list what was taken back in the last 24 hours.

Don't move files out of `inbox/` by hand. If someone does, the relay notices within about a minute, also when it was
restarting at the time, and logs `GONE <file>: moved out of the inbox by hand, never sent`, with where it is now. It can
only tell for a file it had logged as held.

### `<LANE>-<YYYYMMDDTHHMMSS>-<NN>-relay.txt`
```
review-notes.md 3fa9c2e1
```
The fields are a file in `PROMPT_DIR` and the first 8 hex characters of its sha256. The relay types `RELAY_TEXT`
into the lane's running Claude Code session, with the file's full path filled in:

> Read /home/you/Downloads/review-notes.md whole (sha256 starts 3fa9c2e1) and follow it.

The file itself is never typed and never executed. The agent reads it, so the agent knows which version it was sent.

### `<LANE>-<YYYYMMDDTHHMMSS>-<NN>-launch.txt`
```
fix-login-redirect.md opus task 9b01d4aa exit
```
The fields are the file, the model, the mode and the sha8, plus an optional `exit`.
- When the lane is at a shell, the relay types `cc-parallel launch <lane> <file> <model> <mode> <inbox file>`. With that
  last word, one inbox file starts at most once, and not at all after it was taken back.
- With `exit`, a lane that is still running Claude Code gets `/exit` first, and the launch follows once the shell is
  back.
- If Claude Code answers the `/exit` with a question, the relay answers only two, each by its exact words: the
  background-work dialog ("1. Exit and stop tasks", answered `1`), and the unsent-feedback-draft prompt ("Esc to
  discard and exit", answered Esc, never Enter, which would send the draft). The feedback prompt is checked before
  `/exit` is typed, and a relay line is held, not typed, while a lane shows it.
- Without `exit`, the launch waits until the lane is free. One exception: a session that `cc-parallel up` resumed
  (after a reboot or a killed tmux server) and that nobody has given work to since, by a prompt or a relay, is
  ended with `/exit` as if the launch said `exit`, so the launch starts a fresh session (`RESTORED <lane>` in the
  log). A resumed session that has been given work is treated like any other running session.
- With `next` (`cc-parallel queue … --after-done`), the launch waits until the lane's current task runs
  `cc-parallel done`. Then the relay consumes that marker, sends `/exit` and launches. Only one follow-on per lane is
  armed at a time, and a lane that stopped for a ruling never says done, so nothing starts behind its back.
- A lane's launches go in the order they were queued. While an earlier launch for the lane waits in the inbox, a
  later one is held (`waits for <file>, queued earlier`): it neither arms, nor sends `/exit`, nor launches. A relay
  line queued after a launch for its lane waits once that launch has sent `/exit`, so it reaches the session the
  launch starts; before that (the launch held by `HOLD_FILE`, or waiting for `done`) it goes to the running session.
  While a just-launched session starts, a relay line is held as `lane X is starting Claude Code`.

## The checks

Every check runs before anything is typed. A file that fails one is moved to `rejected/`.

- The name matches the patterns above, and the lane is one of `LANES`.
- It is a regular file (not a symlink), under 1 KB, with exactly one line.
- It holds only letters, digits, spaces and `. _ -`: no quotes, no `$`, `;`, `|`, `&`, `>`, `<` or backticks.
- The named file exists in `PROMPT_DIR`, and its sha256 starts with the given 8 characters. This is checked again
  before every attempt, so a file rewritten or removed while its launch is held is refused, never sent as a text
  nobody queued. The log says which, with both sha prefixes and the exact command to re-queue, for example:
  `REJECT A-…-launch.txt: t6.md changed after it was queued (queued sha 40e33262, now 506f1496); nothing was sent.
  To send the new text, re-queue: cc-parallel queue A t6.md opus task --after-done`. If the launch had already been
  armed (its lane's `done` consumed, `/exit` sent), its markers move to `rejected/` too and the `done` marker is put
  back, so the re-queued `--after-done` starts without a second `done`.
- The model is in `MODELS`, and the mode is `task`, `sprint`, `ground` or `resume`.
- A relay line goes only to a lane whose pane is running Claude Code. Otherwise it is held and retried. "Running
  Claude Code" means the pane's foreground process group holds a process named as in `CC_PROCS`. tmux's own
  `pane_current_command` names only that group's leader, which is the wrapper shell for a session `up` resumed.
- A held file is checked again on every poll. Its `HOLD` line is logged once per reason; once it has waited
  `HELD_WARN_MIN` minutes (15) since it was queued, one `WARN HELD <file> for N min` line is logged too, and its
  `SENT` line later says what it was held for.
- A launch goes only to a lane at its shell, or after `/exit` when asked.
- With `HOLD_FILE` set, a launch, including its `/exit`, waits while that file's first line is not `FREE` (a
  missing file or an empty or unknown first line holds too). Relay lines are not held. When the file says `FREE`
  again, every held launch goes in the next poll, so several lanes can start at once.

- With a machine-pressure threshold set (`HOLD_MIN_FREE_MB`, `HOLD_MAX_LOAD`, `HOLD_MAX_TEMP_C`, `HOLD_MIN_FREE_GB`), a launch also
  waits while the machine is busy, then through a cooldown, and launches go one `HOLD_LAUNCH_GAP` apart. See
  "Machine pressure" below.

Before it types, the relay clears the lane's input line (Ctrl-U), so a half-typed draft or a ghost suggestion in the
prompt never merges with the delivered sentence. It does the same at a shell before a launch.

## Never an answer, and never twice

**A lane that is asking something is not typed into.** While Claude Code shows a permission prompt, a question or a plan
to approve, Enter would pick the option it stands on, mostly "Yes". So a relay line and `/exit` are held
(`HOLD … lane A is asking something`) until someone answers in the lane. The relay looks before it types and again just
before Enter; a prompt that opens in the last few hundredths of a second can still get the Enter. It recognises the prompts
of Claude Code by their numbered list or their "esc to cancel" line. Other agents (`AGENT`) are not checked.

**What was typed is not typed again.** Before the first key the relay writes `inbox/.typing-<file>`, and after Enter it
marks it as typed. A closed relay window, `kill`, or even `kill -9` lets the line finish. The next relay then files the
delivery instead of repeating it. Only a line that never got its Enter (a power cut) is typed again, after 15 seconds and
with a `RETYPE` line in the log. For a lane on another machine the relay asks that machine whether the Enter went in, also
when only ssh's answer was lost ([REMOTE.md](REMOTE.md)).

**A launch is `SENT` once the lane has started it**, which it says with `inbox/.started-<file>`. Until then the launch stays
in the inbox (`waiting for the lane to start it`). If nothing starts, it is typed again after a minute and then every ten,
each time with a `WARN` line: look at the lane's window, or take the launch back with `cc-parallel withdraw`. A lane on
another machine counts as started when the line was typed there; if that machine says it was not, it is typed again on the
next poll.

## Stopping and starting

- Ctrl-C in the relay window is ignored on purpose, so a stray keystroke cannot stop it. Stop it with
  `kill $(cat ~/.local/state/cc-parallel/relay/log/relay.pid)`.
- Every start and exit is logged, so a supervisor can tell a stopped relay (a stale `heartbeat`) from a quiet one.
- `cc-parallel up` starts it again if it is not running.
- The log says `MACHINE HOLD` / `MACHINE FREE` each time the hold file or the machine's pressure changes, and the
  `START relay` line names the hold file when one is set.

## Machine pressure

`HOLD_FILE` is a hold that a person or a build script sets. Machine pressure is one the relay sets for itself, from
the machine's own readings, so a launch never piles onto a laptop that is short of memory, overloaded or hot.

| Setting | Holds while | Linux and WSL read | macOS reads |
| --- | --- | --- | --- |
| `HOLD_MIN_FREE_MB` | available RAM is under this many MB | `MemAvailable` in `/proc/meminfo` | `vm_stat`: free, inactive and speculative pages |
| `HOLD_MAX_LOAD` | the 1-minute load average per CPU core is over this | `/proc/loadavg` | `sysctl vm.loadavg` |
| `HOLD_MIN_FREE_GB` | the lanes' disk has under this many GB free | `df` on the first lane | the same |
| `HOLD_MAX_TEMP_C` | the hottest sensor reads over this many °C | `/sys/class/thermal/thermal_zone*/temp` | nothing (needs root): ignored |

- Each threshold is off while empty, and all are off by default, except that `init` sets `HOLD_MIN_FREE_MB` to a quarter
  of the RAM for more than four lanes. `doctor` warns when so many lanes run here without it. A starting point:
  `HOLD_MIN_FREE_MB=4096`, `HOLD_MAX_LOAD=1.5`, `HOLD_MAX_TEMP_C=90`.
- A reading this machine does not have (temperature on macOS, and usually in WSL) is skipped, never held on: the
  `START relay` log is followed by a `MACHINE checks:` line that names what is ignored, and `doctor` warns for it.
  A sensor that reads 0, below 0 or 150 °C and over is one that is not wired up, and is skipped too.
- A threshold that is not a number holds every launch, as a broken `HOLD_FILE` does, and `doctor` fails on it.
- After the last reading over a threshold, launches stay held for `HOLD_COOLDOWN` (120) seconds ("machine cooling
  down"), so a launch that brings the load back up does not make the hold flap. The time of that reading is kept in
  `$STATE_DIR/machine-busy`.
- With any threshold set, two launches go at least `HOLD_LAUNCH_GAP` (30) seconds apart, so the reading before the
  second already sees the first one's Claude Code loaded. Without thresholds, held launches still all go in one poll.
- Machine pressure gates what `HOLD_FILE` gates (relay launches with their `/exit`, `plan` rounds and wake retries),
  except resumes: `up` and `restore` resume sessions whatever the readings say, because a reboot's load would
  otherwise leave every lane at a shell. Relay lines are never held for it.
- The log says `MACHINE HOLD: machine busy (free RAM under 4096 MB) · free RAM 3120 MB · load 0.40/core · temp 71°C`
  when it starts and `MACHINE FREE · ...` when it ends, logged only, never passed to `ON_CHANGE`. Each held launch
  logs its `HOLD` once per cause, not once per reading.
- `cc-parallel status` shows a `machine:` line with the readings and the thresholds; `doctor` shows each threshold
  with this machine's reading. Neither writes anything.
- The reading paths are settings too (`MEMINFO`, `LOADAVG`, `THERMAL_GLOB`), which the smoke tests use to feed
  readings on every platform.

## Low disk

Cleanup (`gc`, with `GC_GLOBS` set) leaves the caches of working lanes and those a process uses alone, so with every
lane busy it may free too little. Two things then happen before the disk is full:

- **A warning.** Every `GC_EVERY` (30) polls the relay looks at the free space. When it is still under
  `GC_MIN_FREE_GB` after cleanup ran, the log says `DISK LOW`, and `status`, the dash's "Needs you" box and your phone
  (`disk` in `NTFY_EVENTS`) say how much is free and which three lanes hold the most, with what each is doing. It is
  sent once: the warning lasts until a tenth more than the limit is free (`DISK OK`), and only then can a new one start.
- **A pause, if you set one.** Under `HOLD_MIN_FREE_GB` new launches wait, as under any machine pressure; running
  sessions go on. When there is room again they start by themselves. Keep it well under `GC_MIN_FREE_GB`, so that
  cleanup and the warning come first (`doctor` warns when it is not).

**What cleanup never removes**, however broad `GC_GLOBS` is: a directory that holds, at any depth, a `.git` (a nested
repository, a submodule or a worktree) or a folder named `*.git` (a bare one), a `.env` or `.env.*` file, or a file that git tracks. `gc` keeps the whole
directory and says why (`gc: keep <dir> (it holds a git repository: clone/.git)`), also with `--dry-run`, and it keeps
it when find or git cannot tell. Tools leave such names in real caches too, so these do not count:

- `.env.example`, `.env.sample` and `.env.template`;
- env files inside a package in `node_modules` (one directly in `node_modules` does count, and so does any `.git`);
- anything in cargo's `build/<crate>-<hash>/out`, which only build scripts write.

Other tools that clone into their build folder (CMake's `_deps`, for one) keep it from being collected: name the folders
beside the clone in `GC_GLOBS`, or delete it yourself. A `.cc-parallel-gc.*` folder that `gc` keeps is what an earlier
version began to delete: take what you need from it, then remove it.

Without `GC_GLOBS`, the warning uses `HOLD_MIN_FREE_GB` as its limit; with neither set, the disk is not watched. The
sizes are of whole lane directories, read by `du` in the background, and refreshed hourly while the disk is low. The
disk is the one the first lane is on; lanes on other hosts are not counted.

## Lane states

Each launch installs six hooks through `--settings`:

| Hook | State |
|---|---|
| `SessionStart` | `resumed`, only for a session `restore` (or `up`) resumed; otherwise the state is left as it is |
| `UserPromptSubmit` | `working` |
| `PreToolUse` | `working` |
| `Notification` | `waiting` |
| `Stop` | `idle` |
| `SessionEnd` | `ended` |

The relay logs every change, and runs `ON_CHANGE` with `LANE`, `STATE` and `EVENT` set whenever a lane turns
`idle` or `waiting`. That is the moment a supervisor should look at the lane, so it is the one worth a notification.

A resumed session gets no prompt, so before 0.2.36 no hook fired and its state said `starting` until someone gave it
work (`doctor` then blamed the hooks). It now says `resumed`: up, at its prompt, with nothing to do. That is not an
`idle` event, so it wakes nobody, and a launch queued for the lane still replaces the session with a fresh one.
Sessions resumed by an older version have no `SessionStart` hook; `status`, the bars and `doctor` show them as
`resumed` too once they have said `starting ... restore` for two minutes.

## Waking an agent on lane events

`ON_CHANGE` tells a person; it gets `WHY` (finished, stopped, paused, waiting, idle or ended) and `TASK`. `NOTIFY_CHAT`
tells the Claude chat you supervise from ([CHAT.md](CHAT.md)). `WAKE_CMD` starts a supervisor: a command the relay runs once per batch of lane events,
so an agent can rule a stop, record a report or start the next task the moment it is needed, with nothing polling.

**Events.** When a lane turns `idle` or `waiting`, the relay looks for files newer than their markers in
`~/.local/state/cc-parallel/wake/mark/`:

- each `NAME=glob` of `WAKE_LANE_GLOBS`, under that lane's directory;
- `status/<lane>.done`, written by the lane's `cc-parallel done`, as the event `DONE`;
- with `LESSONS=on`, `status/<lane>.lesson`, grown by the lane's `cc-parallel lesson`, as the event `LESSON`
  (in the default `WAKE_QUIET_NAMES`, so it rides with the next other event; see [LESSONS.md](LESSONS.md));
- each `NAME=glob` of `WAKE_GLOBAL_GLOBS`, absolute.

Two events come from no file at all: `ENDED`, when a lane's session closes while it works, and `QUIET`, when a lane left
its task with no done, STOP or other event file and is still idle or waiting `QUIET_AFTER` (300) seconds later. Each comes
at most once per launch or relay. A lane that ends its turn while a background job runs can also be `QUIET`; name it in
`WAKE_QUIET_NAMES` if that wakes your supervisor too often.

A marker moves to the newest file it has seen (`touch -r`). The relay's start sets every missing marker without an
event, so turning the wake on never replays old files. A lane turning `working` starts nothing.

**Fewer check-ins for lanes that keep landing.** A lane is *trusted* once its last `TRUST_STREAK` (3) tasks in a
row ran `cc-parallel done` with no stop between (from the sprint metrics in `status/sprints.log`; a task replaced
without either is skipped), and while it has no STOP file waiting. Names in `WAKE_TRUSTED_QUIET` (empty by default;
for example `"DONE REPORT"`) are quiet for a trusted lane: they go into the next batch, but start one on their own only
after waiting `TRUST_MAX_QUIET` (4 h). A new or stopping lane is not trusted, so its every event wakes as before, and
STOP events always wake unless you name them. `cc-parallel status` lists the trusted lanes. Plan events
(`PLAN_DONE`) carry no lane and always wake.

**Overlaps (`CONFLICT`).** The conflict radar (below) adds a `CONFLICT` event, with no lane, the first time two lanes
have changed the same file; its path is `status/conflicts.d/<lane>-<lane>`, which lists the files one per line. A pair
wakes once: it wakes again only after it has cleared and come back. `CONFLICT_WAKE="off"` keeps the radar but sends
no event; or name `CONFLICT` in `WAKE_QUIET_NAMES` to let it ride the next batch.

**Batches.** Each event is one line in `wake/pending`. When a pending event is not quiet (`WAKE_QUIET_NAMES`, default
`LESSON`; `PAUSED` too before 0.2.71), the relay starts a detached batch and goes straight back to its loop. The batch:

1. gathers events (see *Adaptive cadence* below; with `WAKE_ADAPTIVE="off"` it just sleeps `WAKE_BATCH_SLEEP`
   seconds), so events that come together make one run;
2. waits for `WAKE_MIN_GAP` (`WAKE_URGENT_GAP` when it hurries) and `WAKE_MAX_PER_HOUR`, at most `WAKE_MAX_DEFER` seconds (past that it logs
   `WAKE deferred` and leaves the events for the next batch);
3. moves `pending` to `wake/batches/<time>.events` and runs `sh -c "$WAKE_CMD"` with `WAKE_EVENTS_FILE` naming it,
   under `WAKE_TIMEOUT`, with its output in `wake/runs/<time>.log`;
4. logs `WAKE ran rc=<rc> events=<n> log=<path>` to `log/wake.log` and `log/relay.log`.

**Adaptive cadence** (`WAKE_ADAPTIVE="on"`, the default). An idle lane is time lost until the supervisor answers;
a working lane is not. So the batch's pace follows the lanes, and still nothing polls: a batch exists only because an
event came in, and while it gathers it reads the lanes' state files every few seconds.

- *Lanes sit idle:* when `WAKE_URGENT_IDLE` (50) % or more of the live lanes (working, idle or waiting; a lane whose
  session ended, or that never ran, does not count) are idle or waiting with no launch or relay queued for them in the
  inbox, the batch runs `WAKE_URGENT_SLEEP` (20) seconds after it started, and the gap since the last run need only be
  `WAKE_URGENT_GAP` (60) seconds. It logs `WAKE hurries: <n> of <m> live lanes sit idle with nothing queued`.
- *Lanes still work:* each new event gives the batch another `WAKE_BATCH_SLEEP` (90) seconds, so a burst of events
  (several lanes finishing within minutes) becomes one run, up to `WAKE_BATCH_MAX` (600) seconds from its start. The
  usual `WAKE_MIN_GAP` holds. A batch that gathered longer than usual logs `WAKE gathered a burst for <n>s`.

If lanes turn idle while a batch gathers, it hurries from then on. The short wait and gap never exceed the normal
ones, and `WAKE_MAX_PER_HOUR` and `WAKE_MAX_DEFER` hold either way. `cc-parallel status` shows which pace applies now.
The trusted-lane rules above still decide whether an event starts a batch at all.

**Retries.** A run that exits non-zero (a network outage, say) puts its events back at the head of `wake/pending`, and
the same batch tries again: after `WAKE_RETRY_BACKOFF` seconds (120), then twice as long each time, at most
`WAKE_RETRY_MAX_GAP` (1800), for up to `WAKE_RETRIES` (6) retries. A retry goes through steps 1 to 4 again, so
`WAKE_MIN_GAP` and `WAKE_MAX_PER_HOUR` still hold and events that came in meanwhile join it. While `HOLD_FILE` says
anything but `FREE` a retry waits (logged once), as launches do. The backoff is kept in `wake/retry` and counts wall
time, so a laptop that slept through it retries soon after it wakes. A run gets `WAKE_ATTEMPT` (1, then 2 for the first
retry, and so on) and the same event lines again, with their first times. When the retries run out the batch logs `WAKE gave up` and the events stay
in `pending`: the next new event carries them into its run. A run stopped by `WAKE_TIMEOUT` is not retried, because it
may already have acted (rc 124, 137, or 143 where `timeout` is missing). `WAKE_RETRIES=0` turns retries off. So make `WAKE_CMD` exit non-zero only when the round did
not happen.

**Restarts and sleep.** The relay keeps the last state it saw of each lane in `relay/states`. When it starts again (its
window was closed, it was killed, an update), it reports what changed while none ran: a lane that turned `idle` or
`waiting` fires `ON_CHANGE` once, also when it did a whole turn meanwhile (`EVENT` is then `idle->idle`), and the new
files of every lane that is not on a turn become events. A lane that is still working is looked at when its turn ends, and
one on a host that cannot be reached when the host answers. `relay/left` keeps the lanes that may still become `ENDED` or
`QUIET`, so a restart does not lose those either (`QUIET_AFTER` goes on counting). What an earlier relay reported is not reported again, and
with no `relay/states` yet (a first start, or the first after an upgrade) `ON_CHANGE` does not run for the lanes as they
stand.

The relay's start also runs events that are still pending. When a relay poll comes more than two minutes late (the machine
slept) it logs `RESUME`, looks at `WAKE_GLOBAL_GLOBS` for files that came in meanwhile, and starts a batch for any
pending event. Nothing else polls: lane events still come only from lanes turning idle or waiting.

A batch that is stopped during a run, also by `kill -9` or a power cut, does not lose its events: `wake/run` names the
run from before they leave `pending` until its end is dealt with. The next relay poll or batch puts them back, as a
failed run's, so the backoff, `WAKE_RETRIES` and `WAKE_ATTEMPT` apply. Three cases are left alone: a batch that still
lives, a run that still lives without its batch (nothing else runs until it ends), and a run that finished or reached
`WAKE_TIMEOUT`, whose events are not repeated. When a kill took away everything that could see how a run ended, it is
tried again, so a run with `WAKE_ATTEMPT` above 1 should first check what is already done.

Only one batch runs at a time. Events that come in during a run form the next batch, which the same batch starts
after the run. A run is not a lane: `CC_PARALLEL_LANE` is unset for it, so a Claude Code session it starts writes no
lane state. A batch outlives a relay restart.

`cc-parallel wake-test` queues one `TEST` event and runs one batch now, in the foreground, without waiting for a
retry's backoff. With `WAKE_CMD` empty it says the wake is disabled. If its run fails, the `TEST` event is dropped and
any real events go to a detached batch that retries them.

**Example: a headless Claude Code round.** The config:

```bash
WAKE_CMD="$HOME/.local/bin/lanes-orchestrate"
WAKE_LANE_GLOBS="STOP=target/*-scratch/drafts/STOP_QUESTIONS.md PAUSED=target/*-scratch/drafts/PAUSED.md"
WAKE_GLOBAL_GLOBS="REPORT=$HOME/Downloads/*_REPORT_*.md"
```

and `~/.local/bin/lanes-orchestrate`:

```bash
#!/usr/bin/env bash
# One headless round per batch of lane events. It reaches lanes only through the relay inbox.
set -u
cd "$HOME/projects/myapp-lanes" || exit 2
exec claude -p --model opus "$(cat "$HOME/orchestrator-prompt.md")

## Events
$(cat "$WAKE_EVENTS_FILE")"
```

Write the prompt so that the round only reads, writes ruling files into `PROMPT_DIR`, and acts on lanes by writing
relay records (`cc-parallel send` or `cc-parallel queue`), never by typing into a pane, then exits. The relay's checks
then apply to everything it does. Give it the same hard limits you give lanes, and read "Permissions" in the README
before you add `--dangerously-skip-permissions`.

## The conflict radar

Two lanes that edit the same file will meet at merge time. The relay tells you while they still work.

The radar only reports. To keep lanes from starting on the same files (`CLAIMS`), to send the later lane a note on a
new overlap (`CONFLICT_ACT`), and to stop lanes conflicting on the version and changelog (`MERGE_BUMP`), see
[CONFLICTS.md](CONFLICTS.md).

Every `CONFLICT_EVERY` polls (6, so once a minute at `POLL=10`) it lists, for each lane, the files it has changed:
the lane's commits since it left the base, plus staged, unstaged and new untracked files (`git diff --name-only
<merge-base>` and `git ls-files --others --exclude-standard`). A file in two lanes' lists is an overlap.

- **The base** is `CONFLICT_BASE` when set. Otherwise it is the main checkout's `main` (or `master`), or `origin/HEAD`
  when local `main` only trails it. Each lane is measured from its merge-base with it, so work every lane got with the
  base is never counted, and a lane merged into `main` counts only what came after. A lane on `main` itself counts
  only its uncommitted changes.
- **Cheap.** A lane's list is cached in `status/<lane>.files` and read from git again only when its hooks have run
  since (every tool call writes its status), its `HEAD` or the base moved, or the list is `CONFLICT_MAX_AGE` (600)
  seconds old. git is only read: no fetch, and `GIT_OPTIONAL_LOCKS=0`, so a look never writes a lane's index while its
  agent works.
- **Not counted:** files matching `CONFLICT_IGNORE` (globs, matched against the path and the file name, e.g.
  `"Cargo.lock *.snap"`), and Parallel's own signal files (`STOP_GLOB`, `WAKE_LANE_GLOBS`), which every lane writes.
  `VERSION` and `CHANGELOG.md` do count: those are merges you want to see coming.
- **Where it shows.** `status/conflicts` holds one `<lane> <lane> <file>` line per shared file. `cc-parallel status`
  lists each pair and its files; `cc-parallel conflicts` shows the same, and `cc-parallel conflicts --now` reads git
  afresh without writing anything. In the wall, the bottom line counts the overlaps in amber and each lane's title
  names the lanes it shares files with (`⇄ B D`, `<> B D` without UTF-8). `relay.log` gets `CONFLICT A B: n file(s)
  changed in both: ...` when a pair appears or grows, and `CONFLICT-CLEAR A B` when it is gone. With `WAKE_CMD` set, a
  new pair is a `CONFLICT` event (see above).
- `CONFLICT_RADAR="off"` turns it off. `cc-parallel doctor` says which base it measures against.

