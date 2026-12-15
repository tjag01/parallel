# Models per task

A lane runs the model its launch names. With `MODEL_TAGS` a task file can pick its own model by a tag, so routine
work (docs, tests, small fixes) can run on a cheaper model while hard work stays on the strongest one. `status`
then shows, for each tag, how each model did, so the choice can follow the record rather than a guess.
`MODEL_FLOOR` puts a lower bound under all of it.

## Tagging a task

Put a tags line in the first 12 lines of the task or sprint file:

```markdown
# T204 · Update the install docs
**Tags:** docs, small
```

`Tags: docs`, `**Tag:** docs` and `**Tags**: docs` work too. Tags are read in lower case, separated by commas or
spaces.

## Picking the model

```bash
MODELS="opus sonnet"
MODEL_TAGS="docs=sonnet tests=sonnet"
```

A launch whose model is `auto` runs the model of the file's first tag that `MODEL_TAGS` maps, and `DEFAULT_MODEL`
when none is mapped. `auto` is the default of `cc-parallel launch`, and of `cc-parallel queue` while `MODEL_TAGS`
is set; a plan line may name `auto` too. A model named on the command line or in a plan line wins over the tag.

`cc-parallel model FILE [MODEL]` says what a launch would run and why, without launching:

```
$ cc-parallel model t204.md
sonnet (tag docs) · tags: docs small · counted under: docs
```

The launch line in the lane says the same (`T204 · sonnet (tag docs) · task`).

## The floor

```bash
MODEL_RANK="haiku sonnet opus fable"   # weakest to strongest (the default)
MODEL_FLOOR="opus"
MODEL_FLOOR_ACTION="raise"             # or refuse
```

With `MODEL_FLOOR` set, no model ranked below it runs: not from a tag, not named by hand, not in a plan, not when
`up` resumes a lane's session, and not for the planner and closing rounds (`PLAN_MODEL`). A model that `MODEL_RANK`
does not name counts as below any floor, so a new or misspelled name never slips under it.

- `raise` (the default): the floor model runs instead, and the launch line says so
  (`opus (tag docs; sonnet raised to MODEL_FLOOR)`).
- `refuse`: nothing launches. `launch` and `queue` exit with the reason, the relay moves such a launch to
  `rejected/` and logs why, `plan check` refuses the plan, and `restore` leaves the lane at its shell.

The floor model must itself be one of `MODELS`. `cc-parallel doctor` checks the floor, every `MODEL_TAGS` pair, and
`DEFAULT_MODEL` and `PLAN_MODEL` against it. `WAKE_CMD` is your own command, so the floor cannot reach the model it
runs: name the model there yourself.

An Opus floor with tags mapped to Sonnet means every task runs Opus while still being counted under its tag, which
keeps the record going if the floor is ever lowered.

## The record

Every task's line in `status/sprints.log` ends with its tag (`-` for none; lines written before 0.2.23 have no
field). `cc-parallel status` adds a table of the last `METRICS_DAYS` days:

```
by tag and model (MODEL_TAGS picks the model; tokens per done: fresh input + cache writes / cache reads / output)
  TAG            MODEL     RAN DONE STOP  RATE  AVG DONE  TOKENS PER DONE
  docs           opus        2    2    0  100%  0h30m     100/1k/20k           best
  docs           sonnet      2    1    1   50%  1h00m     100/1k/20k
```

`best`, for a tag that two or more models ran, is the one with the highest landing rate, then the fewest output
tokens per landed task. Untagged tasks are left out of this table; the `by model:` line above it counts every task.
