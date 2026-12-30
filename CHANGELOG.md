# Changelog

Earlier versions are described in their commit messages (`git log`).

## 0.2.71 (30 Dec 2026)

The Claude chat you supervise from can now be told when a lane finishes, stops, pauses, reaches its cap, ends or goes
quiet. Before, only a separate background round heard of it. Off by default. See [docs/CHAT.md](docs/CHAT.md).

- **`NOTIFY_CHAT`** names a chat that runs in the cloud. Events that come close together make one message, at most one
  every `NOTIFY_CHAT_GAP` (600) seconds; one that fails is tried again. `cc-parallel chat` shows it, `chat test` tries it.
- **`ENDED` and `QUIET` events:** a session that closes mid-task, and a lane that goes quiet without a done or a stop file,
  used to wake nobody. `QUIET_AFTER` (300) is how long a lane is quiet first.
- **A pause wakes the supervisor.** `PAUSED` is no longer in the default `WAKE_QUIET_NAMES`; add it back to keep pauses quiet.
- **`ON_CHANGE` gets `WHY` and `TASK`**, so a desktop notice can say "lane F (Q12) stopped", and it also runs when a session
  ends mid-task.
- These events and the desktop notice survive a relay restart, as the others do since 0.2.68.
- The relay no longer logs a script error of its own when a lane is parked while it reads that lane's task.
- Tests: `tests/chat-smoke.sh`, in CI on Linux and macOS.

## 0.2.70 (29 Dec 2026)

Cleanup and the merge queue never remove or overwrite your files, a remote note arrives once, and a lane that runs an old
plugin or skill is named. One new setting: `STALE_CHECK` (on).

- **`gc` keeps a directory that may hold work,** however broad `GC_GLOBS` is: one with a git repository, a `.env` or a file
  git tracks in it. It says why. Real caches (`target/`, `node_modules`) still go.
- **The merge queue touches only its own worktree.** It made git forget a lane whose folder was away at that moment. With its
  own folder broken, inside another repository, it could reset that repository.
- **Landed work no longer replaces a file git ignores** (a `.env`) in your checkout. The queue waits and
  `cc-parallel status` names the file.
- **Reusing a parked lane** is refused when that would overwrite such a file; the next free lane is used.
- **A line for a lane on another machine arrives once,** also when only ssh's answer was lost: the relay asks that machine
  whether the line went in. An `/exit` that never got there is typed again instead of holding the launch for good.
- **Old plugins and skills are named** in `cc-parallel status`, `doctor`, the lane's status bar (`old plugin`) and the dash,
  with what to do: [docs/PLUGINS.md](docs/PLUGINS.md).

## 0.2.69 (29 Dec 2026)

Parallel's locks hold on Ubuntu 25.10 and 26.04. No new setting.

