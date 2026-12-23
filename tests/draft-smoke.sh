#!/usr/bin/env bash
# tests/draft-smoke.sh: TASK_DRAFT. When the shared queue runs low, the relay starts a headless round that drafts the next
# tasks from TASK_DRAFT_FROM. It reads the newest base, not an old checkout; drafts wait for a yes (you) or join the queue
# (auto); a bad draft is refused and kept; turned-down ones are named to the next round; no round while drafts wait, too
# soon, under a hold, after three failures, or when nothing was left and nothing new is written.
# Needs tmux and git. Run from the repo root: bash tests/draft-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(cd -P -- "$(mktemp -d "${TMPDIR:-/tmp}/ccp-dr.XXXXXX")" && pwd)"
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpdr.XXXX")"
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin" "$WORK/stub"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-120}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

# A stub claude. In a lane it waits for /exit; headless (-p) it is the drafting round: it keeps its prompt, arguments and
# what it saw, then runs $WORK/round.sh with the round's directory and the names it was given.
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<STUB
if [ "\$1" = -p ]; then
  cat >"$WORK/prompt"; printf '%s\n' "\$@" >"$WORK/args"; pwd >"$WORK/cwd"; cat docs/ROADMAP.md >"$WORK/saw"; echo round >>"$WORK/rounds"
  dir="\$(sed -n 's/^Write each task to a file of its own in \(.*\), named, in this order, .*/\1/p' "$WORK/prompt")"
  names="\$(sed -n 's/^Write each task to a file of its own in .*, named, in this order, //p' "$WORK/prompt" | tr -d ',')"
  . "$WORK/round.sh"; exit
fi
printf '%s\n' "\$@" >>"\$HOME/claude-args-\$CC_PARALLEL_LANE"
while IFS= read -r line; do [ "\$line" = /exit ] && exit 0; done
STUB
export PATH="$WORK/bin:$PATH"
cat >"$WORK/two.sh" <<'R'
set -- $names
printf '# %s · first\n**Files:** src/a/*\n**Priority:** normal\n' "${1%.md}" >"$dir/$1"
printf '# %s · second\n**Files:** src/b/*\n**After:** %s\n' "${2%.md}" "${1%.md}" >"$dir/$2"
R
cp "$WORK/two.sh" "$WORK/round.sh"

R="$WORK/repo"; git init -q -b main "$R"; mkdir -p "$R/docs"; echo "old plan" >"$R/docs/ROADMAP.md"
G -C "$R" add -A && G -C "$R" commit -q -m init
git clone -q --bare "$R" "$WORK/origin.git"; git -C "$R" remote add origin "$WORK/origin.git"; git -C "$R" fetch -q; git -C "$R" remote set-head origin main
git clone -q "$WORK/origin.git" "$WORK/other"; echo "new plan" >"$WORK/other/docs/ROADMAP.md"; G -C "$WORK/other" commit -qam new; git -C "$WORK/other" push -q origin main
"$CCP" init --repo "$R" --lanes 2 >/dev/null   # lanes A B; only B takes shared tasks
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'POLL=1\nCLAUDE_BIN=%q\nWAKE_CMD=true\nWAKE_BATCH_SLEEP=1\nTASK_LANES=B\n' "$WORK/bin/claude" >>"$C"
S="$XDG_STATE_HOME/cc-parallel"; D="$S/tasks/draft"; LOG="$S/relay/log/relay.log"; P="$HOME/Downloads"
rounds() { [ "$(grep -c '' "$WORK/rounds" 2>/dev/null || true)" = "$1" ]; }
said() { "$CCP" "$@" 2>&1; }
has() { grep -F -- "$1" >/dev/null; }

