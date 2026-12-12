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

lane C Q910-C1.md opus task touch=gateway/src/auth/**,gateway/tests/auth/**
lane C Q910-C2.md opus task touch=gateway/src/auth/**
lane D Q910-D.md opus task touch=console/src/signin/**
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

## Commands

```
cc-parallel plan                  list plans, and how far each one that went has got
cc-parallel plan show CODE        the split: lane, sprint, model, mode, state, touches; then whether it can go
cc-parallel plan check CODE       print every reason it cannot go; exit 1 if there is one
cc-parallel plan go CODE          check, copy the sprint files into PROMPT_DIR, queue one launch per sprint
```

`plan check` refuses a plan when:

- a line names a lane that does not exist, a model outside `MODELS`, a mode other than task, sprint, ground or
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

Today, you or a supervisor chat write the plan directory by hand. Coming next: `cc-parallel plan new GOAL_<CODE>.md`
runs a headless planner round on this machine (Opus, waiting while `HOLD_FILE` holds) that writes the plan for you
to read with `plan show`, and a closing round that merges the lanes' reports into one when every sprint has run
`done` or stopped.