- **Two processes could take the same lock.** The `mkdir` there (Rust's coreutils, up to 0.10) can
  tell two processes that ask at the same moment that each of them made the directory. Then two builds could share the
  last build slot, or two runs of the wake, the reviews or the merge queue could start together. Parallel now goes by
  what `mkdir -v` prints, which only the maker gets. Fedora, Debian, macOS and Ubuntu 24.04 were not affected.
- **Locks your agents take** (`LOCKS`): the example in `docs/LOCKS.md` had the same fault. If you copied it, change the
  `until mkdir ...` line to the new one.
- Tests: `tests/locks-smoke.sh`, in CI on Linux and macOS.

## 0.2.68 (29 Dec 2026)

A relay restart, a kill or a reboot no longer loses a lane's STOP or a review. No new setting.

- **What a lane did while no relay ran is reported.** The relay keeps each lane's last state in `relay/states`. A STOP, a
  finish or an ended turn in the gap starts the wake and `ON_CHANGE` once; what was reported before is not repeated. The
  first STOP of a lane that `SCALE` adds is reported too.
- **The events of a wake run that was killed come back,** and the next run is told it may be a repeat (`WAKE_ATTEMPT`).
  A run that finished or reached `WAKE_TIMEOUT` is not repeated, and one that outlived its batch gets no second beside it.
- **Finished work always reaches its review or the merge queue,** once, also when the relay is killed while it takes the
  work in.
- **A review whose runner died goes back in line** (twice at most) instead of staying "running" for ever with its lane's
  gate shut. A verdict it had already written is used.
- **A runner killed while it acts on a verdict or a landing** no longer loses the landing or the findings: that step is
  done again. A note or an event may then come twice; the work lands once.
- **A review that an older version left half done** ends as an error, with a line in `relay.log`, and its gate opens. It
  is not run again, because newer work may have replaced it.
- After a reboot, a pid that now belongs to another process no longer blocks wakes, reviews or the merge queue.

## 0.2.66 (29 Dec 2026)

What the relay types arrives once, and never answers a question for you. Five ways to lose or repeat work, found by an
audit and shown in a scratch copy, are closed. No new setting.

- **A lane that asks something gets no Enter.** A note (or `/exit`) typed while Claude Code showed a permission prompt
  pressed "1. Yes": the command ran and the note was lost. Both are now held until the prompt is answered, and the relay
  looks again just before Enter.
- **A relay stopped while it types** (a closed window, a kill, a crash) no longer sends a note twice, starts a task twice
  or ends the session it has just started. It finishes the line, and the next relay sees that it went out.
- **`launched` means started.** The relay logs a launch as sent once the lane has begun it. It clears the shell's line
  first, and a launch that does not start is typed again after a minute, with a `WARN`.
- **The shared queue** writes down which lane has a task before the launch is out, so a relay killed in between cannot
  give it to a second lane.
- **Test scripts stop** when a scratch directory cannot be made. They went on with an empty path, and the clean-up at
  their end then stopped the default tmux server: on a full disk, your lanes.
- Tests: `tests/delivery-smoke.sh` (36 checks) and `tests/guard-smoke.sh`, in CI on Linux and macOS.

## 0.2.65 (23 Dec 2026)

Two notes the relay writes in the same second no longer share a file. The second replaced the first, whose queued sha then
no longer matched, so the relay refused it and the lane never got it.

- Overlap, rebase, review and could-not-land notes each take a free name as they are made (`-2`, `-3` when it is taken).
- Tests: three more checks in `tests/claims-smoke.sh`.

## 0.2.64 (23 Dec 2026)

A queued launch can be taken back, and an update that waits says why. A launch someone had moved out of the inbox by hand
looked lost, and a hung GitHub check held an update back for 45 minutes with only a log line to show for it.

- **`cc-parallel withdraw LANE|INBOX-FILE [WHY]`** moves a waiting launch (or relay) to `relay/withdrawn/`, logs it with
  your reason and prints how to queue it again. A `done` it had used is put back; one from the shared queue is cancelled
  there too. `status` and the dash list the last 24 hours. See [docs/RELAY.md](docs/RELAY.md#taking-one-back).
- **Moved by hand:** the relay logs `GONE` for a held file that left the inbox another way, also during its restart.
- **Waiting updates:** with `AUTO_UPDATE=pull`, `status`, `update` and the dash say which version waits, how long and why.
  `doctor` warns when a GitHub check failed or the wait passes an hour.
- **Time limits on Parallel's own GitHub checks:** Linux 45 minutes, macOS 55, Windows 20, and less for the setup steps.
- `cc-parallel bottleneck` counts a launch taken back as waiting until then.
- Tests: `tests/withdraw-smoke.sh` (29 checks), and ten more in `tests/update-smoke.sh`.

## 0.2.63 (23 Dec 2026)

Heavy builds take turns, so lanes that all build at once no longer use up the machine's memory. Off by default. See
[docs/SLOTS.md](docs/SLOTS.md).

- **`BUILD_SLOTS`** (empty: off; a number or `auto`): at most this many heavy builds or test runs at once on this
  machine, across all your sessions, oldest waiter first, and only with enough RAM available (`SLOT_MIN_FREE_MB`).
- **`cc-parallel slot CMD`** waits for a slot, says what it waits for, runs CMD and exits as it does. A build that ends
  or is killed frees its slot by itself. `cc-parallel slots`, `status` and `doctor` show them.
- Each kickoff tells the lane, and a Claude Code lane that starts a heavy command without a slot is told how to run it
  (`SLOT_ENFORCE`, `SLOT_COMMANDS`).
- `SLOT_LOCKS` and `SLOT_SKIP` share one limit with a tool that already limits builds, instead of limiting twice.
- Tests: `tests/slots-smoke.sh`, in CI on Linux and macOS.

## 0.2.62 (23 Dec 2026)

Lanes no longer open your sign-ins and private keys by accident. Every Claude Code lane and every headless round
(reviews, plans) gets `Read` deny rules for the usual secret files, with nothing to set up. See
[docs/GUARDRAILS.md](docs/GUARDRAILS.md#secret-files).

- **On by default, for existing setups too**, from each lane's next launch. `SECRET_FILES_EXTRA` adds your own paths,
  `SECRET_FILES` replaces the list, and `SECRET_FILES=""` turns the rules off. `init` writes an example.
- **Private SSH keys are covered whatever they are called**; `config`, `known_hosts` and `*.pub` stay readable.
- The rules are merged with `permissions` you already set in `LAUNCH_SETTINGS_EXTRA`, without repeating any.
- **`doctor` warns** when there are no rules, when some do not reach the lanes, when a running lane started without
  them, and when a lane runs an agent that does not read them.
- **The limit:** this prevents accidental reads (the Read tool, `cat`, `head`). A script a lane runs can still open the
  files. The docs describe Claude Code's strict sandbox, which stops that too, and what it breaks.
- Tests: `tests/secrets-smoke.sh`, on Linux and macOS.

## 0.2.61 (23 Dec 2026)

A laptop that is plugged in no longer stops your lanes when its lid closes. It helps only
while it is plugged in: on battery it sleeps as before. See [docs/AWAKE.md](docs/AWAKE.md).

- **`KEEP_AWAKE`** (off by default): `work` keeps the machine from sleeping while a lane works or something waits to go,
  and for `KEEP_AWAKE_GRACE` (900) seconds after; `on` does so whenever it is plugged in. Unplugged, it sleeps as
  usual, unless `KEEP_AWAKE_BATTERY` names a charge to go down to.
- Closing the lid while kept awake locks the screen, as going to sleep would have (`KEEP_AWAKE_LOCK`). Choosing Suspend
  yourself still works.
- `status`, `doctor` and the log say whether the machine is kept awake and why; `doctor` also says when a restart
  would leave Parallel down (`cc-parallel autostart install --linger`).
- Tests: `tests/awake-smoke.sh` (29 checks), in CI on Linux and macOS.

## 0.2.60 (23 Dec 2026)

From the CloudOS lanes' notes of 23 December.

- **A task's code skips "Sprint".** `# Sprint Q1129 ROSTER` is now `Q1129`, not `Sprint`; the same for `Task`,
  `Grounding` and `Ground` when the next word has a digit. `# Task 3` is `Task-3`. In CloudOS's record 76 of 201 tasks
  were called "Sprint", so they shared one lesson limit and one history.
- **The lesson limit is each task's own.** Only lessons since the lane's launch count towards `LESSONS_PER_TASK`.
- `cc-parallel lesson --help` prints the usage instead of recording "--help" as a lesson. An unknown option is refused; a
  lesson that starts with `-` goes after `--`. The same for `lessons add`.
- **Memory.** With more than four lanes on this machine, `init` sets `HOLD_MIN_FREE_MB` to a quarter of its RAM, and
  `doctor` warns when it is not set. New kind `memory` in **Needs you** and in `NTFY_EVENTS`' default: swap is 90% full
  and under an eighth of the RAM is available (Linux and WSL), sent at most once in 12 hours.
- **The real model.** A task's line in `sprints.log` ends with the model id its answers name (`claude-opus-5-6`).
- `status` says which running lanes have an older Claude Code than the one installed. A lane's next launch is a new
  process, so it gets the new version then; nothing restarts a lane.
- Resuming or launching a lane on another machine waits up to three seconds for a session it has just made there to reach its shell.

## 0.2.59 (23 Dec 2026)

Lanes that follow capacity (docs/CAPACITY.md). Off by default: set `SCALE=watch` to see what it would do, `SCALE=on` to
let it.

- **Lanes are added** when a task of the shared queue has no free lane and a machine has the memory, load and disk for
  one more. Free memory is promised to one lane at a time, across every cc-parallel session on the computer.
- **Idle lanes are parked** once their work has landed: the session ends and the window closes. The worktree, branch
  and build cache always stay. Unlanded commits, changed files, a review, a STOP or a build still running keep a lane.
- **Other machines.** `MACHINES` names computers reached over SSH. Each task goes to the one with the most room, or to
  the one its `**Machine:**` line or tags name. One that is asleep, on battery or only just back gets no lane.
- `cc-parallel scale` shows the readings, the extra lanes and why each stays; `add`, `park` and `pick` work by hand.
- **Changed for remote lanes:** this machine's memory, load and temperature thresholds no longer hold launches on lanes
  that run on another machine. `HOLD_FILE` and `cc-parallel hold` still hold every launch.
- Tests: `tests/scale-smoke.sh`.

## 0.2.58 (23 Dec 2026)

Pacing to your Claude limits (`PACE="on"`, off by default): near the 5-hour or weekly limit the relay holds the less
important launches, so the important ones keep going, and starts the held ones by itself once there is room again. See
[docs/PACING.md](docs/PACING.md).

- **A task's priority** is a `**Priority:** high|normal|low` line in its first 12 lines, or comes from its tags
  (`PRIORITY_TAGS="docs=low security=high"`). Neither: normal.
- Low-priority launches wait from 75% used and normal ones from 90%, only while the use so far would run out before the
  reset. Everything waits at 100% (`PACE_LOW`, `PACE_NORMAL`, `PACE_HIGH`).
- **The numbers are Claude Code's own**, from the data it gives a status line. No credential is read. Your own status
  line still shows. A lane reports from its next launch on.
- A low launch with a more important one queued behind it on its lane goes, so it never blocks it.
- `cc-parallel pace` shows the limits and each waiting launch; `pace lift` holds nothing until the reset. `status`,
  `doctor` and the dash show the limits too. A paced launch is not counted as "Needs you" and sends no notification.
- The shared task queue keeps a paced task in line for any lane; `cc-parallel tasks let CODE` sends it anyway.
- Running sessions are never stopped. The model is never changed, so `MODEL_FLOOR` holds as before.

## 0.2.57 (23 Dec 2026)

`cc-parallel bottleneck` shows what slows the lanes ([docs/BOTTLENECK.md](docs/BOTTLENECK.md)).

- For each lane and overall: how much time was work, tests, builds and landing, and how much was waiting, for a task,
  an answer, memory, review, another lane's files, a pause or a usage limit. The biggest wait comes first, with what
  shortens it, then how many lanes were busy at once and the longest single waits.
- It answers for the past too: it reads `relay.log`, `sprints.log` and the lanes' transcripts as they are, so nothing
  has to be switched on first. `--days N`, `--lane L`, `--md`, and `--json` for other programs.
- Time with the machine asleep or the relay off is set apart and left out of every share.
- Read-only, off the relay's path, and needs python3.

## 0.2.56 (23 Dec 2026)

Batch landing. The merge queue ran the whole of `MERGE_TEST` once per branch, so with many lanes the tests set the pace.

- **`MERGE_BATCH=N`** (default 1, one by one as before) rebases up to N waiting branches onto each other, tests them
  once and lands them together, in one push.
- **A failing batch is split**, by a binary search. The branches before the bad one land at once, the bad one goes back
  to its lane, and the rest are batched again without it.
- **No blame for others' work.** A branch that conflicts with another one of its batch waits for its own turn and goes
  back only if it conflicts with the target itself.
- **Also without batches:** nothing is tested while the target is checked out with work going on (the tests used to run,
  and again on every later try); the reason the queue waits is logged once, not on every try; a branch taken off the
  queue during its test no longer lands; and one whose changes are all on the target already no longer raises the version.
- `status`, `merge` and `doctor` show the batch size. New test: `tests/batch-smoke.sh`.

## 0.2.55 (23 Dec 2026)

Review before landing. Lanes that push to the shared branch themselves are reviewed only afterwards; now they can hand
their work over instead. Off by default. See [docs/REVIEW.md](docs/REVIEW.md#hand-over-review-before-anything-is-pushed).

- **Hand-over.** `HANDOVER="on"`: a lane commits and runs `done`, and Parallel pushes the work only once its review
  approves it, rebased and tested by the merge queue. It turns on `REVIEW`, `MERGE_QUEUE` and `MERGE_LAND=push`. The
  kickoff tells the lane, and a push from its session fails with an error that says what to do (needs git 2.31).
- **The review covers all that would land**, including an earlier task's commits that never did. When a lane hands a task
  over twice, only the newest can land.
- **Work nobody could review is not pushed.** The lane goes on, and its next review covers that work too.
- **A failed review is tried again once** (`REVIEW_RETRIES`, after `REVIEW_RETRY_WAIT` seconds), with or without
  hand-over. This one is on by default. `cc-parallel review LANE` now also runs a failed review again.
- `status`, `doctor` and the failed-review notification say when work is held back.
- Tests: `tests/handover-smoke.sh` (50 checks); CI runs it on Linux and macOS.

## 0.2.54 (23 Dec 2026)

You hear about a disk that is filling up before it is full. Since 0.2.46 cleanup leaves working lanes alone, so with
every lane busy it could free nothing and only say so in the log. See [docs/RELAY.md](docs/RELAY.md#low-disk).

- **Low-disk warning.** When the disk is still under `GC_MIN_FREE_GB` after cleanup, your phone (`disk` in
  `NTFY_EVENTS`, on by default), the dash's "Needs you" box and `status` say how much is free and which lanes hold the
  most. Sent once, until there is clearly room again.
- **`HOLD_MIN_FREE_GB`** (off by default): under this many GB free, new launches wait; they start by themselves once
  there is room. Running sessions go on. `doctor` warns when it is not under `GC_MIN_FREE_GB`.
- With `GC_TRIM=on` the warning waits until the hourly trim, and `gc` after it, have had their chance.
- `GC_EVERY` (30): polls between two looks at the free space.
- Tests: `tests/disk-smoke.sh` (17 checks), in CI on Linux and macOS.

## 0.2.53 (23 Dec 2026)

Your phone hears before lanes break. An expired sign-in, 43 failed reviews and a lane's Mac that was off for nine hours
were each found only by reading logs. Three new kinds in the dash's **Needs you** box and in `NTFY_EVENTS`' default:

- **`signin`: the Claude Code sign-in is about to end.** The relay asks `claude auth status --text` hourly (Claude Code
  2.1.318 or later); no credential file is read, no account is kept or logged. Warns `SIGNIN_WARN_DAYS` (3) days before
  the earliest end, when it can end any day, and when it is gone. New: `cc-parallel signin [check]`, and a line in
  `status` and `doctor`.
- **`reviews`: reviews keep failing.** One notification from the third failure in a row, instead of one per review.
- **`offline`: a lane's machine is off while work waits for it.** After `NTFY_OFFLINE_MIN` (15) minutes, once per outage
  and at most once in 12 hours. A machine closed with nothing to do, or whose lane is paused, stays quiet.
- A config that sets its own `NTFY_EVENTS` gets the new kinds once it names them. They show on the dash either way.
- Tests: `tests/warnings-smoke.sh`.

## 0.2.52 (23 Dec 2026)

One shared task queue. Add tasks without naming a lane (`cc-parallel tasks add FILE...`), and any free lane named in
`TASK_LANES` takes the next one it may start. Off by default; lanes not named there work as before. See
[docs/TASKS.md](docs/TASKS.md).

- **Order.** `**Priority:** high | normal | low`, then oldest first. A task that must wait doesn't hold up the rest.
- **Dependencies.** `**After:** T41` waits until T41's work has landed: by the merge queue, or found on the base as it
  was, rebased or squashed. Until then only a lane whose branch has that work may take the task.
- **Files.** A task waits while its `**Files:**` meet another lane's open task or unlanded change, with `CLAIMS` off too.
- **Assigned work goes first.** A lane with its own launch or relay waiting, a pause, a cap, an open review, a STOP or an
  unfinished task is given nothing. `cc-parallel tasks lanes` says why.
- **Warns when it runs low.** With `TASK_LOW` (1) or fewer tasks waiting, or a lane free and nothing it can start, the wake
  gets a `TASKS_LOW` event, once until that is over.
- GitHub issues for those lanes join the same line.
- Tests: `tests/tasks-smoke.sh` (50 checks), on Linux and macOS.

## 0.2.51 (23 Dec 2026)

Trim tries a lane that was building again within minutes.

- The first trim on a busy machine skipped its largest lane, which held 240 GB of incremental data, because it was
  building; the next chance was an hour later. The relay now tries such lanes again every five minutes, those lanes only.
- `cc-parallel trim [--dry-run] [LANE...]`: trim only the lanes you name.
- Tests: six more checks in `tests/trim-smoke.sh`.

## 0.2.50 (22 Dec 2026)

Reviews of tasks that share a code, or whose `done` names another one. A task file named `Q1121_SPRINT_...` is recorded
as "Sprint", so a lane's sprints one after another looked like one task.

- **Rounds are counted per task.** Only reviews since the task's launch count, and a review that failed is not a round.
  Before, a lane's third "Sprint" started at round 3 of 3, and its "changes" were not sent back to the lane.
- **Findings never overwrite another task's.** When `<code>_REVIEW_<round>.md` exists already, the file also gets the
  lane and commit in its name.
- **A `done` under another code** than the launch recorded is still that task: pushed work is reviewed (0.2.47 read it as
  "no commits ahead"), with its task file, and "changes" go back to the lane.

## 0.2.49 (22 Dec 2026)

`cc-parallel trim` frees disk without throwing build caches away. Off in the relay until `GC_TRIM=on`.

- **Why.** Measured on eight busy Rust lanes: four `target/debug` folders held 390 GB of cargo incremental data, and
  171 GB of it was sessions rustc keeps beside a newer one. `gc` could only delete a whole `target/debug`, which the
  lane then built again: 1.8 TB removed in five days, back to about 170 GB a lane within ten hours.
- **What goes.** Older and unfinished incremental sessions, and crate folders not written for `GC_TRIM_HOURS` (24). The
  newest finished session, libraries, programs and tests stay, so nothing is rebuilt. Task scratch folders
  (`GC_TRIM_SKIP`, `target/*-scratch`) are never entered.
- **Safe while a lane works.** It takes cargo's own build lock without waiting and skips the folder when a build has it.
  Without a `flock` command (macOS) it leaves working lanes and recently used folders alone, as `gc` does.
- With `GC_TRIM=on` the relay trims every `GC_TRIM_EVERY` seconds, in the background. A low disk is trimmed first; whole
  caches go at a later look, five minutes on, only if that was not enough.
- [docs/DISK.md](docs/DISK.md) also says when a compiler cache (sccache) helps, and why lanes should not share a target folder.
- Tests: `tests/trim-smoke.sh`.

## 0.2.48 (22 Dec 2026)

A bad update takes itself back. With `AUTO_UPDATE="pull"` a merge reaches the relays and every lane's hooks within
minutes, and nothing undid one that broke them.

- **A pulled version is watched** for `AUTO_UPDATE_WATCH` (600) s by a separate process running the version before it.
  If the relay stops, finishes no poll for `AUTO_UPDATE_STALL` (240) s, or logs script errors the version before did
  not, the checkout goes back, the relay starts on it in the same window, and that version is not pulled again.
  `AUTO_UPDATE_ROLLBACK="off"` turns it off.
- **You are told**: Needs you on the dash, ntfy (`rollback`), `ON_CHANGE`, a `ROLLBACK` wake event, `status`, `doctor`.
- **Hooks are tried before a version is installed.** One whose hooks fail is not pulled at all.
- Two sessions on one checkout go back together. No other version is pulled while one is being watched.
- `cc-parallel update [rollback [WHY] | retry]`: see the last pull, go back by hand, allow a version again.
- The relay's own errors are kept in `relay/log/relay.err`.
- Tests: `tests/rollback-smoke.sh`.

## 0.2.47 (22 Dec 2026)

Reviews can save their verdict, and cover the right commits. Since 0.2.39 every review round (`REVIEW_BY=round`) ended in "no VERDICT line": 43 of 43
on two live sessions. The reviewer did review, but was refused permission to write `verdict.md`.

- **The cause.** The round was allowed `Write(<path>)`. Claude Code accepts such a rule and never matches it; only
  `Edit(<path>)` covers its file-writing tools. The round now gets `Edit(<its verdict file>)`, and still nothing else.
- **`plan close` had the same fault** and could not write its report. `plan new` worked, as it also passed `Edit`.
- The reviewer may also run `git -C <worktree> log`, `show` and `diff`; some rounds reported git as refused.
- **A review covers the lane's own work.** It took everything since the local target branch: with lanes that push to
  the remote themselves and a local branch nobody updates, 125 commits for a one-commit task, cut at 400 KB before the
  task's own change. It now takes the commits the lane made since it was launched on the task, read from the worktree's
  reflog, and leaves out what other lanes landed before or between them. Work already pushed is reviewed too.
- **Failing reviews are visible.** After three failures in a row `status` says so and `doctor` fails. The relay log's
  error line names the round's log, where the reviewer's answer is.
- Tests: the stub reviewer now refuses a write without an `Edit(path)` rule, as Claude Code does.

After updating, "changes" verdicts are sent to lanes and, with `MERGE_QUEUE=on`, approved work joins the queue. If
neither ever happened because of this fault, check `MERGE_TARGET` and `MERGE_TEST` are what you want first.

## 0.2.46 (21 Dec 2026)

Disk cleanup (`gc`) no longer removes a build cache that is in use. On 21 Dec it removed CloudOS lane J's 111 GB
`target/debug` while J's tests ran from it: the "used in the last N minutes" check read file times only two folders
deep, and a test run reads its binaries without changing any file.

- **A working lane's caches stay.** While a lane is working (or starting), gc keeps every cache under it.
- **A cache a process holds stays.** Any process with its working directory, an open file, its running program or a
  mapped library inside the cache keeps it (`/proc` on Linux, `lsof` on macOS; when neither can tell, it is kept).
- **Newest file at any depth.** The age check looks at every file, not the top two levels (cargo writes into
  `deps/`, `build/<crate>/out/` and `incremental/<crate>/<session>/`).
- **Checked again just before removing,** then renamed away in one step before the slow `rm`, so a build that starts
  meanwhile begins beside it instead of losing files mid-run. A rename an earlier gc could not finish removing is
  finished on the next run. `gc` logs why it kept each cache.
- Tests: `tests/gc-smoke.sh` (14 checks; 9 fail on 0.2.45); CI runs it on Linux and macOS, and under BSD-style tools.

## 0.2.45 (21 Dec 2026)

Parallel picks each task's model. Off by default. See [docs/MODELS.md](docs/MODELS.md#auto-parallel-picks-the-model).

- **Auto model.** `MODEL_AUTO="on"`: an `auto` launch that no tag maps reads the task (how long it is, how many files
  it names, words like refactor, proof, migration or docs, typo) and calls it light, medium or heavy, each with its
  own model (`MODEL_AUTO_LIGHT`, `_MEDIUM`, `_HEAVY`; by default the weakest of `MODELS`, `DEFAULT_MODEL` and the
  strongest). A tag mapped to `auto` (`MODEL_TAGS="proof=auto"`) works with it off. Named models and mapped tags
  still win.
- **Learns from sprints.log.** Untagged tasks are counted as `auto.light`, `auto.medium` or `auto.heavy`. A kind's
  model that lands under `MODEL_AUTO_MIN_RATE` (80%) of at least `MODEL_AUTO_MIN_RUNS` (3) tasks steps up to a
  stronger one; a cheaper model that keeps landing that kind at least as well steps in for it (`MODEL_AUTO_LEARN`
  on | up | off).
- **Never below the floor.** A kind's model below `MODEL_FLOOR` runs the floor model, even with
  `MODEL_FLOOR_ACTION="refuse"`; a step down never goes below it.
- `cc-parallel model FILE` shows the reading, the score and the record; launch lines, `doctor` and `plan new`'s prompt
  say it too; `queue` and issue tasks default to `auto` while it is on.
- Tests: `tests/auto-model-smoke.sh` (22 checks); CI runs it on Linux and macOS.

## 0.2.44 (18 Dec 2026)

Easy onboarding: from nothing to lanes running in about a minute.

- **One-line installer.** `curl -fsSL https://raw.githubusercontent.com/tjag01/parallel/main/install.sh | sh` installs
  `cc-parallel` into `~/.local/bin` from the release it pins (`PIN_VERSION`), and only after the download's SHA-256
  matches `PIN_SHA256`. No sudo, no shell start-up file changed (it prints the PATH line if one is needed), and it
  never replaces a `cc-parallel` it did not put there (a git checkout's link) without `--force`. Then it runs
  `cc-parallel init` in your terminal. Options: `--no-init`, `--prefix`, `--version X --sha256 HEX`, `--force`,
  `--uninstall`. POSIX sh, curl or wget, sha256sum, shasum or openssl. `tests/pin-installer.sh` repins it when a
  release is cut.
- **`cc-parallel init` asks.** With no arguments in a terminal (or `--wizard`) it checks bash, git, tmux 3+ and Claude
  Code with this system's install command for anything missing, asks for the repo (offering `git init` and a first
  commit, which worktrees need), the lane count and the model floor, asks before replacing an existing config (the old
  one is kept as `config.bak-<time>`), and offers a read-only demo task: `parallel-demo.md` in `PROMPT_DIR`, started
  with `up` and queued to the first lane in ground mode, which writes `PARALLEL-DEMO-REPORT.md`. New flags:
  `--yes` (every default, no questions), `--model-floor M|none`, `--session NAME`, `--claude-bin PATH`, `--demo`,
  `--no-demo`. A Claude Code installed in `~/.local/bin` or `~/.claude/local` but not on PATH is found and written
  into the config. `init --repo PATH` without these flags works as before.
- Tests: `tests/install-smoke.sh` (installer through `sh` from stdin, checksum refusal, other releases, foreign links,
  uninstall; the wizard with typed answers, the demo launch), on Linux, macOS and WSL in CI.

## 0.2.43 (18 Dec 2026)

Parallel from your phone. See [docs/PHONE.md](docs/PHONE.md).

- **The dash on a phone.** A **Needs you** box at the top: lanes stopped, waiting for you, capped, paused or held at
  their gate, and holds on launches, each with its button when `DASH_CONTROLS=on`. A sticky header, one column of
  lanes, 44 px buttons on touch screens, room for the notch and the badge, a theme colour, add-to-home-screen.
- **ntfy notifications.** `NTFY_URL` (and `NTFY_TOKEN_FILE`): the relay sends what needs you (`NTFY_EVENTS`: stop,
  waiting for two minutes, capped, a launch held `NTFY_HELD_MIN`, a hand hold, review changes or errors, merge
  conflicts or failures; also merged, approved, machine, paused, gate). Once each, kept across relay restarts, at most
  four a poll. The token goes in a private header file, never on a command line or in the log; the log names the host,
  never the topic. Needs `curl`.
- **Buttons on a notification.** With `DASH_CONTROLS=on` and a dash the phone reaches (`DASH_BIND`, or
  `NTFY_DASH_URL` for a tunnel): Pause, Lift caps, Release launches, Let next task start. Each is a one-use link,
  `<dash>/act/<144 random bits>`, good for `NTFY_ACTION_TTL` (an hour); the dash's server claims it, checks it like a
  dash button and writes the same request for the relay. The dash token never goes to ntfy. A second tap, a late one
  or a made-up one gets `410`. `cc-parallel ntfy [test | revoke]`; `status` and `doctor` lines.
- **A sixth control, `ungate`.** "Let next task start" on the dash and in notifications: what
  `cc-parallel review release LANE` does.
- A notification ntfy could not take is sent again once the server answers (after a minute), not dropped.
- Tests: `tests/phone-smoke.sh` (40 checks); CI runs it on Linux and macOS.

## 0.2.42 (18 Dec 2026)

GitHub issues as tasks. Off by default. See [docs/ISSUES.md](docs/ISSUES.md).

- **Issues become lane tasks.** `ISSUES="on"`: every `ISSUES_EVERY` seconds (300) the relay starts one detached
  `issues sync`, which lists the open issues labelled `ISSUES_LABEL` (`parallel`) with one `gh` call. An issue opened
  by an author in `ISSUES_AUTHORS` (empty: only the account `gh` is signed in as) becomes `GH<n>.md` in `PROMPT_DIR`,
  queued for a free lane in `ISSUES_LANES` (a `lane:C` label picks one), at most `ISSUES_MAX_OPEN` (2) at once. It is
  an ordinary launch from there: holds, claims, caps, `MODEL_FLOOR` and the land gate apply. Others' issues and pull
  requests are left alone.
- **Untrusted text stays quoted.** The task file's header and a fixed note come first; the issue's text follows with
  every line indented, between markers it can't forge, without control or bidi characters, cut at `ISSUES_MAX_KB`.
  Only its first `Tags:` and `Files:` lines are lifted, filtered to safe characters, so tags pick the model and files
  become the claim. Comments on the issue are never read.
- **Linking back.** The same sync follows each task and comments once per step (`ISSUES_COMMENT`): queued, started,
  stopped, done (branch, head, commits ahead), the pull request from the lane's branch, and its merge or the merge
  queue's landing; a refused launch says why. The task asks the lane to write `Fixes #<n>` in its pull request.
- `cc-parallel issues [list | sync | forget N]`; `status` and `doctor` lines; `ISSUE #<n>` lines in `relay.log`.
- Tests: `tests/issues-smoke.sh` (27 checks, a stub `gh`); CI runs it on Linux and macOS.

## 0.2.41 (18 Dec 2026)

Keeping lanes off each other's files, so conflicts are rare, caught early and never reach `main`. All off by default.
See [docs/CONFLICTS.md](docs/CONFLICTS.md).

- **Claims.** `CLAIMS="on"`: a task's `**Files:** src/api/*, docs/API.md` line claims the files it will change. The
  relay records the claim when it launches the task (`status/<lane>.claims`) and holds any other launch whose claims
  overlap a standing claim, or a file another lane has changed that is not on the base yet (the conflict radar's lists;
  a file put back or landed no longer counts), until that lane runs `done` or its change lands. Ground, resume and
  review launches are never held. `CLAIMS_UNDECLARED="reject"` refuses a task with no Files line. The kickoff names the
  lane's claims. `cc-parallel claims [check LANE FILE | let LANE | release LANE]`; `status` and `doctor` lines.
- **Acting on an overlap.** `CONFLICT_ACT="tell"` or `"pause"`: when the radar sees a new pair, the lane on an
  unfinished task that started later gets a note through the relay: put the files back if it doesn't need them, else
  keep the changes small and rebase when the other lands (`tell`), or commit and wait (`pause`). It gets a rebase note
  when the other lane's work lands through the merge queue, the pair clears, or (pause, no queue) the other runs
  `done`. With it set, any lane changing files that just landed gets the rebase note. Logged as `OVERLAP`.
- **Version and changelog at merge time.** `MERGE_BUMP="on"`: the merge queue raises the patch version in
  `MERGE_VERSION_FILE` (on the line `MERGE_VERSION_LINE` picks) and adds a `## <version> (<date>)` section to
  `MERGE_CHANGELOG` from the lanes' `MERGE_CHANGES_DIR/<code>.md` entry files, as one commit after the rebase and
  before `MERGE_TEST`. `MERGE_BUMP_CMD` runs your own step instead. Kickoffs tell lanes to leave both alone. A failed
  step doesn't land and isn't sent back to the lane. Landings are logged with their version.
- Fix: a landing was logged as "rebased" when only the queue's own commit was added; it now says so only after a rebase.
- Tests: `tests/claims-smoke.sh` (36 checks); CI runs it on Linux and macOS.

## 0.2.40 (18 Dec 2026)

- **Lessons: lanes learn from each other's tasks** (`LESSONS=on`, off by default; docs/LESSONS.md). Every kickoff
  tells the agent how to record, in one sentence, what a later task should know (`cc-parallel lesson --code C
  "..."`, at most `LESSONS_PER_TASK` per task). The relay files new ones in `proposed.md` (a repeat of an active,
  proposed or retired lesson is skipped) and the wake gets a quiet `LESSON` event. `cc-parallel lessons` lists them;
  `approve`, `reject`, `drop` and `add` review them (`LESSONS_REVIEW`: `you` by default, `supervisor` lets a wake
  run approve, `off` skips review; a lane may never approve). Each launch appends the active lessons that match its
  lane, tags, mode and agent, most specific first, at most `LESSONS_MAX` (6) and `LESSONS_CHARS` (1500); the planner
  round gets the general ones. Each closed task scores the lessons it was given (`stats`; `sprints.log` field 13 is
  how many), `lessons` flags one that keeps going out before stops, and compares how tasks given lessons landed with
  tasks given none. `lessons for LANE FILE` shows what a launch would get; `status` and `doctor` count them; a wake
  run gets `WAKE_LESSONS` and `WAKE_LESSONS_PROPOSED`. Remote lanes' lessons come back with their hook state.
  `WAKE_QUIET_NAMES` now defaults to `PAUSED LESSON`.

## 0.2.39 (18 Dec 2026)

- **Cross-lane review.** `REVIEW="on"`: when a lane runs `cc-parallel done` with commits ahead of the target branch,
  someone else reviews them before you do: a headless Claude Code round (`REVIEW_BY=round`, `REVIEW_MODEL` opus, under
  `MODEL_FLOOR`, allowed to read and to write only its verdict) or another free lane as a read-only task
  (`REVIEW_BY=lane`; any agent, so Codex can review Claude Code). The reviewer gets the task file, the commits and the
  diff, and writes `VERDICT: approve` or `VERDICT: changes` with findings at `file:line`. "Changes" are typed into the
  author lane (`REVIEW_SEND_BACK`), which fixes them and runs `done` again, for up to `REVIEW_MAX_ROUNDS` (3) rounds.
  `cc-parallel review [LANE | release LANE]`.
- **Merge queue.** `MERGE_QUEUE="on"`: approved branches (or, without `REVIEW`, finished ones) land on `MERGE_TARGET`
  one at a time, in order: the reviewed commit is rebased in `$STATE_DIR/merge/work`, tested with `MERGE_TEST`, then
  fast-forwarded (`MERGE_LAND=local`, compare-and-swap; a checked-out target moves only while clean and its lane is not
  working) or pushed (`push`, never forced). A conflict or failing test goes back to the lane (`MERGE_SEND_BACK`).
  After a landing the conflict radar rescans and `relay.log` names the lanes changing files that just landed.
  Waits on `HOLD_FILE` and machine pressure like a launch. `cc-parallel merge [add LANE | remove LANE | run]`.
- **Land gate.** `LAND_GATE="on"`: a lane's `--after-done` launch waits while its work is in review, being fixed, or
  in the queue, so findings reach the session that wrote the code.
- Wake events `REVIEW`, `MERGED`, `MERGE_FAILED`; `ON_CHANGE` with `EVENT=review-*`, `merged`, `merge-*`; `status` and
  `doctor` lines. Both features are off by default. See [docs/REVIEW.md](docs/REVIEW.md).
- `launch` records the task file in `status/<lane>.file`, for the reviewer.
- Tests: `tests/review-merge-smoke.sh` (41 checks); CI runs it on Linux and macOS.

## 0.2.38 (18 Dec 2026)

- **`cc-parallel report`: what got done and what it cost.** Over the last `REPORT_DAYS` (7) days, or `--days N`,
  optionally `--lane L`: a totals line (tasks done, stopped, left and running; the share that landed; lane time;
  tokens; estimated dollars and dollars per landed task), then tables by lane, by model and by day, and every task.
  `report CODE` does one plan: when it went, its budget against its spend, and each sprint's state, tries, time and
  cost. `--md` prints Markdown tables. It reuses the sprint metrics (`sprints.log`, each lane's current task) and the
  spend caps' prices and counts, and writes nothing. The dash gains a "Spend · last 24 h" line from the same numbers.
  See [docs/BUDGETS.md](docs/BUDGETS.md#the-report).
- Tests: 10 new smoke checks.

## 0.2.37 (18 Dec 2026)

- **Hold and pause by hand.** `cc-parallel hold [WHY]` holds every launch, as `HOLD_FILE` does, until
  `cc-parallel release`; it is a file of its own and never touches `HOLD_FILE`. `cc-parallel pause LANE [WHY]` makes
  the relay send that lane no launch and no relay until `cc-parallel resume LANE`. Neither types into a lane: a
  running session finishes its turn. `status`, the lane's status line and the dash show both; `relay.log` has a
  `CONTROL` line for each change.
- **Controls on the dash (`DASH_CONTROLS=on`, off by default).** Pause/Resume on each lane's card, Lift caps on a
  capped lane, Hold all launches / Release in the machine box. They need the token even on loopback (open the
  `cc-parallel dash url` address once), carry a form key derived from the token, and refuse another origin; the page
  still has no script. A click only writes a request (`ACTION [LANE]`) into `$RELAY/control/`, which the relay checks
  again and applies on its next poll. Scripts can post with `Authorization: Bearer`. See
  [docs/CONTROLS.md](docs/CONTROLS.md).
- The dash cookie is now named per port (`ccp_dash_<port>`), so two sessions' dashes on one machine no longer sign
  each other out; the old name is still accepted.
- Tests: 21 new smoke checks.

## 0.2.36 (18 Dec 2026)

- **Fix: a lane `up` resumed said "starting" for good.** `restore` resumes a session with no prompt, and none of the
  lane hooks (UserPromptSubmit, PreToolUse, Notification, Stop, SessionEnd) fires until someone gives it work, so after
  a reboot its state stayed `starting ... restore` for as long as it sat there (CloudOS lanes G, H and I showed it for
  21 hours), `doctor` said its hooks might not be firing, and the adaptive wake never counted it. Lanes now also get a
  `SessionStart` hook: on a resumed session it writes the new state `resumed` (amber, up and waiting with no work). It
  is not an `idle` event, so it wakes nobody, and a queued launch still replaces the session. A fresh launch's
  `SessionStart` leaves `starting` for its first prompt. Sessions resumed by an older version, which lack the hook, are
  shown as `resumed` by `status`, the bars, the dashboard and `doctor` once they have said `starting ... restore` for
  two minutes. Five smoke checks added.
- **Fix: stale inbox markers lingered.** A launch file that left the inbox other than through the relay (removed by
  hand, or by a relay older than the reject fix) left its `.exit-sent-*` / `.armed-*` markers behind for good; a stale
  `.armed-*` holds that lane's follow-ons. The relay now sweeps such markers into `rejected/` every 12 polls (logged
  `STALE`, a consumed done marker goes back), and `doctor` says whether a stale marker blocks anything.
- **`doctor` says why ssh cannot reach a host.** It used to blame keys for every failure. It now tells a host that is
  off the network (no route, timed out), refuses ssh, does not resolve, has a changed host key, or refuses the key.

## 0.2.35 (16 Dec 2026)

- **Fix: reports written on a remote host were never copied back.** `REMOTE_PULL_GLOBS` (`*.md` by default) was
  expanded in the relay's own directory before it was sent to the host, so a `*.md` file there replaced the pattern
  with that one local name and nothing on the host ever matched. The globs are now passed to the host unexpanded.
  `tests/remote-smoke.sh` puts a `.md` file where the relay runs; without the fix its three copy-back checks fail.

## 0.2.34 (16 Dec 2026)

- **Fix: remote lanes failed on a deep state directory.** The shared SSH connection's socket lived at
  `$STATE_DIR/ssh/%C`; ssh first binds that path plus a 17-character suffix, and with a state directory deeper than
  about 45 bytes the result passed the unix-socket limit (~107 bytes), so every `ssh` exited 255 and `doctor` reported
  the host unreachable though `ssh host` worked by hand (found setting up a lane on a second machine). The sockets now
  move to a short private directory, `/tmp/ccp-ssh-<uid>-<cksum of the state dir>/` (mode 700), when the path would be
  too long. `SSH_CONTROL=off` remained a workaround.

## 0.2.33 (16 Dec 2026)

- **Effort per kind of launch.** `EFFORT_task`, `EFFORT_sprint` and `EFFORT_ground` (empty by default) pass Claude
  Code's `--effort` (low, medium, high, xhigh) to a Claude Code launch of that kind, on this machine or a remote host,
  so a ratified sprint can run at medium while groundings think harder. Empty passes no flag; `doctor` checks values.

## 0.2.32 (16 Dec 2026)

- **A lane left on a dropped API call resumes.** When a Claude Code lane is idle or waiting and the last lines of its
  screen show a dropped request ("API Error: Connection lost", a retry that ran out, `API_RESUME_RE`), standing still for
  `API_RESUME_AFTER` (90) s, the relay types `API_RESUME_TEXT`: check what finished, never redo it, carry on. Once per
  error screen, at most `API_RESUME_MAX` (3) an hour per lane; every line is an `API-RESUME` entry in `relay.log`.
  `API_RESUME="off"` turns it off. An old error with output below it never counts.
- **Locks your agents share are watched.** `LOCKS="NAME=DIR …"` names mkdir-style lock directories: `status` shows who
  holds each (the owner file's first line) and for how long; a lock held over `LOCK_WARN_MIN` (90) min is logged once
  and runs `ON_CHANGE` with `EVENT=lock-old`; `DIR.released-*` copies older than `LOCK_ARCHIVE_HOURS` (24) are moved into
  `locks-archive/` beside them. Parallel never takes, breaks or deletes a lock. `doctor` checks the settings.
  See [docs/LOCKS.md](docs/LOCKS.md).
- Tests: `tests/resume-locks-smoke.sh` (21 checks); CI runs it on Linux and macOS.

## 0.2.31 (15 Dec 2026)

- **The relay updates itself.** `AUTO_UPDATE` (default `restart`): between two polls, when the installed
  cc-parallel declares a newer `VERSION` than the running relay, the relay hands over to it (`exec`: the same pid
  and window, a fresh `START` line), so an upgrade no longer needs the relay window killed by hand. With
  `AUTO_UPDATE="pull"` it also fetches its own checkout every `AUTO_UPDATE_EVERY` (600) s and fast-forwards it to a
  newer upstream version, but only with no local changes or own commits, with the machine free (`HOLD_FILE` and the
  pressure thresholds), with every GitHub check on that commit passed (`AUTO_UPDATE_CI`, via `gh` or the public API)
  and with the new script parsing and reporting its version. It never restarts into a script that does not. Every
  pull, restart and wait is an `UPDATE` line in `relay.log`, each wait once. `doctor` reports the mode. `off` keeps
  the old behaviour. See [docs/UPDATE.md](docs/UPDATE.md).
- Tests: `tests/update-smoke.sh` (a local upstream, holds, local changes, a broken script, the three modes); CI runs
  it on Linux and macOS.
- **A finished lane's clock stops.** The time on a lane's status line ran from its launch for ever, so a lane that
  finished days ago read `110h16m`. It now stops when the lane runs `cc-parallel done` (the `.done` file's time) or
  when its session ends or STOPs (its last state change); it runs on only while the lane is on its task.

## 0.2.30 (15 Dec 2026)

- **Lanes on other machines, over SSH.** `LANE_HOST_<lane>="user@host"` runs that lane on another computer, in a
  clone at its `LANE_DIR_<lane>` there, while one relay, one wall and one inbox stay on this one. Off unless set:
  with no `LANE_HOST_*`, nothing changes. The lane's Claude Code runs in a tmux session on the host, so it keeps
  working when SSH drops; its window here attaches to that session and reattaches by itself. The relay launches
  there (the task file copied to the host's prompt dir), types relay lines, `/exit` and dialog answers into the
  host's session, pulls the hooks' state, `done`, STOP files and the wake's lane files each poll, and copies new
  reports back into `PROMPT_DIR` (local files always win). The host needs ssh with a key, bash 4, tmux, git and
  Claude Code; the relay copies cc-parallel there itself. A host that cannot be reached is logged once
  (`HOST <host> down`), shown as `offline`, gives the wake an `OFFLINE` event, and holds that lane's launches
  until it is back. `REMOTE_HOLD_FILE` is a hold file read on each host. `up` reattaches a remote session that
  is still running and resumes one on a host that rebooted. `status` and `doctor` cover the hosts. See
  [docs/REMOTE.md](docs/REMOTE.md).
- Tests: `tests/remote-smoke.sh`, with a stand-in `ssh`, on Linux and macOS in CI.

## 0.2.29 (15 Dec 2026)

- **Other coding agents as lanes.** A lane can run OpenAI Codex CLI (`AGENT_C="codex"`) or Google Gemini CLI
  (`"gemini"`) instead of Claude Code; `AGENT` sets every lane. Each agent has an adapter (docs/AGENTS.md): its
  launch with the kickoff, the pane commands that mean it is running, where its state comes from, its quit line, and
  an optional session resume. Codex is launched with cc-parallel as its `notify` program, so a lane turns idle when a
  turn ends and `up` can resume its thread (`codex resume`). Agents without hooks get their state from the pane:
  the relay reads the screen each poll (changing: `working`; still for `AGENT_IDLE_SECS`, 45 s: `idle`; agent gone:
  `ended`). Models are per agent (`MODELS_<agent>`; `default` passes no model flag). Any other terminal agent is a
  few variables and an `agent_<name>_launch` function in the config. `status` names the lanes that run another
  agent, and `doctor` checks each one's command.
- **Claude Code lanes are unchanged:** the same command line, hooks, Remote Control, restore, dialogs and metrics.
  Its launch and resume now live in `agent_claude_launch` and `agent_claude_resume`. Models by tag, `MODEL_FLOOR`
  and spend caps apply to Claude Code lanes; another agent's `auto` is its `DEFAULT_MODEL_<agent>`.
- macOS: a hook or notify program that runs cc-parallel under the system bash 3.2 (a login shell's PATH puts /bin
  first) now hands over to Homebrew's bash too. The hand-over's marker no longer reaches the agents cc-parallel starts.
- New smoke test `tests/agents-smoke.sh` with stub `codex` and `gemini`; CI runs it on Linux, macOS and WSL.

## 0.2.28 (15 Dec 2026)

- **Machine-aware launch holds.** The relay can hold launches on its own while the machine is busy:
  `HOLD_MIN_FREE_MB` (available RAM), `HOLD_MAX_LOAD` (1-minute load per CPU core) and `HOLD_MAX_TEMP_C` (hottest
  sensor), alongside `HOLD_FILE`. All are off by default. Linux and WSL read `/proc` and `/sys/class/thermal`; macOS
  reads `vm_stat` and `sysctl`. A reading the machine lacks (temperature on macOS) is skipped and named by `doctor`;
  a threshold that is not a number holds. After a busy reading, launches stay held `HOLD_COOLDOWN` (120 s), and with
  thresholds set two launches go `HOLD_LAUNCH_GAP` (30 s) apart, so held launches no longer all start in one poll.
  Resumes by `up` and `restore` are not held for it. The relay logs `MACHINE HOLD`/`FREE` with the readings,
  `status` gains a `machine:` line and `doctor` checks each threshold. Smoke tests feed readings from files.

## 0.2.27 (15 Dec 2026)

- **The dash: the wall as a read-only web page.** With `DASH="on"` the relay writes a page of every lane's state,
  task and time on it, the relay, the hold, the inbox with why each launch waits, recent rejects, the wake, plans and
  sprint metrics, and serves it with a small `python3` server. Loopback by default; `DASH_BIND="0.0.0.0"` opens it
  to a phone on your network behind a token (`cc-parallel dash url`, opened once, then a cookie). No script, no
  form, `GET`/`HEAD` for `/` only; never a prompt, a pane's screen, a Claude argument, a config command line or a
  token. `status` and `doctor` report it. Bottom-left it carries the same `PARALLEL v<version>` badge as the status
  bar (red, with `installed vX: restart relay`, when the relay runs another version). See docs/DASH.md.

## 0.2.26 (15 Dec 2026)

- **Autostart after a boot (optional, off by default).** `cc-parallel autostart install [--now] [--linger] | remove
  | status` writes, per config, a systemd user service `cc-parallel-<SESSION>.service` (a LaunchAgent on macOS). At
  boot (or login, without lingering) it runs `cc-parallel autostart run`: it waits while `HOLD_FILE` says anything
  but `FREE` (fail-closed: a missing file waits too) and while the first lane's directory is missing, then runs
  `CC_PARALLEL_NO_ATTACH=1 cc-parallel up`, which resumes the lanes' sessions. The service carries the config path
  and the `PATH` and `TMUX_TMPDIR` of the shell `install` ran in. `KillMode=process`: stopping or removing it never
  stops tmux or a lane. Logged in `relay/log/autostart.log`. See docs/AUTOSTART.md.
- **`up` passes `CC_PARALLEL_CONF` on to the session.** When two configs share one tmux server, a window inherits
  the server's environment, not the caller's, so the second session's relay started with the first config, found
  that relay running and quit, and a launch typed in its lanes read the wrong config. `up` now gives each window it
  makes, and the session itself, the `CC_PARALLEL_CONF` it ran with.
- Smoke test: install, status and remove with stub `systemctl`/`launchctl`; a run that waits on a missing hold file
  and on HOLD, then comes up on FREE; a second run on a session that is up.

## 0.2.25 (15 Dec 2026)

- **Conflict radar: see two lanes editing the same files before the merge.** Every `CONFLICT_EVERY` (6) polls the
  relay lists each lane's changed files (its commits since the merge-base with `main`, or `origin/HEAD` when that is
  newer, plus staged, unstaged and untracked files) and keeps the files two lanes share in `status/conflicts`.
  `status` and the new `cc-parallel conflicts [--now]` list each pair and its files; the wall counts the overlaps and
  each lane's title names the lanes it overlaps (`⇄ B`); `relay.log` gets `CONFLICT` when a pair appears or grows and
  `CONFLICT-CLEAR` when it is gone; with `WAKE_CMD`, a new pair is a `CONFLICT` wake event (once per pair). Cheap: a
  lane's list is read from git again only after its hooks ran, its HEAD or the base moved, or 10 minutes passed, and
  git is only read (`GIT_OPTIONAL_LOCKS=0`, no fetch). STOP and wake signal files never count; `CONFLICT_IGNORE` drops
  others. `CONFLICT_RADAR="off"` turns it off. docs/RELAY.md.

## 0.2.24 (15 Dec 2026)

- **Spend caps per lane and per plan.** `BUDGET_TOKENS` and `BUDGET_USD` cap a lane's current task, and
  `BUDGET_DAY_TOKENS` and `BUDGET_DAY_USD` the lane over any 24 h; `NAME_<lane>` sets one lane's. A plan caps all of
  its sprints with a `budget tokens=... usd=...` line in `plan.md`. Tokens are fresh input + cache writes + output,
  from the same transcripts as the sprint metrics; dollars are an estimate at `PRICE_<model>` (API list prices).
  Every `BUDGET_CHECK` (60) seconds the relay counts, and a lane over a cap is capped: it gets no launch and no
  relay line, the wake gets a `CAP` event and `ON_CHANGE` runs with `STATE=capped`. `BUDGET_ACTION="block"` also has
  its hooks refuse tool calls, so the running turn winds down; the relay never types into a lane to pause it.
  `cc-parallel budget` shows spend against caps (read-only), `budget lift LANE` lifts a lane's caps until its next
  launch, `budget lift --plan CODE` a plan's. `status` and `doctor` name capped lanes. docs/BUDGETS.md.

## 0.2.23 (15 Dec 2026)

- **Models per task, by tag.** A task file's `**Tags:** docs, small` line (first 12 lines) picks its model through
  `MODEL_TAGS` (`docs=sonnet tests=sonnet`) when the launch names `auto`: `launch`'s default, and `queue`'s while
  `MODEL_TAGS` is set; plan lines may name it too. A named model wins over the tag. `cc-parallel model FILE` says
  what would run and why.
- **`MODEL_FLOOR`.** No model ranked below it in `MODEL_RANK` (`haiku sonnet opus fable`) runs: not from a tag, by
  hand, in a plan, on restore, or as `PLAN_MODEL`. A model `MODEL_RANK` does not name counts as below.
  `MODEL_FLOOR_ACTION=raise` (default) runs the floor instead and says so; `refuse` launches nothing (the relay
  rejects it, `plan check` refuses the plan). `doctor` checks the floor and every tag against it.
- **The record by tag.** `sprints.log` lines end with the task's tag; `status` shows each tag's tasks by the model
  that ran them (ran, done, stop, landing rate, time and tokens per landed task) and marks the better one.
  docs/MODELS.md.

## 0.2.22 (15 Dec 2026)

- **The version is always in the bottom-left corner.** Every status line (each lane's, the relay window's and a
  wall's) starts with `PARALLEL v<version>`: the version the running relay is on, which the relay now writes to
  `relay/log/relay.version` when it starts (an older relay's version is read from its `START` log line). When it
  differs from the installed cc-parallel the badge turns red and reads `installed v<new>: restart relay`. With no
  relay running it shows the installed version.
- Smoke test: the badge on a lane, the relay window and a wall, and a relay on an older version.

## 0.2.21 (15 Dec 2026)

- **The relay sees Claude Code in a lane `up` resumed.** After a reboot, `up` resumes each lane's session as the
  window's command, under a wrapper shell that gives the lane a shell when the session ends. tmux names a pane after
  its foreground group's leader, which is that shell, so the relay read the lane as `bash`: every relay line was
  held as "not Claude Code" for good, and a launch was typed into the resumed session as a message. The relay,
  `status`, `doctor` and plans now look at the pane's whole foreground group: a process named as in `CC_PROCS`
  there means Claude Code is running.
- **A launch replaces a resumed session nobody has used.** A launch with no `exit`, queued for a lane whose session
  `up` resumed and that has had no prompt or relay since, ends that session (`/exit`) and starts a fresh one with
  its prompt (`RESTORED <lane>` in the log). Before, it waited behind the resumed session (or, with the bug above,
  was typed into it).
- **A relay waits for an earlier launch for its lane**, so it reaches the session that launch starts, not the one
  being replaced.
- **Long holds are logged.** An inbox file held `HELD_WARN_MIN` minutes (15) since it was queued gets one
  `WARN HELD <file> for N min` line, with the reason; its `SENT` line says what it was held for.
- `up` no longer takes a relay that died but was never reaped (a zombie, which still answers `kill -0`) for a
  running one, so it starts a new relay.
- Smoke test: a reboot (tmux server killed, `up`), a relay to a resumed lane, a launch with no `exit` and a relay
  after it.

## 0.2.20 (14 Dec 2026)

- **A chain runs in the order it was queued, always.** The relay walks the inbox once per poll. When it held the first
  of two `--after-done` launches (the lane had not run `done` yet) and `done` landed before it reached the second, the
  second armed and launched first. A launch is now held while an earlier launch for the same lane still waits in the
  inbox. This was the smoke test that failed now and then ("the first of a chain launches after done").

## 0.2.19 (14 Dec 2026)

- **Sprint token counts checked against Claude Code's real transcript format.** The counter now reads each
  transcript line as JSON and takes only the usage of the line's own message. Claude Code 2.1 writes `usage` before
  `content`, so a tool call whose input held a `"usage"` object (a JSON file being written, say) was counted in place
  of the message's own. Subagents' transcripts (`<session>/subagents/agent-*.jsonl`) now count too; before, a lane
  that used subagents showed only the tokens of its main session. A message written over several lines counts each
  number at its largest. Smoke tests use a sanitized transcript in the real format (`tests/fixtures/transcript/`).

## 0.2.18 (14 Dec 2026)

- **Adaptive wake cadence.** The wake's pace follows the lanes (`WAKE_ADAPTIVE="on"`). When `WAKE_URGENT_IDLE` (50) %
  of the live lanes sit idle or waiting with nothing queued for them, a batch runs after `WAKE_URGENT_SLEEP` (20 s)
  and runs may come `WAKE_URGENT_GAP` (60 s) apart. While lanes still work, each new event gives the batch another
  `WAKE_BATCH_SLEEP`, up to `WAKE_BATCH_MAX` (600 s), so a burst becomes one run. No polling is added: a batch still
  starts only from an event. `status` shows the pace that applies now. `WAKE_ADAPTIVE="off"` keeps the fixed 90 s.

## 0.2.17 (12 Dec 2026)

- **Fewer check-ins for lanes that keep landing.** A lane whose last `TRUST_STREAK` (3) tasks ran done with no stop is
  trusted, and `status` names it. Events named in `WAKE_TRUSTED_QUIET` (off by default; e.g. `DONE REPORT`) are quiet
  for a trusted lane: they ride the next batch, and start a wake on their own only after `TRUST_MAX_QUIET` (4 h). New
  and stopping lanes wake as before. docs/RELAY.md.

## 0.2.16 (12 Dec 2026)

- **Plans: one goal split across lanes.** A plan is a directory `$STATE_DIR/plans/<CODE>/` with `plan.md` (lines
  `lane <LANE> <file> <model> <mode> touch=<globs>`) and its sprint files. `cc-parallel plan check` refuses a plan
  whose lanes may touch the same files, that names an unknown lane or a model outside `MODELS`, uses more than
  `PLAN_MAX_LANES` lanes, or needs a lane that is not free. `plan go` copies the sprint files to `PROMPT_DIR` and
  queues them through the inbox (a lane's later sprints `--after-done`), so the relay's rules all hold; it goes once.
  `plan show` and `status` give each sprint's state. Nothing launches without `plan go`. docs/PLANS.md.
- **`cc-parallel plan new GOAL.md`:** a headless planner round (`PLAN_MODEL`, opus) reads a goal file and writes the
  plan and its sprint files, told which lanes are free. It runs with `--permission-mode dontAsk`, allowed only to
  read and to write the plan's own directory, waits while `HOLD_FILE` holds, stops after `PLAN_TIMEOUT`, and
  launches nothing.
- **A finished plan reports itself.** When every sprint of a plan has landed, the relay logs `PLAN <CODE> finished`,
  gives the wake a `PLAN_DONE` event, and (`PLAN_REPORT="on"`) starts `cc-parallel plan close`: a headless closing
  round that merges the sprints' reports and commits into `<CODE>_REPORT.md`, allowed to write only that file.

## 0.2.15 (12 Dec 2026)

- **Sprint metrics in `cc-parallel status`.** A table per lane: the tasks that ended in the last `METRICS_DAYS` (30)
  days, how many landed (`done`), stopped (a STOP file, no done) or were left (replaced), the average time and tokens
  of a landed one, and the current task's time and tokens so far; then each model's landing rate, time and output
  per landed task. `launch` closes the lane's last task with a line in `status/sprints.log`
  (`<end> <lane> <code> <model> <mode> <outcome> <start> <input> <cache write> <cache read> <output>`), and the
  hooks list every session of a task in `status/<lane>.sessions`, so a `/clear` or a resume is counted too. Tokens
  are read from those sessions' transcripts, each API message once. `status` still writes nothing. A task launched
  before this version counts only its last session.
- **docs/GUARDRAILS.md:** running lanes in Claude Code's auto mode with the hard rules as `permissions.deny` and
  `autoMode` rules through `LAUNCH_SETTINGS_EXTRA`, and moving long grounding files into skills. Docs only.

## 0.2.14 (12 Dec 2026)

- **A failed wake run is retried.** A `WAKE_CMD` run that exits non-zero puts its events back in `wake/pending`, and
  the batch tries again with a doubling backoff (`WAKE_RETRIES` 6, `WAKE_RETRY_BACKOFF` 120 s, `WAKE_RETRY_MAX_GAP`
  1800 s), under the rate limits, waiting while `HOLD_FILE` holds. Past the last retry the events stay pending for the
  next new event. A run stopped by `WAKE_TIMEOUT` is not retried. The relay's start runs events left pending, a batch
  stopped during a run gives its events back, and a relay that wakes from sleep (`RESUME` in its log) checks
  `WAKE_GLOBAL_GLOBS` and pending events. tests/smoke.sh covers it (T12 to T16).

## 0.2.13 (11 Dec 2026)

- **`cc-parallel status` shows the whole machine.** After the lane table (now with each lane's task, `+STOP` when it
  wrote a stop file), it shows the relay's pid, version and last poll (and says when the relay runs an older version
  than the command, or has stopped polling), the hold file's state, every file waiting in the inbox with the relay's
  last reason for holding it and for how long, the rejects of the last 24 hours with their full reason (so a launch
  refused because its file changed while held is seen without reading the log), and the wake: queued events, a
  running batch, retries where the wake has them, the last run. It only reads.
- **`cc-parallel doctor`.** Checks this command and the one on PATH, its checkout (local changes, behind its
  upstream as last fetched), bash, tmux, git and Claude Code, the config, REPO and each lane's worktree, PROMPT_DIR,
  the kickoff templates, the state directories, the tmux session's windows, the relay (alive, same version, polling;
  a `relay.pid` left by a dead relay fails), each running lane's hooks (read from its Claude Code process: hooks that
  call a `cc-parallel` that is gone fail, hooks from another copy warn), the inbox (half-made files, `.armed-*` or
  `.exit-sent-*` markers without their launch, launches waiting over an hour and why, recent rejects), the hold file,
  `WAKE_CMD` and `ON_CHANGE` (by command name only: their words are never printed, as they may hold a token), the
  wake's lock, token and last run, and free disk against `GC_MIN_FREE_GB`. It changes nothing, types into no
  window, and exits 1 when a check fails.
- tests/smoke.sh covers both, including a dead relay, a half-made inbox file, a stale marker, a long-held launch, a
  lane whose hooks' `cc-parallel` was removed, and that neither command changes the state it reads.

## 0.2.12 (11 Dec 2026)

- **Lane sessions come back after `up`.** The status hooks keep each lane's Claude Code session id and transcript
  (`status/<lane>.session`), and `launch` keeps its model (`status/<lane>.model`). When `cc-parallel up` recreates a
  lost lane window, it runs `claude --resume <id>` there with the launch model, the same hooks and `CLAUDE_FLAGS`, and
  no prompt; when that session ends the window keeps a shell. A lane stays at a shell, and `up` says why, when it has
  no recorded session, its transcript is gone, its task ran `done`, its session ended with `/exit` or a logout, or
  `HOLD_FILE` does not say `FREE`. `up --no-restore` or `RESTORE_SESSIONS="off"` turns it off; `cc-parallel restore
  LANE` resumes one lane by hand.
  With `REMOTE_CONTROL=on` a resumed session joins Remote Control as a launched one does.
- **A clearer REJECT when a held launch's file changed.** The relay still refuses a file rewritten or removed after it
  was queued, and now says which, with both shas and the exact `cc-parallel queue` (or `send`) command to re-queue it.
- **Fix: a launch refused after it was armed no longer jams its lane.** Its `.armed-*` and `.exit-sent-*` markers move
  to `rejected/` with it, and the `done` it consumed is restored, so the re-queue starts without a second `done`.
- **A nicer wall.** Each lane bar is a chip in its state's colour with the state written out (`● working`,
  `● waiting`, `■ STOP`, `✓ done`, `○ ended`; ASCII without a UTF-8 locale). Wall panes are titled by their lane's
  live bar, and the wall's bottom line shows a chip per lane, the counts and the keys. `statusbar` restyles walls
  that are already open.

## 0.2.11 (11 Dec 2026)

- **Lanes can reach a supervisor on another device (`REMOTE_CONTROL`).** A lane's `ListAgents` and `SendMessage` see
  cloud, claude.ai and other-computer sessions only while the lane's own session is connected to Remote Control.
  With `REMOTE_CONTROL=on` each launch passes `--remote-control <SESSION>-<lane>` (nothing is added when
  `CLAUDE_FLAGS` already holds `--remote-control` or `--rc`), and warns in the lane when its environment would keep
  Remote Control off. Off by default. See docs/SUPERVISOR.md, section 8.
- tests/smoke.sh covers it: the flag, the name, the hooks beside it, the warnings and no duplicate flag.

## 0.2.10 (11 Dec 2026)

- **No inbox file is lost when two arrive in one second.** `send` and `queue` named inbox files to the second, so a
  second call for the same lane in the same second overwrote the first (both said "queued"; the first never ran).
  Names are now `<LANE>-<YYYYMMDDTHHMMSS>-<NN>-<kind>.txt`, `NN` counting up within the second across both kinds, so
  the relay takes them in the order they were made. Each file is written whole and hard-linked into place, so the
  relay never reads one half written and two writers never share a name. Hand-written names without `-NN` still work.
- The relay files an inbox file whose name is already taken in `sent/` or `rejected/` with a suffix. Before, it stayed
  in the inbox and a relay line was typed into the lane again on every poll.
- tests/smoke.sh covers two back-to-back queues, a two-task `--after-done` chain, old-style names and a taken name.

## 0.2.9 (11 Dec 2026)

- **The hold file (`HOLD_FILE`).** While its first line is not `FREE`, the relay starts no launch and sends no
  `/exit` for one. A missing file, an empty line or an unknown word hold too (fail-closed). `ground` launches are held
  like the rest; relay lines are not. Held launches all go on the first poll after `FREE`. The log says
  `MACHINE HOLD` / `MACHINE FREE` at each change (never passed to `ON_CHANGE`), and `START relay` names the file.
- **The wake on lane events (`WAKE_CMD`).** When a lane turns idle or waiting, new files matching
  `WAKE_LANE_GLOBS` (under the lane) or `WAKE_GLOBAL_GLOBS`, and a lane's `cc-parallel done`, become events. The
  relay batches them and runs `WAKE_CMD` once per batch, detached, one run at a time, with `WAKE_EVENTS_FILE`, rate
  limits (`WAKE_MIN_GAP`, `WAKE_MAX_PER_HOUR`, `WAKE_MAX_DEFER`), a timeout (`WAKE_TIMEOUT`) and quiet names
  (`WAKE_QUIET_NAMES`). Off by default. See docs/RELAY.md.
- `cc-parallel wake-test`: one `TEST` event and one run now.
- tests/smoke.sh keeps its tmux sockets under `TMPDIR` when that path is short enough for a socket, and covers the
  hold file and the wake (T1 to T11). tests/bsd-smoke.sh links `rmdir` and `nohup`, which macOS has.
