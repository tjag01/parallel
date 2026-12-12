# Fewer prompts, leaner lanes: auto mode and skills

Two ways to make lanes need you less often, without any new code in cc-parallel. Both are set through things Parallel
already passes to every launch: `CLAUDE_FLAGS` and `LAUNCH_SETTINGS_EXTRA` (members added to each lane's
`--settings`). Checked against the Claude Code docs on 12 Dec 2026:
[auto mode config](https://code.claude.com/docs/en/auto-mode-config),
[permission modes](https://code.claude.com/docs/en/permission-modes), [skills](https://code.claude.com/docs/en/skills).

## 1. Auto mode instead of yes/no prompts

People stop reading approval prompts after the twentieth one. Auto mode replaces routine prompts with a classifier
that still blocks what is irreversible, destructive, or aimed outside your environment (force push,
`git reset --hard`, `curl | bash`, production deploys, mass deletes, merging unapproved PRs, and more by default).
It is a safer middle ground than `--dangerously-skip-permissions`.

Start every lane in it:

```bash
CLAUDE_FLAGS="--permission-mode auto"
```

Auto mode needs a supported model (any current Opus or Fable model is). Claude Code v2.1.283 and later starts
interactive sessions in auto mode by default; setting the flag makes it explicit, and a `claude -p` round (the wake)
needs it said, since `-p` starts in manual mode.

### Write your hard rules as guardrails

Rules a lane must keep whatever its task says belong in settings, not only in the kickoff text, because a sentence in
the conversation can be lost to compaction and a settings rule cannot. Three firmness levels:

| How firm | Where | What it does |
| --- | --- | --- |
| Never, whoever asks | `permissions.deny` | Blocked before the classifier is asked. Matches the start of a command only. |
| Never, unless a person names it | `autoMode.soft_deny` | Prose rule for the classifier; an explicit, specific request clears it. |
| Never, even if asked | `autoMode.hard_deny` | Prose rule for the classifier; no request clears it. |
| Ask a person first | `permissions.ask` | Always prompts, even in auto mode. |

`autoMode` is read from the `--settings` flag (which is how cc-parallel passes the hooks) and from
`~/.claude/settings.json`, never from a repo's own `.claude/settings.json`. Keep `"$defaults"` in every list you set,
or the built-in rules are lost. An example config line, in the style of the hard rules this project runs under:

```bash
LAUNCH_SETTINGS_EXTRA='"permissions":{"deny":["Bash(tmux send-keys *)","Bash(cc-parallel wall*)","Bash(git tag *)","Bash(gh release *)"]},"autoMode":{"environment":["$defaults","Source control: github.com/<you> and its repos"],"hard_deny":["$defaults","Never print or copy ~/.config/cc-parallel/ntfy.env, ~/.config/ntfy-local/ or any token","Never type into another lane'"'"'s tmux window"],"soft_deny":["$defaults","Never edit the live cc-parallel checkout in place","Never start a build or restart while line 1 of the machine hold file says HOLD"]}'
```

Run `cc-parallel doctor` afterwards: it checks that the hooks' `--settings` is valid JSON. In a lane,
`claude auto-mode config` prints the rules in force, and `/permissions` shows what was recently blocked.

### What still stops a lane

- A classifier block three times in a row, or twenty in a session, pauses auto mode and the lane prompts again. The
  relay sees that as `waiting`, as today.
- A STOP is still a STOP. Auto mode removes approval prompts, not the halt-and-report discipline in
  [SUPERVISOR.md](SUPERVISOR.md); the STOP file and the wake work as before.
- Prompts the classifier cannot clear (a `permissions.ask` rule, a block the lane cannot route around) still need you.
  `cc-parallel status` and the wall show the lane as `waiting`.

## 2. Skills instead of long grounding prompts

A long grounding file read at the start of every sprint costs its full length in every lane, every time, and is
still in context hours later when it no longer matters. A skill costs only its one-line description until a lane
needs it; then its `SKILL.md` loads.

- Put a skill in the lanes' repo at `.claude/skills/<name>/SKILL.md` (every worktree has it, since each lane is a
  worktree of one repo), or in `~/.claude/skills/<name>/SKILL.md` on the laptop for all sessions there.
- The `description` decides when a lane loads it: say when, not what ("Use when touching the gateway's sign-in
  flow"). Keep `SKILL.md` under about 500 lines and move reference tables into files beside it, linked from it.
- `disable-model-invocation: true` keeps a skill out of the lane's context until a sprint file names it
  (`/skill-name`). Use that for procedures a lane must run only when told to.

What to move into skills, and what to keep in the sprint file:

| Kind of grounding | Where |
| --- | --- |
| How to build, test, land, record a landing, debug a subsystem | A skill per procedure |
| Facts about one subsystem a lane may or may not touch | A skill, or a reference file inside one |
| This sprint's goal, scope, register of decisions, STOP conditions | The sprint file, as today |
| Rules that must hold whatever the task says | Settings (section 1), plus the kickoff template |

A sprint file then shrinks to its own goal and the names of the skills it expects, and the relay's
`Read … whole (sha256 …)` stays the one thing every lane reads in full.

Parallel itself does not write or edit any project's grounding files. Moving a project's orchestrator prompt into
skills is that project's decision, made where that prompt is owned.
