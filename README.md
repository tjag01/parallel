# Parallel for Claude Code

Run several Claude Code agents at once, each in its own git worktree ("lane"), all visible on one screen, with a safe
inbox that lets a supervisor (you, from any device, or another agent) hand each lane its next task.

![How Parallel works: lanes, the inbox, the relay, the wall and the wake, in 50 seconds](docs/img/how-parallel-works.gif)

<sub>[Full-quality video (MP4, 1440p)](docs/img/how-parallel-works.mp4)</sub>

```
┌ lane A ───────────────┬ lane B ───────────────┬ lane C ───────────────┐
│ ✻ Running tests…      │ ● Step 2 committed    │ ❯ waiting for you     │
├ lane D ───────────────┼ lane E ───────────────┼ lane F ───────────────┤
│ ✻ Reading files…      │ idle 4m               │ ✻ Writing report…     │
└───────────────────────┴───────────────────────┴───────────────────────┘
 parallel · A B C D E F      click to focus · Ctrl-a z zoom · Ctrl-a d close
```

One bash script (`cc-parallel`), tmux and git. No daemon, no account, and it collects nothing about
you ([Privacy](#privacy)).

Lanes run Claude Code by default. A lane can run **OpenAI Codex CLI** or **Google Gemini CLI** instead
(`AGENT_C="codex"`), and any other terminal coding agent takes a few lines of config. See
[docs/AGENTS.md](docs/AGENTS.md).

> Parallel is an independent project. It is not made, endorsed or supported by Anthropic. "Claude" and "Claude
> Code" are Anthropic's trademarks.

## Start in a minute

```
curl -fsSL https://raw.githubusercontent.com/tjag01/parallel/main/install.sh | sh
```

That installs `cc-parallel` into `~/.local/bin` (no sudo), from a pinned release whose SHA-256 it checks, and then
runs `cc-parallel init`: it checks tmux, git and Claude Code and says how to install what is missing, asks for your
repo, how many lanes and the weakest model any lane may run, writes the config, and offers a read-only demo task that
looks around your repo and writes a short report. Then `cc-parallel wall` shows the lanes. Linux, macOS and Windows
(inside WSL2). Want to read the script first? [install.sh](install.sh); the steps without it are under
[Install](#install).

## What it does

- **Lanes:** `cc-parallel init --lanes 8` creates one git worktree per lane. Use as many lanes as your machine and
  your plan can carry (1–26 by letter, or any names you like with `--names`).
- **One tmux session:** a window per lane plus a `relay` window. Detach, close the laptop lid, reattach later.
- **The wall:** `cc-parallel wall` tiles every lane on one screen, up to 9 per wall. You can open more walls, or one
  for a subset: `cc-parallel wall A C E`. It runs on its own tmux server, so it never disturbs the lanes. Each pane's
  title is that lane's bar (below); the wall's bottom line has a chip per lane in its state's colour, how many lanes
  are in each state, and the keys: `Ctrl-a z` zooms a lane, `Ctrl-a d` closes the wall.

  ![The wall: six lanes, each titled by its state](docs/img/wall.png)

- **State from hooks:** each launch passes Claude Code hooks through `--settings`, nothing written into your
  settings files. Each lane reports `working`, `waiting` (Claude Code needs you), `idle` (its turn is over) or
  `ended`.
  - `cc-parallel status` shows all lanes at a glance (state, how long, pane, task), then the relay (version, last
    poll), the machine hold, each launch waiting in the inbox with the relay's reason for holding it, the last
    rejects with why, and the wake (queued events, a running batch, the last run). It only reads.
  - Sprint metrics, in `status`: for each lane, the tasks that ended in the last `METRICS_DAYS` (30) days by outcome
    (`done`: it ran `cc-parallel done`; `stop`: it wrote a STOP file and never ran done; `left`: replaced without
    either), the average time and tokens of a landed one, and its current task's time and tokens so far; then each
    model's landing rate. Each launch closes the lane's last task with a line in `status/sprints.log`. Tokens come
    from the transcripts of every session the task's hooks saw and of their subagents, each API message once, as
    fresh input + cache writes / cache reads / output.
  - Models per task: a task's `**Tags:**` line picks its model through `MODEL_TAGS`, `MODEL_FLOOR` keeps anything
    weaker than a floor from running, and `status` shows each tag's record by model, so a cheaper model earns its
    tasks by its record ([docs/MODELS.md](docs/MODELS.md)). With `MODEL_AUTO="on"` Parallel reads each untagged
    task (length, files, words like refactor or docs) and picks light, medium or heavy itself, moved up or down by how
    each model has landed that kind before, never below `MODEL_FLOOR`; `cc-parallel model FILE` says why.
  - `cc-parallel doctor` checks the tools, the config and worktrees, each running lane's hooks (read from its Claude
    Code process: is the `cc-parallel` they call still there?), the relay (alive, same version, polling), the inbox
    (half-made files, stale markers, launches waiting over an hour), the hold file and the wake. It only reads,
    prints no command line from the config, and exits 1 when a check fails.
  - Every status line (each lane's, the relay window's and a wall's) starts in the bottom-left corner with
    `PARALLEL v<version>`, the version the running relay is on. When the relay runs an older version than the one
    installed, the badge turns red and says which version is installed, so a relay that still needs a restart shows.
  - Each lane's tmux status line shows the lane as a chip, then its state, model, sprint and how long it has run:
    green `● working`, amber `● waiting`, red `■ STOP` when the lane has written a stop file (`STOP_GLOB`) since its
    last launch or relay, blue `✓ done` once it ran `cc-parallel done`, grey `○ ended`. The state is always written
    out, so it never rests on colour alone; every bar sets its own background, so it reads the same in light and
    dark terminals; without a UTF-8 locale the marks are plain ASCII. `cc-parallel statusbar` applies it to open
    windows and walls; `up` and `wall` run it.
  - `ON_CHANGE` runs a command whenever a lane turns idle or waiting, for example a desktop notification.
  - The dash (`DASH=on`): the wall as a read-only web page, for a browser here or, opt-in with a token, your phone
    on your own network. Lanes, hold, inbox, wake, plans and sprint metrics; never a prompt, a pane's screen or a
    token. With `DASH_CONTROLS=on` it gains token-gated buttons to pause a lane, hold all launches or lift a cap,
    which go to the relay as checked requests. See [docs/DASH.md](docs/DASH.md) and [docs/CONTROLS.md](docs/CONTROLS.md).
  - Your phone (`NTFY_URL`): an [ntfy](https://ntfy.sh) notification when a lane stops, waits for you or hits its cap,
    when launches are held, or when a review or a landing goes wrong; and before lanes break: the Claude sign-in is
    about to end, reviews keep failing, a lane's machine is offline with work waiting. Once each. With the dash's controls on, it has
    buttons (pause, lift caps, release launches, let the next task start), each a one-use link through the relay. The
    dash puts what needs you at the top, sized for a phone. See [docs/PHONE.md](docs/PHONE.md).
- **Conflict radar:** once a minute the relay checks which files each lane has changed (its branch since `main`, plus
  uncommitted and untracked files). When two lanes have changed the same file, `status` lists the pair and the files,
  the wall shows `⇄ B` on each lane's title and counts the overlaps, `relay.log` records it, and the wake gets a
  `CONFLICT` event, so you can re-plan before the merge hurts. `cc-parallel conflicts --now` checks on demand. It only
  reads git, and reads a lane again only after its hooks ran. See [docs/RELAY.md](docs/RELAY.md#the-conflict-radar).
- **Review and a merge queue (optional):** with `REVIEW=on`, a lane's finished branch is reviewed before anyone
  else reads it, by a headless Opus round or by another free lane (a Codex lane can review Claude Code's work). A
  "changes" verdict goes back to the lane that wrote the code, which fixes it and runs `done` again. With
  `MERGE_QUEUE=on`, approved branches land in the order they finished, one at a time or several tested together (`MERGE_BATCH`): rebased onto `main` in a
  worktree of their own, tested with `MERGE_TEST`, then fast-forwarded; a conflict or a failing test goes back to the
  lane, and the conflict radar names the lanes that should rebase. See [docs/REVIEW.md](docs/REVIEW.md).
- **Keeping lanes off each other's files (optional):** a task's `**Files:**` line claims what it will change, and the
  relay won't launch a task onto files another lane is changing (`CLAIMS=on`); a new overlap tells the lane that
  started later to keep it small or pause, then to rebase when the other lands (`CONFLICT_ACT`); and the merge queue
  sets the version and changelog as each branch lands, so lanes never conflict on them (`MERGE_BUMP=on`). See
  [docs/CONFLICTS.md](docs/CONFLICTS.md).
- **One shared task queue (optional):** add tasks without naming a lane, and any free lane in `TASK_LANES` takes the next
  one whose `**After:**` tasks have landed and whose `**Files:**` no other lane is changing, high priority first. See
  [docs/TASKS.md](docs/TASKS.md).
- **GitHub issues as tasks (optional):** with `ISSUES=on`, label an issue `parallel` and the relay queues it to a
  free lane as a task file, with its text quoted as untrusted, and only from authors you allow. The issue hears each
  step (queued, started, done on a branch, its pull request, landed). See [docs/ISSUES.md](docs/ISSUES.md).
- **The relay:** a watcher that reads one-line files from an inbox and either types a fixed, checked sentence into a
  lane's running session ("Read <file> whole (sha256 starts …) and follow it.") or launches a task in a free lane.
  It never executes what a file says, and every file is checked first (see [docs/RELAY.md](docs/RELAY.md)). This is
  what lets work continue while you are away. A supervisor writes the next instruction file, and the relay delivers
  it.
- **Sessions come back:** each lane's hooks record its Claude Code session. When `cc-parallel up` has to recreate a
  lane window (after a reboot or a killed tmux server), it resumes that session in it with `claude --resume`, with the
  lane's model, hooks and `CLAUDE_FLAGS`, and sends nothing: a paused sprint waits exactly where it stopped. A lane
  whose task ran `done`, whose session was ended with `/exit`, or whose transcript is gone comes back at a shell, as
  every lane does while `HOLD_FILE` says anything but `FREE`, and `up` says why. `cc-parallel up --no-restore` (or `RESTORE_SESSIONS="off"`) skips it; `cc-parallel restore B` resumes
  lane B's session by hand from that lane's shell. A launch queued for a lane whose resumed session nobody has given
  work to yet ends that session and starts a fresh one; a relay line goes into it as into any running session.
- **Other agents:** `AGENT="codex"` (every lane) or `AGENT_<lane>="gemini"` (one lane) runs that agent instead of
  Claude Code. The worktrees, inbox, queue, holds, `done`, plans, the wake and the wall work the same. Each agent has
  an adapter: how to launch it with the kickoff, how to tell it is running in the pane, how its state is read (its
  hooks, or the pane: changing means working, still for `AGENT_IDLE_SECS` means idle), the line that quits it, and
  whether it can resume a session. Codex resumes its thread after a reboot; token metrics are Claude Code's only.
  Add your own agent in the config: [docs/AGENTS.md](docs/AGENTS.md).
- **Lessons (optional):** with `LESSONS=on` a lane records, in one sentence, what a later task should know (a check
  CI enforces, a command that hangs). Once you approve it, every launch it applies to (by lane, tag, mode or agent)
  gets it in its kickoff, bounded to a few lines, and each lesson keeps a record of how the tasks given it landed.
  See [docs/LESSONS.md](docs/LESSONS.md).
- **Awake while there is work (optional):** `KEEP_AWAKE=work` stops a plugged-in laptop from sleeping, lid closed or
  not, while lanes have work. Unplugged, it sleeps as usual. See [docs/AWAKE.md](docs/AWAKE.md).
- **Back after a boot (optional):** `cc-parallel autostart install` writes a systemd user service (a LaunchAgent on
  macOS) that, when the machine starts, waits for `HOLD_FILE` to say `FREE` and then runs `up`, so a reboot or a
  power cut needs nobody at the keyboard. Off by default; one service per config. See [docs/AUTOSTART.md](docs/AUTOSTART.md).
- **Kickoff templates:** `task`, `sprint`, `ground` (read-only investigation) and `resume`. Each is a text file you
  can edit, sent as the session's first prompt.

## Install

You need bash 4+, tmux 3+, git, and Claude Code installed and signed in (`claude` on your PATH). Parallel runs on
Linux, on macOS and on Windows inside WSL2, and CI runs its tests on all three on every push.

The quickest way is the one-line installer above. It downloads `bin/cc-parallel` from the release tag it pins,
refuses it unless its SHA-256 matches, and links it into `~/.local/bin`. It changes no shell start-up file and never
replaces a `cc-parallel` it did not install. Its options, after `| sh -s --`: `--no-init`, `--prefix DIR`,
`--version X --sha256 HEX` (another release), `--force` and `--uninstall`.

To follow `main` instead, or to hack on Parallel, use a git checkout as below.

### Linux

Install tmux and git with your package manager (on Debian and Ubuntu, `sudo apt install tmux git`), then:

```
git clone https://github.com/tjag01/parallel ~/parallel
```
```
mkdir -p ~/.local/bin
```
```
ln -s ~/parallel/bin/cc-parallel ~/.local/bin/cc-parallel
```
```
cc-parallel --version
```

If the last command says `command not found`, `~/.local/bin` is not on your PATH yet. Add
`export PATH="$HOME/.local/bin:$PATH"` to `~/.bashrc`, then open a new terminal.

### macOS

macOS comes with bash 3.2 and no tmux. Install both from [Homebrew](https://brew.sh):

```
brew install bash tmux
```

Then follow the four Linux steps above, putting the PATH line in `~/.zshrc`. You do not need to change your login
shell: when `cc-parallel` finds itself under bash 3.2, it hands over to Homebrew's bash.

- `cc-parallel install-app` puts `Parallel Wall.command` in `~/Applications`. Double-click it, or keep it in the Dock,
  to open the wall in Terminal.
- tmux on macOS names a pane after its program. If `cc-parallel status` shows a lane's PANE as something other than
  `claude` while Claude Code runs in it (an npm install shows `node`), add that name to `CC_PROCS` in the config.
  `cc-parallel up` points this out for an npm install.

### Windows

tmux needs a Unix terminal, so on Windows Parallel runs inside WSL2. In PowerShell, as administrator:

```
wsl --install -d Ubuntu
```

Then, in the Ubuntu terminal, install tmux and git, install Claude Code inside Ubuntu, and follow the Linux steps.
Keep your repositories in your WSL home (`~`), not under `/mnt/c`. [docs/WINDOWS.md](docs/WINDOWS.md) has the
details, including reading task files from your Windows Downloads folder and a Windows Terminal profile for the wall.

### Updating

Installed with the one-line installer: run it again (add `-s -- --no-init`), and it replaces the old version. A git
checkout: `git -C ~/parallel pull`. To pin a release instead of following `main`:
`git -C ~/parallel checkout v0.2.8`.

## Quick start

`cc-parallel init` on its own walks you through the setup. To do it in one line instead (`--yes` takes every
default without asking, `--model-floor opus` keeps every lane on Opus, `--demo` starts the demo task):

```
cc-parallel init --repo ~/projects/myapp --lanes 6
```
```
cc-parallel up
```
```
cc-parallel wall
```

Write a task file into `~/Downloads` (or set `PROMPT_DIR`), then start it in a lane:

```
cc-parallel launch B fix-login-redirect.md
```

Or queue it, and the relay starts it when lane B is free:

```
cc-parallel queue B fix-login-redirect.md opus task
```

Queue the next task to start the moment the current one is finished, with no one at the keyboard:

```
cc-parallel queue B next-task.md opus sprint --after-done
```

The kickoff templates tell each agent to run `cc-parallel done` as its last action, but only when its task has fully
landed. A lane that stops for a decision never runs it, so its follow-on waits for you.

Split one goal across several lanes as a plan, check that no two lanes touch the same files, then queue it all at
once ([docs/PLANS.md](docs/PLANS.md)):

```
cc-parallel plan new GOAL_Q910.md   # optional: a planner round writes the plan for you to read
cc-parallel plan show Q910
cc-parallel plan go Q910
```

Hand a running lane a follow-up file (a review, a ruling, a correction):

```
cc-parallel send B review-notes.md
```

Cap what a lane or a plan may spend, in tokens or estimated dollars; a lane over its cap gets nothing more from the
relay until you lift it, and the wake hears of it ([docs/BUDGETS.md](docs/BUDGETS.md)):

```
cc-parallel budget          # BUDGET_TOKENS="8M" and BUDGET_DAY_USD="40" in the config
cc-parallel budget lift C
```

Keep important work going as your Claude limit nears: less important launches wait, and start by themselves once there
is room again ([docs/PACING.md](docs/PACING.md)):

```
cc-parallel pace            # PACE="on" in the config, "**Priority:** low" in a task file
```

Have finished work reviewed and landed in order ([docs/REVIEW.md](docs/REVIEW.md)):

```
cc-parallel review          # REVIEW="on" and MERGE_QUEUE="on" in the config, MERGE_TEST="make test"
cc-parallel merge
```

See what got done and what it cost, over a week or for one plan, as text or Markdown
([docs/BUDGETS.md](docs/BUDGETS.md#the-report)):

```
cc-parallel report                  # totals, by lane, by model, by day, each task: landed rate and $ per landed task
cc-parallel report Q910 --md        # one plan's sprints against its budget
```

See what slows the lanes down: how much of their time is work, tests and builds, and what the rest waits for
([docs/BOTTLENECK.md](docs/BOTTLENECK.md)):

```
cc-parallel bottleneck              # the biggest wait first, by lane, and the longest single waits
```

Hold every launch, or pause one lane, without touching a running session; lift it again when you are ready
([docs/CONTROLS.md](docs/CONTROLS.md)):

```
cc-parallel hold "migrating the database"     # cc-parallel release
cc-parallel pause C "reviewing its branch"     # cc-parallel resume C
```

Take a queued launch back before it is sent, with a line in the log ([docs/RELAY.md](docs/RELAY.md#taking-one-back)):

```
cc-parallel withdraw C "rewriting the task"
```

Let any free lane take the next task: name the lanes in `TASK_LANES`, then add tasks without a lane
([docs/TASKS.md](docs/TASKS.md)):

```
cc-parallel tasks add T41.md T42.md   # or: cc-parallel queue any T41.md
cc-parallel tasks                     # what waits, in order, and why
```

Queue work from GitHub: with `ISSUES=on`, an issue you open and label `parallel` becomes a lane's task, and the issue
is told how it went ([docs/ISSUES.md](docs/ISSUES.md)):

```
cc-parallel issues                  # tracked issues, their lanes and pull requests
cc-parallel issues sync             # sync now instead of waiting ISSUES_EVERY
```

Let lanes learn from each other: with `LESSONS=on`, a lane's `cc-parallel lesson "..."` waits for your review, then
goes into every later kickoff it matches ([docs/LESSONS.md](docs/LESSONS.md)):

```
cc-parallel lessons                 # active, proposed, each one's record
cc-parallel lessons approve L7
```

See every lane's state, the relay, the hold and what is waiting:

```
cc-parallel status
```

Check that everything is wired up, without touching the lanes:

```
cc-parallel doctor
```

Run some lanes on a second machine, under the same relay and wall ([docs/REMOTE.md](docs/REMOTE.md)):

```
LANE_HOST_E="you@box"               # in the config: lane E runs on box ...
LANE_DIR_E="/home/you/proj-lanes/e" # ... in this clone there
```

With `WAKE_CMD` set, check the wake end to end (one `TEST` event, one run now):

```
cc-parallel wake-test
```

## Configuration

`~/.config/cc-parallel/config` is plain bash, and `init` writes it. These are the settings you will most likely
change:

| Setting | Default | |
|---|---|---|
| `LANES` | `"A B C D"` | Lane names, as many as you want. Add one, then re-run `init` and `up`. |
| `REPO` | — | The main checkout. The first lane runs there; the others in `$REPO-lanes/<lane>`. |
| `PROMPT_DIR` | `~/Downloads` | Where task and follow-up files are read from. |
| `MODELS`, `DEFAULT_MODEL` | `opus sonnet`, `opus` | What a launch may name. |
| `MODEL_TAGS` | empty | `tag=model` pairs, e.g. `docs=sonnet tests=sonnet`. A task file's `**Tags:**` line then picks its model when the launch names `auto` (the default). `status` shows each tag's record by model. See [docs/MODELS.md](docs/MODELS.md). |
| `MODEL_FLOOR`, `MODEL_FLOOR_ACTION` | empty, `raise` | e.g. `opus`: no model ranked below it in `MODEL_RANK` (`haiku sonnet opus fable`) runs, from a tag, by hand, in a plan or on restore. `raise` runs the floor instead; `refuse` launches nothing. |
| `MODEL_AUTO` | `off` | `on`: an `auto` launch no tag maps reads the task and picks `MODEL_AUTO_LIGHT`, `_MEDIUM` or `_HEAVY` (default the weakest of `MODELS`, `DEFAULT_MODEL`, the strongest), then follows `sprints.log`'s record for that kind (`MODEL_AUTO_LEARN`, `MODEL_AUTO_MIN_RUNS` 3, `MODEL_AUTO_MIN_RATE` 80). Never below `MODEL_FLOOR`. See [docs/MODELS.md](docs/MODELS.md#auto-parallel-picks-the-model). |
| `CLAUDE_FLAGS` | empty | Extra flags for every launch. See "Permissions" below. |
| `REMOTE_CONTROL` | `off` | `on` connects each lane's Claude Code session to Remote Control as `<SESSION>-<lane>` (e.g. `parallel-A`), so a lane can list and message a supervisor on claude.ai, the Claude app, a cloud session or another computer. Without it a lane sees only sessions on this machine. Needs a claude.ai sign-in; see [docs/SUPERVISOR.md](docs/SUPERVISOR.md#8-reaching-a-supervisor-on-another-device). |
| `LAUNCH_SETTINGS_EXTRA` | empty | JSON object members, without the braces, put first in the `--settings` each launch passes, e.g. `'"enabledPlugins":{"some-plugin@marketplace":false}'` to turn a plugin off for lanes only. Empty: the settings are only the hooks and the secret file rules. |
| `SECRET_FILES`, `SECRET_FILES_EXTRA` | the usual sign-ins and private keys, empty | Files Claude Code may not open in a lane, as `Read` deny rules. This prevents accidental reads; a script a lane runs can still open them. `SECRET_FILES_EXTRA` adds yours, `SECRET_FILES=""` turns the rules off. See [docs/GUARDRAILS.md](docs/GUARDRAILS.md#secret-files). |
| `ON_CHANGE` | empty | A command to run when a lane turns idle or waiting. `init` writes an example for your system: `notify-send` on Linux, `osascript` on macOS, a beep on WSL. |
| `AGENT`, `AGENT_<X>` | `claude` | The coding agent of every lane, or of lane X: `claude`, `codex`, `gemini`, or one you define. `MODELS_<agent>` and `DEFAULT_MODEL_<agent>` (`default`: the agent's own model), `CODEX_BIN`/`CODEX_FLAGS`, `GEMINI_BIN`/`GEMINI_FLAGS`, `AGENT_IDLE_SECS` (45). See [docs/AGENTS.md](docs/AGENTS.md). |
| `CC_PROCS` | `claude` and a version number | What Claude Code's process is called (globs). The relay types into a lane only when its pane's command, or a process in the pane's foreground group, matches. |
| `PLAN_MAX_LANES` | `8` | A plan may use at most this many lanes. |
| `PLAN_MODEL` | `opus` | The model of a plan's planner round (`plan new`) and closing round (`plan close`). |
| `PLAN_TIMEOUT` | `1800` | Seconds before a planner or closing round is stopped. |
| `PLAN_REPORT` | `on` | `on`: when every sprint of a plan has landed, the relay starts its closing round, which writes the plan's report. |
| `METRICS_DAYS` | `30` | `status` counts the sprints that ended in the last N days. |
| `REVIEW`, `REVIEW_BY`, `REVIEW_MODEL` | `off`, `round`, `opus` | Review a lane's finished branch (it ran `done` with commits ahead of the target) before it lands: by a headless round or by another free lane (`lane`). "Changes" go back to the lane (`REVIEW_SEND_BACK`, at most `REVIEW_MAX_ROUNDS` rounds). See [docs/REVIEW.md](docs/REVIEW.md). |
| `HANDOVER` | `off` | `on`: lanes commit and run `done` but push nothing (a push from a lane fails); Parallel pushes the work once its review approves it. Turns on `REVIEW`, `MERGE_QUEUE` and `MERGE_LAND=push`. See [docs/REVIEW.md](docs/REVIEW.md#hand-over-review-before-anything-is-pushed). |
| `REVIEW_RETRIES`, `REVIEW_RETRY_WAIT` | `1`, `60` | How often, and after how many seconds, a review that could not run is tried again. |
| `MERGE_QUEUE`, `MERGE_TARGET`, `MERGE_TEST`, `MERGE_LAND` | `off`, `main`/`master`, empty, `local` | Land approved (or, without `REVIEW`, finished) branches in order: rebased onto the target in a worktree of its own, tested with `MERGE_TEST`, then fast-forwarded locally or pushed (`push`, never forced). `LAND_GATE` (on) holds a lane's `--after-done` launch until its work landed. See [docs/REVIEW.md](docs/REVIEW.md). |
| `CONFLICT_RADAR` | `on` | The relay notes files two lanes have both changed, every `CONFLICT_EVERY` (6) polls, and shows them in `status`, the wall and `relay.log`; with `WAKE_CMD`, a new pair is a `CONFLICT` event (`CONFLICT_WAKE`, on). `off`: it never looks. See [docs/RELAY.md](docs/RELAY.md#the-conflict-radar). |
| `CONFLICT_BASE` | empty | The ref lanes are measured against. Empty: `main` or `master`, or `origin/HEAD` when that is newer. |
| `CONFLICT_IGNORE` | empty | Globs of files an overlap never counts, e.g. `"Cargo.lock *.snap"`. |
| `CLAIMS`, `CLAIMS_UNDECLARED` | `off`, `run` | `on`: a task's `**Files:**` line claims what it will change; the relay holds a launch whose claims meet another lane's open claim or a change not on the base yet. `reject`: a task with no Files line is refused. See [docs/CONFLICTS.md](docs/CONFLICTS.md). |
| `CONFLICT_ACT` | `off` | A new overlap sends the lane that started later a note: `tell` (keep it small, rebase when the other lands) or `pause` (commit and wait); then a rebase note when the other lands. See [docs/CONFLICTS.md](docs/CONFLICTS.md). |
| `MERGE_BATCH` | `1` | How many waiting branches are tested together and landed at once. A batch that fails is split: the branch that breaks it goes back to its lane, the others land ([docs/REVIEW.md](docs/REVIEW.md)). |
| `MERGE_BUMP`, `MERGE_VERSION_FILE`, `MERGE_CHANGELOG`, `MERGE_CHANGES_DIR` | `off`, empty, `CHANGELOG.md`, `changes` | `on`: the merge queue raises the version and writes the changelog section as each branch lands; lanes write entries to `changes/<code>.md`. `MERGE_BUMP_CMD`: your own step. See [docs/CONFLICTS.md](docs/CONFLICTS.md#3-the-version-and-changelog-at-merge-time). |
| `TASK_LANES` | empty | The lanes that take tasks from the shared queue (`cc-parallel tasks add FILE`); `all`: every lane. Empty: off. See [docs/TASKS.md](docs/TASKS.md). |
| `ISSUES`, `ISSUES_LABEL`, `ISSUES_AUTHORS`, `ISSUES_LANES` | `off`, `parallel`, empty, empty | `on`: open issues with the label, opened by an allowed author (empty: gh's own account), are queued to a free lane as `GH<n>.md`; a `lane:C` label picks the lane. Progress is commented on the issue (`ISSUES_COMMENT`), with the branch and pull request. See [docs/ISSUES.md](docs/ISSUES.md). |
| `BUDGET_TOKENS`, `BUDGET_USD`, `BUDGET_DAY_TOKENS`, `BUDGET_DAY_USD` | empty | Spend caps: a lane's current task, and the lane over any 24 h, in tokens (fresh input + cache writes + output) or estimated dollars (at `PRICE_<model>`). `NAME_<lane>` sets one lane's. A lane over a cap gets no launch or relay until `cc-parallel budget lift`, and the wake a `CAP` event. A plan's cap is a `budget tokens=... usd=...` line in its `plan.md`. See [docs/BUDGETS.md](docs/BUDGETS.md). |
| `BUDGET_ACTION` | `hold` | `block`: a capped lane's hooks also refuse its tool calls, so its turn winds down. |
| `PACE`, `PACE_LOW`, `PACE_NORMAL`, `PACE_HIGH` | `off`, `75`, `90`, `100` | `on`: near the 5-hour or weekly Claude limit the relay holds low, then normal, then all launches (percent used), and starts them again when there is room. `PACE_<lane>` sets one lane's. See [docs/PACING.md](docs/PACING.md). |
| `PRIORITY_TAGS` | empty | `tag=high\|normal\|low` pairs that give a task its priority when it has no `**Priority:**` line. |
| `STALE_CHECK` | `on` | Say in `status`, `doctor`, the lane's status bar and the dash when a lane runs an old plugin or skill. See [docs/PLUGINS.md](docs/PLUGINS.md). |
| `DASH`, `DASH_BIND`, `DASH_PORT` | `off`, `127.0.0.1`, `8765` | `on`: the relay keeps a read-only web page of the wall and serves it (needs `python3`). Loopback by default; `DASH_BIND=0.0.0.0` opens it to your network behind a token (`cc-parallel dash url`). See [docs/DASH.md](docs/DASH.md). |
| `NTFY_URL`, `NTFY_TOKEN_FILE`, `NTFY_EVENTS` | empty, empty, `stop waiting capped held hold review merge rollback signin reviews offline disk memory` | Notifications to your phone through ntfy, with one-use buttons when `DASH_CONTROLS=on` (needs `curl`). See [docs/PHONE.md](docs/PHONE.md). |
| `RESTORE_SESSIONS` | `on` | `on`: a lane window `up` recreates resumes the lane's last Claude Code session. `off`: it opens at a shell. A launch queued for a resumed session nobody has given work to replaces it with a fresh session. |
| `AUTOSTART_POLL` | `30` | Seconds between two looks at `HOLD_FILE` while `autostart run` waits at boot ([docs/AUTOSTART.md](docs/AUTOSTART.md)). |
| `HELD_WARN_MIN` | 15 | The relay logs one `WARN HELD` line for an inbox file it has held this many minutes. `0`: no warning. |
| `LANE_DIR_<X>` | — | Put one lane anywhere. |
| `API_RESUME`, `API_RESUME_AFTER`, `API_RESUME_MAX`, `API_RESUME_RE`, `API_RESUME_TEXT` | `on`, `90`, `3`, … | A Claude Code lane left idle on a dropped API call gets one resume line, capped per hour. See [docs/LOCKS.md](docs/LOCKS.md). |
| `EFFORT_task`, `EFFORT_sprint`, `EFFORT_ground` | empty | Claude Code `--effort` (low, medium, high, xhigh) for a launch of that kind; empty passes none. |
| `LOCKS`, `LOCK_WARN_MIN`, `LOCK_ARCHIVE_HOURS` | empty, `90`, `24` | `NAME=DIR` lock directories your agents take with `mkdir`: status shows the holder and age; old locks are logged; released copies are archived, never deleted. |
| `BUILD_SLOTS`, `SLOT_MIN_FREE_MB`, `SLOT_GAP`, `SLOT_EXTRA_FREE_MB` | empty, `auto`, `120`, empty | At most this many heavy builds or test runs at once on this machine (`auto`: by its CPU and RAM), oldest waiter first, and only with enough RAM available. Lanes run them as `cc-parallel slot CMD`. Off while empty. See [docs/SLOTS.md](docs/SLOTS.md). |
| `SLOT_ENFORCE`, `SLOT_COMMANDS`, `SLOT_SKIP`, `SLOT_LOCKS`, `SLOT_DIR`, `SLOT_POLL` | `on`, builds and tests, `heavy-run`, empty, empty, `3` | With `BUILD_SLOTS`: refuse a Claude Code lane's heavy command outside a slot, which commands are heavy, and how to share one limit with a tool that already limits builds. |
| `AUTO_UPDATE`, `AUTO_UPDATE_EVERY`, `AUTO_UPDATE_CI` | `restart`, `600`, `on` | `restart`: the relay restarts itself into a newer installed version. `pull`: it also fast-forwards its own checkout to a newer upstream version once that commit's CI has passed and the machine is free. `off`: neither. See [docs/UPDATE.md](docs/UPDATE.md). |
| `AUTO_UPDATE_ROLLBACK`, `AUTO_UPDATE_WATCH`, `AUTO_UPDATE_STALL` | `on`, `600`, `240` | A version the relay pulled is watched for `AUTO_UPDATE_WATCH` seconds. If the relay stops, finishes no poll for `AUTO_UPDATE_STALL` seconds or logs script errors, the checkout goes back to the version before, the relay starts on it, and you are told. See [docs/UPDATE.md](docs/UPDATE.md#when-a-new-version-is-bad). |
| `SCALE`, `SCALE_MAX`, `SCALE_LANE_MB`, `SCALE_KEEP_MB`, `MACHINES` | `off`, `2`, `6144`, `4096`, empty | Extra lanes that follow free memory: added when a queued task has no lane and a machine has room (this one, or any in `MACHINES` over SSH), parked when idle and landed. `watch`: only log what it would do. Parking never removes a worktree. See [docs/CAPACITY.md](docs/CAPACITY.md). |
| `LANE_HOST_<X>` | — | Run lane X on another machine over SSH (`user@host`); its `LANE_DIR_<X>` is then a path on that host, where you keep a clone. One relay, one wall and one inbox stay here. Off unless set. See [docs/REMOTE.md](docs/REMOTE.md). |
| `SSH_OPTS`, `SSH_CONTROL`, `REMOTE_PROMPT_DIR`, `REMOTE_CLAUDE_BIN`, `REMOTE_HOLD_FILE`, `REMOTE_PULL_GLOBS` | empty, `on`, empty, `claude`, empty, `*.md` | For lanes on other machines: extra ssh options, one shared connection per host, the host's prompt dir (default: `PROMPT_DIR`'s place under the home there), Claude Code's command there, a hold file read on each host (HOLD/FREE, fail-closed), and which new files in the host's prompt dir come back to `PROMPT_DIR`. See [docs/REMOTE.md](docs/REMOTE.md). |
| `GC_GLOBS` | empty | Build caches the relay may remove, as globs under each lane, e.g. `target/*-scratch/clone/target`. It runs after a lane says done, and whenever free disk falls below `GC_MIN_FREE_GB` (100). It never touches a lane's current task, a cache of a lane that is working, a cache with any file (at any depth) changed in the last `GC_MIN_AGE_MIN` (60) minutes, a cache any process holds (working directory, open file, running program; read from `/proc` on Linux, `lsof` elsewhere, kept when neither can tell), a lane's own `target/`, or a directory that holds a git repository, a `.env` or a file git tracks ([what counts](docs/RELAY.md#low-disk)). `cc-parallel gc --dry-run` shows what it would remove. When the disk is still under `GC_MIN_FREE_GB` afterwards, you are warned, with the lanes that hold the most ([docs/RELAY.md](docs/RELAY.md#low-disk)). `GC_EVERY` (30) is the polls between two looks at the free space. |
| `GC_TRIM`, `GC_TRIM_EVERY`, `GC_TRIM_HOURS`, `GC_TRIM_SKIP` | `off`, `3600`, `24`, `target/*-scratch` | `on`: the relay regularly removes only the leftovers in the lanes' cargo incremental folders, also while a lane works, and does so before gc removes whole caches when the disk is low. `cc-parallel trim --dry-run` shows what it would free. See [docs/DISK.md](docs/DISK.md). |
| `HOLD_FILE` | empty | A file that another program owns, whose first line says `HOLD` or `FREE`. While it says anything but `FREE` (or is missing or empty), the relay starts no launch, `ground` included, and sends no `/exit` for one: launch records wait in the inbox and go on the first poll after it says `FREE`. **Every launch held during a hold then goes in that one poll, so lanes start together.** Relay lines still go, so a pause note reaches a lane during a hold. The relay reads it every poll, never writes it, and logs `MACHINE HOLD` / `MACHINE FREE` at each change (logged only, never passed to `ON_CHANGE`). A hand-typed `cc-parallel launch` is not held. Empty: no gate. Restart the relay after setting it. |
| `KEEP_AWAKE` | `off` | `work`: the machine does not sleep, lid closed or not, while it is plugged in and lanes have work; `on`: whenever it is plugged in ([docs/AWAKE.md](docs/AWAKE.md)). |
| `KEEP_AWAKE_GRACE` | `900` | With `work`: seconds to stay awake after the last work. |
| `KEEP_AWAKE_BATTERY` | empty | Empty: only on mains power. A number: on battery too, down to this charge in percent. |
| `KEEP_AWAKE_LOCK` | `on` | Lock the screen when the lid closes while kept awake (Linux). |
| `HOLD_MIN_FREE_GB` | empty | Hold launches while the lanes' disk has less than this many GB free, e.g. `25`; they go again by themselves once there is room. Keep it well under `GC_MIN_FREE_GB`. Works like the three below. |
| `HOLD_MIN_FREE_MB`, `HOLD_MAX_LOAD`, `HOLD_MAX_TEMP_C` | empty | Machine pressure: the relay also holds launches while available RAM is under `HOLD_MIN_FREE_MB` MB, the 1-minute load average per CPU core is over `HOLD_MAX_LOAD` (a decimal, e.g. `1.5`), or the hottest temperature sensor reads over `HOLD_MAX_TEMP_C` °C. Each is off while empty. Linux and WSL read `/proc/meminfo`, `/proc/loadavg` and `/sys/class/thermal`; macOS reads `vm_stat` and `sysctl` and has no temperature without root. A reading this machine lacks is skipped (`doctor` names it), never held on; a value that is not a number holds. It gates what `HOLD_FILE` gates (launches, plans, wake retries) but not `up`'s or `restore`'s resumes, so a reboot's load never leaves lanes at a shell. See [docs/RELAY.md](docs/RELAY.md#machine-pressure). |
| `HOLD_COOLDOWN`, `HOLD_LAUNCH_GAP` | 120, 30 | With any threshold set: after the last reading over one, launches stay held `HOLD_COOLDOWN` seconds, so a hold does not flap; and two launches go at least `HOLD_LAUNCH_GAP` seconds apart, so the next reading sees the last one's Claude Code loaded. |
| `WAKE_CMD` | empty | A command run once per batch of lane events, so a supervising agent can act when a lane stops or finishes, without polling. It gets `WAKE_EVENTS_FILE`, a file of `<UTC time> <lane or -> <NAME> <path>` lines. See "Waking an agent on lane events" in [docs/RELAY.md](docs/RELAY.md). Empty: no wake. Restart the relay after setting it. |
| `WAKE_LANE_GLOBS` | empty | `NAME=glob` pairs, relative to each lane's directory, e.g. `"STOP=target/*-scratch/drafts/STOP_QUESTIONS.md"`. A match that is new or changed when the lane turns idle or waiting is a `NAME` event. A lane's `cc-parallel done` is always the event `DONE`. |
| `WAKE_GLOBAL_GLOBS` | empty | `NAME=glob` pairs with absolute globs, e.g. `"REPORT=$HOME/Downloads/*_REPORT_*.md"`, checked whenever any lane turns idle or waiting. |
| `LESSONS`, `LESSONS_REVIEW`, `LESSONS_MAX`, `LESSONS_CHARS` | `off`, `you`, `6`, `1500` | `on`: a lane may record a lesson for later tasks (`cc-parallel lesson`); once approved (`cc-parallel lessons approve`; `supervisor` lets a wake run approve, `off` skips review) each launch's kickoff gets the matching ones, at most `LESSONS_MAX` and `LESSONS_CHARS`. A new one is a quiet `LESSON` wake event. See [docs/LESSONS.md](docs/LESSONS.md). |
| `WAKE_QUIET_NAMES` | `LESSON` | Event names that go into the next batch but never start one on their own. |
| `WAKE_TRUSTED_QUIET` | empty | Event names (e.g. `DONE REPORT`) that are quiet only for a trusted lane: one whose last `TRUST_STREAK` tasks ran done with no stop. Fewer check-ins for lanes that keep landing. See [docs/RELAY.md](docs/RELAY.md). |
| `TRUST_STREAK` | `3` | Tasks in a row that must run done (no stop) before a lane is trusted. |
| `TRUST_MAX_QUIET` | `14400` | Seconds a trusted lane's quiet event waits before it starts a wake on its own. |
| `WAKE_BATCH_SLEEP`, `WAKE_MIN_GAP`, `WAKE_MAX_PER_HOUR`, `WAKE_MAX_DEFER`, `WAKE_TIMEOUT` | 90, 180, 20, 900, 2700 | A batch gathers events for `WAKE_BATCH_SLEEP` seconds before its run. Runs start at least `WAKE_MIN_GAP` seconds apart and at most `WAKE_MAX_PER_HOUR` in any hour; a batch that would wait longer than `WAKE_MAX_DEFER` seconds for that leaves its events for the next one. A run is stopped after `WAKE_TIMEOUT` seconds. |
| `WAKE_ADAPTIVE`, `WAKE_BATCH_MAX`, `WAKE_URGENT_IDLE`, `WAKE_URGENT_SLEEP`, `WAKE_URGENT_GAP` | on, 600, 50, 20, 60 | Adaptive cadence: while lanes still work, each new event gives the batch another `WAKE_BATCH_SLEEP` (up to `WAKE_BATCH_MAX` seconds), so a burst becomes one run; once `WAKE_URGENT_IDLE` % of the live lanes sit idle with nothing queued, the batch runs after `WAKE_URGENT_SLEEP` seconds and runs may come `WAKE_URGENT_GAP` seconds apart. `off`: a fixed `WAKE_BATCH_SLEEP`. See [docs/RELAY.md](docs/RELAY.md). |
| `WAKE_RETRIES`, `WAKE_RETRY_BACKOFF`, `WAKE_RETRY_MAX_GAP` | 6, 120, 1800 | A run that exits non-zero gives its events back and is tried again, up to `WAKE_RETRIES` times: first after `WAKE_RETRY_BACKOFF` seconds, then twice as long each time, at most `WAKE_RETRY_MAX_GAP`. The rate limits still apply, and a retry waits while `HOLD_FILE` holds. After the last, the events wait for the next new event. A run stopped by `WAKE_TIMEOUT` is not retried. `0`: no retries. |

The kickoff templates are in `~/.config/cc-parallel/kickoff/*.txt`, with `{path}`, `{file}`, `{lane}` and `{code}`
filled in. The code is the first word of the task file's `# ` title line, so `# T12 · Fix login` gives `T12`.
After `Sprint`, `Task`, `Grounding` or `Ground` it is the next word, when that has a digit: `# Sprint Q12 login` gives
`Q12`, `# Task 3` gives `Task-3`.

## Privacy

Parallel collects nothing about you. It has no tracking, no usage reports and no account, and it sends nothing to its
author.

**What Parallel keeps, on your own computer:** its settings, your task files, its logs, and its counts of tokens and cost.

**What leaves it:**

- **Claude Code** sends your prompts, and the files it reads (your code and task files), to Anthropic under your own
  account, as it does without Parallel. [Anthropic's page on data use](https://code.claude.com/docs/en/data-usage) says
  what else it sends. A lane that runs Codex or Gemini sends to OpenAI or Google instead.
- **GitHub** sees your download when you install or update, like any other. It shows the author totals of visits and
  clones, not who made them.
- **Lanes** are ordinary coding agent sessions, so they can use the internet or push code when a task calls for it.

**Only if you turn it on,** Parallel itself also connects to other places:

- Phone notifications go through the ntfy server you choose. They can include a lane's name and its task's short label.
- Lane notices to a Claude chat you name (`NOTIFY_CHAT`) go to Anthropic under your own account. They hold lane names,
  task codes, states, times and file paths, never what a lane wrote. See [docs/CHAT.md](docs/CHAT.md).
- GitHub issues as tasks: it reads issues in your repository and comments on them.
- Automatic downloads of updates (`AUTO_UPDATE="pull"`) ask GitHub for new versions.
- The merge queue can fetch from and push to your own repository's remote.
- Lanes on your other machines: it swaps task files, reports and status with them over SSH.
- The web page of your lanes is only for your own computer unless you open it to your network.

Reviews and plans start extra Claude Code sessions, which send to Anthropic in the same way. With Remote Control on, a
copy of each lane's conversation is also kept on Anthropic's servers, so your other devices can show it.

## Permissions: read this

By default each lane asks for permission as Claude Code normally does. The `waiting` state and `ON_CHANGE` tell you
which lane is asking.

You may set `CLAUDE_FLAGS="--dangerously-skip-permissions"` so lanes run unattended. That gives every agent full
command access inside its worktree and beyond. Do it only on a machine and in repositories where you accept that
risk, and give your task files hard limits, for example "never delete", "no network" or "stop and report on
anything unexpected". [docs/SUPERVISOR.md](docs/SUPERVISOR.md) describes the discipline that kept this safe in
practice.

Lanes are kept from opening the usual secret files (sign-ins, private keys) by accident, also with prompts off. A script
they run can still read them; [docs/GUARDRAILS.md](docs/GUARDRAILS.md#secret-files) has the list, the limits and the stronger
option, Claude Code's strict sandbox.

A safer way to run lanes with few prompts is Claude Code's auto mode (`CLAUDE_FLAGS="--permission-mode auto"`),
with your hard rules written as `permissions.deny` and `autoMode` rules in `LAUNCH_SETTINGS_EXTRA`.
[docs/GUARDRAILS.md](docs/GUARDRAILS.md) shows how, and how to move long grounding files into skills.

## How it compares

Running agents in parallel worktrees is a well-trodden idea, and Parallel borrows from the tools that made it popular:

- worktree-per-agent and tmux sessions, as in Claude Squad, workmux, dmux and cmux;
- per-agent status from Claude Code hooks, as in workmux's status plugin and Claude Code's own agent view;
- a single dashboard of all sessions, as in Conductor and other desktop session managers.

**What Parallel adds is the supervised relay.** It is a narrow, checked channel through which a supervisor drives
the lanes, so a long queue of work keeps moving without anyone at the keyboard. The method behind it (sprint files,
verified assumptions, halt-and-report, rulings) is written up in [docs/SUPERVISOR.md](docs/SUPERVISOR.md).

## Tests

```
bash tests/smoke.sh
```

This runs an end-to-end check against a stub `claude` in a throwaway HOME and tmux server. It covers six lanes:
launch, send, the rejections, exit-then-launch, the hooks, `ON_CHANGE`, the hold file, the wake on lane events
(with a stub `WAKE_CMD`), status, the walls and autostart (with stub `systemctl` and `launchctl`). Set `TMPDIR` to keep its files (and, when the path is short enough
for a socket, its tmux sockets) out of `/tmp`.

```
bash tests/install-smoke.sh
```

This runs the one-line installer the way `curl | sh` does (the system's `sh`, from stdin) against a local stand-in
for GitHub: the pinned release, the checksum refusal, another release, a `cc-parallel` it did not install, and
uninstall. It also drives `cc-parallel init` with typed answers and runs its demo against a stub `claude`. It checks
that `install.sh`'s pin matches `bin/cc-parallel` while their versions agree.

```
bash tests/delivery-smoke.sh
```

This stops the relay at the worst moments (between typing a line and filing it, before its Enter, while the shared queue
gives a task out) and checks that each note and launch arrives once. It also checks that nothing is typed into a lane that
shows a permission prompt. `bash tests/guard-smoke.sh` checks that every test script stops when it cannot make its scratch
directory, because one that went on would stop the default tmux server.

```
bash tests/events-smoke.sh
bash tests/review-restart-smoke.sh
```

These kill the relay, a wake run, a review's runner and the merge runner at chosen points. The first checks that each
lane's STOP, finish or ended turn is still reported once. The second checks that finished work still gets its review and
its landing, once each.

```
bash tests/files-smoke.sh
bash tests/remote-once-smoke.sh
bash tests/stale-smoke.sh
```

The first checks that cleanup, the merge queue and the reuse of a lane never remove or overwrite your work. The second
checks that a line for a lane on another machine arrives once when ssh's answer is lost. The third checks that a lane with
an old plugin or skill is named, and that nothing is said when there is nothing to say.

```
bash tests/review-merge-smoke.sh
```

This checks review and the merge queue with a stub reviewer: approve, land and release the gate; "changes" sent back
and reviewed again; a rebased landing; a rebase conflict and a failing `MERGE_TEST` that do not land; `MERGE_LAND=push`
to a bare remote; and `REVIEW_BY=lane` through the relay, with the author's `--after-done` launch held until the
verdict.

```
bash tests/slots-smoke.sh
```

This checks build slots: never more than `BUILD_SLOTS` at once, oldest first, a killed build frees its slot, the memory
check, one limit shared with a tool that uses `flock`, and the hook that refuses a heavy command outside a slot.

```
bash tests/handover-smoke.sh
```

This checks `HANDOVER=on`: a lane's own push fails while its fetch works; approved work is pushed; refused, untested and
unreviewed work is not, and joins the lane's next review; and a review with no verdict is tried once more.

```
bash tests/batch-smoke.sh
```

This checks batch landing: several branches tested once and landed together; a failing batch split until the branch that
breaks it is found and sent back while the others land; branches that conflict with each other; a machine hold and a
removal in the middle; one push per batch.

```
bash tests/claims-smoke.sh
```

This checks keeping lanes apart: two lanes' changelog entries and the version settled by the merge queue as each lands,
with no conflict; `tell` and `pause` notes on a new overlap and the rebase note when the other lane lands or runs
`done`; a launch held by another lane's claim until it runs `done`, and by an unlanded change; `claims let`; and
`CLAIMS_UNDECLARED=reject`.

```
bash tests/tasks-smoke.sh
```

This checks the shared task queue: priority, a task that waits for another to land (a squash, the merge queue) or for
another lane's files, lanes with their own work, paused, busy or left half way, a launch that goes back in line, a hold,
and an issue in the same line.

```
bash tests/agents-smoke.sh
```

This runs lanes on stub `codex` and `gemini` beside a stub `claude`: each agent's launch flags, state from Codex's
notify and from the pane, relays, `done` and `--after-done`, each agent's quit line, a Codex resume after a lost
window, `status` and `doctor`.

```
bash tests/secrets-smoke.sh
```

This checks the secret file rules in a launch's `--settings`: the default list, a private key with an unusual name, a
config with `permissions` of its own, `SECRET_FILES` and `SECRET_FILES_EXTRA`, and `doctor`'s warnings.

```
bash tests/bsd-smoke.sh
```

This runs the same test with BSD-style tools, as on macOS: GNU-only flags are refused and GNU-only tools are absent,
so a Linux-only habit fails before it reaches a Mac. CI runs the smoke test on Linux, on macOS and inside WSL on
Windows.

```
bash tests/remote-smoke.sh
```

This checks lanes on another machine with a stand-in `ssh`: the "host" runs each command here, as another home with
its own tmux server. It covers the launch there, the hooks' state, a relay line, STOP files, reports coming back,
`done` and a follow-on, the host's hold file, a host that goes away and comes back, and restore after both reboot.

```
bash tests/real-claude.sh
```

This one runs the real `claude`, and is the only test that does. It checks what Parallel relies on Claude Code itself
for: which files and commands a review, planner or closing round's permission rules let through, the hooks, `done`,
resuming a session, the spend cap's block, a wake round, and the name tmux gives its pane. It needs a signed-in
`claude` and spends tokens, so it is not in CI; run it before a release ([docs/RELEASING.md](docs/RELEASING.md)).

## Licence

MIT. See [LICENSE](LICENSE).
