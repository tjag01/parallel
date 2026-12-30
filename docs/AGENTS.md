# Other coding agents as lanes

A lane runs Claude Code unless you say otherwise. Since 0.2.29, a lane can run another coding agent instead:
OpenAI's Codex CLI and Google's Gemini CLI are built in, and you can add any other terminal agent in your config.
Worktrees, tmux, the inbox, the queue, holds, `done`, plans and the wall work the same for every agent. What differs
per agent is small, and lives in an **adapter**.

```bash
# ~/.config/cc-parallel/config
LANES="A B C D"
AGENT_C="codex"          # lane C runs Codex CLI
AGENT_D="gemini"         # lane D runs Gemini CLI
# AGENT="codex"          # or make every lane Codex (the default is claude)
```

Restart the relay window after changing this (`tmux kill-window -t "=<session>:relay"`, then `cc-parallel up`).

## What an adapter answers

| Question | Claude Code (`claude`) | Codex CLI (`codex`) | Gemini CLI (`gemini`) |
|---|---|---|---|
| Launch with the kickoff | `claude --model M --settings <hooks> "<kickoff>"` | `codex [--model M] -c notify=[…] "<kickoff>"` | `gemini [-m M] -i "<kickoff>"` |
| Is it running in the pane? | `CC_PROCS` (`claude`, versioned binary) | `AGENT_PROCS_codex` (`codex codex-*`) | `AGENT_PROCS_gemini` (`gemini node`) |
| State (working, idle…) | its hooks (`hooks`) | the pane, plus Codex's `notify` for idle (`pane`) | the pane (`pane`) |
| Quit line the relay types | `/exit` | `/exit` | `/quit` |
| Resume after a reboot (`up`, `restore`) | `claude --resume <id>` | `codex resume <thread id>` | no |
| Models a launch may name | `MODELS` | `MODELS_codex` (`default`) | `MODELS_gemini` (`default`) |
| Token metrics in `status` | yes | no | no |
| Exit dialogs the relay answers | background-work and feedback-draft prompts | none | none |

The model `default` means "pass no model flag": the agent uses its own default. To let a launch name others, list
them, e.g. `MODELS_codex="default gpt-5.5-codex"` and `DEFAULT_MODEL_codex="gpt-5.5-codex"`.
`CODEX_BIN`/`CODEX_FLAGS` and `GEMINI_BIN`/`GEMINI_FLAGS` work like `CLAUDE_BIN`/`CLAUDE_FLAGS`.

### State from the pane

An agent without hooks Parallel can install per launch gets its state from its pane. Every relay poll captures the
lane's screen: when it changed, the lane is `working`; when it has not changed for `AGENT_IDLE_SECS` (45 s by
default), `idle`; when the agent is no longer in front, `ended`. Codex's `notify` program (run on
`agent-turn-complete`) marks the lane idle the moment a turn ends and records its thread id for `restore`. These
states drive the status line, `ON_CHANGE`, the wake and plans exactly as hook states do. The `waiting` state (a
permission prompt) is reported only by agents with hooks; a pane-watched agent asking for permission reads as idle.

Codex lanes override `notify` from your `~/.codex/config.toml` for that session only.

## Adding your own agent

An adapter is a few variables and one or two bash functions. Put them in your config (it is plain bash). For an agent
called `myagent`:

```bash
AGENT_D="myagent"
AGENT_NAME_myagent="My Agent"          # how messages and logs name it (default: myagent)
AGENT_PROCS_myagent="myagent"          # pane commands (globs) that mean it is running (default: myagent)
AGENT_STATE_myagent="pane"             # pane (the relay reads its screen) or hooks (it runs `cc-parallel hook STATE`)
AGENT_EXIT_myagent="/exit"             # the line the relay types to end it before a queued launch (default: /exit)
AGENT_BIN_myagent="myagent"            # what `doctor` looks for on PATH (default: the agent's name)
MODELS_myagent="default"               # models a launch may name; default passes none
agent_myagent_launch() {               # $1 model, $2 kickoff text; runs in the lane's directory. Must exec.
  local m=(); [ "$1" = default ] || m=(--model "$1")
  exec myagent "${m[@]}" "$2"
}
# agent_myagent_resume() { ... }       # $1 session id, $2 model: define it only if the agent can resume a session
```

The launch gets `CC_PARALLEL_LANE`, `CC_PARALLEL_STATUS`, `CC_PARALLEL_BIN` and `CC_PARALLEL_AGENT` in its
environment. An agent with hooks reports state by running `"$CC_PARALLEL_BIN" hook working|waiting|idle|ended`
(session JSON on stdin is optional), or `hook idle --argv '<json>'` from a notify-style callback.

The kickoff tells every agent to run `cc-parallel done CODE` as its last action; any agent that can run a shell
command can do it.

## What stays Claude Code

Supervisor rounds that Parallel runs itself, `plan new`, `plan close` and the examples in `docs/SUPERVISOR.md`, still
use `claude -p`. Remote Control (`REMOTE_CONTROL`) and `LAUNCH_SETTINGS_EXTRA` apply to Claude Code lanes only,
and so do the [secret file rules](GUARDRAILS.md#secret-files): `doctor` names the lanes without them.
The note on [old plugins and skills](PLUGINS.md) is for Claude Code lanes too.
Models by tag (`MODEL_TAGS`) and `MODEL_FLOOR` pick among Claude models: on another agent's lane a launch's `auto`
is that agent's `DEFAULT_MODEL_<agent>`, and the floor does not apply. Spend caps count tokens from Claude Code
transcripts, so they never cap another agent's lane.
