#!/usr/bin/env bash
# tests/resume-locks-smoke.sh: API_RESUME (a lane left on a dropped API call gets one resume line, capped per hour)
# and LOCKS (status shows the holder, an old lock is logged once, released copies are archived, never deleted).
# Needs tmux and git. Run from the repo root: bash tests/resume-locks-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-rl.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccprl.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin" "$WORK/stub"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-80}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

# A stub claude (a copy of bash named claude, as in smoke.sh): prints a dropped-call error, records every line it is
# sent, and prints the error again after each one, so the relay sees a fresh error screen each time.
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<'EOF'
printf '%s\n' "$@" >"$HOME/claude-args-$CC_PARALLEL_LANE"
n=0; quiet=0
err() { [ "$quiet" = 1 ] && return; n=$((n + 1)); printf '∷ API Error: Connection lost mid-response. (%s)\n❯ Resend your message to try again\n' "$n"; }
err
while IFS= read -r line; do
  case "$line" in
    finish) quiet=1; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do printf 'step %s done\n' "$i"; done; continue ;;
    again) quiet=0; err; continue ;;
  esac
  printf '%s\n' "$line" >>"$HOME/claude-input-$CC_PARALLEL_LANE"; [ "$line" = /exit ] && exit 0; err
done
EOF
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; git init -q -b main "$R"; G -C "$R" commit -q --allow-empty -m init
"$CCP" init --repo "$R" --lanes 2 >/dev/null
CONF="$XDG_CONFIG_HOME/cc-parallel/config"
LK="$WORK/locks/build.lock"; mkdir -p "$WORK/locks"
printf 'POLL=1\nCLAUDE_BIN=%q\nBUDGET_CHECK=100000\nAPI_RESUME_AFTER=2\nAPI_RESUME_MAX=2\nLOCKS="build=%s"\nLOCK_WARN_MIN=0\nLOCK_ARCHIVE_HOURS=0\nEFFORT_sprint=medium\n' \
  "$WORK/bin/claude" "$LK" >>"$CONF"
RL="$XDG_STATE_HOME/cc-parallel/relay/log/relay.log"

"$CCP" up >/dev/null
check "the relay starts" wait_for "[ -f '$XDG_STATE_HOME/cc-parallel/relay/log/heartbeat' ]"
printf '# T1\n' >"$HOME/Downloads/t1.md"
"$CCP" queue A t1.md opus task >/dev/null
check "the stub lane starts" wait_for "tmux capture-pane -p -t parallel:A | grep -q 'API Error: Connection lost'"
check "a task launch passes no --effort (EFFORT_task empty)" bash -c "! grep -qx -- --effort '$HOME/claude-args-A'"

# The lane went on after the error and finished: the old error is no longer the last thing on screen.
tmux send-keys -t parallel:A -l finish; tmux send-keys -t parallel:A Enter
check "the stub printed its later output" wait_for "tmux capture-pane -p -t parallel:A | grep -q 'step 12 done'"
CC_PARALLEL_LANE=A "$CCP" hook idle </dev/null >/dev/null 2>&1
sleep 5
check "an error with later output below it is not a dropped call" bash -c "! grep -q 'cut off by a dropped connection' '$HOME/claude-input-A' 2>/dev/null"
tmux send-keys -t parallel:A -l again; tmux send-keys -t parallel:A Enter

# Working: never typed into, however long the error shows.
CC_PARALLEL_LANE=A "$CCP" hook working </dev/null >/dev/null 2>&1
sleep 4
check "a working lane is not typed into" bash -c "! grep -q 'cut off by a dropped connection' '$HOME/claude-input-A' 2>/dev/null"

# Idle with the error standing still: one resume line.
CC_PARALLEL_LANE=A "$CCP" hook idle </dev/null >/dev/null 2>&1
check "an idle lane on a dropped call gets the resume line" wait_for "grep -q 'cut off by a dropped connection' '$HOME/claude-input-A' 2>/dev/null"
# The relay logs after it has typed the line, so on a slow machine the log can come a moment after the input.
check "the relay logs it with the error it saw" wait_for "grep -q 'API-RESUME A: typed the resume line (API Error: Connection lost)' '$RL'"
check "it waited for the error to stand still (not on first sight)" bash -c "[ \$(grep -c 'API-RESUME A: typed' '$RL') -eq 1 ]"
# The stub prints a fresh error: a second line is allowed (cap 2 an hour), a third is not.
check "a fresh error screen gets a second line" wait_for "[ \$(grep -c 'cut off by a dropped connection' '$HOME/claude-input-A') -eq 2 ]"
check "the hourly cap stops a third, and says so once" wait_for "grep -q 'API-RESUME A: not typed, 2 already this hour' '$RL'"
sleep 3
check "nothing more is typed past the cap" test "$(grep -c 'cut off by a dropped connection' "$HOME/claude-input-A")" -eq 2
check "the cap is logged once, not every poll" test "$(grep -c 'API-RESUME A: not typed' "$RL")" -eq 1

# Locks.
check "status: a free lock" bash -c "'$CCP' status 2>/dev/null | grep -q '^lock:   build free'"
mkdir "$LK"; echo "lane B, Q1, step 2" >"$LK/owner"
check "status: who holds it and for how long" bash -c "'$CCP' status 2>/dev/null | grep -Eq '^lock:   build held by lane B, Q1, step 2 for [0-9]+m'"
check "an old lock is logged" wait_for "grep -q 'LOCK build held by lane B, Q1, step 2 for' '$RL'" 120
sleep 14
check "and logged once, not every round" test "$(grep -c 'LOCK build held by' "$RL")" -eq 1
mv "$LK" "$LK.released-B-Q1-20260101T000000Z"
check "a released copy is moved into locks-archive" wait_for "[ -d '$WORK/locks/locks-archive/build.lock.released-B-Q1-20260101T000000Z' ]" 120
check "with its owner file (nothing deleted)" grep -q 'lane B' "$WORK/locks/locks-archive/build.lock.released-B-Q1-20260101T000000Z/owner"
check "the archiving is logged" wait_for "grep -q 'LOCK build: archived build.lock.released-B-Q1-20260101T000000Z' '$RL'" 10   # logged just after the move

# Off means off.
sed 's/^API_RESUME_AFTER=2$/API_RESUME="off"/' "$CONF" >"$CONF.n" && cat "$CONF.n" >"$CONF"
# bash ends the relay only when the command it is in returns: on a slow machine that took over a second, and `up` then
# found the old relay still running and started none. So wait until it is gone.
rp="$(cat "$XDG_STATE_HOME/cc-parallel/relay/log/relay.pid")"; kill "$rp"; wait_for "! kill -0 $rp 2>/dev/null"; "$CCP" up >/dev/null
cnt() { cat "$1" 2>/dev/null | grep -c 'cut off by a dropped connection'; }
printf '# T2\n' >"$HOME/Downloads/t2.md"; "$CCP" queue B t2.md opus sprint >/dev/null
check "lane B starts" wait_for "tmux capture-pane -p -t parallel:B | grep -q 'API Error'"
check "a sprint launch passes --effort medium (EFFORT_sprint)" bash -c "grep -A1 -x -- --effort '$HOME/claude-args-B' | grep -qx medium"
CC_PARALLEL_LANE=B "$CCP" hook idle </dev/null >/dev/null 2>&1
sleep 6
check "API_RESUME=off types nothing" test "$(cnt "$HOME/claude-input-B")" -eq 0

echo "resume-locks-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
