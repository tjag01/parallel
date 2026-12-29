#!/usr/bin/env bash
# tests/agents-smoke.sh: lanes that run other coding agents (docs/AGENTS.md), with stub `codex` and `gemini` beside a
# stub `claude`, in a throwaway HOME and tmux server. Needs tmux and git. Run from the repo root: bash tests/agents-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-agents.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp   # a socket path is capped at ~100 bytes
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpa.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR CODEX_HOME="$WORK/home/.codex"
export XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin" "$WORK/stub"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-40}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { tmux kill-server 2>/dev/null; for s in "$TMUX_TMPDIR"/tmux-*/*; do tmux -S "$s" kill-server 2>/dev/null; done; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
ST="$XDG_STATE_HOME/cc-parallel/status"; LOG="$XDG_STATE_HOME/cc-parallel/relay/log/relay.log"
first() { local s=""; read -r s _ <"$1" 2>/dev/null; printf '%s' "$s"; }

# One stub for every agent, run under a copy of bash named after the agent, so tmux names the pane as it would the
# real one. Each records its arguments, then works on the kickoff and on every line it is sent: a few seconds of
# changing output (the pane reads as working), then still (idle). Codex's stub also runs the notify program it was
# given with -c, with the event's JSON as its last argument, as Codex does on agent-turn-complete, and keeps a rollout
# file for its thread. "done CODE" runs cc-parallel done; the agent's quit line ends it.
cat >"$WORK/stub/agent.sh" <<'EOF'
name="$1"; shift
printf '%s\n' "$@" >"$HOME/$name-args-$CC_PARALLEL_LANE"
quit=/exit; [ "$name" = gemini ] && quit=/quit
notify=""; thread=""
if [ "$name" = codex ]; then
  for a in "$@"; do case "$a" in notify=*) notify="$a" ;; esac; done
  thread="th-$CC_PARALLEL_LANE-$$"; [ "${1:-}" = resume ] && thread="${*: -1}"
  mkdir -p "$CODEX_HOME/sessions/2026/12/15"; : >"$CODEX_HOME/sessions/2026/12/15/rollout-2026-12-15T00-00-00-$thread.jsonl"
