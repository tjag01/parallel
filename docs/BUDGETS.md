# Spend caps: a token or dollar budget per lane and per plan

A lane can run for hours. A spend cap stops it from quietly burning far more than the work is worth: when a lane
passes its cap, the relay stops feeding it, tells the supervisor, and (if you ask for it) makes the lane's own
session wind down. Caps are off until you set one.

## What counts

The numbers come from the same place as the sprint metrics in `status`: every Claude Code transcript of the lane's
current task (each session its hooks saw, with their subagents), each API message counted once.

- **Tokens** are fresh input + cache writes + output. Cache reads are left out: they are a tenth or less of the
  price, and a long session reads its cache millions of times, so counting them would swamp everything else.
- **Dollars** are an estimate from all four counts at `PRICE_<model>`: `$ per million` for fresh input, cache
  write, cache read and output. The defaults are Anthropic's API list prices for Opus 5.5, Sonnet 5.5, Fable 5.2 and
  Haiku 5.5. A model name without its own `PRICE_` uses the family it names (`claude-opus-5-5` uses `PRICE_opus`).
  On a Claude subscription nothing is billed per token: read the dollar figure as "what this would have cost on the
  API", a common yardstick across models. Edit the prices when they change.

## Caps

All in the config; empty or `0` means no cap. Numbers take `k`, `M` or `G` (`5M`, `1.5k`); dollars may start
with `$`. `NAME_<lane>` overrides `NAME` for one lane.

| Setting | What it caps |
|---|---|
| `BUDGET_TOKENS` | the tokens of a lane's current task |
| `BUDGET_USD` | the estimated dollars of a lane's current task |
| `BUDGET_DAY_TOKENS` | a lane's tokens in the last 24 h, every task counted |
| `BUDGET_DAY_USD` | a lane's estimated dollars in the last 24 h |
| `BUDGET_ACTION` | `hold` (default) or `block`, below |
| `BUDGET_CHECK` | seconds between the relay's checks (60) |

```
BUDGET_TOKENS="8M"          # any one task
BUDGET_DAY_USD="40"         # each lane, per 24 h
BUDGET_TOKENS_C="20M"       # lane C runs the long sprints
```

The 24 h count takes each finished task whole, at the time it ended, plus the task running now.

A plan can carry its own cap, for all of its sprints together since `plan go`, the running ones included. Put a
line in its `plan.md`:

```
budget tokens=40M usd=150
```

Either half may be left out. Lane caps still apply to each sprint.

## When a lane passes a cap

Every `BUDGET_CHECK` seconds the relay counts each lane that has a cap (again only when a transcript changed), and
each plan that went and has not finished. A lane over a cap is **capped** (`status/<lane>.capped` says why):

- The relay sends it **no launch and no relay line**, until the cap is lifted. Each waits in the inbox, and
  `status` shows why: `lane C is capped: its task Q910-C1 used 8.2M tokens, over its cap of 8M. Lift: ...`.
- The wake gets a **`CAP`** event for the lane (`<time> C CAP .../status/C.capped`), so a supervisor hears of it
  at once. `CAP` is not quiet unless you add it to `WAKE_QUIET_NAMES`.
- `ON_CHANGE` runs with `STATE=capped`, `EVENT=CAP`, so a desktop notice can say so too.
- `relay.log` gets one `CAP` line.

A plan over its cap is capped as a whole (`plans/<CODE>/capped`): every lane running one of its sprints is capped,
and the plan's sprints still waiting in the inbox stay there.

What happens inside the lane depends on `BUDGET_ACTION`:

- **`hold`** (default): nothing. The session finishes the turn it is on and then sits idle, since nothing new
  reaches it. Work in flight is never cut off halfway.
- **`block`**: the lane's hooks also refuse every tool call (Claude Code's `PreToolUse` hook, exit 2), and tell the
  agent it is over its cap and should end its turn with a note of where the work stands. The turn winds down
  within a tool call or two. Prompts are never refused, so you can still type into the lane. The hooks read the
  config each time, so the setting applies at once.

The relay never types into a lane to pause it.

## Lifting a cap

```
cc-parallel budget                    each lane's task and 24 h spend against its caps, and each plan's (read-only)
cc-parallel budget lift C             lift lane C's caps until its next launch
cc-parallel budget lift --plan Q910   lift plan Q910's cap for good
```

Raising the cap in the config works too: the next check uncaps a lane that is back under. A new task starts with a
fresh count, so a hand-typed `cc-parallel launch` on a capped lane clears the cap (the 24 h cap is checked again at
the next check). Lifting a lane does not lift its plan's cap: `budget lift` says so.

`status` prints one `budget:` line when caps are set, naming any capped lane or plan; `doctor` warns of a capped
lane and of a cap it cannot read as a number.

## The report

`cc-parallel report` puts the same numbers into a summary of what got done and what it cost. It is read-only.

```
cc-parallel report                    the last REPORT_DAYS (7) days: totals, by lane, by model, by day, each task
cc-parallel report --days 30 --lane C one lane over 30 days
cc-parallel report Q910               one plan: its budget and spend, each sprint's state, tries, time and cost
cc-parallel report Q910 --md          the same as Markdown tables, to paste into a PR, a chat or the plan's report
```

It reads `sprints.log` (each task closed at its lane's next launch) and each lane's current task, which shows as
`running` with what it has used so far. `LANDED` is the share of tasks that ran `cc-parallel done` among those that
ended (done, stop or left); `$ PER DONE` divides all the spend, the failed tries included, by the tasks that landed,
so it is what a landed task really cost. Dollars are the same estimate at `PRICE_<model>` as the caps use. The window
report lists the plans that went in it or still run, with their spend against their caps. The dash shows the last
24 h's totals line too.
