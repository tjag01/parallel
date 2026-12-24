# Updating Parallel while lanes run

Lanes run their hooks from the installed `cc-parallel` on every tool call, so a new version reaches them as soon as
the checkout has it. The relay is different: it is one long-running process, and it keeps running the version it
started on until it is restarted. `AUTO_UPDATE` makes the relay do that part itself.

```bash
# in ~/.config/cc-parallel/config
AUTO_UPDATE="pull"        # or "restart" (the default), or "off"
```

| Mode | What the relay does |
|---|---|
| `off` | Nothing. After an upgrade, restart the relay yourself (with tmux: kill the relay window, then `cc-parallel up`). The status bar's badge turns red until you do. |
| `restart` (default) | Between two polls, when the installed `cc-parallel` declares a newer `VERSION` than the one the relay runs, the relay hands over to it (`exec`, so the same process in the same window). You still pull. |
| `pull` | As `restart`, and every `AUTO_UPDATE_EVERY` (600) seconds it fetches the checkout `cc-parallel` lives in and fast-forwards it to the upstream branch, when that branch has a newer `VERSION`. |

## What a pull waits for

The relay pulls only when every one of these holds. Each one it is waiting on is logged once, as an `UPDATE` line in
`relay.log`, not on every poll:

- the checkout is a git clone, on a branch with an upstream;
- the upstream's `bin/cc-parallel` declares a **newer** version (a commit that does not bump `VERSION` is not pulled,
  and an older one never is);
- the checkout has **no local changes** to tracked files, and **no commits of its own** (fast-forward only);
- the machine is **free**: `HOLD_FILE` and the machine-pressure thresholds hold a pull as they hold a launch;
- with `AUTO_UPDATE_CI="on"` (the default), **every GitHub check run on that commit has passed**. The relay asks
  with `gh` when it is installed and signed in, otherwise with `curl` and the public API (a public repository only;
  it asks only when there is a newer version upstream). No checks yet, checks still running, or GitHub out of reach:
  it waits;
- the new script **parses** (`bash -n`), reports the version it declares, and **every hook in it works** when tried on
  a made-up lane. This is checked on the fetched script before the checkout is touched: a broken hook would reach
  every lane at its next tool call;
- the version has not been taken back here before, and the last pull is no longer being watched (below).

While it waits, `cc-parallel status`, `cc-parallel update` and the dash's Machine box say which version, for how long and
why: `update: v0.2.54 (cda9038f) has waited 45m to be pulled: its CI is pending (windows-wsl)`. It turns red on the dash,
and `doctor` warns, when a check has failed or the wait has passed an hour. A failed check doesn't clear by itself:
re-run it on GitHub, or push a newer version.

Then it runs `git merge --ff-only`, logs `UPDATE pulled v<new> (<sha8>)`, and restarts into it on the same poll.

## The restart

A restart happens at the top of a poll, before the inbox is read, so a launch is never half-sent across it, and the
next launch goes out on the new version. The relay logs `UPDATE relay v<old> -> v<new>: restarting`, stops the dash
server, and `exec`s `cc-parallel relay` again: the same pid, the same tmux window, a fresh `START relay <new>` line.
It re-reads the config, so a config change made alongside the upgrade takes effect too.

It does not restart while the machine is held, nor into a script that does not parse or does not report the version
it declares (a half-written file, say). It logs why and stays on its version.

Lane sessions are not restarted: their hooks already run the new file. The status line and the wall pick up the new
version on their next refresh.

## When a new version is bad

With `AUTO_UPDATE_ROLLBACK="on"` (the default), a version the relay pulled is watched for `AUTO_UPDATE_WATCH` (600)
seconds. The watch is a process of its own, running a copy of the version before, so it does not depend on the relay or
on the new code. It takes the update back when the relay:

- **stops** (its process is gone, and nobody stopped it: a `kill` or a closed relay window is not a fault);
- **stalls**: no poll finished for `AUTO_UPDATE_STALL` (240) seconds. A disk cleanup or a sleeping machine does not count;
- **logs script errors**: three or more of bash's own (`command not found`, `unbound variable` and the like) that the
  version before did not log. The relay's stderr is kept in `relay/log/relay.err` for this.

Then, in this order: the version goes on a list, so it is not pulled again; the checkout goes back to the commit before
the pull (`git reset --keep`, which never discards a local change), and the lanes' hooks with it; the relay is started
on that version in the window it had. Lane sessions go on as they were. This happens under a machine hold too:
the relay that comes back still holds every launch.

You are told: a **Needs you** line on the dash and an ntfy notification (`rollback` in `NTFY_EVENTS`; add it if your
config sets that list), `ON_CHANGE` with `EVENT=rollback`, a `ROLLBACK` wake event, and lines in `status`, `doctor` and
`relay.log`. If going back fails too, or the checkout has local changes, the notification is urgent and says so.

The next version is pulled as usual once upstream has one **newer** than the one taken back. A commit that keeps the
same `VERSION` is not enough.

```
cc-parallel update                  the last pull, whether it is still watched, and what was taken back
cc-parallel update rollback [WHY]   go back to the version before the last pull yourself, at any time
cc-parallel update retry            allow versions that were taken back again
```

**Two sessions on one checkout** share the last pull and the list. When one takes a version back, the other's relay
sees it on its next poll and restarts into the version before as well.

What it does not cover: a version you pulled by hand; a machine that restarts during the watch; and a fault that leaves
the relay polling without errors, for which there is `update rollback`. Files are not converted back: the version before
reads the state directory as the newer one left it. So a change to Parallel must keep the files it already has readable
by the version before it: add a new file, or a field at the end of a line, rather than change what a field means.

## Checking it

`cc-parallel doctor` reports the mode, and for `pull` whether the checkout can be pulled. `grep UPDATE` in
`relay/log/relay.log` shows every pull, every restart, and what any pending one waits for.
