# Locks your agents share, and resuming after a dropped API call

## Locks (`LOCKS`)

Some steps must not run in two lanes at once: landing a commit that rewrites generated files every lane touches, a
deploy, a migration. The simplest lock is a directory, because only one process can make it:

```bash
L=~/locks/build.lock
until [ -n "$(mkdir -v "$L" 2>/dev/null)" ]; do sleep 60; done      # take it
echo "lane $CC_PARALLEL_LANE, $SPRINT, step 3, $(date -u +%FT%TZ)" > "$L/owner"
# … the locked step …
mv "$L" "$L.released-$CC_PARALLEL_LANE-$(date -u +%Y%m%dT%H%M%SZ)"   # release: a rename, so nothing is deleted
```

Take the lock by what `mkdir -v` prints, as above, not by its exit status (`until mkdir "$L"`). On Ubuntu 25.10 and 26.04
`mkdir` can exit 0 for two processes that ask at the same moment; only the one that made the directory prints a line.

Tell Parallel about it and it watches the lock for you:

```bash
# ~/.config/cc-parallel/config
LOCKS="build=$HOME/locks/build.lock"   # NAME=DIR, space-separated for several
LOCK_WARN_MIN=90                       # held longer than this: one LOCK line in relay.log, and ON_CHANGE with EVENT=lock-old
LOCK_ARCHIVE_HOURS=24                  # DIR.released-* older than this move into DIR's parent/locks-archive/
```

- `cc-parallel status` prints `lock:   build held by <the owner file's first line> for 12m`, or `free`.
- Parallel never takes, breaks or deletes a lock. Archiving is a `mv`, owner file included.

## Resuming after a dropped API call (`API_RESUME`)

When Claude Code's request to the API drops ("API Error: Connection lost mid-response", or a retry that ran out), the
session stops at its prompt and waits for someone to type. With `API_RESUME="on"` (the default) the relay does it:

- only for a Claude Code lane whose state is idle or waiting;
- only when one of `API_RESUME_RE`'s errors is among the last ten non-blank lines of its screen, so an old error with
  newer output below it never counts;
- only after that screen has stood still for `API_RESUME_AFTER` (90) seconds, once per error screen, and at most
  `API_RESUME_MAX` (3) times an hour per lane (the cap is logged once);
- it types `API_RESUME_TEXT`, which tells the agent to check what actually finished before going on.

Each line it types is an `API-RESUME` line in `relay.log`. `API_RESUME="off"` turns it off.
