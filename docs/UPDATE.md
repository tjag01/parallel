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
- the new script **parses** (`bash -n`) and, run, reports the version it declares. This is checked on the fetched
  script before the checkout is touched.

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

## Checking it

`cc-parallel doctor` reports the mode, and for `pull` whether the checkout can be pulled. `grep UPDATE` in
`relay/log/relay.log` shows every pull, every restart, and what any pending one waits for.
