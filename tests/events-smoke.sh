#!/usr/bin/env bash
# tests/events-smoke.sh: a lane's change, its STOP and the events of a wake run are reported once, also when the relay, the
# wake's batch or its run is killed. No agent runs: the lanes' hooks are called by hand, and a stub stands in for WAKE_CMD.
# Needs tmux and git. Run from the repo root: bash tests/events-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-ev.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory"; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpev.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; } && [ -n "$TMUX_TMPDIR" ] || { echo "no directory for the test's own tmux server"; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin"; export PATH="$WORK/bin:$PATH"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "$((${2:-120} * 5 / 2))"); do eval "$1" && return 0; sleep 0.1; done; return 1; }   # CONDITION [QUARTER-SECONDS]
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

S="$XDG_STATE_HOME/cc-parallel"; LOG="$S/relay/log/relay.log"; WL="$S/relay/log/wake.log"; W="$S/wake"; K="$WORK/k"; CH="$WORK/changes"
mkdir -p "$K"; : >"$CH"
# WAKE_CMD: keeps each run's events and attempt, says when two run at once, and stays while $K/hold is there. "alone" in
# $K/end makes it end by killing its batch first, "crash" by killing both.
cat >"$WORK/bin/stub" <<STUB
#!/bin/sh
mkdir "$K/on" 2>/dev/null || echo x >>"$K/overlap"
n=\$(( \$(cat "$K/count" 2>/dev/null || echo 0) + 1 )); echo \$n >"$K/count"; echo \$\$ >"$K/pid"
echo "\$WAKE_ATTEMPT" >"$K/attempt.\$n"; cat "\$WAKE_EVENTS_FILE" >"$K/run.\$n"
while [ -e "$K/hold" ]; do sleep 0.1; done
rmdir "$K/on"
case "\$(cat "$K/end" 2>/dev/null)" in alone) kill -9 "\$(cat "$W/batch.d/pid")" ;; crash) kill -9 "\$(cat "$W/batch.d/pid")" \$\$ ;; esac
exit 0
STUB
chmod +x "$WORK/bin/stub"

R="$WORK/repo"; git init -q -b main "$R"; echo one >"$R/a.txt"; G -C "$R" add -A && G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 6 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'POLL=1\nHOLD_MIN_FREE_MB=\nWAKE_CMD="exec %s"\nWAKE_LANE_GLOBS="STOP=q*/STOP.md"\nON_CHANGE=%q\n' "$WORK/bin/stub" "echo \"\$LANE \$EVENT\" >>'$CH'" >>"$C"
printf 'WAKE_ADAPTIVE=off\nWAKE_BATCH_SLEEP=0\nWAKE_MIN_GAP=0\nWAKE_MAX_PER_HOUR=1000\nWAKE_RETRIES=2\nWAKE_RETRY_BACKOFF=1\nWAKE_RETRY_MAX_GAP=1\n' >>"$C"
hook() { echo '{}' | CC_PARALLEL_LANE="$1" "$CCP" hook "$2"; }   # LANE STATE, as the lane's own hooks say it
dir() { case "$1" in A) echo "$R" ;; *) echo "$R-lanes/${1,,}" ;; esac; }
stop() { mkdir -p "$(dir "$1")/$2"; echo x >"$(dir "$1")/$2/STOP.md"; }   # LANE NAME
relay_pid() { cat "$S/relay/log/relay.pid"; }
relay_kill() { kill -9 "$(relay_pid)"; wait_for '! kill -0 "$(relay_pid)" 2>/dev/null'; rmdir "$W/pending.lock" 2>/dev/null; }   # a lock it held would stop the wake for a minute
up_again() { tmux kill-window -t "=parallel:relay" 2>/dev/null; "$CCP" up --no-restore >/dev/null 2>&1; }
relay_again() { up_again; polls 1; }
polls() { for _ in $(seq 1 "$1"); do rm -f "${S:?}/relay/log/heartbeat"; wait_for "[ -s '$S/relay/log/heartbeat' ]" 60; done; }
events() { cat "$WL" 2>/dev/null | grep -c " EVENT $1 .*$2"; }   # LANE PATTERN -> how many were noted
changes() { grep -c "^$1 " "$CH"; }
runs() { cat "$K/count" 2>/dev/null || echo 0; }
ran() { cat "$K"/run.* 2>/dev/null | grep -c -- "$1"; }   # PATTERN -> in how many runs
quiet() { wait_for "[ ! -d '$W/batch.d' ] && [ ! -s '$W/pending' ]" 80; }
tree() { local p; echo "$1"; for p in $(ps -A -o pid= -o ppid= | awk -v p="$1" '$2 == p { print $1 }'); do tree "$p"; done; }   # PID and all below it
batch_pid() { cat "$W/batch.d/pid"; }
held_run() { : >"$K/hold"; r0="$(runs)"; stop "$1" "$2"; "$CCP" wake-scan "$1"; wait_for "[ \"\$(runs)\" = $((r0 + 1)) ]"; sleep 0.3; }   # LANE NAME: a run with this STOP, that stays
go_on() { rm -f "${K:?}/hold"; }
crash() { local -a p; mapfile -t p; [ "${#p[@]}" -gt 1 ] && kill -9 "${p[@]}" 2>/dev/null; rmdir "$K/on" 2>/dev/null; wait_for "! kill -0 ${p[0]:-0} 2>/dev/null" 20; }   # the pids on stdin

