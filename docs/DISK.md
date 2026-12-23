# Build folders and disk space

Every lane is its own git worktree with its own build folder. With Rust that adds up: on one busy machine four lanes
held about 170 GB each. This page says what fills them, what Parallel can remove without costing you a rebuild, and
when a cache shared between lanes helps.

## What fills a cargo build folder

Measured on 22 December 2026 on a workspace of 83 crates, lanes E, G and J, in each `target/debug`:

| Folder | Size per lane | What it is |
|---|---|---|
| `incremental` | about 120 GB | Work rustc keeps so a changed crate compiles faster. About 50 GB of it was sessions older than the newest one |
| `deps`, programs | about 44 GB | Test programs, each with every library linked in |
| `deps`, libraries | about 5 GB | The compiled dependencies: the only part a shared cache would store once |

Your project will differ. `du -sh target/debug/*` shows yours.

## Trim: remove the leftovers, keep the cache

```
cc-parallel trim --dry-run     # what it would free, per lane; removes nothing
cc-parallel trim               # do it now
```

It removes, from every cargo `incremental` folder under each local lane:

- sessions older than the newest finished one, which is the only one rustc reads again;
- sessions a failed or killed build left behind (`-working`);
- a crate's whole incremental folder when it was not written for `GC_TRIM_HOURS` (24). That crate compiles in full once
  when it next changes. Set `GC_TRIM_HOURS=""` to keep these.

It never enters a task's scratch folder (`GC_TRIM_SKIP`, by default `target/*-scratch`), where drafts and evidence live.

Libraries, programs and tests stay, so a build that was up to date still is.

It is safe while a lane works. Cargo locks a build folder for as long as it compiles; trim takes the same lock without
waiting and skips the folder if a build has it. It then moves the leftovers aside, lets go of the lock and deletes them.
This needs the `flock` command, which Linux has. Without it (macOS), trim skips lanes that are working, folders changed
in the last `GC_MIN_AGE_MIN` minutes and folders a process uses.

Sizes are what `du` says. On a compressed disk (btrfs, ZFS) the space you get back is smaller.

Name lanes to trim only those: `cc-parallel trim E G`.

### From the relay

A lane that is building when the relay trims is tried again every five minutes until it isn't.

| Setting | Default | |
|---|---|---|
| `GC_TRIM` | `off` | `on`: the relay trims by itself, in the background |
| `GC_TRIM_EVERY` | `3600` | at most once in this many seconds |
| `GC_TRIM_HOURS` | `24` | see above; empty keeps crate folders whatever their age |
| `GC_TRIM_SKIP` | `target/*-scratch` | globs under each lane that trim leaves alone; empty: none |

With `GC_GLOBS` set as well, trim goes first. When free space is under `GC_MIN_FREE_GB`, the relay trims, looks again
five minutes later, and only then removes whole caches (`gc`). Lanes on other machines are not trimmed; run it there.

## Should lanes share a build cache?

**Not one shared target folder** (`CARGO_TARGET_DIR`). Cargo locks it, so one lane's build waits for another's, and lanes
on different branches keep replacing each other's crates. In a test with two worktrees that differed in one crate, each
build after the other's compiled five to seven crates again. Cargo's developers do not endorse sharing it between workspaces.

**A compiler cache such as [sccache](https://github.com/mozilla/sccache) saves time, not disk.** Each lane still has
its own copy of the result. It pays off when lanes build the same code from scratch, for example after a `gc`. Check it
is really used with `sccache --show-stats`:

- Incremental compiles are not cached. With `incremental = true`, cargo's default for your own crates, only the
  dependencies are. Recent versions can cache them with `SCCACHE_ALLOW_INCREMENTAL=cache`.
- Clippy runs are not cached; they show up as "multiple input files".
- Programs and tests are not cached: anything that runs the linker is built each time.
- Lanes are different paths, so set `SCCACHE_BASEDIRS` to all lane folders, separated by `:`. Set
  `SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS=CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH` too, or a crate that bakes its own path in
  may get another lane's.

`incremental = false` for the lanes removes the largest folder altogether and lets sccache work on your own crates. The
price is a slower build after a small change to a large crate. Try it on one lane first.

Leave release builds out of all of this if they must be reproducible.