fi
turn() {
  for i in 1 2 3 4 5 6; do echo "$name thinking $i $RANDOM"; sleep 0.4; done
  echo "$name ready"
  if [ -n "$notify" ]; then
    local bin; bin="$(printf '%s' "$notify" | sed 's/^notify=\["\([^"]*\)".*/\1/')"
    "$bin" hook idle --argv "{\"type\":\"agent-turn-complete\",\"thread-id\":\"$thread\",\"turn-id\":\"1\"}" </dev/null
  fi
}
for _ in $(seq 1 40); do echo; done
[ "${1:-}" = resume ] || turn
while IFS= read -r line; do
  printf '%s\n' "$line" >>"$HOME/$name-input-$CC_PARALLEL_LANE"
  [ "$line" = "$quit" ] && exit 0
  case "$line" in "done "*) "$CC_PARALLEL_BIN" done "${line#done }" ;; esac
  turn
done
EOF
for a in claude codex gemini; do
  cp "$(command -v bash)" "$WORK/stub/$a"
  printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$WORK/stub/$a" "$WORK/stub/agent.sh" "$a" >"$WORK/bin/$a"
  chmod +x "$WORK/bin/$a"
done
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
"$CCP" init --repo "$R" --names "A B C" >/dev/null
cat >>"$XDG_CONFIG_HOME/cc-parallel/config" <<EOF
POLL=1
AGENT_IDLE_SECS=3
CLAUDE_BIN="$WORK/bin/claude"
CODEX_BIN="$WORK/bin/codex"
GEMINI_BIN="$WORK/bin/gemini"
AGENT_B="codex"
AGENT_C="gemini"
MODELS_codex="default gpt-x"
EOF
"$CCP" up >/dev/null
check "up starts the relay" wait_for "[ -f '$XDG_STATE_HOME/cc-parallel/relay/log/heartbeat' ]"

# Claude Code is still the default, launched as before.
printf '# T0 · claude task\n' >"$HOME/Downloads/t0.md"
"$CCP" queue A t0.md >/dev/null
check "lane A (no AGENT_A) still launches Claude Code with its hooks" wait_for "grep -q '\"Stop\"' '$HOME/claude-args-A' 2>/dev/null"
check "... with DEFAULT_MODEL" grep -qx opus "$HOME/claude-args-A"
check "... and writes no agent marker" test ! -e "$ST/A.agent"

# Codex.
printf '# T1 · codex task\nDo it.\n' >"$HOME/Downloads/t1.md"
"$CCP" queue B t1.md >/dev/null
check "lane B launches Codex CLI with the kickoff" wait_for "grep -q 'T1 · lane B' '$HOME/codex-args-B' 2>/dev/null"
check "... with no --model for the model 'default'" bash -c "! grep -qx -- --model '$HOME/codex-args-B'"
check "... and cc-parallel as its notify program" grep -q "^notify=\[\"$CCP\",\"hook\",\"idle\",\"--argv\"\]$" "$HOME/codex-args-B"
check "the status line names the agent when the model is its default" grep -qx 'Codex CLI · T1 codex task' "$ST/B.label"
check "the relay reads lane B's pane: working while it changes" wait_for "[ \"\$(first '$ST/B')\" = working ]" 40
check "Codex's notify marks it idle at the end of a turn" wait_for "grep -q '^idle .* notify$' '$ST/B'" 40
check "... and records its thread id and rollout for restore" wait_for "grep -q '^th-B-' '$ST/B.session' && grep -q 'rollout-.*th-B-' '$ST/B.session'"
check "the relay logs Codex's state changes as it does Claude's" wait_for "grep -q 'STATE B working -> idle' '$LOG'"

printf 'A ruling.\n' >"$HOME/Downloads/r1.md"
"$CCP" send B r1.md >/dev/null
check "send types the checked line into the Codex session" wait_for "grep -q 'Read $HOME/Downloads/r1.md whole' '$HOME/codex-input-B' 2>/dev/null"

printf '# T2 · next\n' >"$HOME/Downloads/t2.md"
check "queue refuses a model not in MODELS_codex for a Codex lane" bash -c "'$CCP' queue B t2.md opus task 2>&1 | grep -q 'opus (named) is not one of MODELS_codex: default gpt-x'"
printf 't2.md opus task %s\n' "$(sha256sum "$HOME/Downloads/t2.md" 2>/dev/null | cut -c1-8 || shasum -a 256 "$HOME/Downloads/t2.md" | cut -c1-8)" >"$XDG_STATE_HOME/cc-parallel/relay/inbox/B-20260101T000000-launch.txt"
check "... and so does the relay, for an inbox line written by hand" wait_for "grep -q 'REJECT B-20260101T000000-launch.txt: model must be auto or one of: default gpt-x' '$LOG'"
"$CCP" queue B t2.md gpt-x task --after-done >/dev/null
sleep 3
check "--after-done waits while the Codex lane has not run done" bash -c "! grep -q 'T2 · lane B' '$HOME/codex-args-B'"
tmux send-keys -t "parallel:$(tmux list-windows -t parallel -F '#{window_index} #{window_name}' | awk '$2 == "B" {print $1}')" -l "done T1"
tmux send-keys -t "parallel:$(tmux list-windows -t parallel -F '#{window_index} #{window_name}' | awk '$2 == "B" {print $1}')" Enter
check "the Codex agent's cc-parallel done lets the follow-on start" wait_for "grep -q 'T2 · lane B' '$HOME/codex-args-B' 2>/dev/null" 80
check "... after /exit ended the old session" grep -qx /exit "$HOME/codex-input-B"
check "... with the model named" bash -c "grep -qx -- --model '$HOME/codex-args-B' && grep -qx gpt-x '$HOME/codex-args-B'"

# Gemini: no hooks, no notify. Its state comes from its pane alone.
printf '# T3 · gemini task\n' >"$HOME/Downloads/t3.md"
"$CCP" queue C t3.md >/dev/null
check "lane C launches Gemini CLI with --prompt-interactive" wait_for "grep -qx -- --prompt-interactive '$HOME/gemini-args-C' 2>/dev/null"
check "... and the kickoff" grep -q 'T3 · lane C' "$HOME/gemini-args-C"
check "lane C reads as working from its pane" wait_for "[ \"\$(first '$ST/C')\" = working ]" 40
check "... then idle once the pane has been still for AGENT_IDLE_SECS" wait_for "grep -q '^idle .* pane$' '$ST/C'" 60
printf '# T4 · gemini again\n' >"$HOME/Downloads/t4.md"
"$CCP" queue C t4.md default task --exit >/dev/null
check "--exit types Gemini's own quit line, /quit, then launches" wait_for "grep -q 'T4 · lane C' '$HOME/gemini-args-C' 2>/dev/null" 80
check "... and the quit line reached the session" grep -qx /quit "$HOME/gemini-input-C"
check "the relay never typed /exit into Gemini" bash -c "! grep -qx /exit '$HOME/gemini-input-C'"
wait_for "[ \"\$(first '$ST/C')\" = idle ]" 60
CW="parallel:$(tmux list-windows -t parallel -F '#{window_index} #{window_name}' | awk '$2 == "C" {print $1}')"
tmux send-keys -t "$CW" -l /quit; tmux send-keys -t "$CW" Enter
check "an agent that leaves its pane reads as ended" wait_for "grep -q '^ended .* pane$' '$ST/C'" 40

# status, doctor, plan check.
check "status names each lane's agent" bash -c "'$CCP' status | grep -q 'agents: Claude Code, except B codex, C gemini'"
"$CCP" doctor >"$WORK/doctor.out" 2>&1
check "doctor checks Codex CLI's command" grep -q "Codex CLI at $WORK/bin/codex" "$WORK/doctor.out"
check "doctor checks Gemini CLI's command" grep -q "Gemini CLI at $WORK/bin/gemini" "$WORK/doctor.out"
check "doctor never warns that a non-Claude lane lacks Claude's hooks" bash -c "! grep -q 'lane [BC] runs Claude Code' '$WORK/doctor.out'"

# Restore after a lost window: Codex resumes its thread; Gemini (no resume) comes back at a shell, saying why.
tmux kill-window -t "parallel:$(tmux list-windows -t parallel -F '#{window_index} #{window_name}' | awk '$2 == "B" {print $1}')"
tmux kill-window -t "$CW"
"$CCP" up >"$WORK/up.out" 2>&1
check "up resumes lane B's Codex thread" wait_for "[ \"\$(head -n 1 '$HOME/codex-args-B')\" = resume ] && grep -q '^th-B-' '$HOME/codex-args-B'" 40
check "... with the model it was launched with" bash -c "grep -qx gpt-x '$HOME/codex-args-B'"
check "up leaves lane C at a shell: Gemini has no resume in cc-parallel" grep -q "window C (at a shell: .*Gemini CLI has no session resume" "$WORK/up.out"

# A lane's agent with no adapter is refused with a pointer, not run.
printf 'AGENT_A="nosuch"\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
check "launch refuses an agent with no adapter" bash -c "'$CCP' launch A t0.md 2>&1 | grep -q \"agent 'nosuch' has no adapter\""

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
