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

Every task's line in `status/sprints.log` has its tag (`-` for none; lines written before 0.2.23 have no
field), then how many lessons it was given and, since 0.2.60, the model id its answers name (`claude-opus-5-6`): what
`opus` stood for that day. `cc-parallel status` adds a table of the last `METRICS_DAYS` days:

```
by tag and model (MODEL_TAGS picks the model; tokens per done: fresh input + cache writes / cache reads / output)
  TAG            MODEL     RAN DONE STOP  RATE  AVG DONE  TOKENS PER DONE
  docs           opus        2    2    0  100%  0h30m     100/1k/20k           best
  docs           sonnet      2    1    1   50%  1h00m     100/1k/20k
```

`best`, for a tag that two or more models ran, is the one with the highest landing rate, then the fewest output
tokens per landed task. Untagged tasks are left out of this table; the `by model:` line above it counts every task.

## Auto: Parallel picks the model

```bash
MODEL_AUTO="on"
```

With `MODEL_AUTO` on, a launch whose model is `auto` and whose task no `MODEL_TAGS` pair maps reads the task file and
picks the model itself. A tag mapped to `auto` (`MODEL_TAGS="proof=auto"`) does the same even with `MODEL_AUTO` off. A
named model, and a tag mapped to a model, still win. While `MODEL_AUTO` is on, `queue`'s default model is `auto`, and
so is an issue task's.

**The reading.** Each task gets a score from what it says:

| What | Score |
|---|---|
| each word of `MODEL_AUTO_HEAVY_WORDS` it uses (refactor, migration, proof, kani, invariant, concurrency, race, security, unsafe, parser, kernel, performance...), at most two | +2 |
| each word of `MODEL_AUTO_LIGHT_WORDS` (docs, readme, typo, changelog, wording, rename, lint, format, bump), at most two | -1 |
| at least `MODEL_AUTO_BIG` (800) words long / at most `MODEL_AUTO_SMALL` (150) | +2 / -1 |
| names at least `MODEL_AUTO_MANY_FILES` (6) files / one or two | +2 / -1 |

Files are those of its `**Files:**` line and the paths it names (`src/api.rs`, `README.md`); a path's own words don't
count as the task's. Words match with common endings (refactoring, proofs, races). A score of 2 or more is **heavy**,
-2 or less **light**, anything else **medium**, and each kind has a model:

```bash
MODEL_AUTO_LIGHT=""    # empty: the weakest of MODELS (by MODEL_RANK)
MODEL_AUTO_MEDIUM=""   # empty: DEFAULT_MODEL
MODEL_AUTO_HEAVY=""    # empty: the strongest of MODELS
```

**The record.** The task is counted in `sprints.log` under its tag, or `auto.light`, `auto.medium` or `auto.heavy`
when it has none, so `status`'s "by tag and model" table shows how each model did on each kind. Before it launches,
auto looks at that record for the last `MODEL_AUTO_DAYS` (empty: `METRICS_DAYS`) days:

- **Up.** When the kind's model has run at least `MODEL_AUTO_MIN_RUNS` (3) such tasks and landed (`done`) under
  `MODEL_AUTO_MIN_RATE` (80%) of them, the next stronger model whose record isn't as poor runs instead.
- **Down.** Otherwise, the cheapest model that has run at least 3 such tasks, landed at least 80% of them, and landed
  them at least as well as the kind's model, runs instead. A model below `MODEL_FLOOR` is never a step down.

`MODEL_AUTO_LEARN="up"` allows only the first, `off` neither.

**The floor.** Auto never picks below `MODEL_FLOOR`: a kind whose model ranks below it runs the floor model, even with
`MODEL_FLOOR_ACTION="refuse"` (refuse still applies to a model named by hand or by a tag). With an Opus floor, auto
chooses between Opus and anything stronger in `MODELS`, and the record still builds under each kind.

**Why.** `cc-parallel model FILE` shows the reading and the record:

```
$ cc-parallel model t2.md
opus (auto heavy: refactor, prove, invariant, 23 words, 6 files; opus landed 3/3 of auto.heavy, down from fable) · tags: none · counted under: auto.heavy
  read: 23 words, 6 file(s) named, heavy words: refactor prove invariant, light words: -, size: short many-files -> score 5: heavy -> fable
  record (auto.heavy, last 30 days): fable 1/3 done, opus 3/3 done -> down to opus
  (light at most -2 <= medium < 2 <= heavy; MODEL_AUTO_LEARN on: needs 3 runs, 80% landed)
```

The lane's launch line carries the first part, and `cc-parallel doctor` names each kind's model under the floor.
