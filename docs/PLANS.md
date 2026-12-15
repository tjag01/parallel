# Plans: one goal split across lanes

A plan is one goal split into sprints, one or more per lane, that run side by side. `cc-parallel plan` checks the
split and queues it; from then on it is ordinary lane work through the relay. Nothing about hand-written sprints
changes, and a plan launches nothing until someone runs `cc-parallel plan go`.

## A plan on disk

A plan is a directory `$STATE_DIR/plans/<CODE>/` (by default `~/.local/state/cc-parallel/plans/<CODE>/`) holding
`plan.md` and the plan's sprint files. Lines of `plan.md` that start with `lane` are the plan; everything else is
prose for whoever reviews it:

```
# Plan Q910: sign-in rework, split three ways
Why the split falls where it does, and what each lane must not touch.

lane C Q910-C1.md opus task touch=api/src/auth/**,api/tests/auth/**
lane C Q910-C2.md opus task touch=api/src/auth/**
lane D Q910-D.md opus task touch=web/src/signin/**
lane E Q910-E.md opus ground touch=docs/auth/**
```

Each line is `lane <LANE> <sprint file> <model> <mode> touch=<glob>[,<glob>...]`. The sprint files are ordinary
sprint files (SUPERVISOR.md, section 1), each starting with a `# <CODE> ...` heading.

- **Several lines for one lane** run one after another: each starts after the one before it runs
  `cc-parallel done`. Work that depends on other work goes on the same lane.
- **`touch=`** names the files a sprint may change, as globs relative to the repo. Lanes that run at the same time
  must not overlap. Overlap is judged by each glob's literal start, before its first `*`, `?` or `[`: `src/a/**` and
  `src/a/x.rs` overlap, and so do `src/a*` and `src/ab/**`; `src/a/**` and `src/b/**` do not. A glob that starts
  with a wildcard overlaps everything. It errs on the side of refusing.

A plan may also carry a spend cap for all its sprints together, as a line `budget tokens=40M usd=150` (either
half may be left out). Over it, the lanes running its sprints are capped and its queued sprints wait; see
[BUDGETS.md](BUDGETS.md).

## Commands

```
cc-parallel plan                  list plans, and how far each one that went has got
cc-parallel plan show CODE        the split: lane, sprint, model, mode, state, touches; then whether it can go
cc-parallel plan check CODE       print every reason it cannot go; exit 1 if there is one
cc-parallel plan go CODE          check, copy the sprint files into PROMPT_DIR, queue one launch per sprint
```

`plan check` refuses a plan when:

- a line names a lane that does not exist, a model outside `MODELS` (or `auto`, which picks by the sprint file's
  tag, [MODELS.md](MODELS.md)), a model `MODEL_FLOOR` refuses, a mode other than task, sprint, ground or
  resume, a sprint file that is not in the plan's directory, or no `touch=`;
- two lanes may touch the same files;
- it uses more than `PLAN_MAX_LANES` (8) lanes;
- a sprint file of the same name already sits in `PROMPT_DIR` with other content;
- a lane is not free: it has a launch or relay waiting in the inbox, it stopped and waits for a ruling, or Claude
  Code runs there and its task has not run `cc-parallel done`. A lane at a shell, or one whose task landed, is free.

`plan go` refuses whatever `plan check` refuses, queues nothing then, and goes only once per plan. It queues
through the inbox as `cc-parallel queue` does: a lane's first sprint is a plain launch when the lane is at a shell,
and `--after-done` when the lane's last task landed (the relay sends `/exit`, then launches); its later sprints are
`--after-done`. So every relay rule holds: `HOLD_FILE`, the sha256 check, a file rewritten while held is
rejected, and one follow-on per lane at a time.

## Seeing it run

`plan show CODE` gives each sprint's state: `queued`, `running`, `done`, `stop` (it wrote a STOP file and waits for a
ruling) or `left` (replaced without either). `cc-parallel status` adds one line per plan that went, for example
`plan Q910: 4 sprint(s), 1 done, 2 running, 1 queued`. The states come from the sprint metrics (`status/sprints.log`),
so they need lanes launched by 0.2.15 or later.

STOPs stay with you or the supervisor: rule on them as on any other lane's (SUPERVISOR.md, section 3).

## Who writes a plan

You, a supervisor chat, or a planner round:

```
cc-parallel plan new GOAL_Q910.md
```

reads the goal file from `PROMPT_DIR` (its heading's first word, `# Q910 · ...`, names the plan), waits while
`HOLD_FILE` holds, and runs one headless `claude -p` round on `PLAN_MODEL` (opus) in `REPO`. The round is told which
lanes are free, what the busy ones are doing, the models it may name and `PLAN_MAX_LANES`, and it runs with
`--permission-mode dontAsk`, allowed only to read and to write inside the plan's directory: it cannot edit the
repository, run commands, commit or push. It stops after `PLAN_TIMEOUT` (1800) seconds. Its prompt is
`$CONF_DIR/plan-prompt.txt` (written on first use; edit it to taste), and the directory keeps `goal.md`,
`planner-prompt.txt` and `planner.log`. `plan new` then prints `plan show`. It never launches anything and never
writes over an existing plan.

Read the plan and its sprint files before `plan go`: the planner proposes, you (or the supervisor) approve.

## When a plan finishes

Every minute or so the relay looks at each plan that went. Once every sprint has landed (`done`, or `left` for a
later task), the plan is finished, once:

- the relay log says `PLAN <CODE> finished: ...`, and the plan directory gets a `finished` marker;
- with `WAKE_CMD` set, the wake gets a `PLAN_DONE` event whose path is the plan's directory;
- with `PLAN_REPORT="on"` (the default), the relay starts `cc-parallel plan close <CODE>` detached: a headless
  closing round on `PLAN_MODEL` that finds each sprint's report (in `PROMPT_DIR` and the lanes' directories) and its
  commits, and writes `<CODE>_REPORT.md` in the plan's directory: deviations and STOPs first, then per sprint what
  landed and what is left. It may read, run `git log` and `git show`, and write that one file; nothing else. Its
  prompt is `$CONF_DIR/plan-close-prompt.txt`.

A plan with a sprint that stopped is not finished: the STOP waits for a ruling as any lane's does, and the plan
finishes once that sprint lands. Run `plan close <CODE>` by hand for a report at any time.

