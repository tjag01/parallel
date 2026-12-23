# Fewer prompts, leaner lanes: auto mode and skills

Two ways to make lanes need you less often, and the [secret file rules](#secret-files) every lane gets. The two are set through things Parallel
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

## Secret files

Every Claude Code lane, and every headless round Parallel starts (reviews, plan rounds), gets `permissions.deny` rules
for the usual secret files. They are on by default and need no setup:

- Parallel's own dash and ntfy tokens, the ntfy client's config;
- sign-ins: GitHub CLI, git, netrc, Claude Code, Codex, Gemini, AWS, Azure, Google Cloud, Kubernetes, Docker, npm, PyPI, cargo;
- private SSH keys: on this machine every file in `~/.ssh`, whatever its name, but `config`, `known_hosts`,
  `authorized_keys`, `allowed_signers` and `*.pub`. A [lane on another machine](REMOTE.md) gets the usual key names and `*.pem` only;
- GnuPG, `pass`, the desktop's saved passwords (GNOME, KDE, macOS), and the Android debugging key.

```bash
SECRET_FILES_EXTRA="~/.config/my-app/token ~/keys/**"   # add your own
SECRET_FILES="~/.ssh/id_* ~/.aws/**"                    # or replace the whole list; SECRET_FILES="" turns the rules off
```

Paths are separated by spaces, `~/` is the home directory, `*` and `**` work as in `.gitignore`, and `?` stands for a
space in a name. The rules are merged into any `permissions` you set in `LAUNCH_SETTINGS_EXTRA`, and a rule you already have there is not
repeated. A lane gets a change at its next launch. `cc-parallel doctor` warns when there are no rules, when some do not
reach the lanes, when a running lane started without them, and when a lane runs another agent (the rules are Claude
Code's; Codex and Gemini lanes do not have them).

A lane that must read or change one of these files cannot: say so in the task, or replace the list. Programs are not
affected, so `git push`, `gh`, `aws` and `docker` go on using their own sign-ins.

### What this does not stop

**It prevents accidents. It is not a security boundary.** Tried with made-up files on Claude Code 2.1.357, also with
permission prompts off:

| A lane tries to open a listed file with | Rules (the default) | Rules and the strict sandbox |
| --- | --- | --- |
| the Read tool | blocked | blocked |
| `cat`, `head` | blocked | blocked |
| a script (`python3 -c "open(...)"`) | **reads it** | blocked |

A search that does not name the file (`grep -r` from a folder above it) and environment variables are not covered by the
rules either.

### The strict sandbox: stronger, with a cost

Claude Code can also run every shell command in an [operating-system sandbox](https://code.claude.com/docs/en/sandboxing),
where the same rules hold for scripts too:

```bash
LAUNCH_SETTINGS_EXTRA='"sandbox":{"enabled":true,"allowUnsandboxedCommands":false,"failIfUnavailable":true}'
```

`allowUnsandboxedCommands: false` is what makes it strict: without it, a lane with prompts off can simply run the
command again outside the sandbox. Linux and WSL2 need `bubblewrap` and `socat`. Parallel leaves it off, because much
ordinary lane work fails in it or needs exceptions:

- Docker and Podman, virtual machines, Android builds and phone tests, local test servers;
- git over SSH: the sandbox hides `~/.ssh`, and making the key readable again gives up the protection;
- writes outside the worktree: build caches, reports in `PROMPT_DIR`, Parallel's own state (`cc-parallel done`). Each
  folder has to be allowed (`sandbox.filesystem.allowWrite`);
- `excludedCommands` runs a command outside the sandbox with no protection at all, and does not match every way of writing it, such
  as one chained after `cd`.

It suits lanes that only edit and test code inside their worktree; try it on one before relying on it. Claude Code's
documentation says even this is not a full security boundary. For work you do not trust, use a container or a
virtual machine that never held the secrets.

## 2. Skills instead of long grounding prompts

A long grounding file read at the start of every sprint costs its full length in every lane, every time, and is
still in context hours later when it no longer matters. A skill costs only its one-line description until a lane
needs it; then its `SKILL.md` loads.

- Put a skill in the lanes' repo at `.claude/skills/<name>/SKILL.md` (every worktree has it, since each lane is a
  worktree of one repo), or in `~/.claude/skills/<name>/SKILL.md` on the laptop for all sessions there.
- The `description` decides when a lane loads it: say when, not what ("Use when touching the API's sign-in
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
