#!/usr/bin/env bash
# tests/auto-model-smoke.sh: MODEL_AUTO reads a task (length, files named, words) and picks light, medium or heavy;
# sprints.log's record for that kind moves the pick up from a model that keeps missing, or down to a cheaper one that
# keeps landing; MODEL_FLOOR still holds (auto never picks below it, even with refuse); a tag mapped to auto; named
# models and mapped tags still win; queue defaults to auto; doctor and launch say what was picked.
# Needs git. Run from the repo root: bash tests/auto-model-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-am.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
[ -n "${KEEP:-}" ] && trap "echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"$HOME/claude-args"\n' >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
export PATH="$WORK/bin:$PATH"
R="$WORK/repo"; git init -q -b main "$R"; printf 'x\n' >"$R/f"; G -C "$R" add -A && G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 2 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"; P="$WORK/prompts"; S="$WORK/state"; mkdir -p "$P" "$S/status"
printf 'STATE_DIR=%q\nPROMPT_DIR=%q\nSESSION=no-such-session\nCLAUDE_BIN=%q\nMODELS="opus sonnet fable"\nMODEL_AUTO=on\n' \
  "$S" "$P" "$WORK/bin/claude" >>"$C"
m() { "$CCP" model "$@" 2>&1; }

printf '# T1 · fix a typo\nFix the typo in README.md.\n' >"$P/t1.md"
{ printf '# T2 · the relay loop\nRefactor the relay loop and prove its invariant holds.\nIt touches src/a.rs, src/b.rs, src/c.rs, lib/d.ts, e/f.py and g/h.go.\n'; } >"$P/t2.md"
{ printf '# T3 · a status flag\n'; for _ in $(seq 1 12); do printf 'Add a quiet flag to the status command, so it prints one line per lane.\n'; done; } >"$P/t3.md"
printf '# T4 · the docs\n**Tags:** docs\nRefactor the proofs chapter.\n' >"$P/t4.md"
printf '# T5 · big\n' >"$P/t5.md"; for _ in $(seq 1 90); do printf 'one two three four five six seven eight nine ten\n'; done >>"$P/t5.md"

check "auto: a short typo fix naming one file reads light, the weakest model" bash -c "m(){ \"$CCP\" model \"\$@\"; }; m t1.md | head -1 | grep -qx 'sonnet (auto light: typo, 11 words, 1 file) · tags: none · counted under: auto.light'"
check "auto: refactor + proof + many files reads heavy, the strongest model" bash -c "'$CCP' model t2.md | head -1 | grep -q '^fable (auto heavy: refactor, prove, invariant, .*6 files) · tags: none · counted under: auto.heavy$'"
check "auto: a plain task reads medium, DEFAULT_MODEL" bash -c "'$CCP' model t3.md | head -1 | grep -q '^opus (auto medium: .* words) · tags: none · counted under: auto.medium$'"
check "auto: a long task reads heavier" bash -c "'$CCP' model t5.md | head -1 | grep -q '^fable (auto heavy: 904 words)'"
check "auto: model explains the reading and the record" bash -c "m=\$('$CCP' model t2.md); grep -q '^  read: .* -> score [0-9]*: heavy -> fable$' <<<\"\$m\" && grep -q '^  record (auto.heavy, last 30 days): none yet -> keeps fable$' <<<\"\$m\""
check "auto: an unmapped tag is read too, counted under the tag" bash -c "'$CCP' model t4.md | head -1 | grep -q '^fable (auto heavy: refactor, proof, docs.*) · tags: docs · counted under: docs$'"
check "auto: a named model still wins" bash -c "'$CCP' model t2.md sonnet | grep -qx 'sonnet (named) · tags: none · counted under: -'"
printf 'MODEL_TAGS="docs=sonnet"\n' >>"$C"
check "auto: a mapped tag still wins" bash -c "'$CCP' model t4.md | grep -qx 'sonnet (tag docs) · tags: docs · counted under: docs'"
printf 'MODEL_TAGS="docs=auto"\nMODEL_AUTO=off\n' >>"$C"
check "auto: a tag mapped to auto is read even with MODEL_AUTO off" bash -c "'$CCP' model t4.md | head -1 | grep -q '^fable (tag docs; auto heavy: .*) · tags: docs · counted under: docs$'"
check "auto: with MODEL_AUTO off an untagged task runs DEFAULT_MODEL" bash -c "'$CCP' model t2.md | grep -qx 'opus (DEFAULT_MODEL) · tags: none · counted under: -'"
printf 'MODEL_TAGS=""\nMODEL_AUTO=on\n' >>"$C"

