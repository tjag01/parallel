# Lanes on other machines (over SSH)

Some lanes can run on a second computer, while one relay, one wall and one inbox stay on this one. It is off unless
you name a host for a lane. With no `LANE_HOST_<lane>` in the config, nothing below runs and nothing changes.

```bash
# in ~/.config/cc-parallel/config
LANES="A B C D E F"
LANE_HOST_E="tom@box"                    # lane E runs on box ...
LANE_DIR_E="/home/tom/proj-lanes/e"      # ... in this directory there (a path on box)
LANE_HOST_F="tom@box"
LANE_DIR_F="/home/tom/proj-lanes/f"
```

What the other machine needs: `ssh` access without a password prompt (a key; connect once by hand so its host key
is known), bash 4 or newer, tmux, git, Claude Code signed in, and a clone of the repository at each lane's directory
(cc-parallel does not clone; `cc-parallel init` and `doctor` say what is missing). It does not need cc-parallel: the
relay copies its own script there.

## How it works

| Part | Local lane | Remote lane |
|---|---|---|
| Worktree | `git worktree` of `REPO` | a clone on the host at `LANE_DIR_<lane>`, made by you; it pushes its branch as any lane does |
| The session | a window in tmux session `SESSION` | tmux session `<SESSION>-lane-<lane>` **on the host**, so Claude Code keeps running when SSH drops |
| The wall | the window | the local window runs `cc-parallel remote-attach <lane>`: `ssh -t host tmux new-session -A` to that session, reconnecting every 10 s while the host cannot be reached. `wall` shows it as any lane |
| Typing (relay, `send`, `/exit`, dialogs) | `tmux send-keys` into the window | one `ssh` call per line, whose script runs `tmux send-keys` in the remote session, never through the viewer |
| What the pane runs | `pane_current_command` (and its foreground group) | `pane_current_command` of the remote pane, over SSH |
| Launch | the relay types `cc-parallel launch` | the relay runs `cc-parallel launch` itself: it copies the task file to the host's prompt dir, writes a launch script on the host and types `bash <script>` into the remote session |
| Hooks and `done` | `cc-parallel hook` / `done` write `status/` | the same script, copied to the host (`~/.local/state/cc-parallel-remote/<SESSION>/bin/cc-parallel`), writes the host's `status/`; the relay pulls it every poll |
| STOP files, wake lane globs | globbed in the lane dir | the relay mirrors the files that `STOP_GLOB` and `WAKE_LANE_GLOBS` match (up to 1 MB each, mtimes kept) into `state/remote/lanes/<lane>/` and globs there |
| Reports | written to `PROMPT_DIR` | written to the host's prompt dir; new files there that match `REMOTE_PULL_GLOBS` (`*.md`) are copied back into `PROMPT_DIR`, so `WAKE_GLOBAL_GLOBS` see them |
| Restore after a reboot | `up` resumes the session | if the remote session is still there, `up` just reattaches (nothing was lost); if the host rebooted, `up` resumes the session there with `claude --resume`, under the same rules |
| Token counts | read from the transcripts | the copied script counts them on the host (`cc-parallel tokens`, over SSH) |
| gc | `GC_GLOBS` | not on remote lanes (run gc on the host yourself) |

The host's prompt dir mirrors `PROMPT_DIR`: if `PROMPT_DIR` is `~/Downloads` here, it is `~/Downloads` there, so a
sprint file that names `~/Downloads/X_REPORT.md` means the same file on both. If `PROMPT_DIR` is not under your home,
it is `~/.local/state/cc-parallel-remote/<SESSION>/prompts`. Set `REMOTE_PROMPT_DIR` to choose. Local files always win:
a file is copied back only when `PROMPT_DIR` does not have it, or still has the copy cc-parallel pulled earlier,
unchanged. Only files changed on the host after cc-parallel first set it up are looked at, so old downloads there
stay there.

SSH runs with `BatchMode=yes`, `ConnectTimeout=5` and a shared connection (`ControlMaster`, sockets under
`state/ssh/`), so a poll costs a few milliseconds per lane, and a host that is down never stops the relay for long.
Add your own options in `SSH_OPTS`.

## The hold

`HOLD_FILE` (this machine) holds every launch, remote lanes included, as before. `REMOTE_HOLD_FILE`, if set, is a path
read **on each host** (the same HOLD/FREE format, fail-closed): a launch or resume on a remote lane waits while its
host's file is missing, unreadable, not FREE, or the host cannot be reached.

## When a host cannot be reached

- The relay notes it once (`HOST <host> down: ...` in `relay.log`, and `HOST <host> up` when it is back), and
  writes `status/<lane>.host`. `status`, the status line and the wall show the lane as `offline`.
- The lane's last pulled state stays as it was. Nothing is guessed: a lane that was working is not taken for done.
- Inbox files for its lanes are held (`lane E's host tom@box cannot be reached`) and go when it is back. Launches are
  never retried on another host.
- With the wake on, each lane on that host gets an `OFFLINE` event (path: `status/<lane>.host`).
- Claude Code itself keeps running on the host inside its tmux session; when SSH comes back, the wall reattaches and
  the relay pulls whatever happened meanwhile (a `done`, a STOP) and acts on it then.

## A line arrives once, also when ssh fails

ssh can fail before it did anything, or after the line went in, when only the answer is lost. From here both look the same,
so the relay asks the host. A relay line, `/exit`, a launch and the API resume line each have a name (the inbox file and its
time). The host's tmux records that name, in the option `@cc_said` of the lane's session, in the same step as the Enter.

- When ssh fails while the relay types, the file stays in the inbox (`ssh to box failed while typing into lane E`), and
  nothing else goes to that host in that poll. On the next poll the relay asks for the name. It is there: the file is
  `SENT` (`as box says; its answer had not come back`). It is not: `RETYPE`, and the line is typed again.
- While the host does not answer, nothing is typed and nothing is given up. A relay killed in the middle is handled the
  same way by the next one. A line of which only the text went in, without its Enter, is cleared and typed again.
- Two notes with the same text are two inbox files, so both arrive.
- The option holds the last 40 names and goes when the session goes. There is nothing to clean up on the host.

What is left: if the host's tmux server dies (a reboot) after the Enter and before the relay has heard of it, the name is gone
too, and the line is typed again into the lane's next session. It errs towards twice, never towards lost. A line typed by
hand, or by `cc-parallel launch` or `restore` run by hand, has no name.

## Limits (this first version)

- The remote lane's clocks must agree (NTP): STOP files and markers are compared by mtime.
- The planner and closing rounds of `plan` read only this machine's lanes; a remote lane's work is seen through its
  pushed commits and copied-back report.
- The "replace a resumed session nobody used" rule (0.2.21) applies to local lanes only.
- The conflict radar compares local lanes only.
- Old plugins and skills are not checked for remote lanes ([PLUGINS.md](PLUGINS.md)).
- A remote lane runs Claude Code only (no `AGENT_<lane>` adapters there yet).
- The machine-pressure holds (RAM, load, temperature) read this machine, and hold launches on this machine's lanes only.
- To have lanes added on other machines as work and memory allow, see [CAPACITY.md](CAPACITY.md).
- Spend caps (docs/BUDGETS.md) count a remote lane's tokens on its host and hold its launches and relays at the cap;
  `BUDGET_ACTION=block` cannot stop a turn already running there (the host's hooks have no config).
- `doctor` checks each host (reachable, bash, tmux, git, Claude Code, the lane dir is a git checkout) but changes
  nothing there.
