# Lanes that follow capacity

Parallel can add a lane when work waits and a machine has the memory for it, and put the lane away again when nobody
needs it. The lanes in `LANES` stay as they are; this only adds and parks *extra* lanes beside them. It is off by
default, and with `SCALE=off` and no `scale` command run, nothing here does anything.

```bash
# in ~/.config/cc-parallel/config
SCALE="watch"          # first only log what it would do; then "on"
SCALE_MAX=2            # at most two extra lanes on this machine
SCALE_LANE_MB=6144     # what one more lane needs, builds and tests included
```

If this computer is already the bottleneck, `SCALE_MAX=0` adds no lane here and uses only your other machines (below).

Lanes are added only for tasks in the shared task queue, so by itself it also needs that queue on (`TASK_LANES`).

```
cc-parallel scale                 each machine's readings and room, the extra lanes and why each stays
cc-parallel scale pick FILE       which machine a lane for this task would go to now, and why not the others
cc-parallel scale add [MACHINE]   one more lane now (--force: without the memory check)
cc-parallel scale park LANE       put an extra lane away now, if nothing on it is unfinished
```

## When a lane is added

A ready task has waited `SCALE_WAIT` seconds, no free lane fits it, no hold is on, and a machine has room. Room means:

- free memory, less what must stay free (`SCALE_KEEP_MB`, or `HOLD_MIN_FREE_MB` when that is more), less what was
  promised to lanes added in the last `SCALE_SETTLE` seconds, covers `SCALE_LANE_MB` (twice that for a task that reads
  heavy, or `SCALE_HEAVY_MB`). The promises are shared by every cc-parallel session you run on this computer, so two
  sessions never count the same free memory;
- the load per core is at most `SCALE_MAX_LOAD`, and the disk has `SCALE_MIN_DISK_GB` free;
- the machine has fewer extra lanes than its limit.

When memory cannot be read, or a setting is not a number, nothing is added. One lane is added at a time, at least
`SCALE_GAP` seconds apart. It is named `X1`, `X2`, ... here, and `mac1`, `mac2`, ... on a machine called `mac`. It gets
a git worktree on a branch of its own (`parallel/x1`) at the newest main, and a window; an open wall shows it after
`cc-parallel wall --rebuild`. Files git ignores, such as `.env`, are not copied into it.

## When a lane is parked

An extra lane is parked after `SCALE_IDLE_MIN` idle minutes with no waiting task for it (after two minutes when its
machine is short of memory). Parking ends its session with `/exit` and closes its window. **The worktree, its branch
and its build cache stay**, and the next lane reuses them; when it does, commits the branch moves away from keep a ref
under `refs/cc-parallel/parked/`. A worktree is passed over, with the reason in the relay log, when it holds changes, or
a file git ignores or does not track (a `.env`) where the newest main has a file of its own: nothing in it is touched,
and the next free name is used. Parallel never removes a worktree: `cc-parallel scale` lists the parked ones, and
`git worktree remove DIR` is yours to run.

A lane stays, and `cc-parallel scale` says why, while any of these holds:

- it is working, its task has not run `cc-parallel done`, a STOP waits, or you paused it;
- a launch or relay waits in its inbox, or a GitHub issue is on it;
- its work is in review or in the merge queue;
- its worktree has changed or untracked files, a rebase under way, or commits that are not on main (a rebased or
  squashed landing counts as landed; the squash check needs git 2.38);
- Claude Code says background work still runs in the session (the `/exit` is taken back), or some process still runs
  in the worktree after it;
- its machine cannot be reached.

`SCALE_KEEP_RETRY` seconds later the relay looks again. Under a hold no lane is added and none is parked.

## Other machines

Any computer you can reach over SSH without a password prompt can take extra lanes: a Mac, a desktop, a server you
rent. Parallel does not rent or start one.

```bash
MACHINES="mac"
MACHINE_HOST_mac="you@mac"                   # as you would ssh to it
MACHINE_REPO_mac="/Users/you/proj"           # a clone there; lanes become worktrees in /Users/you/proj-lanes/
MACHINE_MAX_mac=1                            # extra lanes there (1 by default)
MACHINE_LANE_MB_mac=6144                     # default: SCALE_LANE_MB
MACHINE_KEEP_MB_mac=2048                     # memory kept free there
MACHINE_TAGS_mac="ios swift"                 # tasks with one of these tags run only there
```

It needs what a remote lane needs ([REMOTE.md](REMOTE.md)): bash 4, tmux, git, and Claude Code signed in. Run `claude`
once in the clone there and accept its trust question; that covers the worktrees too. `cc-parallel doctor` checks the
rest.

The relay reads each machine's memory, load, disk and power every `SCALE_PROBE_EVERY` seconds, in the background, so a
closed laptop delays nothing. A machine gets a lane only after it has answered for `SCALE_STABLE` seconds in a row, and
not while it runs on battery (`MACHINE_BATTERY_<m>=on` allows it). If it goes to sleep in the middle of a task, the lane shows
`offline` and carries on when it is back; the task is not started again elsewhere.

**Which machine.** A task can name one in its first 12 lines, `**Machine:** mac` or `**Machine:** local`, or carry a
tag from a `MACHINE_TAGS_<m>`. Otherwise the machine with the most memory left over wins, counted down by its load;
`MACHINE_ORDER="local mac"` makes it the first with room instead.

**Review.** Review, hand-over and the merge queue cover lanes on this machine only. While one is on, a task that changes code
goes to another machine only when you bound it there; read-only (`ground`) tasks may go anywhere.
`SCALE_UNREVIEWED=on` lifts that.

**Holds.** `HOLD_FILE` and `cc-parallel hold` hold every launch, on every machine. The memory, load and temperature
thresholds of this machine hold only launches on this machine: when it is full is when another one helps.

**Disk.** With `GC_GLOBS` set, the relay also collects old build caches of the extra lanes on other machines, every 30
minutes, under the same rules as here (never of a working lane, nor one a process uses, nor one that may hold work:
[RELAY.md](RELAY.md#low-disk)). By hand:
`cc-parallel scale gc [--dry-run]`.

## Limits

- The conflict radar does not see lanes on other machines. Claims (`**Files:**` lines, `CLAIMS=on`) do cover them.
- A planner round does not plan onto extra lanes, as one may be parked before the plan starts.
- Memory a fixed lane is about to use is not known in advance; `SCALE_KEEP_MB` is the margin for it.