# The record: sonnet keeps missing light tasks; opus keeps landing heavy ones that fable missed.
now=$(date +%s); L="$S/status/sprints.log"
{ for o in "done" "stop" "stop"; do echo "$now A X sonnet task $o $((now - 100)) 1 1 1 1 auto.light"; done
  for o in "done" "done" "done"; do echo "$now A X opus task $o $((now - 100)) 1 1 1 1 auto.heavy"; done
  for o in "done" "stop" "stop"; do echo "$now A X fable task $o $((now - 100)) 1 1 1 1 auto.heavy"; done
  for o in "done" "done" "done"; do echo "$((now - 40 * 86400)) A X sonnet task $o $((now - 100)) 1 1 1 1 auto.medium"; done; } >"$L"
check "learn: a kind's model that keeps missing steps up" bash -c "'$CCP' model t1.md | head -1 | grep -q '^opus (auto light: .*; sonnet landed 1/3 of auto.light, up to opus) '"
check "learn: a cheaper model that keeps landing a kind steps down" bash -c "'$CCP' model t2.md | head -1 | grep -q '^opus (auto heavy: .*; opus landed 3/3 of auto.heavy, down from fable) '"
check "learn: the record is shown, sorted" bash -c "'$CCP' model t2.md | grep -qx '  record (auto.heavy, last 30 days): fable 1/3 done, opus 3/3 done -> down to opus'"
check "learn: records older than METRICS_DAYS are left out" bash -c "'$CCP' model t3.md | grep -qx '  record (auto.medium, last 30 days): none yet -> keeps opus'"
printf 'MODEL_AUTO_LEARN=up\n' >>"$C"
check "learn: up only never steps down" bash -c "'$CCP' model t2.md | head -1 | grep -q '^fable (auto heavy'"
printf 'MODEL_AUTO_LEARN=off\n' >>"$C"
check "learn: off keeps the reading's model" bash -c "'$CCP' model t1.md | head -1 | grep -q '^sonnet (auto light'"
printf 'MODEL_AUTO_LEARN=on\n' >>"$C"

# The floor: auto never picks below it, raise or refuse.
printf 'MODEL_FLOOR=opus\nMODEL_FLOOR_ACTION=refuse\n' >>"$C"
check "floor: a light task runs the floor, not refused" bash -c "'$CCP' model t1.md | head -1 | grep -q '^opus (auto light: .*; sonnet raised to MODEL_FLOOR) '"
check "floor: a named model below it is still refused" bash -c "! '$CCP' model t1.md sonnet >/dev/null"
"$CCP" doctor >"$WORK/doctor.out" 2>&1
check "doctor: names each kind's model under the floor" grep -q '^ok    MODEL_AUTO on: light=opus (from sonnet, MODEL_FLOOR) medium=opus heavy=fable; learns from sprints.log: on' "$WORK/doctor.out"

# launch and queue
"$CCP" launch A t2.md >"$WORK/launch.out" 2>&1
check "launch: runs the auto pick and says why" bash -c "grep -A1 -x -- --model '$HOME/claude-args' | grep -qx opus && grep -q 'T2 · opus (auto heavy: ' '$WORK/launch.out'"
check "launch: the task is counted under auto.heavy" grep -q ' T2 opus task auto.heavy$' "$S/status/A.sprint"
"$CCP" queue B t1.md >/dev/null 2>&1
check "queue: with MODEL_AUTO on, the default model is auto" bash -c "cat '$S'/relay/inbox/B-*-launch.txt | grep -q '^t1.md auto task '"

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