# 1. Off by default.
check "off by default: a round by hand says how to turn it on" bash -c "'$CCP' tasks draft 2>&1 | grep -F 'set TASK_DRAFT to you or auto' >/dev/null"
"$CCP" up >/dev/null; wait_for "[ -f '$S/tasks/low' ]"; sleep 2
check "off: a low queue starts no round" bash -c "[ ! -e '$WORK/rounds' ] && [ ! -e '$D/at' ]"
tmux kill-window -t "=parallel:relay"
printf 'TASK_DRAFT=you\n' >>"$C"
check "doctor wants to know what to draft from" bash -c "'$CCP' doctor | grep -F 'TASK_DRAFT needs TASK_DRAFT_FROM' >/dev/null"
printf 'TASK_DRAFT_FROM="docs/ROADMAP.md docs/none.md"\n' >>"$C"
check "doctor names a file that is not there" bash -c "'$CCP' doctor | grep -F 'TASK_DRAFT_FROM: no file docs/none.md' >/dev/null"
printf 'TASK_DRAFT_FROM="docs/ROADMAP.md"\nTASK_DRAFT_GAP=2\n' >>"$C"
check "doctor is content once it is" bash -c "'$CCP' doctor | grep -F 'drafted from docs/ROADMAP.md when the queue runs low (they wait for your yes)' >/dev/null"

# 2. Low queue: the relay starts one round; its drafts wait.
"$CCP" up >/dev/null
check "a low queue starts a round, and its drafts wait" wait_for "[ -f '$D/wait/AUTO1.md' ] && [ -f '$D/wait/AUTO2.md' ]"
check "it read the newest base, not the old checkout" bash -c "grep -x 'new plan' '$WORK/saw' && grep -x 'old plan' '$R/docs/ROADMAP.md'"
check "in a worktree of its own" bash -c "[ \"\$(cat '$WORK/cwd')\" = '$D/work' ]"
check "allowed to read, and to write only into its own directory" bash -c "grep -E '^Read,Grep,Glob,Bash\(git log \*\),Bash\(git show \*\),Edit\(/$D/rounds/[^)]*/\*\*\)\$' '$WORK/args'"
sleep 5
check "no second round while drafts wait for a yes" rounds 1
check "none of them is in line or in PROMPT_DIR" bash -c "! ls '$S'/tasks/queue/*.task '$P'/AUTO*.md 2>/dev/null"
check "drafts lists them" bash -c "'$CCP' tasks drafts | grep -F 'AUTO2 · second' >/dev/null && '$CCP' status | grep -F 'tasks: 2 drafted, waiting for your yes' >/dev/null"
check "the wake is told" grep -q TASKS_DRAFTED "$S/relay/log/wake.log"

# 3. drop and accept.
check "drop turns one down" bash -c "'$CCP' tasks drop AUTO2 | grep -x 'turned down: AUTO2' >/dev/null && [ -f '$D/dropped/AUTO2.md' ]"
"$CCP" hold "a test" >/dev/null
check "accept puts the other in line" bash -c "'$CCP' tasks accept AUTO1 | grep -x 'in line: AUTO1' >/dev/null && [ -f '$P/AUTO1.md' ] && [ ! -e '$D/wait/AUTO1.md' ]"
check "a code that does not wait is refused" bash -c "! '$CCP' tasks accept AUTO1 2>/dev/null && ! '$CCP' tasks drop ../x 2>/dev/null"
sleep 4; check "no round under a hold" rounds 1
echo 'exit 1' >"$WORK/round.sh"; "$CCP" release >/dev/null
check "lane B runs the accepted task" wait_for "grep -qs /AUTO1.md '$HOME/claude-args-B'"
sleep 1; "$CCP" "done" AUTO1 --lane B >/dev/null   # a free lane and nothing to give it: low again

# 4. Failures: the relay stops after three in a row; a round by hand that works starts it again.
check "after three failures it stops, and says so" wait_for "grep -q '(3 in a row: no more until' '$LOG'" 200
n="$(grep -c '' "$WORK/rounds")"; sleep 5; check "and no more are started" rounds "$n"
check "doctor says so" bash -c "'$CCP' doctor | grep -F 'drafting failed 3 times in a row' >/dev/null"