# 1. First starts.
for l in B C E F; do hook "$l" idle; done; hook A idle; stop A q0; hook D idle
"$CCP" up >/dev/null; polls 1
check "a first start reports no lane that was idle before" [ ! -s "$CH" ]
check "nor a STOP from before" [ "$(events A STOP) $(runs)" = "0 0" ]

# 2. What happens while no relay runs.
for l in A C F; do hook "$l" working; done; polls 2
relay_kill
stop A q1; hook A idle          # stopped, and says so
stop B q1                       # already idle: the file is all that is new
hook C waiting                  # no file
"$CCP" "done" T1 --lane D >/dev/null; hook D ended   # finished and gone
hook E working; hook E idle     # a whole turn, back to the same state
stop F q1; hook F working       # still on its turn
relay_again; wait_for '[ "$(ran D.done)" -ge 1 ]' 40; quiet
check "a STOP and a turn that ended while the relay was down are reported" [ "$(events A STOP) $(changes A)" = "1 1" ]
check "with the change itself" grep -qx 'A working->idle' "$CH"
check "so is a STOP of a lane that was idle all along" [ "$(events B STOP) $(changes B)" = "1 0" ]
check "a change with no file fires ON_CHANGE" [ "$(changes C)" = 1 ]
check "the DONE of a lane whose session has ended arrives" [ "$(events D DONE)" = 1 ]
check "a whole turn in the gap counts as a change" grep -qx 'E idle->idle' "$CH"
check "each reached one run" [ "$(ran 'A STOP') $(ran 'B STOP') $(ran 'D DONE')" = "1 1 1" ]
check "a lane still on its turn is not reported" [ "$(events F STOP) $(changes F)" = "0 0" ]
hook F idle; check "until the turn ends" wait_for '[ "$(events F STOP) $(changes F)" = "1 1" ]' 40
polls 1; quiet; a="$(grep -c EVENT "$WL") $(grep -c '' "$CH") $(runs)"
relay_kill; relay_again; tmux kill-window -t "=parallel:relay"; relay_again
check "two more restarts repeat nothing" [ "$(grep -c EVENT "$WL") $(grep -c '' "$CH") $(runs)" = "$a" ]
relay_kill; rm -f "${S:?}/relay/states"; relay_again
check "a start with no saved states, as after an upgrade, is quiet too" [ "$(grep -c EVENT "$WL") $(grep -c '' "$CH") $(runs)" = "$a" ]
relay_kill; stop B q2; mkdir "$W/pending.lock"; up_again; sleep 3; rmdir "$W/pending.lock"
check "a lock that a killed relay left delays the report and loses nothing" wait_for '[ "$(events B q2)" = 1 ]' 40
mkdir -p "$R-lanes/x1" "$S/scale"; echo "X1 local $(date +%s) - $R-lanes/x1" >>"$S/scale/lanes"; polls 2
relay_kill; stop X1 q1; hook X1 idle; relay_again
check "the first STOP of a lane that scale added is reported" wait_for '[ "$(events X1 STOP)" = 1 ]' 20
quiet

