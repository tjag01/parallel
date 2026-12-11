# Changelog

Earlier versions are described in their commit messages (`git log`).

## Unreleased

- **A failed wake run is retried.** A `WAKE_CMD` run that exits non-zero puts its events back in `wake/pending`, and
  the batch tries again with a doubling backoff (`WAKE_RETRIES` 6, `WAKE_RETRY_BACKOFF` 120 s, `WAKE_RETRY_MAX_GAP`
  1800 s), under the rate limits, waiting while `HOLD_FILE` holds. Past the last retry the events stay pending for the
  next new event. A run stopped by `WAKE_TIMEOUT` is not retried. The relay's start runs events left pending, a batch
  stopped during a run gives its events back, and a relay that wakes from sleep (`RESUME` in its log) checks
  `WAKE_GLOBAL_GLOBS` and pending events. tests/smoke.sh covers it (T12 to T16).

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
