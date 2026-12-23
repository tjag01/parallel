# Pacing to your Claude limits

A Claude subscription has a 5-hour and a weekly usage limit, shared by everything on the account. With `PACE="on"` the
relay holds less important launches as a limit nears, so important ones keep going, and starts the held ones by itself
once there is room again. It works within the limits of the one account you are signed in to.

```bash
PACE="on"                                # in the config; PACE_C="off" leaves lane C out
PRIORITY_TAGS="docs=low security=high"   # optional
```

## A task's priority

Put a line in the first 12 lines of the task file:

```markdown
# T204 · Update the install docs
**Priority:** low
```

`high`, `normal` or `low`. Without the line, the first tag that `PRIORITY_TAGS` maps decides; without that, it is
normal. A review given to a lane is high, as it finishes work already paid for.

## What waits, and when

| Used | Waits |
|---|---|
| `PACE_LOW` (75%) | low, while on course to run out before the reset |
| `PACE_NORMAL` (90%) | low; and normal, while on course to run out before the reset |
| `PACE_HIGH` (100%) | everything (empty: never, for example with paid extra usage) |

"On course to run out" compares the use with the time gone: 80% used halfway through the window is, 80% used with 15
minutes left is not. It is an average over the whole window, so a sudden burst near the end can still reach the limit.
Both windows are checked, and the stricter one counts. Holding launches lowers the average, so work slows down rather
than stopping. After a window's reset time it holds nothing.

- Only new launches wait. A running session is never stopped or typed into, and follow-up files (`send`) still go. A
  session that does reach the 5-hour limit is continued by Claude Code itself after the reset (its
  `autoContinueAtUsageLimit` setting, on by default).
- A lane's launches still go in the order they were queued. A low one with a more important one behind it on the same
  lane counts as that important, so it does not keep it waiting.
- A shared task ([TASKS.md](TASKS.md)) that is paced stays in the queue, so it holds no lane. `cc-parallel tasks let CODE`
  sends it anyway.
- Pacing never changes a task's model. `MODEL_FLOOR` holds as always.
- `cc-parallel launch` typed by hand is not paced. Neither are review, plan and wake rounds, or lanes that run another
  agent than Claude Code.

## Seeing it, and overruling it

```
cc-parallel pace            the limits, and each waiting launch with its priority and whether it is paced
cc-parallel pace lift       hold nothing until the limit resets
cc-parallel pace unlift     pace again
```

`status`, `doctor` and the dash show the limits. The relay log has one `PACE` line for each change. A paced launch waits
on purpose, so it is not listed under "Needs you" and sends no notification.

## Where the numbers come from

Claude Code gives a [status line](https://code.claude.com/docs/en/statusline) the percentage used and the reset time of
both windows. A lane launched with `PACE="on"` gets `cc-parallel statusline` as its status line. It keeps those numbers
in `PACE_DIR` (default `~/.local/state/cc-parallel-usage`, shared by all your Parallel sessions on the machine) and then
runs your own status line, so yours still shows. No credential is read and nothing is asked over the network.

What to know:

- A lane reports from its next launch on. Until one has, nothing waits, and `doctor` says so.
- The numbers move only when a lane gets a reply. Use elsewhere (claude.ai, another computer) shows at the next one.
- Claude Code gives no separate number for a limit on one model (a weekly Opus limit, for example), so pacing cannot see
  one coming.
- With an API key there are no such limits and no numbers: nothing waits. Use [spend caps](BUDGETS.md) there.
- Lanes on other machines are held too, but do not report. If a lane there uses another account, set `PACE_<lane>="off"`.
- Sessions on this machine signed in to different accounts need a `PACE_DIR` each.
- It needs `python3`, to find your own status line. If `LAUNCH_SETTINGS_EXTRA` sets a `statusLine`, that one stands and
  no lane reports.
