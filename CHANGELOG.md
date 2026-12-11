# Changelog

Earlier versions are described in their commit messages (`git log`).

## Unreleased

- **Lane sessions come back after `up`.** The status hooks keep each lane's Claude Code session id and transcript
  (`status/<lane>.session`), and `launch` keeps its model (`status/<lane>.model`). When `cc-parallel up` recreates a
  lost lane window, it runs `claude --resume <id>` there with the launch model, the same hooks and `CLAUDE_FLAGS`, and
  no prompt; when that session ends the window keeps a shell. A lane stays at a shell, and `up` says why, when it has
  no recorded session, its transcript is gone, its task ran `done`, its session ended with `/exit` or a logout, or
  `HOLD_FILE` does not say `FREE`. `up --no-restore` or `RESTORE_SESSIONS="off"` turns it off; `cc-parallel restore
  LANE` resumes one lane by hand.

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