# 5. Bad drafts are refused, with those that wait for them; names it was not given are ignored.
tmux kill-window -t "=parallel:relay"
cat >"$WORK/round.sh" <<'R'
set -- $names
printf '# %s · no files\n' "${1%.md}" >"$dir/$1"
printf '# %s · waits for it\n**Files:** x\n**After:** %s\n' "${2%.md}" "${1%.md}" >"$dir/$2"
printf '# %s · fine\n**Files:** y\n' "${3%.md}" >"$dir/$3"
printf '# EVIL · x\n**Files:** y\n' >"$dir/EVIL.md"
R
said tasks draft >"$WORK/out"
check "one without Files is refused" bash -c "grep -F 'AUTO3: no **Files:** line' '$WORK/out' >/dev/null && [ -f '$D/bad/AUTO3.md' ]"
check "and the one that waits for it" bash -c "grep -F 'AUTO4: it waits for AUTO3, which was refused' '$WORK/out' >/dev/null && [ ! -e '$D/wait/AUTO4.md' ]"
check "the good one waits, under a number never used before" test -f "$D/wait/AUTO5.md"
check "a file under another name is ignored" bash -c "[ ! -e '$D/wait/EVIL.md' ]"
check "the round was told what was turned down and what ran" bash -c "grep -F 'AUTO2 · second (drafted before and turned down)' '$WORK/prompt' >/dev/null && grep -E '^- AUTO1 \(lane B' '$WORK/prompt' >/dev/null"
check "a round that works clears the failures" bash -c "[ ! -e '$D/fails' ]"
cat >"$WORK/round.sh" <<'R'
set -- $names; echo secret >"$dir/real"; ln -s "$dir/real" "$dir/$1"
printf '# %s · unknown\n**Files:** z\n**After:** NEVER\n' "${2%.md}" >"$dir/$2"; printf '# OTHER · x\n**Files:** z\n' >"$dir/$3"
R
"$CCP" tasks drop all >/dev/null; said tasks draft >"$WORK/out"
check "a link, an unknown After and a wrong heading are refused" bash -c "grep -F 'not a plain file' '$WORK/out' >/dev/null && grep -F 'it waits for NEVER' '$WORK/out' >/dev/null && grep -F 'its heading does not start with its code' '$WORK/out' >/dev/null"

# 6. Nothing left: said once, and no more until the sources change.
echo 'echo "All of it is done." >"$dir/NONE.md"' >"$WORK/round.sh"; said tasks draft >"$WORK/out"
check "nothing left to draft is said, with why" grep -q 'nothing left to draft: All of it is done' "$WORK/out"
n="$(grep -c '' "$WORK/rounds")"; "$CCP" tasks draft --auto
check "the relay's rounds then cost nothing" rounds "$n"
echo "newer plan" >"$WORK/other/docs/ROADMAP.md"; G -C "$WORK/other" commit -qam newer; git -C "$WORK/other" push -q origin main
cp "$WORK/two.sh" "$WORK/round.sh"

# 7. auto: drafts join the queue at once and run.
printf 'TASK_DRAFT=auto\n' >>"$C"; "$CCP" up >/dev/null
check "with auto a change to the roadmap brings tasks, straight into the queue" wait_for "[ \"\$(grep -c ': drafted, now in line' '$LOG')\" -ge 2 ]" 200
x="$(sed -n 's/.*TASK \(AUTO[0-9]*\): drafted, now in line.*/\1/p' "$LOG" | sed -n 2p)"
check "and a free lane runs the first" wait_for "grep -qs '/$x.md' '$HOME/claude-args-B'"
check "nothing waits for a yes" bash -c "'$CCP' tasks drafts | grep -x 'no drafts wait' >/dev/null"
check "the relay logged no script errors" bash -c "! grep 'cc-parallel: line' '$S/relay/log/relay.err'"
echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