# 3. A batch that is killed.
held_run A qk1; relay_kill; tree "$(batch_pid)" | crash; go_on; relay_again
check "a batch and its run killed: the relay's start gives the events back" wait_for '[ "$(ran repo/qk1)" = 2 ]' 40
check "the run is told that it may be a repeat" [ "$(cat "$K/attempt.$(runs)")" = 2 ]
quiet; check "they come back once" [ "$(ran repo/qk1)" = 2 ]
held_run A qk2; relay_kill; tree "$(batch_pid)" | crash; go_on; stop B qk3; "$CCP" wake-scan B
check "a batch that takes over the token runs them, with the new event" wait_for "grep -q 'repo/qk2' '$K/run.$((r0 + 2))' 2>/dev/null && grep -q 'b/qk3' '$K/run.$((r0 + 2))'" 40
quiet; relay_again; check "once" [ "$(ran repo/qk2) $(ran b/qk3)" = "2 1" ]
held_run A qk4; tree "$(batch_pid)" | crash; go_on
check "killed under a running relay, they come back without a new event" wait_for '[ "$(ran repo/qk4)" = 2 ]' 40
quiet
held_run A qk5; relay_kill; relay_again; stop B qk5; "$CCP" wake-scan B; polls 1
check "a live batch is left alone by a new relay" [ "$(runs)" = $((r0 + 1)) ]
go_on; wait_for '[ "$(ran b/qk5)" = 1 ]'; quiet; check "and nothing of it is repeated" [ "$(ran repo/qk5) $(ran b/qk5)" = "1 1" ]
held_run A qk6; relay_kill; kill -9 "$(batch_pid)"; stop B qk6; relay_again; "$CCP" wake-scan B; polls 2
check "a run that outlives its batch gets no second one beside it" [ "$(runs)" = $((r0 + 1)) ]
go_on; check "what came meanwhile runs when it has ended" wait_for '[ "$(ran b/qk6)" = 1 ]' 40
quiet; check "and its own events do not, since it finished" [ "$(ran repo/qk6)" = 1 ]
held_run A qkt; kill "$(batch_pid)"; sleep 0.3; go_on; polls 2; quiet
check "nor do those of a run that finishes after its batch was told to stop" [ "$(ran repo/qkt)" = 1 ]
# timeout(1) of newer systems (coreutils on Ubuntu 26.04) takes its command with it when it is killed. Elsewhere, and on
# macOS, the command lives on, so a stand-in shows that case everywhere.
cat >"$WORK/bin/timeout" <<'STUB'
#!/bin/sh
[ "$1" = -k ] && shift 2
t="$1"; shift; "$@" & p=$!
( while [ "$t" -gt 0 ] && kill -0 $p 2>/dev/null; do sleep 1; t=$((t - 1)); done; [ "$t" -gt 0 ] || kill $p 2>/dev/null ) &
wait $p
STUB
chmod +x "$WORK/bin/timeout"
held_run A qk7; tree "$(batch_pid)" | grep -vx "$(cat "$K/pid")" | crash; mkdir "$K/on"; stop B qk7; "$CCP" wake-scan B; polls 2
check "nor does a run whose every parent was killed" [ "$(runs)" = $((r0 + 1)) ]
go_on; check "nobody saw how that one ended, so it is tried again" wait_for '[ "$(ran repo/qk7)" = 2 ]' 40
quiet; held_run A qk12; tree "$(batch_pid)" | grep -vx "$(cat "$K/pid")" | crash; P="$(cat "$K/pid")"; touch -t 202001010000 "$W"/runs/*.run; polls 2
check "one that is long past WAKE_TIMEOUT, with nobody left to stop it, is stopped and not repeated" bash -c "case \"\$(ps -o stat= -p $P)\" in ''|Z*) ;; *) false ;; esac && [ ! -e '$W/run' ] && [ $(ran repo/qk12) = 1 ]"
rm -f -- "${WORK:?}/bin/timeout"; go_on; quiet; echo alone >"$K/end"; stop A qk8; "$CCP" wake-scan A; wait_for '[ "$(ran repo/qk8)" -ge 1 ]'; polls 2; quiet
check "a run that finished as its batch was killed is not repeated" [ "$(ran repo/qk8)" = 1 ]
rm -f "${K:?}/end"; echo WAKE_TIMEOUT=2 >>"$C"; held_run A qk9; kill -9 "$(batch_pid)"; wait_for "! kill -0 $(cat "$K/pid") 2>/dev/null"; rmdir "$K/on"; go_on; polls 2; quiet
check "nor one that WAKE_TIMEOUT stopped after its batch was killed" [ "$(ran repo/qk9)" = 1 ]
echo WAKE_TIMEOUT=600 >>"$C"; echo crash >"$K/end"; stop A qk10; "$CCP" wake-scan A
check "a run that takes everything down each time is given up on" wait_for "grep -q 'gave up after 3 failed runs' '$WL'" 80
polls 2; check "after WAKE_RETRIES more tries, with its events kept" [ "$(ran repo/qk10) $(grep -c repo/qk10 "$W/pending")" = "3 1" ]
rm -f "${K:?}/end"; stop B qk10; "$CCP" wake-scan B; wait_for '[ "$(ran repo/qk10)" = 4 ]' 40; quiet

# 4. After a reboot the pids on file belong to other processes.
relay_kill; sleep 300 & P=$!
mkdir -p "$W/batch.d" "$W/batches" "$W/runs"; echo $P >"$W/batch.d/pid"; echo old-1 >"$W/run"; echo "$P 1" >"$W/runs/old-1.run"
echo "$(date -u +%FT%TZ) A STOP $R/qk11/STOP.md" >"$W/batches/old-1.events"; relay_again
check "a pid that is now another process's blocks no wake" wait_for '[ "$(ran repo/qk11)" = 1 ]' 40
kill $P; quiet
check "never two runs at once" [ ! -e "$K/overlap" ]
check "no record is left behind" bash -c "! ls '$W/run' '$W'/runs/*.run '$W'/*.new 2>/dev/null | grep ."

echo "$pass passed, $fail failed"
[ "$fail" = 0 ] || { tail -n 60 "$LOG" "$WL"; exit 1; }
